#!/bin/bash
# 不把开发目录中的临时资料打包。ZIP 只含独立测试程序、测试输入、使用说明及相应源码。
set -euo pipefail
project="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$project"
out=dist/Gecko-QA
test -x "$out/IsletGecko.app/Contents/MacOS/firefox"
cp Kernel/QA/{run.py,IsletDeviceTest.html} "$out/"
cp docs/Gecko-QA.md "$out/README.md"
python3 -B - <<'PY'
from pathlib import Path
import subprocess
import tempfile
from zipfile import ZipFile, ZIP_DEFLATED

out = Path("dist/Gecko-QA")
archive = out.parent / "IsletGecko-QA-macOS-arm64.zip"
# 同时提供构建目录结构，方便从源码包直接运行脚本。
with ZipFile(out / "IsletGecko-QA-source.zip", "w", ZIP_DEFLATED) as source:
    for root in [Path("Kernel"), Path("docs/IsletGecko.md"), Path("docs/Gecko-QA.md")]:
        for file in sorted(root.rglob("*")) if root.is_dir() else [root]:
            if file.is_file() and not file.is_symlink() and file.suffix != ".pyc" and not file.name.startswith("."):
                source.write(file, Path("IsletGecko-QA") / file)
with tempfile.TemporaryDirectory() as tmp:
    stage = Path(tmp) / out.name
    stage.mkdir()
    for name in ["IsletGecko.app","README.md","run.py","IsletDeviceTest.html","IsletGecko-QA-source.zip"]:
        subprocess.run(["ditto","--norsrc",out/name,stage/name],check=True)
    subprocess.run(["codesign","--verify","--deep","--strict",stage/"IsletGecko.app"],check=True)
    subprocess.run(["ditto","-c","-k","--norsrc","--keepParent",stage,archive],check=True)
print(archive)
PY
