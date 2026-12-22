#!/bin/bash
# 只同步已经使用合成资料渲染的窗口，不触碰签名应用或品牌源文件。
# 先核对全部输出再复制，避免网站混用两次构建的组件或漏掉深色版本。
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p Design/Preview Site docs
files=( {home,editor,batch,network,tool-groups,tool-backup,tool-packages}{,-dark} home-{blue,sage,iris,sand}
    theme-settings proxies-dark proxies addons templates engines source-IsletChromium source-IsletGecko-dark deployment windows blink firefox region kernel
    parameters experiment protection device tool-cookies tool-links data incompatible tool-service restore-review )
for image in "${files[@]}"; do
    [[ -s ".build/$image.png" ]] || { echo "请先运行 ./scripts/build.sh render 缺少 $image.png" >&2; exit 1; }
done
cp .build/{home,editor,batch,network,tool-groups,tool-backup,tool-packages}{,-dark}.png Site/
cp .build/home-{blue,sage,iris,sand}.png Site/
cp .build/{theme-settings,proxies-dark}.png Design/Preview/
# 官网直接指向 GitHub Releases，避免将本机构建误当作公开版本。
cp .build/home.png docs/环境列表.png
cp .build/proxies.png docs/代理池.png
cp .build/addons.png docs/扩展中心.png
cp .build/templates.png docs/环境模板.png
cp .build/engines.png docs/内核管理.png
cp .build/source-IsletChromium.png docs/Chromium来源.png
cp .build/source-IsletGecko-dark.png docs/Gecko来源.png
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

cp .build/device.png docs/日常浏览.png
cp .build/data.png docs/数据管理.png
cp .build/tool-groups.png docs/代理组.png
cp .build/tool-backup.png docs/环境备份.png
cp .build/restore-review.png docs/恢复清单.png
cp .build/tool-cookies.png docs/Cookie管理.png
cp .build/tool-links.png docs/默认书签.png
cp .build/tool-packages.png docs/本地扩展.png
cp .build/tool-service.png docs/本机接口.png
cp .build/incompatible.png docs/兼容性提示.png
