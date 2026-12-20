#!/usr/bin/env python3
"""macOS 成品 Gecko 验收，仅依赖 Python 3 标准库。

python3 Tests/kernel_smoke.py /完整路径/Firefox.app/Contents/MacOS/firefox
每次启动输出一行 JSON。退出码 0 为通过，1 为断言失败，2 为参数或运行错误。
--strict-only 只跑严格组的三次启动。默认组不指定 FPP 和 RFP，严格组复用管理器的目标选择。
"""

import argparse
import json
import os
from pathlib import Path
import secrets
import signal
import socket
import subprocess
import tempfile
import time
from http.server import BaseHTTPRequestHandler, HTTPServer


HOST = "127.0.0.1"
interrupted = False


def request_stop(signum, frame):
    # 信号可能正好落在 Popen 返回之前或目录清理期间。只标记中断，让主循环
    # 走同一个 finally，避免异步异常跳过进程回收或打断临时目录删除。
    global interrupted
    interrupted = True


class SmokeError(Exception):
    """仅携带脚本预定义的错误字段，不能把系统异常或浏览器文本写入报告。"""


# 默认组只写隔离和启停所需的偏好，尤其不能替内核设置并发数或屏蔽调试扩展。
# 给 HTTP、HTTPS 和其余代理流量都指定同一个只绑定、不监听的本地端口。
# 关闭直连回退、预取和后台探测，回环测试页是唯一需要访问的地址。
def common_preferences(port):
    return {
        "network.proxy.type": 1,
        "network.proxy.http": HOST,
        "network.proxy.http_port": port,
        "network.proxy.ssl": HOST,
        "network.proxy.ssl_port": port,
        "network.proxy.socks": HOST,
        "network.proxy.socks_port": port,
        "network.proxy.socks_remote_dns": True,
        "network.proxy.no_proxies_on": HOST,
        "network.proxy.failover_direct": False,
        "network.dns.disablePrefetch": True,
        "network.prefetch-next": False,
        "network.http.http3.enable": False,
        "network.http.speculative-parallel-limit": 0,
        "network.trr.mode": 5,
        "network.captive-portal-service.enabled": False,
        "network.connectivity-service.enabled": False,
        "browser.startup.homepage_override.mstone": "ignore",
        "browser.startup.page": 0,
        "browser.shell.checkDefaultBrowser": False,
        "browser.aboutwelcome.enabled": False,
        "browser.newtabpage.enabled": False,
        "datareporting.policy.dataSubmissionEnabled": False,
        "toolkit.telemetry.enabled": False,
        "app.update.auto": False,
        "extensions.update.enabled": False,
        # 收到回执后主动关窗，给 Firefox 正常写回偏好的机会。
        "dom.allow_scripts_to_close_windows": True,
    }


def managed_preferences(strict):
    # 默认组跳过本函数。严格组必须与 Swift 端一致地关闭 CPU 分档，
    # 否则上游分档会取代用户要求的两线程上限。恢复时同步重置目标列表。
    targets = ["+CanvasRandomization","-EfficientCanvasRandomization", "+AudioContext", "+AudioSampleRate",
               "+WebGLRenderInfo", "+WebGLRenderCapability"]
    if strict:
        targets.extend(["+CanvasImageExtractionPrompt", "+CanvasExtractionBeforeUserInputIsBlocked",
                        "+CanvasExtractionFromThirdPartiesIsBlocked", "-NavigatorHWConcurrencyTiered"])
    # user.js 会合并进 prefs.js，恢复时必须显式写回，直接删掉旧行并不可靠。
    return {
        "privacy.fingerprintingProtection": True,
        "privacy.fingerprintingProtection.overrides": ",".join(targets),
        "dom.webaudio.enabled": not strict,
        "dom.maxHardwareConcurrency": 2 if strict else 8,
        "webgl.disabled": strict,
        "webgl.enable-debug-renderer-info": False,
        "dom.webnotifications.enabled": not strict,
        "media.peerconnection.enabled": not strict,
        "media.navigator.enabled": not strict,
        "geo.enabled": not strict,
        "dom.webgpu.enabled": not strict,
    }


