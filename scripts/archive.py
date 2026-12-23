"""生成可审阅的源码包和包含独立浏览器的本机开发包。"""
from pathlib import Path
from zipfile import ZipFile, ZIP_DEFLATED
import os
import subprocess
import tempfile

project = Path(__file__).resolve().parent.parent
os.chdir(project)
# 管理器和最终 ZIP 可以放到独立版本目录，常规内核始终来自显式的构建位置。
# 默认路径与既有构建命令兼容，也避免用正式版管理器搭配开发版说明书。
dist = Path(os.environ.get("ISLET_DIST_DIR") or project / "dist").resolve()
kernels = Path(os.environ.get("ISLET_KERNEL_DIR") or project / "dist").resolve()
dist.mkdir(parents=True, exist_ok=True)

# 源码采用明确的文件清单，不打入日志、浏览器数据、代理缓存和编译中间文件。
with ZipFile(dist / "Islet-source.zip", "w", ZIP_DEFLATED) as source:
    for name in ("README.md", "Package.swift", ".gitignore", ".github/workflows/dual-dmg.yml",
                 "Resources", "Sources", "Tests", "docs",
                 "examples", "licenses", "scripts", "Kernel", "Design", "Site"):
        path = Path(name)
        for item in sorted(path.rglob("*")) if path.is_dir() else [path]:
            if (set(item.parts) & {"node_modules", ".cache", ".build", "__pycache__", ".git"}
                    or item.is_symlink() or not item.is_file()):
                continue
            # 发布公钥属于程序输入。私钥、临时配置和任何环境备份都不应随源码分发。
            if item.name == ".DS_Store" or item.name.startswith(".env") or item.suffix.lower() in {
                ".pyc", ".zip", ".dmg", ".p12", ".key", ".pem", ".ed25519", ".isletenv", ".isletbackup",
            }:
                continue
            source.write(item, Path("Islet") / item)

# 保留原来的管理器独立包。完整版使用 ditto 保持 macOS 包结构和权限，
# 两个应用各自独立签名，更新浏览器无需重签管理器。
def run(*args):
    subprocess.run(args, check=True)

with tempfile.TemporaryDirectory(prefix="islet-release-") as temp:
    folder = Path(temp) / "Islet"
    folder.mkdir()
    # QA 内核保留在独立子目录，防止同名应用覆盖常规 Gecko，或被常规启动器选中。
    (folder / "Gecko-QA").mkdir()
    apps = ["Islet.app", "IsletGecko.app", "Gecko-QA/IsletGecko.app"]
    name = "Islet-Gecko-macOS-arm64.zip"
    # 双内核版单独打包，必须明确请求并通过全部签名检查。
    if os.environ.get("ISLET_INCLUDE_CHROMIUM") == "1":
        apps.append("IsletChromium.app")
        name = "Islet-Dual-macOS-arm64.zip"
    for app in apps:
        run("ditto", "--norsrc", (dist if app == "Islet.app" else kernels) / app, folder / app)
        run("codesign", "--verify", "--deep", "--strict", folder / app)
    for file in ("IsletDeviceTest.html","run.py"):
        run("ditto", "--norsrc", "Kernel/QA/" + file, folder / "Gecko-QA" / file)
    run("ditto", "--norsrc", "docs/Gecko-QA.md", folder / "Gecko-QA/README.md")
    # 保留指南之间的相对链接和真实截图。只纳入明确的文档/插图类型，避免云盘元数据进入产物。
    (folder / "docs").mkdir()
    for item in sorted(Path("docs").iterdir()):
        if item.is_file() and not item.is_symlink() and item.suffix in {".md", ".png"}:
            run("ditto", "--norsrc", item, folder / item)
    # 明确标识本地验证包，不能让用户把同一个上游版本当成正式更新。
    label = folder / "IsletChromium.app/Contents/Resources/IsletShutdownBuild"
    candidate = label.is_file() and label.read_bytes() == b"r4-local-relink"
    message = ("**本地退出修复验证版**　Chromium 使用 r4 框架和重新链接的入口，未经 Apple 公证。"
               "请查看[退出修复与验证](docs/Chromium退出修复.md)。\n\n" if candidate else "")
    (folder / "先读我.md").write_text(
        "# Islet 屿境浏览器\n\n" + message +
        "请保留同级应用及 Gecko-QA 目录，打开 Islet.app。升级前请先停止环境、备份资料库并保留钥匙串。\n\n"
        "[安装与升级](docs/版本与部署.md) · [数据管理](docs/数据管理.md) · [本机接口](docs/本机API.md)"
        " · [竞品对比与开发路线](docs/竞品对比与开发路线.md) · [内核来源](docs/内核来源与更新.md)\n\n"
        "核验脚本、维护文档中的源码引用和构建依赖说明见 Islet-source.zip。\n", encoding="utf-8")
    run("ditto", "--norsrc", dist / "Islet-source.zip", folder / "Islet-source.zip")
    run("ditto", "-c", "-k", "--norsrc", "--keepParent", folder,
        dist / name)

# 双内核版必须同时生成可拖动的 DMG 和独立的校验文件。使用刚生成的 ZIP
# 作为唯一输入，避免从默认 dist 目录捡到旧内核。打包或验收失败应中断发布。
if "IsletChromium.app" in apps:
    run("bash", project / "scripts/dmg.sh", dist / name)
