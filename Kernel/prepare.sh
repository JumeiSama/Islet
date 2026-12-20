#!/bin/bash
# 将上游源码、SDK、Cargo 缓存和对象文件放入独立临时目录。
# mach 对带空格的绝对路径有限制，不直接使用本项目的中文工作区作为构建根目录。
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $(uname -sm) == 'Darwin arm64' ]] || { echo "需要 Apple Silicon Mac"; exit 1; }
mkdir -p .build
if [[ -n "${ISLET_GECKO_ROOT:-}" ]]; then
    ROOT="$ISLET_GECKO_ROOT"
elif [[ -f .build/gecko-dir && -d $(cat .build/gecko-dir) ]]; then
    ROOT="$(cat .build/gecko-dir)"
else
    ROOT="$(mktemp -d /private/tmp/islet-gecko.XXXXXXXX)"
fi
[[ "$ROOT" == /* && "$ROOT" != *' '* && "$ROOT" != / ]] || exit 2
mkdir -p "$ROOT"
printf '%s\n' "$ROOT" > .build/gecko-dir
cd "$ROOT"

# 只有完整归档通过固定摘要校验才解包。中断时保留 .part，避免将半成品识别为源码。
extract() {
    local archive=$1 url=$2 bits=$3 hash=$4 folder=$5
    if [[ ! -f "$archive" ]] || ! echo "$hash  $archive" | shasum -a "$bits" -c -; then
        curl -fsSL --proto '=https' --proto-redir '=https' --retry 3 --connect-timeout 30 \
            "$url" -o "$archive.part"
        echo "$hash  $archive.part" | shasum -a "$bits" -c -
        mv "$archive.part" "$archive"
    fi
    if [[ ! -d "$folder" ]]; then
        local staging
        staging="$(mktemp -d "$ROOT/extract.XXXXXXXX")"
        tar -xf "$archive" --strip-components 1 -C "$staging"
        mv "$staging" "$folder"
    fi
}
extract firefox.tar.xz https://archive.mozilla.org/pub/firefox/releases/162.0.1/source/firefox-162.0.1.source.tar.xz 512 \
    1346b00738c3e6ec2fc21203b1b82df9855b1642923cc05ac840d3af3d5301aba6ea44e1f85fd3bb21d6bfebe723a84415e748b93a993b4302820ec2b4ab5f1a src
extract wasi.tar.gz https://github.com/WebAssembly/wasi-sdk/releases/download/wasi-sdk-34/wasi-sdk-34.0-arm64-macos.tar.gz 256 \
    9c59398106b417f8f14913380fdf0097a8cc0ff4af9eb3ce0065a859e88d49e9 wasi
if [[ ! -x tools/bin/cbindgen || "$(tools/bin/cbindgen --version)" != 'cbindgen 0.29.4' ]]; then
    CARGO_HOME="$ROOT/cargo" cargo install cbindgen --version '=0.29.4' --locked --root "$ROOT/tools" -j 5
fi
echo "Gecko 编译目录 $ROOT"
