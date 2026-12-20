"""生成可审阅的源码包和包含独立浏览器的本机开发包。"""
from pathlib import Path
from zipfile import ZipFile, ZIP_DEFLATED
import os
import subprocess
import tempfile

project = Path(__file__).resolve().parent.parent
os.chdir(project)
dist = project / "dist"
dist.mkdir(exist_ok=True)

# 源码采用明确的文件清单，不打入日志、浏览器数据、代理缓存和编译中间文件。
with ZipFile(dist / "Islet-source.zip", "w", ZIP_DEFLATED) as source:
    for name in ("README.md", "Package.swift", ".gitignore", "Resources", "Sources", "Tests", "docs",
                 "examples", "licenses", "scripts", "Kernel", "Design", "Site"):
        path = Path(name)
        for item in sorted(path.rglob("*")) if path.is_dir() else [path]:
            if "node_modules" in item.parts or item.is_symlink() or not item.is_file() or "__pycache__" in item.parts:
                continue
            if item.name != ".DS_Store" and item.suffix.lower() not in {".pyc", ".zip", ".dmg", ".p12", ".key"}:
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
        run("ditto", "--norsrc", dist / app, folder / app)
        run("codesign", "--verify", "--deep", "--strict", folder / app)
    for file in ("IsletDeviceTest.html","run.py"):
        run("ditto", "--norsrc", "Kernel/QA/" + file, folder / "Gecko-QA" / file)
    run("ditto", "--norsrc", "docs/Gecko-QA.md", folder / "Gecko-QA/README.md")
    run("ditto", "--norsrc", "docs/AdsPower功能对比.md", folder / "AdsPower功能对比.md")
    run("ditto", "--norsrc", dist / "Islet-source.zip", folder / "Islet-source.zip")
    run("ditto", "--norsrc", "docs/版本与部署.md", folder / "版本与部署.md")
    run("ditto", "--norsrc", "docs/IsletGecko.md", folder / "IsletGecko.md")
    run("ditto", "-c", "-k", "--norsrc", "--keepParent", folder,
        dist / name)
