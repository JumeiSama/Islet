"""只读安装包的组件信息。不访问登录帐号、运行中的进程或用户资料目录。"""
import io
import json
import zipfile
import plistlib
import struct
import sys
from pathlib import Path


def inspect(app):
    contents = app / "Contents"
    with (contents / "Info.plist").open("rb") as src:
        info = plistlib.load(src)
    framework = contents / "Frameworks/Electron Framework.framework/Resources/Info.plist"
    with framework.open("rb") as src:
        electron = plistlib.load(src)
    print("应用版本", info["CFBundleShortVersionString"])
    print("Electron", electron.get("CFBundleShortVersionString", electron.get("CFBundleVersion", "已检测到")))
    with (contents / "Resources/app.asar").open("rb") as src:
        # ASAR 文件头有两段 pickle。长度字段含对齐填充，实际 JSON 目录长度由第四个数给出。
        _, header_size, _, length = struct.unpack("<4I", src.read(16))
        if not 0 < length <= header_size <= 64 * 1024 * 1024:
            raise ValueError("无法识别 ASAR 索引")
        files = json.loads(src.read(length))["files"]
        print("归档根目录", ", ".join(files))

        def entry(path):
            item = {"files": files}
            for part in path.split("/"):
                item = item["files"][part]
            return item

        def read(path, limit):
            item = entry(path)
            if item["size"] > limit or "offset" not in item:
                raise ValueError("归档项大小或位置不符合预期")
            src.seek(8 + header_size + int(item["offset"]))
            return src.read(item["size"])

        package = json.loads(read("package.json", 1024 * 1024))
        print("主进程入口", package["main"])
        print("直接依赖", ", ".join(sorted(package["dependencies"])))
        # 只展示选定依赖的存在性。归档里含有某个包并不代表运行时一定使用它。
        modules = entry("node_modules")["files"]
        print("代理相关模块", ", ".join(sorted(k for k in modules if "proxy" in k or k == "socks")))
        path = "dist/static/browser"
        for platform, folder in entry(path)["files"].items():
            for name, item in folder.get("files", {}).items():
                print(f"{path}/{platform}/{name}  {item.get('size', 0):,} B")
                if name != "chrome.zip":
                    continue
                # 只读取嵌套 ZIP 的中央目录和结尾记录，既不解压也不执行浏览器。
                start = 8 + header_size + int(item["offset"])
                src.seek(start + item["size"] - 22)
                end = src.read(22)
                magic, _, _, _, count, size, offset, comment = struct.unpack("<4s4H2LH", end)
                if (magic != b"PK\x05\x06" or comment or size > 8 * 1024 * 1024
                        or offset + size + 22 != item["size"]):
                    print("跳过格式不匹配的 ZIP 目录")
                    continue
                src.seek(start + offset)
                with zipfile.ZipFile(io.BytesIO(src.read(size) + end)) as archive:
                    print("ZIP 目录项", count)
                    for member in archive.namelist():
                        if "/Contents/MacOS/" in member and not member.endswith("/"):
                            print("  启动组件", member)
        # 仅统计公开 Chromium 参数的字面量命中，不反混淆或导出 JS。
        js = read("dist/main.js", 64 * 1024 * 1024)
        for switch in ["--user-data-dir", "--proxy-server", "--lang=", "--window-size", "--disable-webgl"]:
            print(switch, js.count(switch.encode()), "次明文命中")


if __name__ == "__main__":
    inspect(Path(sys.argv[1] if len(sys.argv) > 1 else "/Applications/AdsPower Global.app"))
