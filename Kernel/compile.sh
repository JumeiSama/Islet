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
./mach build -j "${ISLET_JOBS:-8}" >"$ROOT/build.log" 2>&1 || { tail -45 "$ROOT/build.log"; exit 1; }
tail -12 "$ROOT/build.log"
