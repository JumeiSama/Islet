"""解压成品并运行独立浏览器验收。只使用临时目录和回环服务，禁止依赖开发目录。"""
from http.server import HTTPServer, BaseHTTPRequestHandler
from pathlib import Path
import hashlib
import json
import plistlib
import secrets
import subprocess
import sys
import tempfile
import time
import zipfile

project = Path(__file__).resolve().parents[1]
archive = Path(sys.argv[1]).resolve()
tests = Path(sys.argv[2]).read_text().splitlines()
# 旧版本也打印双路浏览器测试的结束行。逐项要求本版关键用例成功，避免旧日志被当作新包的验收依据。
passed = [line for line in tests if line.startswith('PASS: ')]
required = ['出口范围匹配启动', '翻页控制区的滚轮方向', '新版 Chromium 定位', '环境目录占用统计', '回收站重开', '批量真实启动与停止', '本机 HTTP 接口',
            '测速记录持久化', '订阅加密与定时检查', '本机加密快照', '窗口坐标转换',
            'Excel / CSV 往返', 'ZIP 双格式', 'IsletGecko 环境版本锁定',
            '出口地区单次预览', '调用任务取消后等待临时代理退出', 'IsletGecko 定位、手柄', '独立监听、双路 Chrome']
if 'Dual' in archive.name:
    required += ['Chromium 临时启动与日常钥匙串隔离','WebGPU catalog 180','WebGPU 型号目录','双内核 GPU 型号编码','Chromium 管理器启动后 GPU 型号在 WebGL 与 WebGPU 一致','键鼠面板的跨屏坐标','双内核出口定位','双内核日常浏览参数','IsletChromium 环境版本锁定', 'IsletChromium 离线检测 17 项一致']
missing = [key for key in required if not any(key in line for line in passed)]
if missing or any('FAIL:' in x for x in tests):
    raise SystemExit('缺少成功的管理器回归结果 ' + '、'.join(missing))

class LocalTest(BaseHTTPRequestHandler):
    def log_message(self,*args):
        pass

    def do_GET(self):
        if self.path == '/' + self.server.token:
            # 普通 HTTP 文档仅观察构造函数和内存属性，不能自行修改被测值。
            body = b"""<script>
            const values = [!!window.AudioContext,!!window.OfflineAudioContext,
                            'deviceMemory' in navigator];
            fetch(location.pathname + '/' + values.map(Number).join(''));
            </script>"""
        elif self.path.startswith('/' + self.server.token + '/'):
            self.server.received = self.path.split('/')[-1]
            body = b'ok'
        else:
            return self.send_error(404)
        self.send_response(200)
        self.send_header('Content-Type','text/html')
        self.send_header('Cache-Control','no-store')
        self.end_headers()
        self.wfile.write(body)