# 页面与专用 Worker 执行同一份探针。原始并发数、像素和采样率在各自上下文
# 内就转成布尔值。即使回传失败，也不会在 URL、日志或磁盘报告中留下原值。
PAGE = r"""<!doctype html><meta charset="utf-8"><script>
function measure() {
    const canvas = () => typeof document === "undefined"
        ? new OffscreenCanvas(64, 64) : document.createElement("canvas");
    const cpu = navigator.hardwareConcurrency;
    const valid = Number.isInteger(cpu) && cpu > 0;
    const result = {
        cpu_le_8: valid && cpu <= 8,
        cpu_le_2: valid && cpu <= 2,
        memory_absent: typeof navigator.deviceMemory === "undefined",
        debug_unavailable: true,
        gpu_disabled: !("gpu" in navigator),
    };
    // 每种类型用独立画布。同一画布切换上下文类型会返回 null，造成误判。
    // 同时检查扩展列表和实际可用性，不读取任何 GPU 厂商或型号参数。
    for (const type of ["webgl", "experimental-webgl", "webgl2"]) {
        const surface = canvas();
        let gl;
        try {
            gl = surface.getContext(type);
        } catch (error) {
            // OffscreenCanvas 的 WebIDL 枚举可能不接受历史别名。标准类型
            // 抛错仍算探针失败，不能把任意异常当作 WebGL 已禁用。
            if (type !== "experimental-webgl" || error.name !== "TypeError") throw error;
            gl = null;
        }
        result[type + "_disabled"] = gl === null;
        const name = "WEBGL_debug_renderer_info";
        if (gl && (gl.isContextLost() || gl.getExtension(name) !== null ||
                   (gl.getSupportedExtensions() || []).includes(name))) {
            result.debug_unavailable = false;
        }
    }
    return result;
}

async function workerProbe() {
    // 临时 Worker 没有外部脚本依赖。失败、超时和成功均回收线程和 Blob URL。
    const source = "postMessage((" + measure.toString() + ")())";
    const url = URL.createObjectURL(new Blob([source], {type: "text/javascript"}));
    let worker;
    try {
        worker = new Worker(url);
        return await new Promise((resolve, reject) => {
            worker.onmessage = event => resolve(event.data);
            worker.onerror = worker.onmessageerror = reject;
        });
    } finally {
        if (worker) worker.terminate();
        URL.revokeObjectURL(url);
    }
}

function canvasProbe() {
    const c = document.createElement("canvas");
    c.width = c.height = 64;
    const ctx = c.getContext("2d");
    // 固定的 8×8 色块阵列，完全不透明，避免透明度预乘舍入和字体差异。
    // 构造或写入失败是探针故障，只有读取时的权限拒绝才算限制。
    const expected = ctx.createImageData(64, 64);
    for (let i = 0; i < 4096; ++i) {
        const x = (i % 64) >> 3, y = i >> 9;
        expected.data.set([x * 32, y * 32, (x + y) * 16, 255], i * 4);
    }
    ctx.putImageData(expected, 0, 0);
    try {
        const bytes = ctx.getImageData(0, 0, 64, 64).data;
        return {canvas_blocked: false,
                canvas_changed: bytes.some((v, i) => v !== expected.data[i])};
    } catch (error) {
        if (!["SecurityError", "NotAllowedError"].includes(error.name)) throw error;
        return {canvas_blocked: true, canvas_changed: false};
    }
}

async function audioProbe() {
    const result = {
        audio_disabled: typeof AudioContext === "undefined",
        offline_audio_disabled: typeof OfflineAudioContext === "undefined",
    };
    if (__DEFAULT__) {
        // 不指定 sampleRate，不创建音源、不连接输出、不请求设备、不 resume。
        // 仅取默认上下文的属性并立即关闭，不做渲染或采集。读取失败也只汇报。
        let context, rate;
        try {
            context = new AudioContext();
            rate = context.sampleRate;
        } catch {} finally {
            if (context) await context.close().catch(() => {});
        }
        result.sample_rate_readable = Number.isFinite(rate) && rate > 0;
        result.sample_rate_is_44100 = rate === 44100;
        result.sample_rate_is_48000 = rate === 48000;
    }
    return result;
}

let stage = "page_failed";
async function probe() {
    const page = measure();
    stage = "canvas_failed";
    const canvas = canvasProbe();
    stage = "audio_failed";
    const data = {...page, ...canvas, ...await audioProbe(),
        location_disabled: !("geolocation" in navigator),
        media_disabled: !("mediaDevices" in navigator),
        rtc_disabled: typeof RTCPeerConnection === "undefined",
        notifications_disabled: typeof Notification === "undefined"};
    stage = "worker_failed";
    for (const [key, value] of Object.entries(await workerProbe())) {
        data["worker_" + key] = value;
    }
    return data;
}
// 失败只发阶段标记，避免把浏览器异常、路径或任意文本当成验收结果。
probe().catch(() => ({[stage]: true})).then(data => fetch(location.pathname, {
    method: "POST", body: JSON.stringify(data), credentials: "omit"
})).then(() => window.close());
</script>"""


