"""检查移动后的 Windows 内核。运行测试只加载本地页面，并使用一次性资料目录。"""
import argparse
import configparser
import hashlib
import json
import os
from pathlib import Path
import struct
import subprocess
import tempfile

GECKO = "162.0.1"
CHROME = "162.0.8228.0"
BRANDS = {"gecko": "IsletGecko", "chromium": "IsletChromium"}
FILES = {
    "gecko": ["firefox.exe", "xul.dll", "mozglue.dll", "nss3.dll", "plugin-container.exe",
              "omni.ja", "browser/omni.ja", "application.ini", "vcruntime140.dll",
              "vcruntime140_1.dll", "msvcp140.dll", "msvcp140_atomic_wait.dll"],
    "chromium": ["chrome.exe", "chrome_proxy.exe"] + [CHROME + "/" + name for name in (
        "chrome.dll", "chrome_elf.dll", CHROME + ".manifest", "icudtl.dat", "resources.pak",
        "chrome_100_percent.pak", "locales/en-US.pak", "libEGL.dll", "libGLESv2.dll",
        "v8_context_snapshot.bin")],
}


def check_layout(root, engine):
    for path in root.rglob("*"):
        # 拒绝指向构建缓存的链接和 Windows 目录联接，防止拷到另一台机器后失效。
        if path.is_symlink() or getattr(path.lstat(), "st_file_attributes", 0) & 0x400:
            raise ValueError(f"不允许链接 {path}")
    for name in FILES[engine]:
        path = root / name
        if not path.is_file() or not path.stat().st_size:
            raise ValueError(f"缺少运行文件 {path}")
        if path.suffix.lower() in (".dll", ".exe"):
            with path.open("rb") as stream:
                header = stream.read(64)
                if len(header) != 64 or header[:2] != b"MZ":
                    raise ValueError(f"无效 PE {path}")
                stream.seek(struct.unpack_from("<I", header, 60)[0])
                if stream.read(6) != b"PE\0\0\x64\x86":
                    raise ValueError(f"需要 AMD64 {path}")
    if engine == "gecko":
        # 上游 build/moz.build 只在显示名与基础名不同时才会生成 CodeName。
        # 缺省时沿用 Name，但显式错误的 CodeName、Name 或 Version 一律拒绝。
        ini = configparser.ConfigParser(interpolation=None)
        ini.read(root / "application.ini", encoding="utf-8-sig")
        app = ini["App"]
        if (app.get("Name") != BRANDS["gecko"] or app.get("Version") != GECKO
                or app.get("CodeName", app.get("Name")) != BRANDS["gecko"]):
            raise ValueError(f"Gecko 品牌或版本不符 {app.get('Name')} {app.get('CodeName')} {app.get('Version')}")


def accept(root, engine):
    check_layout(root, engine)
    exe = root / FILES[engine][0]
    # 从资源表读取实际产品名。通过环境变量传路径，避免把路径拼入 PowerShell 代码。
    script = ("$v=[Diagnostics.FileVersionInfo]::GetVersionInfo($env:ISLET_EXE); "
              "if ($v.ProductName -cne $env:ISLET_PRODUCT) {throw $v.ProductName}; "
              "if ($env:ISLET_PRODUCT -eq 'IsletChromium' -and "
              "$v.ProductVersion -ne '" + CHROME + "') {throw $v.ProductVersion}")
    subprocess.run(["powershell.exe", "-NoProfile", "-NonInteractive", "-Command", script],
                   env=dict(os.environ, ISLET_EXE=str(exe), ISLET_PRODUCT=BRANDS[engine]), check=True)
    for blocked in (False, True):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp).resolve()
            profile = folder / "profile"
            profile.mkdir()
            page = folder / "test.html"
            page.write_text("<!doctype html><title>Islet</title><p>Local test</p>", encoding="utf-8")
            png = folder / "result.png"
            env = dict(os.environ, APPDATA=tmp, LOCALAPPDATA=tmp, MOZ_CRASHREPORTER_DISABLE="1")
            if engine == "gecko":
                (profile / "user.js").write_text(
                    'user_pref("islet.privacy.blockOfflineAudio", ' + json.dumps(blocked) + ');\n'
                    'user_pref("browser.shell.checkDefaultBrowser", false);\n', encoding="utf-8")
                args = ["-no-remote", "-profile", profile, "-headless", "-screenshot", png]
            else:
                args = ["--headless", "--no-first-run", "--no-default-browser-check",
                        "--disable-background-networking", "--user-data-dir=" + str(profile),
                        "--screenshot=" + str(png)]
                if blocked:
                    args.append("--disable-blink-features=IsletRendererInfo,IsletDeviceMemory,IsletOfflineAudio")
            subprocess.run([exe, *args, page.as_uri()], cwd=folder, check=True, env=env, timeout=120)
            if not png.read_bytes().startswith(b"\x89PNG\r\n\x1a\n"):
                raise ValueError("未生成有效截图")
    print("启动与截图通过", root)


def inventory(root):
    # 验收后覆盖所有文件，包括静态检查没有逐一列举的语言包和辅助进程。
    entries = {}
    for path in sorted((root / "Kernels").rglob("*")):
        if path.is_file():
            with path.open("rb") as stream:
                entries[path.relative_to(root).as_posix()] = hashlib.file_digest(stream, "sha256").hexdigest()
    return entries


def write_manifest(root):
    (root / "sha256.json").write_text(json.dumps(inventory(root), indent=2), encoding="utf-8")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--engine", choices=["both", *BRANDS], default="both")
    parser.add_argument("--static", action="store_true", help="只查文件、架构和摘要，不运行程序")
    args = parser.parse_args()
    root = args.output.resolve()
    engines = list(BRANDS) if args.engine == "both" else [args.engine]
    for name in engines:
        check_layout(root / "Kernels" / BRANDS[name], name)
    if inventory(root) != json.loads((root / "sha256.json").read_text(encoding="utf-8")):
        raise ValueError("文件集合或摘要不符")
    if not args.static:
        for name in engines:
            accept(root / "Kernels" / BRANDS[name], name)
    print("验收通过", root)
