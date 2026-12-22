#!/bin/bash
# 从同一次构建同步图标、演示窗口、文档和官网下载包。
# 所有截图由 Tests/Render.swift 在临时库渲染，避免把本机环境或订阅写入网页。
set -euo pipefail
cd "$(dirname "$0")/.."
python3 scripts/brand.py
bash scripts/build.sh render
bash scripts/build.sh
mkdir -p Design/Logo Site
cp Resources/Islet.svg Design/Logo/Islet.svg
cp Resources/Islet.svg Site/islet.svg
xcrun swift scripts/Icon.swift .build/Islet.iconset Design/Logo/Islet.png
cp dist/Islet.app/Contents/Resources/Islet.icns Design/Logo/
# 其他配色仅导出为品牌素材。Dock 始终使用石墨版，主题选择不会改动签名包。
for color in white blue sage iris sand; do
    name="Design/Logo/Islet-$color"
    xcrun swift scripts/Icon.swift ".build/$color.iconset" "$name.png" "$name.svg"
    iconutil -c icns ".build/$color.iconset" -o "$name.icns"
done
bash scripts/sync-previews.sh