class ProbeServer(HTTPServer):
    def handle_error(self, request, client_address):
        # 预连接可能提前关闭。不让默认异常处理把端口和堆栈打印到终端。
        # 若最终没有收到合法回报，主循环会以超时或进程提前退出报错。
        pass


class ProbeHandler(BaseHTTPRequestHandler):
    # 浏览器可能预开空连接。限制每个请求的等待时间，主循环另设整轮时限。
    timeout = 1

    def log_message(self, *args):
        pass

    def valid_route(self):
        return self.path == self.server.route and self.headers.get("Host") == self.server.host

    def do_GET(self):
        if not self.valid_route():
            return self.send_error(404)
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Security-Policy",
                         "default-src 'none'; script-src 'unsafe-inline'; "
                         "worker-src blob:; connect-src 'self'")
        self.send_header("Content-Length", str(len(self.server.page)))
        self.end_headers()
        self.wfile.write(self.server.page)

    def do_POST(self):
        if not self.valid_route() or self.headers.get("Origin") != self.server.origin:
            return self.send_error(403)
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if not 0 < length <= 2048:
                raise ValueError
            data = json.loads(self.rfile.read(length))
            if not isinstance(data, dict) or any(type(v) is not bool for v in data.values()):
                raise ValueError
        except (ValueError, RecursionError):
            return self.send_error(400)
        self.send_response(204)
        self.end_headers()
        self.server.result = data


BOTH = ("gpu_disabled", "cpu_le_8", "cpu_le_2", "memory_absent", "debug_unavailable",
        "webgl_disabled", "experimental-webgl_disabled", "webgl2_disabled")
WINDOW = ("location_disabled", "media_disabled", "audio_disabled", "offline_audio_disabled", "rtc_disabled", "notifications_disabled")
SAMPLE = ("sample_rate_readable", "sample_rate_is_44100", "sample_rate_is_48000")


def check(mode, data, baseline):
    # 只接受完整、已知的布尔字段。Worker 不回报或脚本抛错时不能空集通过。
    prefixes = ("", "worker_")
    expected = {prefix + key for prefix in prefixes for key in BOTH}
    expected.update(WINDOW + ("canvas_blocked", "canvas_changed"))
    if mode == "default":
        expected.update(SAMPLE)
    if data.keys() != expected:
        for stage in ("page_failed", "canvas_failed", "audio_failed", "worker_failed"):
            if data == {stage: True}:
                raise SmokeError(stage)
        raise SmokeError("probe_failed")

    if mode == "default":
        required = ("cpu_le_8", "memory_absent", "debug_unavailable")
        return (all(data[p + k] for p in prefixes for k in required)
                and data["sample_rate_is_44100"] and not data["offline_audio_disabled"]
                and (data["canvas_blocked"] or data["canvas_changed"]))
    if mode == "restore":
        # 无图形后端的 headless 环境可能本来就没有 WebGL。完整运行时与干净
        # 目录比较可用性和 CPU 档位，不假设机器一定有超过两个逻辑处理器。
        restored = not any(data[k] for k in WINDOW) and all(data[p + "cpu_le_8"] for p in prefixes)
        if baseline is not None:
            restored &= all(data[p + k] == baseline[p + k] for p in prefixes
                            for k in BOTH if k.endswith("_disabled") or k == "cpu_le_2")
        return restored and all(data[p + "memory_absent"] and data[p + "debug_unavailable"] for p in prefixes)

    required = ("memory_absent", "gpu_disabled", "cpu_le_2", "webgl_disabled", "experimental-webgl_disabled", "webgl2_disabled")
    return (all(data[p + k] for p in prefixes for k in required)
            and all(data[k] for k in WINDOW)
            and (data["canvas_blocked"] or data["canvas_changed"]))


def stop_browser(process):
    # 新会话只属于本次启动。先等父进程退出并回收，再检查整个进程组，
    # 避免父进程先退时遗留内容进程，也不会按名称影响用户正在使用的 Firefox。
    for sig in (signal.SIGTERM, signal.SIGKILL):
        if sig == signal.SIGTERM and process.poll() is None:
            process.send_signal(sig)
        else:
            # 如果主进程也卡住，最后一次强制退出必须同时覆盖其子进程。
            try:
                os.killpg(process.pid, sig)
            except ProcessLookupError:
                process.wait(timeout=1)
                return
        deadline = time.monotonic() + 3
        while time.monotonic() < deadline:
            process.poll()
            try:
                os.killpg(process.pid, 0)
            except ProcessLookupError:
                process.wait(timeout=1)
                return
            time.sleep(0.05)
    raise SmokeError("cleanup_failed")


