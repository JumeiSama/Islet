"""只在临时本地文档中读取原生接口是否存在，不修改页面 API 或真实用户资料。"""
import json
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

import verify


def check_audio(root, engine):
    # 源码补丁要求离线开关不影响实时 Web Audio。页面初始红色，脚本未执行、
    # 接口状态不符、空白页均不能得到绿色像素。用系统组件取色，无需安装测试扩展。
    exe = root / verify.FILES[engine][0]
    reader = """
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
$bitmap = [System.Drawing.Bitmap]::new($env:ISLET_TEST_PNG)
try {
    $color = $bitmap.GetPixel([int]($bitmap.Width/2),[int]($bitmap.Height/2))
    if ($color.G -lt 200 -or $color.R -gt 40 -or $color.B -gt 40) {
        throw "Unexpected test result $color"
    }
} finally { $bitmap.Dispose() }
"""
    with TemporaryDirectory() as tmp:
        folder = Path(tmp).resolve()
        profile = folder / "profile"
        profile.mkdir()
        # 在同一份临时资料里重新启用，验证旧 user.js 或启动参数没有残留。
        for index, blocked in enumerate((False, True, False)):
            page = folder / f"audio-{index}.html"
            png = folder / f"audio-{index}.png"
            page.write_text(
                '<!doctype html><html style="background:#f00"><title>Audio check</title><body>'
                '<script>if(typeof AudioContext==="function" && typeof OfflineAudioContext==="'
                + ("undefined" if blocked else "function") +
                '")document.documentElement.style.background="#0f0"</script></body></html>',
                encoding="utf-8")
            if engine == "gecko":
                (profile / "user.js").write_text(
                    'user_pref("islet.privacy.blockOfflineAudio", ' + json.dumps(blocked) + ');\n'
                    'user_pref("browser.shell.checkDefaultBrowser", false);\n', encoding="utf-8")
                args = ["-no-remote", "-profile", profile, "-headless", "-screenshot", png]
            else:
                args = ["--headless", "--no-first-run", "--no-default-browser-check",
                        "--disable-background-networking", "--user-data-dir=" + str(profile),
                        "--screenshot=" + str(png)]
                if blocked:
                    args.append("--disable-blink-features=IsletOfflineAudio")
            env = dict(os.environ, APPDATA=tmp, LOCALAPPDATA=tmp, MOZ_CRASHREPORTER_DISABLE="1",
                       ISLET_TEST_PNG=str(png))
            subprocess.run([exe, *args, page.as_uri()], cwd=folder, check=True, env=env, timeout=100)
            subprocess.run(["powershell.exe", "-NoProfile", "-NonInteractive", "-Command", reader],
                           cwd=folder, check=True, env=env, timeout=20)
            print(f"{engine} OfflineAudioContext blocked={blocked}, AudioContext available", flush=True)
    return f"PASS {verify.BRANDS[engine]} OfflineAudioContext on/off/on, AudioContext retained"
