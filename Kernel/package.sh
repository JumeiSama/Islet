#!/bin/bash
# 使用上游清单生成真正可以移动的 .app。开发用 dist/bin 含大量指向源码树
# 的链接，直接复制会在换机器或清理编译目录后失效。
set -euo pipefail
project="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="${ISLET_GECKO_ROOT:-$(cat "$project/.build/gecko-dir")}"
[[ -f "$ROOT/obj/browser/installer/Makefile" ]] || exit 2
source "$project/Kernel/environment.sh"
cd "$ROOT/src"
# 不允许把带有实验绑定的 XUL 复制到管理器自动选择的正式路径。
outdir="$project/dist"
if [[ "${ISLET_GECKO_QA:-0}" == 1 ]]; then
    outdir="$project/dist/Gecko-QA"
    test -f dom/base/IsletDeviceTest.h
elif [[ -e dom/base/IsletDeviceTest.h ]] || LC_ALL=C grep -aq 'islet.qa.fixture' "$ROOT/obj/dist/bin/XUL"; then
    echo "对象目录仍有 QA 代码，请先重新运行 Kernel/compile.sh。" >&2
    exit 1
fi
# 每次使用空的分发目录。mozpack 会按时间戳复用上次产物，重试时不能
# 让未完成 strip 或上轮签名的文件混入当前包。
pkg="$(mktemp -d "$ROOT/obj/dist/IsletPack.XXXXXXXX")"
gmake -C "$ROOT/obj/browser/installer" "MOZ_PKG_DIR=${pkg##*/}" stage-package > "$ROOT/package.log" 2>&1 || {
    tail -30 "$ROOT/package.log" | cut -c1-350
    exit 1
}
app="$pkg/IsletGecko.app"
test -x "$app/Contents/MacOS/firefox"
python3 - "$app" <<'PY'
from pathlib import Path
import sys
root = Path(sys.argv[1]).resolve()
for link in root.rglob("*"):
    if link.is_symlink() and (link.readlink().is_absolute() or not link.resolve(strict=True).is_relative_to(root)):
        raise SystemExit(f"发现无法随应用迁移的链接 {link}")
PY
# 随包附上本次源码入口和本地定制脚本。完整上游第三方声明可在 about:license 查看。
notice="$app/Contents/Resources/IsletSource"
mkdir -p "$notice"
cp "$project"/Kernel/{prepare.sh,environment.sh,mozconfig,compile.sh,customize.py,package.sh,gecko-device.patch,gecko-region.patch,IsletGPU.h} "$notice/"
cp "$project/docs/IsletGecko.md" "$notice/"
if [[ "${ISLET_GECKO_QA:-0}" == 1 ]]; then
    cp -R "$project/Kernel/QA" "$notice/"
else
    # 只允许包含当前地区提供方的完整常规构建标记为可用。
    LC_ALL=C grep -aq 'ISLET_COARSE_LOCATION' "$ROOT/obj/dist/bin/XUL" || exit 1
    # 保留旧管理器读取的标识，另签一项能力，避免自动更新后旧环境无法启动。
    printf '1' >"$app/Contents/Resources/IsletVirtualDevice"
    printf '1' >"$app/Contents/Resources/IsletGPUModel"
    printf '1' >"$app/Contents/Resources/IsletGPUIdentity"
fi
cp LICENSE "$notice/UPSTREAM-LICENSE"
# 仅对当前构建做本机签名，不申请系统权限、不更改 Gatekeeper 或浏览器的沙箱设置。
codesign --force --deep --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"
mkdir -p "$outdir"
out="$outdir/IsletGecko.app"
stage="$(mktemp -d "$outdir/.gecko.XXXXXXXX")"
ditto --norsrc "$app" "$stage/IsletGecko.app"
codesign --verify --deep "$stage/IsletGecko.app"
# 不合并不同版本的包，也不删除旧包。保留上一版，便于验证失败时手动回退。
if [[ -e "$out" ]]; then
    backup="$(mktemp -d "$project/.build/previous-gecko.XXXXXXXX")"
    mv "$out" "$backup/"
    echo "上一版内核保存在 $backup"
fi
mv "$stage/IsletGecko.app" "$out"
rmdir "$stage"
echo "已生成 $out"
