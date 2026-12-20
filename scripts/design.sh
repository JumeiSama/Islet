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
cp .build/{home,editor,batch,network}{,-dark}.png Site/
cp .build/home-{blue,sage,iris,sand}.png Site/
cp .build/{theme-settings,proxies-dark}.png Design/Preview/
# 官网直接指向 GitHub Releases，避免将本机构建误当作公开版本。
cp .build/home.png docs/环境列表.png
cp .build/proxies.png docs/代理池.png
cp .build/addons.png docs/扩展中心.png
cp .build/templates.png docs/环境模板.png
cp .build/engines.png docs/内核管理.png
cp .build/deployment.png docs/扩展部署.png
cp .build/windows.png docs/窗口同步.png
cp .build/batch.png docs/批量管理.png
# 编辑器与列表一同更新，避免说明书里仍然出现旧版控件。
cp .build/blink.png docs/Chromium隐私保护.png
cp .build/firefox.png docs/Firefox隐私保护.png
cp .build/region.png docs/代理地区.png
cp .build/kernel.png docs/内核测试.png
cp .build/parameters.png docs/指纹参数.png
cp .build/experiment.png docs/离线实验设置.png
cp .build/protection.png docs/隐私保护.png
