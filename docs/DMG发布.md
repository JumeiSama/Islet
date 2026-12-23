# 双内核 DMG 的打包、验收与发布

## 安装与升级

[构建 17 预发布版 DMG](https://github.com/JumeiSama/Islet/releases/download/v0.10.0-build.17/Islet-Dual-macOS-arm64.dmg) · [DMG 校验值](https://github.com/JumeiSama/Islet/releases/download/v0.10.0-build.17/Islet-Dual-macOS-arm64.dmg.sha256)

适用于 Apple 芯片 Mac，需 macOS 14 或更新版本。应用采用本机临时签名，未经 Apple 公证。

1. 升级前先停止环境，退出旧管理器，备份 `~/Library/Application Support/Islet/`，保留旧应用与钥匙串。
2. 将 DMG 和同名的 `.dmg.sha256` 放在同一目录，在该目录运行 `shasum -a 256 -c Islet-Dual-macOS-arm64.dmg.sha256`。核对通过后打开 DMG。
3. 把左边的 Islet 拖到右边的「应用程序」。复制完成后推出磁盘，从「应用程序」打开 Islet。使用过旧 ZIP 时请核对 Dock 中的快捷方式是否指向新安装的应用。
4. 在现有环境的「基本信息」里选用「随包版」IsletChromium，确认内核信息显示「有序退出」。已固定的旧 r4 不会自动改用新内核。

DMG 的 `Islet.app/Contents/Helpers` 包含 Mihomo、IsletChromium、常规 IsletGecko 和独立 IsletGeckoQA。应用可整体移动。运行时下载的内核放在资料库，切换或回退不修改应用签名。使用双内核 ZIP 时仍需保留同级应用和 `Gecko-QA` 文件夹。

## 生成安装包

在 Apple 芯片 Mac 的项目根目录操作，使用 Xcode 命令行工具和 Python 3.11 或更高版本。首次打包会在 `.build/dmg/venv` 安装带 SHA-256 约束的打包依赖。构建常规 Gecko、Chromium 和独立 QA 后执行下列命令。

```bash
bash scripts/build.sh
ISLET_INCLUDE_CHROMIUM=1 python3 -B scripts/archive.py
python3 -B Tests/verify_dmg.py dist/Islet-Dual-macOS-arm64.dmg --full
```

使用 `ISLET_DIST_DIR` 时，管理器和归档命令需指向同一输出目录。另设 `ISLET_KERNEL_DIR` 可指定三份内核的位置。打包流程会从新生成的双内核 ZIP 生成同名 DMG 及独立校验文件。只重新打包镜像可运行 `bash scripts/dmg.sh dist/Islet-Dual-macOS-arm64.zip`。Gecko 单内核包与管理器独立包不触发 DMG。

- 脚本先核对原管理器和内核签名，仅在临时副本中嵌入内核、写布局标记并签署外层应用。三个内核的 CDHash 必须保持一致。检测到 Developer ID 管理器会停止，以免覆盖开发者签名。
- 打包命令会检查镜像、访达布局与 `/Applications` 快捷方式，将应用复制到临时目录，推出安装盘并严格验签。失败时命令返回非零，请勿上传旧产物。
- 只对可信来源的成品运行 `Tests/verify_dmg.py`。它会执行复制出的管理器读取实际内核路径。加 `--full` 后还会在登录的图形会话中验证 Chromium 退出与 Cookie 重开、Gecko QA、定位权限和双内核常规窗口。验收使用临时资料。

## 发布到 GitHub

随双内核 ZIP 一起上传 `Islet-Dual-macOS-arm64.dmg` 和 `Islet-Dual-macOS-arm64.dmg.sha256`。更新官网及 README 时，DMG 和校验链接需引用同一标签。ZIP、内核更新清单与独立内核附件继续沿用原发布流程。

[自动打包工作流](../.github/workflows/dual-dmg.yml)在正式版或预发布版发布时检查附件。已有镜像和校验文件时核对 GitHub 摘要，不重复上传。只有双内核 ZIP 时在 macOS 构建，验收后单独授权上传。没有双内核 ZIP 时跳过。若先发布再添加 ZIP，可在 Actions 的 Dual-kernel macOS DMG 中选择 Run workflow 并指定标签。通过其他 Actions 的默认 GITHUB_TOKEN 创建发行时，发布流程应直接上传本地生成的文件或显式触发该工作流。

构建 17 首次补发的 DMG 使用已发布 ZIP 的三个内核和增加内置布局识别的同版本管理器。旧 ZIP 的管理器仅识别同级内核，因此补发时通过 `--manager` 传入重新编译的管理器，先核对版本、构建号、最低系统和更新公钥。原标签和原 ZIP 保持不变，DMG 的对应源码见该发行说明。后续正常发布无需此参数。