def regular(app, profile, block):
    with HTTPServer(('127.0.0.1',0),LocalTest) as http:
        http.token = secrets.token_hex(12)
        http.received = None
        http.timeout = 0.4
        prefs = {'islet.privacy.blockOfflineAudio':block,'dom.webaudio.enabled':True,
                 'browser.aboutwelcome.enabled':False,'browser.shell.checkDefaultBrowser':False,
                 'browser.startup.homepage_override.mstone':'ignore','network.proxy.type':0}
        (profile/'user.js').write_text(''.join('user_pref(%s,%s);\n'%(json.dumps(k),json.dumps(v)) for k,v in prefs.items()))
        url = 'http://127.0.0.1:%d/%s'%(http.server_port,http.token)
        browser = subprocess.Popen([app/'Contents/MacOS/firefox','-headless','-no-remote',
                                    '-profile',profile,url],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        try:
            deadline = time.monotonic()+65
            while not http.received and browser.poll() is None and time.monotonic()<deadline:
                http.handle_request()
        finally:
            if browser.poll() is None:
                browser.terminate()
                try:
                    browser.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    browser.kill()
                    browser.wait()
        if http.received != ('100' if block else '110'):
            raise RuntimeError('常规 Gecko 页面返回值异常 '+str(http.received))
        return {'blockOffline':block,'realtime':True,'offline':not block,'deviceMemory':False}

with tempfile.TemporaryDirectory(prefix='islet-package-') as temp:
    subprocess.run(['ditto','-x','-k',archive,temp],check=True)
    root = Path(temp)/'Islet'
    dual = 'Dual' in archive.name
    apps = ['Islet.app','IsletGecko.app','Gecko-QA/IsletGecko.app'] + (['IsletChromium.app'] if dual else [])
    result = {'versions':{},'archive':archive.name,'checks':[x for x in tests if x.startswith(('PASS:','QA ','  IsletGecko '))]}
    for app in apps:
        subprocess.run(['codesign','--verify','--strict','--deep',root/app],check=True)
        result['versions'][app] = plistlib.loads((root/app/'Contents/Info.plist').read_bytes())['CFBundleShortVersionString']
    assert result['versions']['Islet.app'] == '0.9.3'
    result['managerTestsPassed'] = len(passed)
    # 直接检查解压后的 Mach-O，防止错误地把高版本编译机生成的旧应用装入发行包。
    # 同时检查声明和实际目标，使验收报告能反映用户拿到的管理器最低系统要求。
    manager = root/'Islet.app/Contents'
    # 发布版不能携带测试用钥匙串开关，尤其不能从测试启动分支泄漏到日常环境。
    assert b'--use-mock-keychain' not in (manager/'MacOS/Islet').read_bytes()
    info = plistlib.loads((manager/'Info.plist').read_bytes())
    assert info['CFBundleVersion'] == '15'
    result['managerBuild'] = info['CFBundleVersion']
    declared = info['LSMinimumSystemVersion']
    build = subprocess.check_output(['xcrun','vtool','-show-build',manager/'MacOS/Islet'],text=True)
    minimum = [line.split()[1] for line in build.splitlines() if line.strip().startswith('minos ')]
    assert minimum == [declared] and declared == '14.0', (minimum,declared)
    result['managerMinimumMacOS'] = declared
    assert (root/'Islet.app/Contents/Resources/KernelFeed.pub').read_bytes() == (project/'Resources/KernelFeed.pub').read_bytes()
    assert any('签名安装' in line and 'IsletGecko' in line for line in tests)
    if dual:
        assert any('签名安装' in line and 'IsletChromium' in line for line in tests)
    with zipfile.ZipFile(root/'Islet-source.zip') as source:
        assert source.read('Islet/Package.swift') == (project/'Package.swift').read_bytes()
        assert not any(name.endswith(('.ed25519','.key','.p12','.dmg','.zip')) for name in source.namelist())
        assert source.testzip() is None
        for folder in ['Sources','Kernel','Tests','Resources','scripts','Site','Design','docs']:
            for file in (project/folder).rglob('*'):
                if "node_modules" not in file.parts and file.is_file() and file.suffix not in ['.pyc','.zip','.dmg','.key','.p12'] and file.name != '.DS_Store':
                    assert source.read('Islet/'+str(file.relative_to(project))) == file.read_bytes(),file
    for file in ['inspect.html','IsletDeviceTest.html']:
        assert (root/'Islet.app/Contents/Resources'/file).read_bytes() == (project/('Resources' if file=='inspect.html' else 'Kernel/QA')/file).read_bytes()
    profile = Path(temp)/'Profile'
    profile.mkdir()
    result['regular'] = [regular(root/'IsletGecko.app',profile,flag) for flag in (False,True,False)]
    qa = subprocess.check_output(['python3','-B','run.py','--gpu','包内检查','--memory','12.5','--noise','-54'],cwd=root/'Gecko-QA',timeout=120)
    result['qa'] = json.loads(qa)
    assert result['qa']['passed']
    if dual:
        result['regionPermission'] = subprocess.check_output(
            [sys.executable,'-B',project/'Tests/region_browsing.py',root/'IsletChromium.app',root/'IsletGecko.app'],
            text=True,timeout=180).splitlines()
        result['virtualDevice'] = json.loads(subprocess.check_output(
            [sys.executable,'-B',project/'Tests/device_browsing.py',root/'IsletChromium.app',root/'IsletGecko.app'],
            timeout=1800))
        result['privacy'] = subprocess.check_output(['python3','-B',project/'Kernel/Chromium/privacy.py',root/'IsletChromium.app'],text=True,timeout=220).splitlines()
        result['blink'] = subprocess.check_output(['python3',project/'Kernel/Chromium/smoke.py',root/'IsletChromium.app'],text=True).splitlines()
    with archive.open('rb') as f:
        result['sha256'] = hashlib.file_digest(f,'sha256').hexdigest()
    path = archive.with_suffix('.tests.json')
    path.write_text(json.dumps(result,ensure_ascii=False,indent=2)+'\n')
    print(result['versions'],result['sha256'],path)
