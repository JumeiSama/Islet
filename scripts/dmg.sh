#!/bin/bash
# Finder 布局需要写入 .DS_Store。把依赖放在本项目的缓存里，不要求 sudo、
# 全局 pip 或辅助功能权限。pip 校验 wheel 摘要，安装失败时不会继续生成半成品。
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
envdir="$here/../.build/dmg/venv"
if [[ ! -x "$envdir/bin/python" ]]; then
    python3 -m venv "$envdir"
fi
"$envdir/bin/python" -m pip install --disable-pip-version-check --only-binary=:all: \
    --require-hashes -r "$here/dmg-requirements.txt"
exec "$envdir/bin/python" -B "$here/dmg.py" "$@"
