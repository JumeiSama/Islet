#!/bin/bash
# 每次从同一对象目录恢复，编译和下载都不改变已安装的 Firefox。
set -euo pipefail
project="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="${ISLET_GECKO_ROOT:-$(cat "$project/.build/gecko-dir")}"
[[ -d "$ROOT/src" && "$ROOT" != *" "* && -x "$ROOT/src/mach" ]] || exit 2
cd "$ROOT/src"
mkdir -p "$ROOT/state"
source "$project/Kernel/environment.sh"
# 避免相同内容覆盖导致全量重编。
cmp -s "$project/Kernel/mozconfig" "$MOZCONFIG" || cp "$project/Kernel/mozconfig" "$MOZCONFIG"
python3 "$project/Kernel/customize.py" .
# 常规包与 QA 包在同一份上游源码上互斥构建。已应用时只验证，避免
# 每次重写 WebIDL 和静态偏好导致无效的全量编译。
device="$project/Kernel/gecko-device.patch"
if [[ "${ISLET_GECKO_QA:-0}" != 1 ]] && ! git apply -R --check "$device" 2>/dev/null; then
    git apply --check "$device"
    git apply "$device"
fi
# 将同一份型号表放在使用它的源文件旁，避免开发机绝对路径进入发行构建。
if [[ "${ISLET_GECKO_QA:-0}" != 1 ]] && ! cmp -s "$project/Kernel/IsletGPU.h" dom/webgpu/IsletGPU.h; then
    cp "$project/Kernel/IsletGPU.h" dom/webgpu/
fi
region="$project/Kernel/gecko-region.patch"
if ! git apply -R --check "$region" 2>/dev/null; then
    git apply --check "$region"
    git apply "$region"
fi
./mach build -j "${ISLET_JOBS:-8}" >"$ROOT/build.log" 2>&1 || { tail -45 "$ROOT/build.log"; exit 1; }
tail -12 "$ROOT/build.log"
