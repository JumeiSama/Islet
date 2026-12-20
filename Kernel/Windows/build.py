"""Windows x64 双内核。仅操作构建工具专属目录，复用已验证的源码和对象缓存。"""
import argparse
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

import verify

HERE = Path(__file__).resolve().parent
REV = "9f4260e1b9001cba8c27c9cc0a382a37884d1e24"
SHA512 = ("1346b00738c3e6ec2fc21203b1b82df9855b1642923cc05ac840d3af3d5301ab"
          "a6ea44e1f85fd3bb21d6bfebe723a84415e748b93a993b4302820ec2b4ab5f1a")
URL = "https://archive.mozilla.org/pub/firefox/releases/162.0.1/source/firefox-162.0.1.source.tar.xz"


def run(cwd, *args, env=None):
    print(">", *args, flush=True)
    subprocess.run(args, cwd=cwd, env=env, check=True)


def config(path, name):
    # Windows checkout 可能自动转 CRLF。shell 配置与补丁始终使用 LF。
    data = (HERE / name).read_text(encoding="utf-8").encode()
    if not path.exists() or path.read_bytes() != data:
        path.write_bytes(data)


def patch(src, engine):
    # 只接受完整原版或本版已完整应用的补丁。git apply 默认整批失败，不产生 .rej。
    env = dict(os.environ, GIT_CEILING_DIRECTORIES=str(src.parent))
    data = (HERE / (engine + ".patch")).read_text(encoding="utf-8").encode()
    args = ["git", "-c", "core.autocrlf=false", "apply", "--no-index", "-p1"]
    result = subprocess.run(args + ["--reverse", "--check"], cwd=src, input=data,
                            env=env, stderr=subprocess.PIPE)
    if result.returncode:
        subprocess.run(args, cwd=src, input=data, env=env, check=True)


def gecko(base, stage, jobs, prepare):
    src = base / "src"
    archive = base / "firefox.tar.xz"
    if not src.exists():
        if not archive.exists():
            part = archive.with_suffix(".part")
            run(base, "curl.exe", "-fL", "--proto", "=https", "--proto-redir", "=https",
                "--retry", "3", "-o", part, URL)
        else:
            part = archive
        with part.open("rb") as stream:
            if hashlib.file_digest(stream, "sha512").hexdigest() != SHA512:
                raise ValueError(f"Mozilla 源码摘要不符，检查 {part}")
        if part != archive:
            part.rename(archive)
        # 在同一卷解包，成功后整体换名，避免中断后误用残缺目录。
        with tempfile.TemporaryDirectory(dir=base) as tmp:
            # 托管机的 tar.exe 处理大 XZ 时长时间无输出。优先分阶段解开，
            # 每阶段都有独立返回码，避免管道只报告末尾命令的退出状态。
            if extractor := shutil.which("7z.exe"):
                run(base, extractor, "x", "-y", "-txz", "-o" + tmp, archive)
                run(base, extractor, "x", "-y", "-ttar", "-o" + tmp, Path(tmp) / "firefox.tar")
            else:
                run(base, "tar.exe", "-xf", archive, "-C", tmp)
            (Path(tmp) / "firefox-162.0.1").rename(src)
    if (src / "browser/config/version.txt").read_text().strip() != verify.GECKO:
        raise ValueError("Gecko 源码版本错误")
    patch(src, "gecko")
    config(src / "mozconfig", "mozconfig")
    if prepare:
        return
    env = dict(os.environ, MOZCONFIG=(src / "mozconfig").as_posix(),
               MOZ_DISABLE_TELEMETRY="1", MOZ_NOSPAM="1", PYTHONUTF8="1")
    run(src, sys.executable, "mach", "build", "-j", str(jobs), env=env)
    run(src, sys.executable, "mach", "package", env=env)
    # mach package 使用 browser/installer/package-manifest.in 并写入 dist/firefox。
    # 复制整个发行目录，不能使用带开发链接的 dist/bin。
    shutil.copytree(base / "obj/dist/firefox", stage, symlinks=True)
    return src


