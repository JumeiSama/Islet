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
# 旧版日志不能覆盖 0.10 新增的数据工具与代理组。关键集成检查必须来自完整回归。
required += ['C++17 双引擎 Cookie 元数据', '默认书签继承', '备份和恢复取消清理', '多环境加密备份',
             '恢复前只读清单预览', '代理组轮换', 'API 分段请求', '内核来源、能力标记', '已安装内核兼容性报告']
required += ['取消后仍等待超过四秒的写回']
if 'Dual' in archive.name:
    required += ['真实主进程暂停 4.3 秒', '三环境同源隔离', '管理器重开后 HTTP 实收持久及 HttpOnly Cookie',
                 'Chromium 冷启动期间请求停止', '浏览器侧退出触发会话']
    required += ['经管理器启动 IsletChromium', '恢复后重新确认', '双内核临时目录一起加密导出']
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
                    status = browser.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    browser.kill()
                    browser.wait()
                    raise
                assert status in (0, -15), status
            else:
                raise RuntimeError('Gecko 提前退出')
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
    # 用仓库的声明对照已经签名的成品，防止打包器从旧目录取错管理器。
    expected_info = plistlib.loads((project/'Resources/Info.plist').read_bytes())
    assert result['versions']['Islet.app'] == expected_info['CFBundleShortVersionString']
    for page in ('版本与部署.md','竞品对比与开发路线.md','数据管理.md','内核来源与更新.md','本机API.md'):
        assert (root/'docs'/page).read_bytes() == (project/'docs'/page).read_bytes()
    assert (root/'先读我.md').is_file()
    result['externalBrowserWarnings'] = [line for line in tests if line.startswith('WARN: 外部 ')]
    result['managerTestsPassed'] = len(passed)
    # 直接检查解压后的 Mach-O，防止错误地把高版本编译机生成的旧应用装入发行包。
    # 同时检查声明和实际目标，使验收报告能反映用户拿到的管理器最低系统要求。
    manager = root/'Islet.app/Contents'
    # 发布版不能携带测试用钥匙串开关，尤其不能从测试启动分支泄漏到日常环境。
    assert b'--use-mock-keychain' not in (manager/'MacOS/Islet').read_bytes()
    info = plistlib.loads((manager/'Info.plist').read_bytes())
    assert info['CFBundleVersion'] == expected_info['CFBundleVersion']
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
        assert not any(name.lower().endswith(('.ed25519','.key','.p12','.pem','.dmg','.zip','.isletenv','.isletbackup'))
                       or Path(name).name.startswith(('.env', 'Ant-Browser-')) for name in source.namelist())
        assert source.testzip() is None
        for folder in ['Sources','Kernel','Tests','Resources','scripts','Site','Design','docs']:
            for file in (project/folder).rglob('*'):
                if (not (set(file.parts) & {"node_modules", ".cache", ".build", "__pycache__", ".git"})
                        and file.is_file() and not file.is_symlink() and file.name != '.DS_Store'
                        and not file.name.startswith('.env')
                        and file.suffix.lower() not in ['.pyc','.zip','.dmg','.key','.pem','.p12','.ed25519','.isletenv','.isletbackup']):
                    assert source.read('Islet/'+str(file.relative_to(project))) == file.read_bytes(),file
    for file in ['inspect.html', 'extension-start.html', 'extension-start.js', 'IsletDeviceTest.html']:
        folder = 'Kernel/QA' if file == 'IsletDeviceTest.html' else 'Resources'
        assert (manager/'Resources'/file).read_bytes() == (project/folder/file).read_bytes()
    # 单独核验应用包内的来源声明，可选附带签名更新清单。这里不执行下载或访问私钥。
    if dual:
        command = ['xcrun', 'swift', project/'scripts/verify-kernel-provenance.swift', root]
        if len(sys.argv) > 3:
            command.append(Path(sys.argv[3]).resolve())
        evidence = subprocess.check_output(command, timeout=240)
        result['kernelProvenance'] = json.loads(evidence)
        assert result['kernelProvenance']['verifiedSignedChannel'] == (len(sys.argv) > 3)
        (archive.parent/'kernel-provenance.json').write_bytes(evidence)
        print('PASS: 内核来源、常规与 QA 隔离及对应签名检查', flush=True)
    profile = Path(temp)/'Profile'
    profile.mkdir()
    result['regular'] = [regular(root/'IsletGecko.app',profile,flag) for flag in (False,True,False)]
    qa = subprocess.check_output(['python3','-B','run.py','--gpu','包内检查','--memory','12.5','--noise','-54'],cwd=root/'Gecko-QA',timeout=120)
    result['qa'] = json.loads(qa)
    assert result['qa']['passed']
    if dual:
        # 每次都用本次解压出来的内核。要求每一组同时具备写入和重开的真实 HTTP 回执，
        # 避免临时目录中已有的 Cookie、旧测试日志或缺少用例掩盖错误。
        checks = subprocess.check_output([sys.executable, '-B', project/'Tests/chromium_shutdown.py',
                                          root/'IsletChromium.app'], text=True, timeout=900)
        rows = [json.loads(line) for line in checks.splitlines()]
        modes = {'cli', 'managed', 'window', 'session', 'navigation'}
        assert len(rows) == len(modes)*2 and all(row['passed'] for row in rows)
        assert {(row['mode'], row['phase']) for row in rows} == {(m, p) for m in modes for p in ['write','read']}
        result['chromiumShutdown'] = rows
        print('PASS: Chromium 写入、真实重开、连续导航、Cookie 及进程回收', flush=True)
        result['regionPermission'] = subprocess.check_output(
            [sys.executable,'-B',project/'Tests/region_browsing.py',root/'IsletChromium.app',root/'IsletGecko.app'],
            text=True,timeout=180).splitlines()
        result['virtualDevice'] = json.loads(subprocess.check_output(
            [sys.executable,'-B',project/'Tests/device_browsing.py',root/'IsletChromium.app',root/'IsletGecko.app'],
            timeout=1800))
        result['privacy'] = subprocess.check_output(['python3','-B',project/'Kernel/Chromium/privacy.py',root/'IsletChromium.app'],text=True,timeout=220).splitlines()
        # 主进程通知退出与命令行导出 DOM 使用不同的收尾路径。分别记录结果，
        # 二者都要求六轮逐项符合且正常退出。命令行异常时仍保留已验证的项目和摘要，
        # 但脚本最终返回失败，绝不将一次成功的页面回执当成正常退出。
        blink = [sys.executable, '-B', project/'Kernel/Chromium/smoke.py', root/'IsletChromium.app']
        result['managedBlink'] = subprocess.check_output(blink + ['--managed-exit'], text=True, timeout=360).splitlines()
        assert len(result['managedBlink']) == 6
        print('PASS: Chromium 回环页面回执与管理器主进程退出，共六轮', flush=True)
        cli = subprocess.run(blink, capture_output=True, text=True, timeout=560)
        result['blink'] = cli.stdout.splitlines()
        result['commandLineExit'] = cli.returncode
        result['passed'] = cli.returncode == 0 and result['blink'] == result['managedBlink']
        if not result['passed']:
            result['commandLineIssue'] = ('Teardown watchdog expired' if 'Teardown watchdog expired' in cli.stderr
                                          else '命令行回执或退出状态不符合预期')
            print(cli.stderr[-1800:], file=sys.stderr)
    with archive.open('rb') as f:
        result['sha256'] = hashlib.file_digest(f,'sha256').hexdigest()
    path = archive.with_suffix('.tests.json')
    path.write_text(json.dumps(result,ensure_ascii=False,indent=2)+'\n')
    print(result['versions'],result['sha256'],path)
    if dual and not result['passed']:
        raise SystemExit('独立 --dump-dom 验收失败，已保留双内核和管理器回执。')
