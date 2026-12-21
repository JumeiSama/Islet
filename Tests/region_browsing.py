"""普通网页在临时资料中验证两种定位请求。允许和拒绝分开验证，均不读用户浏览数据。"""
from pathlib import Path
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
import os
import json
import subprocess
import sys
import tempfile
import threading
import time

# 无头 Chromium 不会弹出用户授权框，使用标准测试协议对临时回环源设置
# 允许或拒绝，不在发布版中改变权限策略，也不传入任何模拟坐标。
GRANT = r'''
const [port, path, origin, setting] = process.argv.slice(1);
const socket = new WebSocket('ws://127.0.0.1:'+port+path);
socket.onopen = () => socket.send(JSON.stringify({id:1,method:'Browser.setPermission',
    params:{permission:{name:'geolocation'},setting,origin}}));
socket.onmessage = e => {
  const r = JSON.parse(e.data);
  if (r.error) { console.error(r.error); process.exit(1); }
  if (r.id === 1) socket.send(JSON.stringify({id:2,method:'Target.createTarget',params:{url:origin+'/'}}));
  if (r.id === 2) console.log('ready');
};
'''


class RegionSite(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        self.send_response(200)
        self.send_header('Content-Type','text/html')
        self.end_headers()
        self.wfile.write(b"""<script>
        async function probe(kind) {
          return new Promise(done => {
            let id;
            id = navigator.geolocation[kind](p => {
              if (kind==='watchPosition') navigator.geolocation.clearWatch(id);
              done([p.coords.latitude,p.coords.longitude,p.coords.accuracy]);
            },e=>done(e.code),{timeout:6000});
          });
        }
        Promise.all(['getCurrentPosition','watchPosition'].map(probe)).then(
          result=>fetch('/result',{method:'POST',body:JSON.stringify(result)}));
        </script>""")

    def do_POST(self):
        if self.path != '/result':
            return self.send_error(404)
        self.server.result = json.loads(self.rfile.read(min(512,int(self.headers['Content-Length']))))
        self.send_response(204)
        self.end_headers()
        self.server.done.set()


def exercise(app, allowed):
    gecko = app.name == 'IsletGecko.app'
    with tempfile.TemporaryDirectory() as temp, ThreadingHTTPServer(('127.0.0.1',0),RegionSite) as server:
        profile = Path(temp)
        if gecko:
            settings = {'browser.aboutwelcome.enabled':False,'browser.shell.checkDefaultBrowser':False,
                        'browser.startup.homepage_override.mstone':'ignore',
                        'permissions.default.geo':1 if allowed else 2}
            (profile/'user.js').write_text(''.join('user_pref(%s,%s);\n'%(json.dumps(k),json.dumps(v))
                                                  for k,v in settings.items()))
            args = [app/'Contents/MacOS/firefox','-headless','-no-remote','-profile',temp]
        else:
            args = [app/'Contents/MacOS/IsletChromium','--headless','--no-first-run','--use-mock-keychain',
                    '--remote-debugging-port=0','--disable-background-networking','--disable-component-update','--user-data-dir='+temp]
        server.done = threading.Event()
        threading.Thread(target=server.serve_forever,daemon=True).start()
        origin = f'http://127.0.0.1:{server.server_port}'
        child = subprocess.Popen(args+[origin+'/' if gecko else 'about:blank'],
                                 env={**os.environ,'ISLET_COARSE_LOCATION':'355,-1223'},
                                 stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        controller = None
        try:
            if not gecko:
                endpoint = profile/'DevToolsActivePort'
                for _ in range(200):
                    if endpoint.exists() and len(endpoint.read_text().splitlines()) == 2:
                        break
                    time.sleep(.05)
                port, path = endpoint.read_text().splitlines()
                controller = subprocess.Popen(['node','-e',GRANT,port,path,origin,'granted' if allowed else 'denied'],
                               stdout=subprocess.DEVNULL)
            if not server.done.wait(30):
                raise RuntimeError('等待定位回执超时')
        finally:
            if controller is not None:
                controller.terminate()
                controller.wait(timeout=5)
            if child.poll() is None:
                child.terminate()
                try:
                    child.wait(timeout=8)
                except subprocess.TimeoutExpired:
                    child.kill()
                    child.wait()
            server.shutdown()
        print(app.name,allowed,server.result,flush=True)
        assert server.result == ([[35.5,-122.3,50000]]*2 if allowed else [1,1])


if __name__ == '__main__':
    for path in sys.argv[1:]:
        for allowed in [False,True]:
            exercise(Path(path).resolve(), allowed)
