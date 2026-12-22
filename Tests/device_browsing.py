"""对解压出的普通内核做黑盒验证。HTTP 文档只读 Web API，不接收配置、也不引入 QA 文件。"""
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PAGE = """<!doctype html><meta charset="utf-8"><title>设备能力读数</title>
<script>
async function measure(offset, length) {
  const ctx = new OfflineAudioContext(2, length, 48000);
  if (offset) {
    const node = ctx.createConstantSource();
    node.offset.value = offset;
    node.connect(ctx.destination);
    node.start();
  }
  const completed = new Promise(done => ctx.oncomplete = e => done(e.renderedBuffer));
  const data = await ctx.startRendering();
  if (data !== await completed) throw Error('完成事件和 Promise 的 AudioBuffer 不同');
  return [0,1].map(ch => {
    const a = data.getChannelData(ch);
    const b = new Float32Array(length);
    data.copyFromChannel(b,ch);
    if (a.some((v,i) => v !== b[i])) throw Error('缓冲区读数不一致');
    let energy = 0;
    for (const v of a) energy += (v-offset)**2;
    if (!Number.isFinite(energy)) throw Error('无效样本');
    return energy === 0 ? null : 10*Math.log10(energy/length);
  });
}
// 主页面和专用 Worker 使用相同的探针。申请设备并验证缓冲区回读，
// 避免只有适配器名称正确、设备创建或基本操作却失败的情况。
async function webGPU() {
  const adapter = await navigator.gpu?.requestAdapter();
  if (!adapter) throw Error('无法取得 WebGPU 适配器');
  const device = await adapter.requestDevice();
  try {
    const buffer = device.createBuffer({size:4, usage:GPUBufferUsage.MAP_READ | GPUBufferUsage.COPY_DST});
    device.queue.writeBuffer(buffer,0,new Uint32Array([123456]));
    await buffer.mapAsync(GPUMapMode.READ);
    if (new Uint32Array(buffer.getMappedRange())[0] !== 123456) throw Error('WebGPU 缓冲区数据错误');
    buffer.unmap();
    buffer.destroy();
    // 分别读取适配器和设备，不能用相同对象的两次读取代替两个接口。
    const read = ({description,vendor,architecture,device}) => ({description,vendor,architecture,device});
    return [read(adapter.info), read(device.adapterInfo)];
  } finally {
    device.destroy();
  }
}
async function observe() {
  const worker = new Worker('/worker');
  const result = await new Promise((resolve,reject) => {
    worker.onmessage = e => resolve(e.data);
    worker.onerror = e => reject(Error(e.message));
  });
  worker.terminate();
  if (result.error) throw Error(result.error);
  const webgpu = [await webGPU(), result.gpu];
  const gpu = ['webgl','webgl2'].map(kind => {
    const gl = document.createElement('canvas').getContext(kind);
    if (!gl) throw Error(kind+' 无法创建');
    gl.clearColor(.5,0,0,1);
    gl.clear(gl.COLOR_BUFFER_BIT);
    if (gl.getError() !== gl.NO_ERROR) throw Error('绘制失败');
    const ext = gl.getExtension('WEBGL_debug_renderer_info');
    return [gl.getParameter(gl.RENDERER),ext && gl.getParameter(ext.UNMASKED_RENDERER_WEBGL)];
  });
  return {gpu,webgpu,memory:[navigator.deviceMemory,result.memory],live:!!window.AudioContext,
          silent:await measure(0,48001),signal:await measure(.25,288007)};
}
observe().catch(e=>({error:String(e)})).then(result =>
  fetch('/receipt',{method:'POST',body:JSON.stringify(result)}));
</script>""".encode()


# 同源脚本没有接收管理器的期望型号，所有结果都来自浏览器的公开接口。
WORKER = PAGE[PAGE.index(b'async function webGPU()'):PAGE.index(b'async function observe()')] + b"""
webGPU().then(gpu => postMessage({gpu,memory:navigator.deviceMemory}))
        .catch(e => postMessage({error:String(e)}));"""