def chromium(base, stage, jobs, prepare):
    tools = Path(os.environ["ISLET_DEPOT_TOOLS"]).resolve()
    env = dict(os.environ, PATH=str(tools) + os.pathsep + os.environ["PATH"],
               DEPOT_TOOLS_WIN_TOOLCHAIN="0", DEPOT_TOOLS_UPDATE="0",
               GIT_CONFIG_COUNT="1", GIT_CONFIG_KEY_0="core.autocrlf", GIT_CONFIG_VALUE_0="false")
    src = base / "src"
    if not (base / ".gclient").exists():
        run(base, tools / "gclient.bat", "config",
            "https://chromium.googlesource.com/chromium/src.git", env=env)
    # 首次同步和失败重试固定 DEPS。随后只运行 hooks，避免覆盖本地品牌补丁。
    marker = base / ("synced-" + REV)
    if not marker.exists():
        run(base, tools / "gclient.bat", "sync", "--nohooks", "--no-history",
            "--revision", "src@" + REV, env=env)
    head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=src, text=True).strip()
    if head != REV:
        raise ValueError(f"Chromium 修订错误 {head}")
    marker.touch()
    patch(src, "chromium")
    if prepare:
        return
    run(src, tools / "gclient.bat", "runhooks", env=env)
    out = "out/IsletWin"
    (src / out).mkdir(parents=True, exist_ok=True)
    config(src / out / "args.gn", "args.gn")
    run(src, tools / "gn.bat", "gen", out, "--fail-on-unused-args", env=env)
    command = [tools / "autoninja.bat", "-C", out, "-j", str(jobs)]
    if env.get("ISLET_CHROMIUM_STAGED") == "1":
        import stages
        if not stages.compile_batches(src, out, env, command):
            return None
    else:
        run(src, *command, "chrome/installer/mini_installer:mini_installer_archive", env=env)
    # chrome.7z 内的 Chrome-bin 是可移动的版本程序集。保留 manifest 和版本子目录。
    with tempfile.TemporaryDirectory(dir=stage.parent) as tmp:
        run(src, "7z.exe", "x", "-y", "-o" + tmp, src / out / "chrome.7z")
        (Path(tmp) / "Chrome-bin").rename(stage)
    return src


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--work", required=True, type=Path)
    parser.add_argument("--output", type=Path, default=Path("dist/windows-x64"))
    parser.add_argument("--jobs", type=int, default=8)
    parser.add_argument("--engine", choices=["both", *verify.BRANDS], default="both")
    parser.add_argument("--prepare", action="store_true", help="只准备固定版本源码及补丁")
    args = parser.parse_args()
    work = args.work.resolve()
    output = args.output.resolve()
    if sys.platform != "win32" or sys.maxsize <= 2**32 or args.jobs < 1:
        parser.error("需要 Windows x64、64 位 Python 3.11+ 和正整数并发数")
    if not re.fullmatch(r"[A-Za-z]:[\\A-Za-z0-9_-]+", str(work)) or work == Path(work.anchor):
        parser.error(r"工作目录请用独立短路径，如 D:\ik")
    if output.is_relative_to(work) or work.is_relative_to(output):
        parser.error("构建缓存与发布目录必须分开")
    engines = list(verify.BRANDS) if args.engine == "both" else [args.engine]
    if not args.prepare and output.exists():
        parser.error("请指定尚不存在的输出目录，避免合并旧版本")
    work.mkdir(parents=True, exist_ok=True)
    if not args.prepare:
        output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=work if args.prepare else output.parent) as tmp:
        release = Path(tmp) / "release"
        for engine in engines:
            base = work / engine
            marker = base / ".islet-windows"
            base.mkdir(exist_ok=True)
            if not marker.exists() and any(base.iterdir()):
                parser.error(f"拒绝使用非专属目录 {base}")
            marker.touch()
            stage = release / "Kernels" / verify.BRANDS[engine]
            stage.parent.mkdir(parents=True, exist_ok=True)
            builder = gecko if engine == "gecko" else chromium
            src = builder(base, stage, args.jobs, args.prepare)
            if args.prepare:
                continue
            if engine == "chromium" and src is None:
                # 中间作业只输出可续编缓存，绝不创建通过验收的输出目录。
                if args.engine != "chromium":
                    raise RuntimeError("分段续编只能单独构建 Chromium")
                return
            notice = stage / "IsletSource"
            notice.mkdir()
            shutil.copyfile(src / "LICENSE", notice / "LICENSE")
            for file in ("build.py", "verify.py", "README.md", engine + ".patch",
                         "mozconfig" if engine == "gecko" else "args.gn"):
                shutil.copyfile(HERE / file, notice / file)
            if engine == "chromium":
                shutil.copyfile(HERE / "stages.py", notice / "stages.py")
            verify.accept(stage, engine)
        if not args.prepare:
            verify.write_manifest(release)
            release.rename(output)
            print(output)


if __name__ == "__main__":
    main()
