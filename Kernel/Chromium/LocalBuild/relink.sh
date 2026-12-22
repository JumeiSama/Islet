#!/bin/bash
# 仅供 macOS arm64 本机复核。没有完整 checkout 时复用公开 r4 归档，
# 在全新的输出目录重链入口。既不覆盖正式版，也不为这个候选包生成更新清单。
set -euo pipefail
[[ $# == 2 && $(uname -sm) == 'Darwin arm64' ]] || {
  echo '用法：relink.sh <原版 r4 内核 ZIP> <不存在的本地输出目录>' >&2
  exit 2
}
archive=$1
output=$2
src="$(cd "$(dirname "$0")" && pwd)"
version=162.0.8228.0
hash=3d099a672bb7f890c4b8dddf9704f0c5a914e727a5b72e849dbaab9a35a6ba2e
[[ "$(shasum -a 256 "$archive" | cut -d' ' -f1)" == "$hash" ]] || {
  echo '输入必须是 Islet 0.10.0 原始 IsletChromium r4 ZIP' >&2
  exit 1
}
# 先核对整个归档摘要，再解包和验签。所有临时文件都由本次构建独占。
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
ditto -x -k "$archive" "$work"
app="$work/IsletChromium.app"
codesign --verify --deep --strict "$app"
framework='IsletChromium Framework'
relative="../Frameworks/$framework.framework/Versions/$version"
fw="$app/Contents/MacOS/$relative"
helper="$fw/Helpers/IsletChromium Helper.app"
queue=libIsletScheduling.dylib
# 与上游 chrome/BUILD.gn 保持一致。libaperitif 必须在 Chromium 之前载入，
# Helper 从版本目录下的 Helpers 子目录运行，依赖路径不同于浏览器主程序。
compiler=(xcrun clang++ -std=c++17 -arch arm64 -mmacosx-version-min=13.0 -O2
          -Wall -Wextra -Werror -fvisibility=hidden -fno-exceptions -fno-rtti)
"${compiler[@]}" -dynamiclib -install_name "@executable_path/$relative/Libraries/$queue" \
  "$src/Scheduling.cpp" -o "$fw/Libraries/$queue"
links=("$fw/Libraries/libaperitif.dylib" "$fw/Libraries/$queue" "$fw/$framework" -Wl,-headerpad_max_install_names)
"${compiler[@]}" "$src/Entry.cpp" "${links[@]}" -o "$app/Contents/MacOS/IsletChromium"
exe="$helper/Contents/MacOS/IsletChromium Helper"
"${compiler[@]}" -DHELPER_EXECUTABLE "$src/Entry.cpp" "${links[@]}" -o "$exe"
changes=()
for library in Libraries/libaperitif.dylib "Libraries/$queue" "$framework"; do
  changes+=(-change "@executable_path/$relative/$library" "@executable_path/../../../../$library")
done
install_name_tool "${changes[@]}" "$exe"
printf 1 >"$app/Contents/Resources/IsletShutdownQoS"
printf 'r4-local-relink' >"$app/Contents/Resources/IsletShutdownBuild"
# 不改变原有 Framework 的代码或沙箱设置，先从内向外签名，再验证整个包。
for part in "$fw/Libraries/$queue" "$helper" "$fw" "$app"; do
  codesign --force --sign - --timestamp=none "$part"
done
codesign --verify --deep --strict "$app"
mkdir "$output"
ditto --norsrc "$app" "$output/IsletChromium.app"
codesign --verify --deep --strict "$output/IsletChromium.app"