class Site(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        worker = self.path == '/worker'
        self.send_response(200)
        self.send_header('Cache-Control','no-store')
        self.send_header('Content-Type','text/javascript' if worker else 'text/html')
        self.end_headers()
        self.wfile.write(WORKER if worker else PAGE)

    def do_POST(self):
        if self.path != '/receipt':
            return self.send_error(404)
        self.server.result = json.loads(self.rfile.read(min(6000, int(self.headers['Content-Length']))))
        self.send_response(204)
        self.end_headers()
        self.server.done.set()


def run(app, profile, model, mib, db, vendor='', architecture='', device=''):
    gecko = app.name == 'IsletGecko.app'
    assert (app/'Contents/Resources/IsletVirtualDevice').read_bytes() == b'1'
    assert (app/'Contents/Resources/IsletGPUModel').read_bytes() == b'1'
    assert (app/'Contents/Resources/IsletGPUIdentity').read_bytes() == b'1'
    with ThreadingHTTPServer(('127.0.0.1',0),Site) as site:
        site.done = threading.Event()
        threading.Thread(target=site.serve_forever,daemon=True).start()
        url = f'http://127.0.0.1:{site.server_port}/'
        # macOS 无头 Gecko 默认无法取得 WebGPU 适配器。两套浏览器都使用
        # 正常窗口和临时资料，不强制打开受限接口，也不跳过适配器测试。
        if gecko:
            prefs = {'browser.aboutwelcome.enabled':False, 'browser.shell.checkDefaultBrowser':False,
                     'browser.startup.homepage_override.mstone':'ignore','webgl.islet.virtualModel':model,
                     'webgl.enable-debug-renderer-info':bool(model),'dom.islet.memoryEnabled':bool(mib),
                     'dom.islet.memoryMiB':mib,'dom.islet.noiseDBFS':db}
            (profile/'user.js').write_text(''.join('user_pref(%s,%s);\n'%(json.dumps(k),json.dumps(v,ensure_ascii=False))
                                                   for k,v in prefs.items()))
            args = [app/'Contents/MacOS/firefox','-no-remote','-profile',profile]
        else:
            args = [app/'Contents/MacOS/IsletChromium','--no-first-run','--use-mock-keychain',
                    '--disable-background-networking','--disable-component-update','--user-data-dir='+str(profile)]
            if model:
                args.append('--islet-virtual-gpu='+model)
            if mib:
                args.append('--islet-virtual-memory-mib='+str(mib))
            if db:
                args.append('--islet-offline-noise-dbfs='+str(db))
        child = subprocess.Popen(args+[url],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        try:
            if not site.done.wait(50):
                raise RuntimeError(f'{app.name} 等待普通网页读数超时')
        finally:
            if child.poll() is None:
                child.terminate()
                try:
                    child.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    child.kill()
                    child.wait()
            site.shutdown()
        result = site.result
        print(app.name, model or 'default', result.get('error',''), file=sys.stderr, flush=True)
        assert 'error' not in result, result
        assert result['live'] and len(result['gpu']) == 2
        if model:
            assert result['gpu'] == [[model]*2]*2
            expected = dict(description=model,vendor=vendor,architecture=architecture,device=device)
            assert result['webgpu'] == [[expected]*2]*2, (model,result['webgpu'])
        else:
            assert all(len(pair)==2 for pair in result['webgpu'])
        assert result['memory'][0] == result['memory'][1]
        if mib or gecko:
            assert result['memory'][0] == (mib/1024 if mib else None)
        levels = result['silent'] + result['signal']
        assert len(levels) == 4
        assert all(math.isclose(v,db,abs_tol=.25) if db else v is None for v in levels)
        return result


def verify(app):
    # 同一目录重启，交替启用、分别覆盖、恢复默认值，确保没有旧偏好残留。
    with tempfile.TemporaryDirectory() as folder:
        # 预期值独立列出，不从产品目录反推，防止两个内核共同出错却通过验证。
        cases = [
            ('',0,0),
            ('NVIDIA GeForce RTX 4090',12800,-72,'nvidia','lovelace','0x2684'),
            ('AMD Radeon RX 7900 XTX',32768,-54,'amd','rdna-3','0x744c'),
            ('Intel Arc A770',256,-36,'intel','gen-12hp','0x56a0'),
            ('Apple M2 Pro',0,0,'apple','metal-3',''),
            ('RTX 3060',0,0,'nvidia','ampere','0x2503'),
            ('GeForce RTX-3060 Laptop GPU',0,0,'nvidia','ampere','0x2520'),
            ('绘图 A',12800,-72),
            ('B 2 / A+B & 100%',32768,-54),
            ('AMD RTX 4090',0,0),
            ('rx 9070 xt',0,0,'amd','rdna-4','0x7550'),
            ('Intel Arc B580',0,0,'intel','xe-2hpg','0xe20b'),
            ('RTX 5070',0,0,'nvidia','blackwell','0x2f04'),
            ('',256,-36),('',0,0)
        ]
        values = [run(app,Path(folder),*data) for data in cases]
        assert values[0] == values[-1]
        # 报告对外发布，只保留指定的虚拟配置，不包含验收机器的真实硬件。
        for value, (model, mib, db, *_) in zip(values,cases):
            if not model:
                value['gpu'] = 'default'
                value['webgpu'] = 'default'
            if not mib:
                value['memory'] = 'default'
        return values


if __name__ == '__main__':
    print(json.dumps({Path(path).name:verify(Path(path).resolve()) for path in sys.argv[1:]},ensure_ascii=False))
