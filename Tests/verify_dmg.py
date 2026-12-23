"""本机验收已知来源的双内核 DMG。用临时安装副本和隔离浏览器目录运行，不写入 /Applications。"""
from pathlib import Path
import argparse
import hashlib
import json
import os
import plistlib
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def require(ok, message):
    if not ok:
        raise RuntimeError(message)


def test(script, *args):
    return subprocess.check_output([sys.executable, '-B', ROOT / script, *args], text=True, timeout=1200)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('image', type=Path)
    parser.add_argument('--full', action='store_true', help='同时运行浏览器、网站存储与关闭测试，需要图形会话')
    args = parser.parse_args()
    image = args.image.resolve()
    with image.open('rb') as stream:
        sha = hashlib.file_digest(stream, 'sha256').hexdigest()
    require(image.with_suffix('.dmg.sha256').read_text().strip() == f'{sha}  {image.name}', 'DMG 校验值不同')
    subprocess.run(['hdiutil', 'verify', '-quiet', image], check=True)
    with tempfile.TemporaryDirectory(prefix='islet-installed-') as tmp:
        root = Path(tmp).resolve()
        volume = root / 'mounted'
        volume.mkdir()
        # 同时验证空格和非 ASCII 路径，卸载镜像后才运行，防止误用镜像内的文件。
        app = root / '模拟安装 Applications' / 'Islet.app'
        subprocess.run(['hdiutil', 'attach', '-readonly', '-quiet', '-nobrowse', '-noautoopen',
                        '-mountpoint', volume, image], check=True)
        try:
            require(os.readlink(volume / 'Applications') == '/Applications', 'Applications 快捷方式无效')
            subprocess.run(['ditto', volume / 'Islet.app', app], check=True)
        finally:
            subprocess.run(['hdiutil', 'detach', '-quiet', volume], check=True)
        subprocess.run(['codesign', '--verify', '--deep', '--strict', app], check=True)
        info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
        require(info.get('IsletEmbeddedKernels') is True and info.get('IsletKernelLayoutVersion') == 1,
                '管理器不支持内置布局')
        helpers = app / 'Contents/Helpers'
        gecko, chromium, qa = [helpers / name for name in ('IsletGecko.app', 'IsletChromium.app', 'IsletGeckoQA.app')]
        expected = [gecko / 'Contents/MacOS/firefox', chromium / 'Contents/MacOS/IsletChromium', qa / 'Contents/MacOS/firefox']
        # 走实际发布版的路径解析分支。管理器在读取用户资料库前即退出。
        paths = subprocess.check_output([app / 'Contents/MacOS/Islet', '--check-bundled-kernels'],
                                        timeout=20, cwd=root, text=True).splitlines()
        require([Path(p) for p in paths] == expected, '管理器未命中复制后的三个内置二进制')
        require(os.access(helpers / 'mihomo', os.X_OK), 'Mihomo 不可执行')
        print('PASS DMG', sha, info['CFBundleShortVersionString'], info['CFBundleVersion'], '路径、快捷方式与签名')
        if not args.full:
            return
        shutdown = [json.loads(line) for line in test('Tests/chromium_shutdown.py', chromium).splitlines()]
        require(len(shutdown) == 10 and all(row['passed'] for row in shutdown), 'Chromium 退出或重开失败')
        print('PASS 10 次 Chromium 退出、Cookie 读回与进程清理')
        require(json.loads(test('Kernel/QA/run.py', '--binary', expected[2]))['passed'], '独立 QA 内核失败')
        print('PASS Gecko QA')
        test('Tests/region_browsing.py', chromium, gecko)
        devices = json.loads(test('Tests/device_browsing.py', chromium, gecko))
        require(set(devices) == {chromium.name, gecko.name} and all(len(v) == 15 for v in devices.values()),
                '双内核页面回执不完整')
        print('PASS 两个内核的定位权限和 30 组窗口测试')


if __name__ == '__main__':
    main()
