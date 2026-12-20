#!/usr/bin/env python3
"""在全新临时目录启动真实的 Gecko。测试页面只接收本机回执地址。"""
import argparse
import json
import math
import os
from pathlib import Path
import secrets
import signal
import socket
import subprocess
import tempfile
import time
from http.server import HTTPServer, BaseHTTPRequestHandler

HERE = Path(__file__).resolve().parent
APP = Path("IsletGecko.app/Contents/MacOS/firefox")
BINARY = HERE / APP if (HERE / APP).exists() else HERE.parents[1] / "dist/Gecko-QA" / APP
FIXTURE = HERE / "IsletDeviceTest.html"
HOST = "127.0.0.1"


class LocalHandler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        if self.path != self.server.path:
            return self.send_error(404)
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.end_headers()
        self.wfile.write(FIXTURE.read_bytes())

    def do_POST(self):
        size = int(self.headers.get("Content-Length", 0))
        if self.path != self.server.path or not 0 < size <= 4096:
            return self.send_error(400)
        data = json.loads(self.rfile.read(size))
        self.server.results.append(data)
        self.send_response(204)
        self.end_headers()


def launch(binary, gpu, mib, noise, mode):
    # 地址和临时目录每次均重新生成，不复用用户资料、Cookie、扩展、节点或管理器的偏好。
    with tempfile.TemporaryDirectory(prefix="islet-qa-") as tmp, \
            HTTPServer((HOST, 0), LocalHandler) as server, socket.socket() as blocked:
        root = Path(tmp).resolve()
        profile = root / "profile"
        profile.mkdir()
        fixture = root / FIXTURE.name
        fixture.write_bytes(FIXTURE.read_bytes())
        server.results = []
        server.timeout = 0.25
        server.path = "/" + secrets.token_hex(16) + "/" + FIXTURE.name
        sink = f"http://{HOST}:{server.server_port}{server.path}"
        target = fixture.as_uri()
        if mode == "copy":
            other = root / "other" / FIXTURE.name
            other.parent.mkdir()
            other.write_bytes(fixture.read_bytes())
            target = other.as_uri()
        if mode == "http":
            target = sink
        # 拒绝非回环请求。仅留一个占用但不监听的本机端口，关闭直连回退。
        blocked.bind((HOST, 0))
        port = blocked.getsockname()[1]
        prefs = {
            "network.proxy.type": 1, "network.proxy.no_proxies_on": HOST,
            "network.proxy.failover_direct": False, "network.http.http3.enable": False,
            "network.captive-portal-service.enabled": False, "network.connectivity-service.enabled": False,
            "browser.shell.checkDefaultBrowser": False, "browser.aboutwelcome.enabled": False,
            "browser.startup.homepage_override.mstone": "ignore",
            "datareporting.policy.dataSubmissionEnabled": False,
            "network.dns.disablePrefetch": True, "network.prefetch-next": False,
            "network.trr.mode": 5, "network.proxy.socks_remote_dns": True,
            "islet.qa.fixture": "" if mode == "off" else fixture.as_uri(),
            "islet.qa.gpu": gpu, "islet.qa.memory_mib": mib, "islet.qa.noise_dbfs": noise,
        }
        for proto in ("http", "ssl", "socks"):
            prefs["network.proxy." + proto] = HOST
            prefs["network.proxy." + proto + "_port"] = port
        (profile / "user.js").write_text("".join(
            f"user_pref({json.dumps(k)}, {json.dumps(v,ensure_ascii=False)});\n" for k, v in prefs.items()))
        args = [str(binary), "-no-remote", "-headless", "-profile", str(profile), target + "#" + sink]
        deadline = time.monotonic() + 60
        with tempfile.TemporaryFile() as log:
            proc = subprocess.Popen(args, cwd=root, env=dict(os.environ, HOME=tmp, TMPDIR=tmp),
                                    start_new_session=True, stdout=log, stderr=log)
            try:
                while len(server.results) < (1 if mode == "http" else 2):
                    if time.monotonic() > deadline or proc.poll() is not None:
                        log.seek(0)
                        print(log.read().decode(errors="replace")[-1200:])
                        raise RuntimeError(f"{mode} 浏览器超时或提前退出 {server.results}")
                    server.handle_request()
                    if any("error" in r for r in server.results):
                        raise RuntimeError(server.results)
            finally:
                # 只终止本次 QA 启动的进程组，不触碰其他浏览器。
                if proc.poll() is None:
                    proc.terminate()
                try:
                    proc.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    os.killpg(proc.pid, signal.SIGKILL)
                    proc.wait()
        return server.results


def check(binary, gpu, mib, noise, mode):
    results = launch(binary, gpu, mib, noise, mode)
    if [r["frame"] for r in results] != ([False] if mode == "http" else [False, True]):
        raise RuntimeError("页面回执顺序不符")
    for entry in results:
        actual = entry["values"]
        active = mode == "on" and not entry["frame"]
        expected = "Islet QA / " + gpu if active and gpu else "default"
        levels = actual["signal"] + actual["silent"]
        audio = all(v is not None and math.isclose(v, noise, abs_tol=0.25)
                    if active and noise else v is None for v in levels)
        if (actual["renderers"] != [expected] * 2 or not audio or
                actual["memory"] != (mib / 1024 if active and mib else None)):
            raise RuntimeError(f"{mode} 内核读数未达到预期 {entry}")
    print(json.dumps({"mode":mode,"passed":True,"readings":results},ensure_ascii=False),flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path, default=BINARY)
    parser.add_argument("--gpu", default="Apple M2 Pro")
    parser.add_argument("--memory", type=float, default=16, help="GiB，0 表示不提供接口")
    parser.add_argument("--noise", type=int, choices=[0,-72,-54,-36],default=-54)
    parser.add_argument("--suite",action="store_true",help="同时检查其他档位、关闭状态、同名文件和 HTTP 负例")
    args = parser.parse_args()
    if (len(args.gpu.encode()) > 240 or not all(c.isprintable() for c in args.gpu)
            or (args.memory != 0 and not (0.25 <= args.memory <= 1024 and (args.memory * 1024).is_integer()))):
        parser.error("型号限 240 UTF-8 字节。内存支持 0 或 0.25 至 1024 GiB 的整 MiB 容量。")
    binary = args.binary.resolve(strict=True)
    settings = (args.gpu, int(args.memory * 1024), args.noise)
    check(binary,*settings,"on")
    if args.suite:
        for row in [("测试显卡",256,-72),("Graphics QA",24576,-36),("",0,0)]:
            check(binary,*row,"on")
        for mode in ("off","copy","http"):
            check(binary,*settings,mode)


if __name__ == "__main__":
    main()
