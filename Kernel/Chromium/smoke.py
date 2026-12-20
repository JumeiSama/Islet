"""在本机独立临时目录中验证三项 Blink 接口的默认、关闭和重开行为。"""
from pathlib import Path
import subprocess
import sys
import tempfile

exe = Path(sys.argv[1]).resolve() / 'Contents/MacOS/IsletChromium'
with tempfile.TemporaryDirectory(prefix='islet-blink-') as temp:
    root = Path(temp)
    page = root / 'check.html'
    page.write_text("""<!doctype html><body><script>
      const gl = document.createElement('canvas').getContext('webgl');
      const items = ['deviceMemory' in navigator, !!window.OfflineAudioContext,
                     !!gl?.getExtension('WEBGL_debug_renderer_info'), !!window.AudioContext, !!gl];
      document.body.textContent = items.map(Number).join('');
    </script>""")
    for flags, expected in [('', '11111'), ('IsletDeviceMemory', '01111'),
                            ('IsletOfflineAudio', '10111'), ('IsletRendererInfo', '11011'),
                            ('IsletDeviceMemory,IsletOfflineAudio,IsletRendererInfo','00011'), ('','11111')]:
        # 仅无登录资料的临时测试使用测试钥匙串，管理器日常启动不传此参数。
        args = [str(exe), '--headless', '--use-mock-keychain', '--no-first-run', '--disable-background-networking',
                '--disable-component-update', '--dump-dom', '--user-data-dir='+str(root/'Profile')]
        if flags:
            args.append('--disable-blink-features=' + flags)
        result = subprocess.run(args+[page.as_uri()],capture_output=True,timeout=90,text=True)
        if result.returncode:
            raise SystemExit(f'退出码 {result.returncode}，回执 {result.stdout[:180]}，日志 {result.stderr[-1600:]}')
        if '<body>'+expected+'</body>' not in result.stdout:
            raise SystemExit('接口状态与预期不同，请检查 WebGL 可用性和实际输出 '+result.stdout[:200])
        print('PASS',flags or 'default',expected,flush=True)
