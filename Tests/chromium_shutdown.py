"""用临时资料和真实 HTTP 请求检查 IsletChromium 关闭、重开及站点数据。"""
import argparse
from http.cookies import SimpleCookie
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import secrets
import signal
import sqlite3
import subprocess
import tempfile
import threading
import time


def serve_data(handler, path, record):
    # Swift 管理器通过本机代理替身访问同一站点，独立内核通过回环地址访问。
    # token 只用于本轮合成数据。服务端只记录断言，不把 Cookie 头或值写进报告。
    match = re.fullmatch(r'/shutdown/([a-f0-9]{32})/(write|read)(?:/([01]{4}))?', path)
    if not match:
        return handler.send_error(404)
    token, phase, checks = match.groups()
    write = phase == 'write'
    expected = {'server': token, 'client': token}
    if write:
        expected['session'] = token
    cookies = SimpleCookie(handler.headers.get('Cookie', ''))
    actual = {key: item.value for key, item in cookies.items()}
    if checks:
        # 页面提交时已完成 JS 写入，服务端校验 HttpOnly、脚本 Cookie 及会话边界。
        result = dict(httpOnly=actual.get('server') == token, client=actual.get('client') == token,
                      session=actual.get('session') == token if write else 'session' not in actual,
                      exact=actual == expected, page=checks == '1111')
        body = b'ok' if all(result.values()) else b'failed'
    else:
        # read 不回写任何内容。必须在第一次导航时就带回之前的值，不能用重建 Cookie
        # 来冒充持久化。不同资料目录同源、键名相同，能检测串用其他环境的情况。
        initial = actual == ({} if write else expected)
        code = """
        const fresh = localStorage.getItem('islet') === null;
        localStorage.setItem('islet', token);
        document.cookie = 'client=' + token + '; Max-Age=3600; Path=/; SameSite=Lax';
        """ if write else 'const fresh = true;'
        # 此处只访问本机，使用同步回执让 --dump-dom 也一定等到站点收到请求。
        # 管理器测试则在收到回执后立即关闭，故意不为数据库额外预留空闲时间。
        body = f"""<!doctype html><meta charset="utf-8"><body><script>
        const token = '{token}';
        {code}
        const bits = [{json.dumps(initial)} && fresh, localStorage.getItem('islet') === token,
            document.cookie.includes('client=' + token), !document.cookie.includes('server=')];
        const request = new XMLHttpRequest();
        request.open('GET', location.pathname + '/' + bits.map(Number).join(''), false);
        request.send();
        document.body.textContent = request.responseText;
        </script>""".encode()
    handler.send_response(200)
    if write and not checks:
        handler.send_header('Set-Cookie', f'server={token}; Max-Age=3600; Path=/; HttpOnly; SameSite=Lax')
        handler.send_header('Set-Cookie', f'session={token}; Path=/; SameSite=Lax')
    handler.send_header('Content-Type', 'text/html; charset=utf-8')
    handler.send_header('Cache-Control', 'no-store')
    handler.send_header('Content-Length', str(len(body)))
    handler.end_headers()
    handler.wfile.write(body)
    if checks:
        record(token, phase, result)


# 连续导航覆盖真实跨文档的网络请求和多笔排队写回。每页写 8 条同源 Cookie，
# 并替换同一条 HttpOnly 值。下一页服务器必须收到上一步的精确结果才能继续。
PAGES = 12
PER_PAGE = 8


