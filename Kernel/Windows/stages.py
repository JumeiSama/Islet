"""在不同的临时 Windows 主机之间移交 Chromium 中间对象。这里没有发布步骤。"""
import hashlib
import os
from pathlib import Path
import re
import subprocess
import time

TARGET = "chrome/installer/mini_installer:mini_installer_archive"
# 只使用上游图中实际引用、可直接写进 Ninja 的对象名。遇到空格等需要转义的
# 特殊路径，留给最后的标准归档目标构建，不猜测 Windows 参数的转义方式。
OUTPUT = re.compile(rb'(?:^|\s)/Fo"?(obj[\\/][a-zA-Z0-9_./\\+@-]+\.obj)"?(?=\s|$)', re.I)
STATE = (".siso_deps", ".siso_fs_state", ".siso_filegroups")
ARCHIVE = "islet-progress.7z"


def objects(commands):
    result = {}
    for command in commands:
        found = OUTPUT.search(command)
        if found:
            name = found.group(1).decode("ascii").replace("\\", "/")
            if ".." in name.split("/"):
                raise ValueError("无效对象路径")
            result[name] = None
    return list(result)


def plan(src, out, env):
    # ninja 仅展开目标图，不执行命令。编译统一交给 Chromium 的 Siso，
    # 这样每个批次正常退出时都能写完整的依赖、命令和文件状态。
    ninja = src / "third_party/ninja/ninja.exe"
    with subprocess.Popen([ninja, "-C", out, "-t", "commands", TARGET], cwd=src,
                          env=env, stdout=subprocess.PIPE) as process:
        names = objects(process.stdout)
        if process.wait() or len(names) < 10000:
            raise RuntimeError(f"无法获取 Chromium 的实际编译目标，共 {len(names)} 项")
    return names


def batch_file(folder, names):
    # Siso 不支持 Ninja 的 include，使用 subninja 引入 GN 原图。
    # 不修改原始 build.ninja，更不会把半成品注册为最终归档。
    (folder / "islet-batch.ninja").write_text(
        "subninja build.ninja\nbuild islet_batch: phony " + " ".join(names) + "\n",
        encoding="ascii", newline="\n")


def checkpoint(folder, archive, remaining):
    # 只转移本次编译的目标文件及 Siso 判定是否需要重新编译的元数据。
    # 不上传 SDK、源码树、可执行工具、环境变量文件、构建日志或用户目录。
    if not all((folder / file).is_file() for file in STATE[:2]):
        raise RuntimeError("缺少 Siso 增量状态")
    files = [file for file in STATE if (folder / file).is_file()]
    files.extend(p.relative_to(folder).as_posix() for p in (folder / "obj").rglob("*.obj")
                 if p.is_file() and not p.is_symlink())
    (folder / "islet-files.txt").write_text("\n".join(files), encoding="utf-8")
    archive.unlink(missing_ok=True)
    subprocess.run(["7z.exe", "a", "-t7z", "-mx=3", "-mmt=4", "-ms=64m", "-scsUTF-8",
                    archive, "@islet-files.txt"], cwd=folder, check=True)
    # 两代缓存交替，给仓库已有的 Swift 与 WinUI 缓存保留空间。
    if archive.stat().st_size > 3800 * 1024**2:
        raise ValueError("缓存超过单段存储预算，停止后续构建")
    with archive.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
        print(f"digest={digest}", file=output)
        print(f"remaining={remaining}", file=output)
    print(f"中间缓存已生成，剩余 {remaining} 个对象，尚未形成浏览器成品", flush=True)


def compile_batches(src, out, env, command):
    folder = src / out
    archive = Path(os.environ["GITHUB_WORKSPACE"]) / ARCHIVE
    previous = env.get("PREVIOUS_DIGEST", "")
    if previous:
        # 只信任同一次工作流、前一段通过输出参数传来的摘要，禁止模糊缓存命中。
        with archive.open("rb") as stream:
            if hashlib.file_digest(stream, "sha256").hexdigest() != previous:
                raise ValueError("中间缓存摘要不符")
        subprocess.run(["7z.exe", "x", "-y", archive], cwd=folder, check=True)
    started = time.monotonic()
    names = plan(src, out, env)
    remaining = [name for name in names if not (folder / name).is_file()]
    print(f"实际目标 {len(names)}，本机仍需编译 {len(remaining)}", flush=True)
    if previous and len(remaining) > int(env["PREVIOUS_REMAINING"]) + 32:
        raise RuntimeError("上一段的目标文件未正确恢复")
    # 每段预留 SDK 安装、同步、压缩与上传的时间。首段先做短批次，
    # 用下一台独立主机验证缓存确实能恢复，再进入长时间编译。
    while remaining:
        count = 1200 if not previous else 600
        batch_file(folder, remaining[:count])
        subprocess.run([*command, "-f", "islet-batch.ninja", "islet_batch"], cwd=src,
                       env=env, check=True)
        pending = [name for name in remaining if not (folder / name).is_file()]
        if len(pending) >= len(remaining):
            raise RuntimeError("本段未产生新对象，停止以免重复消耗构建时间")
        remaining = pending
        elapsed = time.monotonic() - started
        print(f"本段用时 {elapsed / 60:.1f} 分钟，剩余 {len(remaining)} 个对象", flush=True)
        if not previous or elapsed >= 240 * 60:
            checkpoint(folder, archive, len(remaining))
            return False
    # 只有真正调用完整目标后才转入现有的品牌检查、启动截图和摘要验收。
    # Siso 检查所有对象的依赖和命令，缓存命中不能代替最终的完整构建。
    subprocess.run([*command, TARGET], cwd=src, env=env, check=True)
    return True