def launch(binary, profile, mode, timeout):
    # 占住无效代理端口直至子进程全部退出，避免探测空闲端口后被其他服务复用。
    with socket.socket() as proxy, ProbeServer((HOST, 0), ProbeHandler) as server:
        proxy.bind((HOST, 0))
        prefs = common_preferences(proxy.getsockname()[1])
        if mode != "default":
            prefs.update(managed_preferences(mode != "restore"))
        content = "".join(f"user_pref({json.dumps(k)}, {json.dumps(v)});\n"
                          for k, v in sorted(prefs.items()))
        (profile / "user.js").write_text(content, encoding="utf-8")

        # 每轮新端口和随机路径，旧标签页、favicon 请求或上轮回报不能冒充本轮。
        server.host = f"{HOST}:{server.server_port}"
        server.origin = "http://" + server.host
        server.route = "/" + secrets.token_hex(16)
        server.page = PAGE.replace("__DEFAULT__", json.dumps(mode == "default")).encode()
        server.result = None
        server.timeout = 0.2
        args = [str(binary), "-profile", str(profile), "-headless", "-no-remote",
                server.origin + server.route]
        env = dict(os.environ, HOME=str(profile.parent), TMPDIR=str(profile.parent),
                   MOZ_CRASHREPORTER_DISABLE="1", MOZ_DISABLE_AUTO_SAFE_MODE="1")
        deadline = time.monotonic() + timeout
        process = subprocess.Popen(args, env=env, cwd=profile.parent, start_new_session=True,
                                   stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                   stderr=subprocess.DEVNULL)
        try:
            while server.result is None:
                if interrupted:
                    raise SmokeError("interrupted")
                if process.poll() is not None:
                    raise SmokeError("early_exit")
                if time.monotonic() >= deadline:
                    raise SmokeError("timed_out")
                server.handle_request()
            # macOS 关闭最后一个窗口后应用仍可能驻留。短暂等待写回，
            # 然后统一回收。已回报却崩溃的进程也不能视为成功。
            close_by = min(deadline, time.monotonic() + 3)
            while process.poll() is None and time.monotonic() < close_by and not interrupted:
                time.sleep(0.05)
            if interrupted:
                raise SmokeError("interrupted")
            if process.returncode not in (0, None):
                raise SmokeError("abnormal_exit")
            return server.result
        finally:
            stop_browser(process)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("firefox", type=Path, help="Firefox 可执行文件的绝对路径")
    parser.add_argument("--timeout", type=int, default=45, help="每次启动的超时秒数，默认 45")
    parser.add_argument("--strict-only", action="store_true", help="仅执行严格组及其重启检查")
    args = parser.parse_args()
    binary = args.firefox
    if not binary.is_absolute() or not binary.is_file() or not os.access(binary, os.X_OK):
        parser.error("请传入可执行的 firefox 二进制绝对路径")
    if args.timeout <= 0:
        parser.error("超时必须是正整数")

    modes = ["strict", "restore", "strict_restart"]
    if not args.strict_only:
        modes.insert(0, "default")
    baseline = None
    passed = True
    mode = "setup"
    try:
        with tempfile.TemporaryDirectory(prefix="gecko-smoke-") as root:
            for mode in modes:
                if interrupted:
                    raise SmokeError("interrupted")
                profile = Path(root) / ("default" if mode == "default" else "strict")
                profile.mkdir(exist_ok=True)
                result = launch(binary, profile, mode, args.timeout)
                ok = check(mode, result, baseline)
                if mode == "default":
                    baseline = result
                # 单项断言失败仍继续重启，便于区分一直失败和切换后才失败。
                print(json.dumps({mode: dict(result, passed=ok)}, sort_keys=True), flush=True)
                passed &= ok
    except (OSError, SmokeError, subprocess.SubprocessError) as exc:
        reason = str(exc) if isinstance(exc, SmokeError) else "run_error"
        print(json.dumps({mode: {reason: True, "passed": False}}), flush=True)
        return 2
    return 0 if passed else 1


if __name__ == "__main__":
    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, request_stop)
    raise SystemExit(main())
