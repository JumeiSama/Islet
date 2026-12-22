"""用普通网页及站点收到的 HTTP 头验证常规内核，始终使用临时目录和回环服务。"""
import json
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

app = Path(sys.argv[1]).resolve()
exe = app / 'Contents/MacOS/IsletChromium'
assert (app / 'Contents/Resources/IsletPrivacyRevision').read_bytes() == b'2'

class Page(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        # 只记录两个请求头是否存在。先由首页协商，再由 iframe 与子资源走不同请求路径。
        if self.path in ('/frame', '/part'):
            self.server.headers_seen[self.path] = [name in self.headers for name in ('Device-Memory','Sec-CH-Device-Memory')]
        if self.path == '/':
            body = '''<!doctype html><body><iframe src="/frame"></iframe><script>
            async function observe() {
              await fetch('/part');
              const state = (await navigator.permissions.query({name:'geolocation'})).state;
              const worker = new Worker('/worker');
              const memory = await new Promise(done => worker.onmessage=e=>done(e.data));
              worker.terminate();
              const gl = document.createElement('canvas').getContext('webgl');
              const adapter = await navigator.gpu?.requestAdapter();
              const result = [state, 'deviceMemory' in navigator, memory, !!gl,
                  !!gl?.getExtension('WEBGL_debug_renderer_info'), !!window.OfflineAudioContext,
                  !!window.AudioContext, !!adapter];
              // 只有已拒绝时才发起定位验证，不会在基线轮次弹窗或申请实际系统定位。
              if (state === 'denied') {
                for (const method of ['getCurrentPosition','watchPosition']) {
                  result.push(await new Promise(done => navigator.geolocation[method](
                    ()=>done('unexpected'),error=>done(error.code),{timeout:2000})));
                }
              }
              await fetch('/result',{method:'POST',body:JSON.stringify(result)});
            }
            window.onload=observe;
            </script>'''.encode()
        elif self.path == '/worker':
            body = b"postMessage('deviceMemory' in navigator)"
        else:
            body = b'ok'
        self.send_response(200)
        self.send_header('Cache-Control','no-store')
        self.send_header('Accept-CH','Device-Memory, Sec-CH-Device-Memory')
        self.send_header('Content-Type','text/javascript' if self.path == '/worker' else 'text/html')
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        if self.path != '/result':
            return self.send_error(404)
        self.server.result = json.loads(self.rfile.read(min(500,int(self.headers['Content-Length']))))
        self.send_response(204)
        self.end_headers()
        self.server.done.set()

with tempfile.TemporaryDirectory() as temp, ThreadingHTTPServer(('127.0.0.1',0),Page) as server:
    threading.Thread(target=server.serve_forever,daemon=True).start()
    # 连续复用目录，核对开关恢复以及旧的跨次协商结果。开启对照组并单独验证位置和硬件。
    for hardware,geo in [(False,False),(True,False),(False,True),(True,True),(False,False)]:
        server.done = threading.Event()
        server.headers_seen = {}
        args = [str(exe),'--headless','--no-first-run','--use-mock-keychain','--disable-background-networking',
                '--disable-component-update','--user-data-dir='+temp]
        if hardware:
            args += ['--islet-block-memory-hints','--blink-settings=webGPUEnabled=false',
                     '--disable-blink-features=IsletDeviceMemory,IsletRendererInfo,IsletOfflineAudio']
        if geo:
            args.append('--islet-block-geolocation')
        child = subprocess.Popen(args+['http://127.0.0.1:%d/'%server.server_port],
                                 stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        try:
            if not server.done.wait(30):
                raise RuntimeError('浏览器未提交回执')
        finally:
            if child.poll() is None:
                child.terminate()
                try:
                    child.wait(timeout=8)
                except subprocess.TimeoutExpired:
                    child.kill()
                    child.wait()
        result = server.result
        print('hardware',hardware,'geo',geo,result,server.headers_seen,flush=True)
        assert result[0] == ('denied' if geo else 'prompt')
        assert result[1:7] == [not hardware,not hardware,True,not hardware,not hardware,True]
        assert not hardware or result[7] is False
        assert result[8:] == ([1,1] if geo else [])
        assert set(server.headers_seen)=={'/frame','/part'}
        assert all(not any(flags) if hardware else all(flags) for flags in server.headers_seen.values())
    server.shutdown()
    print('PASS IsletChromium web permissions, JS, Worker and HTTP client hints')
