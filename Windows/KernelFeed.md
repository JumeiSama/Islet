# Islet Windows x64 内核发布

管理器从应用目录的 `KernelFeed.pub` 读取 Base64 编码的 32 字节 Ed25519 原始公钥。打包时复制仓库中的 `Resources/KernelFeed.pub`，保护管理器和公钥所在目录的写权限。换钥需要重新分发管理器。源目录只放清单和压缩包，私钥始终保存在签名机上。

## 配置与回退

在「内核管理」填写 HTTPS 目录或本地盘绝对目录，点击「验证并保存更新源」。不预设线上地址。HTTPS 地址不带凭据、查询串或片段，允许最多五次 HTTPS 重定向。两个内核分别检查、启用自动更新和切换历史版本。宿主在 UI 线程调用 `ScheduledAsync()`，每个开启自动更新的内核每 12 小时最多检查一次，忙时跳过。手动切换会暂停自动更新。

随附文件位于应用目录的 `Kernels/IsletGecko/firefox.exe` 和 `Kernels/IsletChromium/chrome.exe`。更新保存在 `Paths.Root/Kernels/<browser>/<sha256>/`，状态保存在 `Paths.Root/Kernels/win-x64.json`。切换时核验签名历史、PE 架构和文件版本。摘要覆盖安装时的 ZIP，安装后的文件仍依赖本机目录权限保护。请保留旧版本目录用于离线回退。系统浏览器和用户配置目录不参与更新。

## 清单格式

目录根部的 `catalog-win-x64.json` 是 UTF-8 JSON，最多 65,536 字节。字段 `payload` 为下列 UTF-8 JSON 原始字节的标准 Base64，`signature` 为对同一原始字节签名得到的 64 字节 Ed25519 签名的标准 Base64。不要签 Base64 文本。下例是解码后的结构，摘要和长度只作示意。

```json
{"schema":1,"platform":"win-x64","releases":[{"browser":"IsletGecko","version":"140.0.1","revision":1,"bytes":123456,"sha256":"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"}]}
```

每种内核最多一条，可单独发布。版本取主程序的数字 FileVersion，2 至 4 段，缺失段补零比较。同版本重建须递增正整数 revision。禁止复用同一构建编号替换内容。文件名由管理器生成，例如 `IsletGecko-140.0.1-r1-win-x64.zip`。签名只证明来源，首次安装仍应核对发布版本。已安装过的最高版本和随附版本构成更新下限。

## 在签名机打包

在仓库根目录准备 `build-win/IsletGecko/firefox.exe` 和 `build-win/IsletChromium/chrome.exe` 及各自完整依赖。仅使用自编译的 Windows x64 产物。将下面代码保存到工作区外的 `publish.py`，用 Python 3.10+ 和 `cryptography` 运行。调整版本号和修订号。环境变量 `ISLET_SIGNING_KEY` 指向与内置公钥配对的原始 32 字节私钥文件。脚本不生成或替换密钥。

```python
import base64, hashlib, json, os, re, stat, tempfile, zipfile
from pathlib import Path
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat

builds = [("IsletGecko", "140.0.1", 1), ("IsletChromium", "140.0.7339.16", 1)]
key = Ed25519PrivateKey.from_private_bytes(Path(os.environ["ISLET_SIGNING_KEY"]).read_bytes())
expected = base64.b64decode(Path("Resources/KernelFeed.pub").read_bytes().strip(), validate=True)
if key.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw) != expected:
    raise ValueError("签名密钥与管理器公钥不匹配")

def encode(data):
    return base64.b64encode(data).decode("ascii")

def pack(data):
    return json.dumps(data, separators=(",", ":")).encode("utf-8")

out = Path("feed-win-x64")
out.mkdir(exist_ok=True)
items = []
# 同卷暂存，所有包就绪后才替换清单，避免半成品被客户端读取。
with tempfile.TemporaryDirectory(dir=out) as tmp:
    for browser, version, revision in builds:
        exe = {"IsletGecko": "firefox.exe", "IsletChromium": "chrome.exe"}[browser]
        if not re.fullmatch(r"(0|[1-9][0-9]{0,7})(\.(0|[1-9][0-9]{0,7})){1,3}", version) or not 0 < revision <= 2147483647:
            raise ValueError("版本或修订号无效")
        root = Path("build-win") / browser
        name = f"{browser}-{version}-r{revision}-win-x64.zip"
        if (out / name).exists() or not (root / exe).is_file():
            raise ValueError("构建已存在或缺少主程序")
        archive = Path(tmp) / name
        total = 0
        with zipfile.ZipFile(archive, "x", zipfile.ZIP_DEFLATED, allowZip64=False) as z:
            for path in sorted(root.rglob("*")):
                info = path.lstat()
                if path.is_symlink() or getattr(info, "st_file_attributes", 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT:
                    raise ValueError(f"不允许链接 {path}")
                if path.is_dir():
                    continue
                total += info.st_size
                if not path.is_file() or info.st_size > 1_500_000_000 or total > 3_000_000_000 or len(z.filelist) >= 20000:
                    raise ValueError(f"文件类型、大小或数量超限 {path}")
                z.write(path, path.relative_to(root).as_posix())
        size = archive.stat().st_size
        if size > 900_000_000:
            raise ValueError("ZIP 超限")
        digest = hashlib.sha256()
        with archive.open("rb") as f:
            while block := f.read(1024 * 1024):
                digest.update(block)
        items.append(dict(browser=browser, version=version, revision=revision,
                          bytes=size, sha256=digest.hexdigest()))
    payload = pack(dict(schema=1, platform="win-x64", releases=items))
    catalog = Path(tmp) / "catalog-win-x64.json"
    catalog.write_bytes(pack(dict(payload=encode(payload), signature=encode(key.sign(payload)))))
    for archive in Path(tmp).glob("*.zip"):
        archive.rename(out / archive.name)
    catalog.replace(out / catalog.name)
```

先用本地 `feed-win-x64` 目录在 Windows x64 验证两个内核的安装、启动、回退与忙时保护。发布到 HTTPS 时先上传 ZIP，最后替换清单。使用普通单卷无注释 ZIP，主程序直接放在压缩包根部，文件名使用正斜杠。中央目录最多 16 MiB，禁用符号链接、重解析点、重复路径、设备名和备用数据流。清单签名不替代 Windows Authenticode 代码签名。
