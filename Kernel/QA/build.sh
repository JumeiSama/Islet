#!/bin/bash
# 仅在本次构建中启用 QA 源码；无论构建是否成功，都恢复原开发树。
# 普通包和测试包使用不同输出目录，不能同时在同一个对象目录启动两次 mach。
set -euo pipefail
project="$(cd "$(dirname "$0")/../.." && pwd)"
ROOT="${ISLET_GECKO_ROOT:-$(cat "$project/.build/gecko-dir")}"
src="$ROOT/src"
qa="$project/Kernel/QA"
patch="$qa/gecko-162.patch"
cd "$src"
[[ "$(cat browser/config/version.txt)" == 162.0.1 && ! -e dom/base/IsletDeviceTest.h ]] || exit 2
device="$project/Kernel/gecko-device.patch"
restore_device=0
applied_qa=0
undo_qa_changes() {
    if [[ "$applied_qa" == 1 ]]; then git apply -R "$patch"; fi
    if [[ "$restore_device" == 1 ]]; then git apply "$device"; fi
    if cmp -s "$qa/IsletDeviceTest.h" dom/base/IsletDeviceTest.h; then
        mv dom/base/IsletDeviceTest.h "$ROOT/last-qa-header.h"
    fi
}
trap undo_qa_changes EXIT
if git apply -R --check "$device" 2>/dev/null; then
    git apply -R "$device"
    restore_device=1
fi
git apply --check "$patch"
git apply "$patch"
applied_qa=1
cp "$qa/IsletDeviceTest.h" dom/base/
export ISLET_GECKO_QA=1
"$project/Kernel/compile.sh"
"$project/Kernel/package.sh"
