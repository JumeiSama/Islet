#!/bin/bash
# 在当前 Mac 构建离线可运行的应用，不全局安装工具或写入 /Applications。
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $(uname -sm) == "Darwin arm64" ]] || { echo "需要 Apple Silicon Mac"; exit 1; }
# 开发预览可选独立输出目录，保留正式版包和已经固定的双内核。
out="${ISLET_DIST_DIR:-dist}"
mkdir -p .build/deps "$out"
# 编译中间产物放入临时目录。Documents 启用云同步时会生成重名 .o，不能通配链接整个工作区。
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/obj"
export MACOSX_DEPLOYMENT_TARGET=14.0
export CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache" SWIFT_MODULECACHE_PATH="$PWD/.build/ModuleCache"
dep=.build/deps
version=v1.19.35
download() {
  # 编译和测试可并行。各自验证完整的临时文件后再交给共享缓存，避免覆盖对方的下载。
  local url=$1 digest=$2 dest=$3 part="$tmp/download.part"
  if [[ ! -f "$dest" ]] || ! echo "$digest  $dest" | shasum -a 256 -c - >/dev/null 2>&1; then
    curl -fLsS --proto '=https' --proto-redir '=https' --retry 3 --connect-timeout 20 --max-time 300 "$url" -o "$part"
    echo "$digest  $part" | shasum -a 256 -c -
    mv "$part" "$dest"
  fi
}
download "https://github.com/MetaCubeX/mihomo/releases/download/$version/mihomo-darwin-arm64-$version.gz" \
  82964a173f0c8741e22cf361dd9b78da1e8840c02ec0a1af6b5aa849a684aed7 "$dep/core.gz"
download https://pyyaml.org/download/libyaml/yaml-0.2.5.tar.gz \
  c642ae9b75fee120b2d96c712538bd2cf283228d2337df2cf2988e3c02678ef4 "$dep/yaml-0.2.5.tar.gz"