def navigate(handler, phase, step, token):
    site = handler.server
    write = phase == 'write'
    finish = step == PAGES
    count = step if write else PAGES
    expected = {f'c{i}': str(i) for i in range(count * PER_PAGE)}
    if count:
        expected['server'] = f'{token}-{count}'
        if write:
            expected['session'] = token
    actual = {k: v.value for k, v in SimpleCookie(handler.headers.get('Cookie', '')).items()}
    ok = site.next_step == step and actual == expected
    site.next_step += 1
    handler.send_response(200)
    handler.send_header('Cache-Control', 'no-store')
    handler.send_header('Content-Type', 'text/html; charset=utf-8')
    if write and not finish:
        handler.send_header('Set-Cookie', f'server={token}-{step+1}; HttpOnly; Max-Age=3600; Path=/')
        handler.send_header('Set-Cookie', f'session={token}; Path=/')
    if finish or not ok:
        html = b'ok' if ok else b'failed'
    else:
        html = f"""<!doctype html><body><script>
        // read 阶段绝不重设任何值。每一页在导航前都验证此前页面留下的键。
        let good = !document.cookie.includes('server=') && localStorage.length === {count};
        for (let i=0; i<{count}; ++i) good &&= localStorage.getItem('p'+i) === '{token}'+i;
        if ({json.dumps(write)}) {{
            for (let i={step * PER_PAGE}; i<{(step + 1) * PER_PAGE}; ++i)
                document.cookie = 'c'+i+'='+i+'; Max-Age=3600; Path=/';
            localStorage.setItem('p{step}', '{token}{step}');
        }}
        // 使用常规文档导航。失败时直接请求末尾页，让服务器断言顺序错误。
        setTimeout(() => location.assign('./' + (good ? {step+1} : {PAGES+1})), 100);
        </script>""".encode()
    handler.send_header('Content-Length', str(len(html)))
    handler.end_headers()
    handler.wfile.write(html)
    if finish or not ok:
        site.record(token, phase, dict(exact=ok, pages=finish, httpOnly=ok, session=ok))


