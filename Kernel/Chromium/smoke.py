"""用隔离目录验证 Blink 默认、单项关闭、全部关闭及重开，也验证浏览器能正常退出。"""
import argparse
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import secrets
import subprocess
import tempfile
import time

from exit_checks import clean_exit

# 两种运行方式复用同一段普通页面代码和同一张期望表，避免测试条件随退出方式改变。
PAGE = """<!doctype html><body><script>
  const gl = document.createElement('canvas').getContext('webgl');
  const items = ['deviceMemory' in navigator, !!window.OfflineAudioContext,
                 !!gl?.getExtension('WEBGL_debug_renderer_info'), !!window.AudioContext, !!gl];
  document.body.textContent = items.map(Number).join('');
  if (location.protocol === 'http:') fetch(location.pathname + '/' + document.body.textContent);
</script>"""

CASES = [
    ('', '11111'), ('IsletDeviceMemory', '01111'), ('IsletOfflineAudio', '10111'),
    ('IsletRendererInfo', '11011'), ('IsletDeviceMemory,IsletOfflineAudio,IsletRendererInfo', '00011'),
    ('', '11111'),
]


class Probe(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def setup(self):
        super().setup()
        # 不让一个只连接却不发送请求的本机进程无限阻塞这轮验收。
        self.connection.settimeout(2)

    def do_GET(self):
        route = self.server.route
        if self.path == route:
            data = PAGE.encode()
        elif self.path.startswith(route + '/'):
            self.server.receipt = self.path[len(route) + 1:]
            data = b'ok'
        else:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)


def managed(args, app):
    # 管理器只通知它启动的主进程。以新端口和一次性路径接收每一轮的
    # 实际页面结果，不能让上轮页面或不同的浏览器会话误报成功。无需网页调试端口。
    with HTTPServer(('127.0.0.1', 0), Probe) as server, tempfile.TemporaryFile() as log:
        server.route = '/' + secrets.token_hex(16)
        server.receipt = None
        server.timeout = .25
        url = f'http://127.0.0.1:{server.server_port}{server.route}'
        proc = subprocess.Popen(args + [url], stdout=subprocess.DEVNULL, stderr=log)
        try:
            deadline = time.monotonic() + 50
            while server.receipt is None and time.monotonic() < deadline and proc.poll() is None:
                server.handle_request()
            if proc.poll() is not None or server.receipt is None:
                raise RuntimeError('未取得页面回执或浏览器在请求停止前已退出')
            clean_exit(proc, app)
            return server.receipt
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait()


def run():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('app', type=Path)
    cli.add_argument('--managed-exit', action='store_true', help='使用管理器的回环页面、回执和主进程退出路径')
    options = cli.parse_args()
    exe = options.app.resolve() / 'Contents/MacOS/IsletChromium'
    with tempfile.TemporaryDirectory(prefix='islet-blink-') as temp:
        root = Path(temp)
        page = root / 'check.html'
        page.write_text(PAGE)
        for flags, expected in CASES:
            # 仅无登录资料的临时测试使用测试钥匙串，管理器日常启动不传此参数。
            args = [str(exe), '--headless', '--use-mock-keychain', '--no-first-run', '--disable-background-networking',
                    '--disable-component-update', '--user-data-dir=' + str(root / 'Profile')]
            if flags:
                args.append('--disable-blink-features=' + flags)
            if options.managed_exit:
                actual = managed(args, options.app)
                if actual != expected:
                    raise SystemExit(f'管理器页面回执不符，期望 {expected}，实际 {actual!r}')
            else:
                # 保留独立内核构建的原有命令行测试。无论 DOM 是否正确，非零退出都算失败。
                # 子进程可能继承文件描述符。使用临时文件和 wait 分别判断主进程状态、
                # 页面内容和看门狗，不能因读取管道等不到 EOF 就误诊主进程超时。
                with tempfile.TemporaryFile() as out, tempfile.TemporaryFile() as log:
                    result = subprocess.run(args + ['--dump-dom', page.as_uri()],
                                            stdout=out, stderr=log, timeout=60)
                    out.seek(0)
                    log.seek(0)
                    html = out.read().decode(errors='replace')
                    errors = log.read().decode(errors='replace')
                if result.returncode or 'watchdog expired' in errors:
                    raise SystemExit(f'退出码 {result.returncode}，回执 {html[:180]}，日志 {errors[-1600:]}')
                if '<body>' + expected + '</body>' not in html:
                    raise SystemExit('接口状态与预期不同，请检查 WebGL 可用性和实际输出 ' + html[:200])
            print('PASS', flags or 'default', expected, flush=True)


if __name__ == '__main__':
    run()