gzip -dc "$dep/core.gz" > "$tmp/mihomo.tmp"
chmod 755 "$tmp/mihomo.tmp"
mv "$tmp/mihomo.tmp" "$dep/mihomo"
yaml="$tmp/yaml-0.2.5"
tar -xzf "$dep/yaml-0.2.5.tar.gz" -C "$tmp"
# 从校验过的源码静态链接，避免依赖本机 Homebrew 路径，或把其他系统的部署版本带入应用。
for file in "$yaml"/src/*.c; do
  obj="$tmp/obj/$(basename "$file" .c).o"
  if [[ ! -f "$obj" || "$file" -nt "$obj" ]]; then
    xcrun clang -O2 -I"$yaml/include" -DYAML_VERSION_MAJOR=0 -DYAML_VERSION_MINOR=2 \
      -DYAML_VERSION_PATCH=5 -DYAML_VERSION_STRING='"0.2.5"' -c "$file" -o "$obj"
  fi
done
xcrun clang -Wall -Wextra -O2 -I"$yaml/include" -c Sources/Core/Ports.c -o "$tmp/obj/Ports.o"
# 与两个浏览器共享型号表，不在 Swift 中额外维护一份易漂移的型号映射。
xcrun clang++ -std=c++17 -Wall -Wextra -O2 -I"$yaml/include" -c Sources/Core/GPU.cpp -o "$tmp/obj/GPU.o"
# C++17 只读确认本次 Chromium Helper 已结束，避免主进程先退出时提前解锁。
xcrun clang++ -std=c++17 -Wall -Wextra -O2 -I"$yaml/include" -c Sources/Core/ChromiumChildren.cpp -o "$tmp/obj/ChromiumChildren.o"
# C++17 通过固定查询只返回站点统计，SQLite 使用 macOS 系统库。
xcrun clang++ -std=c++17 -Wall -Wextra -O2 -I"$yaml/include" -c Sources/Core/SiteData.cpp -o "$tmp/obj/SiteData.o"
[[ ${1:-} != core ]] || exit 0
# Swift 驱动可能忽略环境中的部署版本，默认链接到编译机的系统版本。
# 所有入口显式使用相同的目标，编译时也能发现超出最低系统版本的 API。
common=(-target "arm64-apple-macosx${MACOSX_DEPLOYMENT_TARGET}" Sources/Shared/{ReleaseNumber,ExtensionPolicy}.swift Sources/Core/Clash.swift Sources/App/{Fingerprint,Compatibility,Firefox,ProxyRegion,KernelQA,Management,Workspace,KernelUpdates,ProfileOps,LocalService,ProxyTools,ProxyGroups,LocalPackages,EnvironmentBackup,SiteData,Vault,WindowTools,Sheets,AddonTools}.swift -swift-version 5 -parse-as-library -import-objc-header Sources/Core/IsletCore.h
        "$tmp"/obj/*.o -lc++ -lsqlite3 -I"$yaml/include" -framework Security -framework AppKit)
if [[ ${1:-} == render ]]; then
  xcrun swiftc -D ISLET_RENDER "${common[@]}" Sources/App/{Model,Runtime,Subscription,Controls,Views,ManagementViews,WorkspaceViews,ProfileOpsViews,DataToolsViews,DistributionViews,ProxyToolsViews,VaultViews,WindowToolsViews,SheetsViews,AddonToolsViews,Editor}.swift Tests/Render.swift -o "$tmp/Render"
  "$tmp/Render"
  exit 0
fi
if [[ ${1:-} == test ]]; then
  xcrun clang++ -std=c++17 -Wall -Wextra Tests/GPUCatalog.cpp -o "$tmp/GPUCatalog"
  "$tmp/GPUCatalog"
  xcrun swiftc -D ISLET_TESTS "${common[@]}" Sources/App/{Model,Runtime,Subscription}.swift Tests/{Tests,ShutdownTests,OperationsTests,SiteDataTests,FingerprintTests,ProxyRegionTests,FirefoxTests,ManagementTests,WorkspaceTests,ProfileOpsTests,ProxyToolsTests,VaultTests,WindowToolsTests,SheetsTests,AddonToolsTests}.swift -o .build/Tests
  .build/Tests "${@:2}"
  exit 0
fi
app="$tmp/Islet.app/Contents"
mkdir -p "$app/"{MacOS,Resources,Helpers}
xcrun swiftc "${common[@]}" -O Sources/App/{Model,Runtime,Subscription,Controls,Views,ManagementViews,WorkspaceViews,ProfileOpsViews,DataToolsViews,DistributionViews,ProxyToolsViews,VaultViews,WindowToolsViews,SheetsViews,AddonToolsViews,Editor,Main}.swift -o "$tmp/Islet"
# 检查可执行文件中的实际最低版本，避免 plist 标称的兼容范围与二进制不符。
minimum=$(xcrun vtool -show-build "$tmp/Islet" | awk '$1 == "minos" { print $2 }')
declared=$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' Resources/Info.plist)
if [[ "$minimum" != "$declared" ]]; then
  echo "管理器最低版本 $minimum 与 Info.plist 中的 $declared 不一致" >&2
  exit 1
fi
install -m755 "$tmp/Islet" "$app/MacOS/Islet"
install -m755 "$dep/mihomo" "$app/Helpers/mihomo"
cp Resources/Info.plist "$app/"
cp Resources/KernelFeed.pub Resources/Islet.svg Resources/inspect.html Resources/extension-start.{html,js} Kernel/QA/IsletDeviceTest.html licenses/{LibYAML-MIT,Mihomo-GPL-3.0}.txt "$app/Resources/"
xcrun swift scripts/Icon.swift "$tmp/Islet.iconset"
iconutil -c icns "$tmp/Islet.iconset" -o "$app/Resources/Islet.icns"
codesign --force --sign - "$app/Helpers/mihomo"
# 在本地临时目录签名，防止云盘的 FinderInfo 元数据破坏 codesign。
codesign --force --sign - "$tmp/Islet.app"
codesign --verify --deep --strict "$tmp/Islet.app"
ditto --norsrc "$tmp/Islet.app" "$out/Islet.app"
codesign --verify --deep "$out/Islet.app"
ditto -c -k --norsrc --keepParent "$tmp/Islet.app" "$out/Islet-macOS-arm64.zip"
"$app/Helpers/mihomo" -v
echo "已生成 $(cd "$out" && pwd)/Islet.app"
