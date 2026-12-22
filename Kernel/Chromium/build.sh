#!/bin/bash
# 使用官方 depot_tools 和专用源码树。输出使用非组件模式，使包可脱离构建目录。
set -euo pipefail
project="$(cd "$(dirname "$0")/../.." && pwd)"
root="${ISLET_CHROMIUM_ROOT:-$(cat "$project/.build/chromium-dir")}"
test -x "$root/depot_tools/gclient" && test -d "$root/checkout/src/.git" || exit 2
export PATH="$root/depot_tools:$PATH" DEPOT_TOOLS_UPDATE=0
cd "$root/checkout/src"
python3 "$project/Kernel/Chromium/customize.py" .
if [[ "${ISLET_RUN_HOOKS:-1}" == 1 ]]; then
    gclient runhooks >"$root/hooks.log" 2>&1 || { tail -15 "$root/hooks.log"; exit 1; }
fi
# 不调用远程编译服务，不使用 Google 私有品牌文件。关闭调试符号以降低磁盘占用。
out=out/Islet
gn gen "$out" --fail-on-unused-args --args='target_cpu="arm64" is_debug=false symbol_level=0 is_component_build=false use_remoteexec=false is_chrome_branded=false chrome_pgo_phase=0' >"$root/gn.log" 2>&1 || { tail -25 "$root/gn.log"; exit 1; }
autoninja -C "$out" -j "${ISLET_JOBS:-8}" chrome >"$root/build.log" 2>&1 || {
    tail -24 "$root/build.log" | cut -c1-300
    exit 1
}
app=IsletChromium.app
test -x "$out/$app/Contents/MacOS/IsletChromium"
stage="$(mktemp -d "$root/release.XXXXXXXX")"
ditto --norsrc "$out/$app" "$stage/$app"
cp LICENSE "$stage/$app/Contents/Resources/Islet-Chromium-LICENSE"
# 将能力级别和程序一同签名。管理器发现选中旧内核时可在启动前明确提示，
# 避免未知启动参数被静默忽略后仍向用户承诺已禁用网站定位。
printf '2' >"$stage/$app/Contents/Resources/IsletPrivacyRevision"
# 保留旧管理器读取的标识，另签一项能力，避免自动更新后旧环境无法启动。
printf '1' >"$stage/$app/Contents/Resources/IsletVirtualDevice"
printf '1' >"$stage/$app/Contents/Resources/IsletGPUModel"
printf '1' >"$stage/$app/Contents/Resources/IsletGPUIdentity"
printf '1' >"$stage/$app/Contents/Resources/IsletShutdownQoS"
printf 'gn-source' >"$stage/$app/Contents/Resources/IsletShutdownBuild"
codesign --force --deep --sign - --timestamp=none "$stage/$app"
codesign --verify --deep --strict "$stage/$app"
# 验收实际包，仅成功时才替换发行目录。保留上一次应用，便于回退。
python3 -B "$project/Kernel/Chromium/smoke.py" "$stage/$app" | tee "$root/acceptance.log"
python3 -B "$project/Kernel/Chromium/smoke.py" "$stage/$app" --managed-exit | tee -a "$root/acceptance.log"
python3 -B "$project/Kernel/Chromium/privacy.py" "$stage/$app" | tee -a "$root/acceptance.log"
python3 -B "$project/Tests/chromium_shutdown.py" "$stage/$app" | tee -a "$root/acceptance.log"
mkdir -p "$project/dist"
if [[ -e "$project/dist/$app" ]]; then
    backup="$(mktemp -d "$project/.build/previous-chromium.XXXXXXXX")"
    mv "$project/dist/$app" "$backup/"
fi
ditto --norsrc "$stage/$app" "$project/dist/$app"
ditto -c -k --norsrc --keepParent "$stage/$app" "$project/dist/IsletChromium-macOS-arm64.zip"