class Page(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        if not self.path.startswith(self.server.route + '/'):
            return self.send_error(404)
        route = re.fullmatch(r'/shutdown/([a-f0-9]{32})/(write|read)/browse/([0-9]{1,3})', self.path)
        if route:
            return navigate(self, route[2], int(route[3]), route[1])
        serve_data(self, self.path, self.server.record)


def remaining(profile, group):
    # 只匹配本次随机临时目录的 Chromium 进程。PID 查询只读，不按名称停止进程。
    pattern = r'/IsletChromium\.app/.* --user-data-dir=' + re.escape(str(profile)) + r'( |$)'
    result = subprocess.run(['/usr/bin/pgrep', '-f', pattern], capture_output=True, text=True)
    if result.returncode not in (0, 1):
        raise RuntimeError('无法检查本次浏览器的残留进程')
    matches = {int(pid) for pid in result.stdout.split()}
    # 每轮通过 start_new_session 创建独占进程组。即使特定服务不携带资料参数，
    # 也不能漏掉随浏览器退出而过继给 launchd 的子进程。
    members = subprocess.run(['/usr/bin/pgrep', '-g', str(group), '.'], capture_output=True, text=True)
    if members.returncode not in (0, 1):
        raise RuntimeError('无法核对独立进程组')
    return sorted(matches.union(int(pid) for pid in members.stdout.split()))


def database_check(profile, expected):
    # 不读取 Cookie 内容。只读完整性与条数检查和服务器解密后实际收到的请求相互独立。
    db = profile / 'Default/Network/Cookies'
    connection = sqlite3.connect(db.as_uri() + '?mode=ro', uri=True)
    try:
        ok = connection.execute('PRAGMA quick_check').fetchone() == ('ok',)
        count = connection.execute(
            'SELECT count(*) FROM cookies WHERE host_key = ? AND is_persistent = 1', ('127.0.0.1',)
        ).fetchone()[0]
        return ok and count == expected
    finally:
        connection.close()


def visit(app, site, profile, mode, phase):
    args = [app / 'Contents/MacOS/IsletChromium', '--no-first-run', '--no-default-browser-check',
            '--use-mock-keychain', '--disable-component-update', '--disable-background-networking',
            '--disable-sync', '--disable-default-apps', '--user-data-dir=' + str(profile)]
    if mode not in ('window', 'navigation'):
        args.append('--headless')
    if mode == 'cli':
        args.append('--dump-dom')
    route = site.route + '/' + phase
    navigation = mode == 'navigation'
    expected = PAGES * PER_PAGE + 1 if navigation else 2
    if navigation:
        site.next_step = 0
        route += '/browse/0'
    done = threading.Event()
    receipt = {}

    def record(token, step, result):
        if step == phase and site.route == '/shutdown/' + token:
            receipt.update(result)
            done.set()

    site.record = record
    started = time.monotonic()
    # 用文件收集日志，子进程继承描述符不能阻止主进程 wait 或吞掉退出码。
    with tempfile.TemporaryFile() as out, tempfile.TemporaryFile() as log:
        proc = subprocess.Popen(args + [f'http://127.0.0.1:{site.server_port}{route}'],
                                stdout=out, stderr=log, start_new_session=True)
        try:
            while not done.wait(.02):
                if time.monotonic() - started > 45 or proc.poll() is not None:
                    raise RuntimeError(f'{mode} {phase} 未收到测试站回执，退出码 {proc.poll()}')
            if mode != 'cli':
                if proc.poll() is not None:
                    raise RuntimeError('浏览器在停止请求前已经退出')
            closing = time.monotonic()
            if mode == 'window':
                # 真正的 macOS 应用退出，与普通窗口下的管理器 SIGINT 导航测试分开。
                subprocess.run([site.quit_tool, str(proc.pid), app], check=True, timeout=10)
            elif mode != 'cli':
                proc.send_signal(signal.SIGTERM if mode == 'session' else signal.SIGINT)
            status = proc.wait(timeout=40)
            elapsed = time.monotonic() - closing
        finally:
            # 只有测试失败才会走此清理路径。超时异常仍向上抛出。
            if proc.poll() is None:
                proc.kill()
                proc.wait()
        out.seek(0)
        log.seek(0)
        watchdog = b'watchdog expired' in log.read()
        dom = mode != 'cli' or b'<body>ok</body>' in out.read()
    deadline = time.monotonic() + 4
    while remaining(profile, proc.pid) and time.monotonic() < deadline:
        time.sleep(.1)
    prefs = json.loads((profile / 'Default/Preferences').read_bytes())
    return dict(mode=mode, phase=phase, pid=proc.pid, exitCode=status, watchdog=watchdog,
                stopMs=round(elapsed * 1000), dom=dom, receipt=receipt, residual=remaining(profile, proc.pid),
                unlocked=not os.path.lexists(profile / 'SingletonLock'), database=database_check(profile, expected),
                documents=PAGES if navigation else 1, expectedPersistent=expected,
                exitType=prefs.get('profile', {}).get('exit_type'))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('--modes', nargs='+', choices=['cli', 'managed', 'window', 'session', 'navigation'],
                        default=['cli', 'managed', 'window', 'session', 'navigation'])
    parser.add_argument('--rounds', type=int, default=1)
    options = parser.parse_args()
    if options.rounds < 1:
        parser.error('至少运行一轮')
    failures = 0
    with tempfile.TemporaryDirectory() as tools, ThreadingHTTPServer(('127.0.0.1', 0), Page) as site:
        if 'window' in options.modes:
            site.quit_tool = Path(tools) / 'RequestBrowserQuit'
            subprocess.run(['xcrun', 'swiftc', Path(__file__).with_name('RequestBrowserQuit.swift'),
                            '-o', site.quit_tool], check=True, timeout=90)
        threading.Thread(target=site.serve_forever, daemon=True).start()
        try:
            for iteration in range(options.rounds):
                for mode in options.modes:
                    with tempfile.TemporaryDirectory(prefix='islet-shutdown-') as temp:
                        profile = Path(temp).resolve() / 'Profile'
                        site.route = '/shutdown/' + secrets.token_hex(16)
                        for phase in ('write', 'read'):
                            row = visit(options.app.resolve(), site, profile, mode, phase)
                            row['round'] = iteration + 1
                            row['passed'] = (row['exitCode'] == 0 and not row['watchdog'] and row['dom']
                                             and all(row['receipt'].values()) and not row['residual']
                                             and row['unlocked'] and row['database']
                                             and row['exitType'] == ('SessionEnded' if mode == 'session' else 'Normal'))
                            print(json.dumps(row), flush=True)
                            failures += not row['passed']
                            if row['residual'] or not row['unlocked']:
                                raise RuntimeError('子进程或资料锁尚未释放，终止重开测试')
        finally:
            site.shutdown()
    if failures:
        raise SystemExit(f'{failures} 项未通过')


if __name__ == '__main__':
    main()
