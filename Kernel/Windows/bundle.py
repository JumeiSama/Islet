"""在独立 Windows x64 验收机合并三个可信构建。脚本没有发布凭据，也不修改草稿。"""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
from zipfile import ZipFile

import verify


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def check_manager(archive, expected_hash):
    # 摘要须来自管理器构建日志。只接受标准应用目录，拒绝预先夹带内核或自测结果。
    if digest(archive) != expected_hash.lower():
        raise ValueError("管理器 ZIP 摘要不符")
    with ZipFile(archive) as z:
        files = set()
        for entry in z.infolist():
            path = entry.filename.rstrip("/")
            segments = path.split("/")
            if (segments[0] != "Islet" or "\\" in path or ":" in path
                    or any(s in ("", ".", "..") or s.endswith((" ", ".")) for s in segments)
                    or path.lower().startswith("islet/kernels/") or path.lower() == "islet/self-test.log"
                    or path.lower() in files or entry.external_attr >> 28 == 10):
                raise ValueError("管理器归档包含冲突或非法路径")
            files.add(path.lower())
        for name in ("Islet.exe", "Islet.pri", "App.xbf", "mihomo.exe", "KernelFeed.pub",
                     "bridge/IsletBridge.exe", "bridge/swiftCore.dll"):
            record = z.getinfo("Islet/" + name)
            if record.file_size < 1 or record.is_dir():
                raise ValueError("缺少管理器组件 " + name)


def check_kernel(source, engine):
    # 只能从指定内核目录复制。额外核对本次自编译携带的源码补丁，避免误用官方浏览器。
    brand = verify.BRANDS[engine]
    folder = source / "Kernels" / brand
    verify.check_layout(folder, engine)
    if verify.inventory(source) != json.loads((source / "sha256.json").read_text(encoding="utf-8")):
        raise ValueError("内核摘要或文件集合不符 " + brand)
    patch = engine + ".patch"
    # inventory 已逐字节验证原包。跨 Windows 与 macOS 工作树比较补丁时，
    # 只统一 Git 自动转换的 CRLF 与 LF，其他字节（包括行尾空格）必须相同。
    def source_bytes(file):
        return file.read_bytes().replace(b"\r\n", b"\n")
    if source_bytes(folder / "IsletSource" / patch) != source_bytes(Path(__file__).with_name(patch)):
        raise ValueError("内核补丁版本不符 " + brand)
    return folder


def require_launch(report):
    lines = set(report.read_text(encoding="utf-8-sig").splitlines())
    for brand in verify.BRANDS.values():
        if "PASS isolated launch and stop " + brand not in lines:
            raise ValueError("整包缺少实际启停记录 " + brand)
    if "PASS desktop self-test" not in lines or "PASS Mihomo HTTP forwarding via loopback" not in lines:
        raise ValueError("管理器或 Mihomo 验收未完成")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("manager", "gecko", "chromium", "output"):
        parser.add_argument("--" + name, required=True, type=Path)
    parser.add_argument("--manager-sha256", required=True)
    args = parser.parse_args()
    if sys.platform != "win32" or sys.maxsize <= 2**32:
        parser.error("仅支持 Windows x64")
    target = args.output.resolve()
    if target.exists():
        parser.error("请使用新的输出目录")
    check_manager(args.manager, args.manager_sha256)
    folders = {engine: check_kernel(getattr(args, engine), engine) for engine in verify.BRANDS}
    target.parent.mkdir(parents=True, exist_ok=True)
    # 先在同一卷完成两轮验证，成功后才原子移动到输出目录，避免误发半成品。
    with TemporaryDirectory(dir=target.parent) as tmp:
        work = Path(tmp)
        app = work / "Islet"
        with ZipFile(args.manager) as z:
            z.extractall(work)
        for engine, folder in folders.items():
            dest = app / "Kernels" / verify.BRANDS[engine]
            shutil.copytree(folder, dest)
            verify.accept(dest, engine)
        verify.write_manifest(app)
        subprocess.run([app / "Islet.exe", "--self-test"], cwd=app, check=True, timeout=200)
        if verify.inventory(app) != json.loads((app / "sha256.json").read_text(encoding="utf-8")):
            raise ValueError("浏览器启动后内核目录有变化")
        report = app / "self-test.log"
        require_launch(report)
        release = work / "release"
        release.mkdir()
        report = report.rename(release / "Windows-dual-acceptance.txt")
        # 双内核包采用独立说明，防止把管理器预览包的缺件说明带入正式验收。
        (app / "README.md").write_text(
            "# Islet Windows x64 双内核验收包\n\n完整解压后运行 Islet.exe。"
            "在环境编辑器选择 IsletGecko 或 IsletChromium。"
            "请保留 bridge、Kernels 及其他运行文件。内核更新源需单独配置。\n",
            encoding="utf-8")
        archive = Path(shutil.make_archive(str(release / "Islet-Windows-x64-Dual"), "zip", work, "Islet"))
        with ZipFile(archive) as z:
            if z.testzip() is not None:
                raise ValueError("最终 ZIP 校验失败")
        (release / "SHA256SUMS-Dual.txt").write_text(
            "".join(f"{digest(f)}  {f.name}\n" for f in (archive, report)), encoding="utf-8", newline="\n")
        release.rename(target)


if __name__ == "__main__":
    main()
