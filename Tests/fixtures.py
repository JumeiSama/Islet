"""本机 HTTP 代理替身：只返回各自的标记，不创建任何出站连接，也不打印请求。"""
import threading
import sys
from pathlib import Path
from chromium_shutdown import serve_data
from urllib.parse import urlsplit,unquote
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Marker(BaseHTTPRequestHandler):
    def do_CONNECT(self):
        # Mihomo 对 HTTP 目标也可能使用 CONNECT。原地接收隧道内的请求，绝不转发。
        if self.path != "islet.invalid:80":
            return self.send_error(403)
        self.send_response(200, "Connection Established")
        self.end_headers()
        self.close_connection = False

    def do_HEAD(self):
        # Mihomo 健康检查使用 HEAD，curl 使用 GET，模拟的线路故障要同时覆盖两者。
        self.do_GET()

    def do_GET(self):
        route = urlsplit(self.path)
        if route.path.startswith("/shutdown/"):
            def record(token, phase, checks):
                # token 和 phase 均通过 serve_data 的固定格式校验。原子发布避免
                # 管理器在文件创建但回执尚未完全写入的瞬间读到空内容。
                target = Path(sys.argv[1] + "." + token + "." + phase)
                pending = target.with_suffix(".pending")
                pending.write_text("ok" if all(checks.values()) else "failed")
                pending.replace(target)
            return serve_data(self, route.path, record)
        if route.path == "/region":
            if self.server.label == "B":
                return self.send_error(503)
            if route.query == "coordinates=1":
                return self.respond(b'{"success":true,"country_code":"JP","timezone":{"id":"Asia/Tokyo"},"latitude":35.681,"longitude":139.767}', "application/json")
            return self.respond(b'{"success":true,"country_code":"JP","timezone":{"id":"Asia/Tokyo"}}', "application/json")
        # 恢复测试只在本机代理替身中生成虚构数据，回执仅有布尔状态。
        # 不记录传入 Cookie，也不会把请求转发到真正的网站。
        if route.path in ["/portable/Gecko", "/portable/Chromium"]:
            kind = route.path.split("/")[-1]
            content = ("""<!doctype html><title>Islet test</title><script>
            const mode = localStorage.getItem('islet-check') ? 'restored' : 'fresh';
            localStorage.setItem('islet-check', 'example');
            fetch('/seen/%s/' + mode);
            </script>""" % kind).encode()
            self.send_response(200)
            self.send_header("Content-Type","text/html")
            self.send_header("Set-Cookie","islet-test=synthetic; Max-Age=86400; Path=/; HttpOnly; SameSite=Lax")
            self.send_header("Content-Length",str(len(content)))
            self.end_headers()
            self.wfile.write(content)
            return
        if route.path in ["/seen/"+k+"/"+s for k in ("Gecko","Chromium") for s in ("restored","fresh")]:
            Path(sys.argv[1]+"."+route.path.split("/")[-2]+"."+route.path.split("/")[-1]).touch()
            return self.respond(b"ok","text/plain")
        if route.path == "/package-test":
            # 冷启动时 Chromium 可能先打开首页，随后才注册扩展的内容脚本。
            # 独立记录首屏和下一次正常导航，任何一次出现旧版本都是失败。
            return self.respond(b"""<!doctype html><title>plain</title>
            <script>addEventListener('load',() => setTimeout(async () => {
                await fetch('/package-initial/' + document.title)
                location.replace('/package-confirm')
            }, 800))</script>""","text/html")
        if route.path in ["/package-initial/"+v for v in ("plain","sample-1.0","sample-2.0")]:
            Path(sys.argv[1]+".initial").write_text(route.path.split("/")[-1])
            return self.respond(b"ok","text/plain")
        if route.path == "/package-confirm":
            return self.respond(b"""<!doctype html><title>plain</title>
            <script>addEventListener('load',() => setTimeout(() => {
                fetch('/package-result/' + document.title)
            }, 500))</script>""","text/html")
        # 只接收测试代码中写死的三个回执，不允许 URL 控制文件名或任意落盘内容。
        if route.path in ["/package-result/"+v for v in ("plain","sample-1.0","sample-2.0")]:
            target = Path(sys.argv[1])
            tmp = target.with_suffix(".pending")
            tmp.write_text(route.path.split("/")[-1])
            tmp.replace(target)
            return self.respond(b"ok","text/plain")
        if route.path == "/privacy":
            # 测试页面仅返回 API 存在性和预设值，不请求权限、音频输出或实际 GPU 信息。
            return self.respond(b"""<!doctype html><script>
            const n=navigator, c=document.createElement('canvas'),ctx=c.getContext('2d');
            c.width=c.height=64;
            const d=ctx.createImageData(64,64);
            for(let i=0;i<d.data.length;i++) d.data[i]=i%4===3?255:(i*i+3*i)%251;
            ctx.putImageData(d,0,0);
            let changed=true;
            try { changed=ctx.getImageData(0,0,64,64).data.some((v,i)=>v!==d.data[i]) } catch {}
            const g=document.createElement('canvas').getContext('webgl');
            // Observe the default rate without creating a source or playing sound.
            const audio=window.AudioContext ? new AudioContext() : null;
            const rate=audio?.sampleRate ?? 0;
            audio?.close();
            const data=[n.language,Intl.DateTimeFormat().resolvedOptions().timeZone,n.deviceMemory??'none',
              !!window.RTCPeerConnection,n.hardwareConcurrency,!!window.AudioContext,!!window.OfflineAudioContext,
              !!g,!!g?.getExtension('WEBGL_debug_renderer_info'),changed,rate];
            fetch('/result?'+encodeURIComponent(data.join('|')));
            </script>""","text/html")
        if route.path == "/result" and self.server.label=="A" and len(sys.argv)==2:
            report=Path(sys.argv[1])
            tmp=report.with_suffix('.tmp')
            tmp.write_text(unquote(route.query)[:200])
            tmp.replace(report)
            return self.respond(b"ok","text/plain")
        if self.path in ["/generate_204", "http://islet.invalid/generate_204"]:
            offline = Path(sys.argv[1] + ".offline")
            if offline.exists() and self.server.label in offline.read_text():
                return self.send_error(503)
            self.send_response(204)
            self.end_headers()
            return
        if self.path not in ["/check", "http://islet.invalid/check"]:
            return self.send_error(403)
        content = ("""<!DOCTYPE html><body><script>
        const marker = '%s', previous = localStorage.getItem('marker') || 'empty';
        localStorage.setItem('marker', 'stored-' + marker);
        const gl = document.createElement('canvas').getContext('webgl');
        document.body.textContent = ['islet-' + marker, navigator.language,
        Intl.DateTimeFormat().resolvedOptions().timeZone, previous, gl ? 'webgl-on' : 'webgl-off'].join('|')
        </script></body>""" % self.server.label).encode()
        self.respond(content,"text/html")

    def respond(self,content,mime):
        self.send_response(200)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(content)))
        self.end_headers()
        self.wfile.write(content)

    def log_message(self, *args):
        pass


servers = [ThreadingHTTPServer(("127.0.0.1", 0), Marker) for _ in "AB"]
for server, label in zip(servers, "AB"):
    server.label = label
    threading.Thread(target=server.serve_forever, daemon=True).start()
print(*(server.server_port for server in servers), flush=True)
threading.Event().wait()
