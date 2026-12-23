"""从双内核 ZIP 制作单应用 DMG，重新挂载并验证安装副本后才输出成品。"""
import argparse
import hashlib
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile

import dmgbuild
from ds_store import DSStore

HERE = Path(__file__).resolve().parent
STEM = 'Islet-Dual-macOS-arm64'
# QA 和常规 Gecko 的内部名称相同。仅给 QA 的外部文件夹改名，避免嵌套的
# 代码签名目录出现同名项，保留原始内核及其下所有 Helper 的签名。
BUNDLES = {
    'IsletGecko.app': 'IsletGecko.app',
    'IsletChromium.app': 'IsletChromium.app',
    'Gecko-QA/IsletGecko.app': 'IsletGeckoQA.app',
}
POSITIONS = {'Islet.app': (150, 162), 'Applications': (470, 162)}


def require(ok, message):
    # Python 的 -O 会去掉 assert，交付前的检查必须始终有效。
    if not ok:
        raise ValueError(message)


def digest(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def run(*args):
    subprocess.run(args, check=True)


def verify_signature(path):
    run('codesign', '--verify', '--strict', '--deep', path)
    detail = subprocess.run(['codesign', '--display', '--verbose=4', path],
                            check=True, capture_output=True, text=True).stderr
    cdhash = re.search(r'^CDHash=(\w+)$', detail, re.M)
    require(cdhash, f'无法核对签名摘要 {path}')
    return cdhash[1]


def info(app):
    return plistlib.loads((app / 'Contents/Info.plist').read_bytes())


def assemble(source, work, manager):
    # 使用新目录而非覆盖已有 app，避免打入旧构建残留和云同步附加的 Finder 元数据。
    original = source / 'Islet.app'
    app = work / 'Islet.app'
    verify_signature(original)
    run('ditto', '--norsrc', manager or original, app)
    verify_signature(app)
    signature = subprocess.run(['codesign', '-dv', app], check=True, capture_output=True, text=True).stderr
    require('Signature=adhoc' in signature, '仅适用于临时签名管理器，不可覆盖 Developer ID 签名。')
    meta = info(app)
    keys = ('CFBundleIdentifier', 'CFBundleShortVersionString', 'CFBundleVersion', 'LSMinimumSystemVersion')
    require(meta['CFBundleIdentifier'] == 'local.islet.browser' and
            all(meta[k] == info(original)[k] for k in keys), '管理器与双内核包版本不匹配')
    require(meta.get('IsletKernelLayoutVersion') == 1, '此管理器不支持 DMG 内置内核，请先构建新版管理器。')
    helpers = app / 'Contents/Helpers'
    verify_signature(helpers / 'mihomo')
    require(digest(app / 'Contents/Resources/KernelFeed.pub') == digest(original / 'Contents/Resources/KernelFeed.pub'),
            '更新公钥不同，不能混用管理器')
    hashes = {}
    for src, dest in BUNDLES.items():
        hashes[dest] = verify_signature(source / src)
        require(not os.path.lexists(helpers / dest), '目标应用已包含内核，拒绝合并')
        run('ditto', '--norsrc', source / src, helpers / dest)
    # 先封入所有内核，再单独签最外层管理器。不能用 --deep 重签内核，
    # 否则可能改变 Chromium 的 Helper 权限、Gecko 身份或已有的来源证据。
    run('plutil', '-insert', 'IsletEmbeddedKernels', '-bool', 'YES', app / 'Contents/Info.plist')
    run('codesign', '--force', '--sign', '-', '--timestamp=none', app)
    hashes['manager'] = verify_signature(app)
    return app, hashes


def verify_image(image, work, hashes):
    # 既检查压缩镜像的数据完整性，也检查用户从只读卷拖出的实际副本。
    # 验收使用私有临时目录，绝不写入本机 /Applications 或启动下载来的代码。
    run('hdiutil', 'verify', '-quiet', image)
    volume = work / 'volume'
    volume.mkdir()
    copy = work / 'Applications' / 'Islet.app'
    run('hdiutil', 'attach', '-readonly', '-quiet', '-nobrowse', '-noautoopen', '-mountpoint', volume, image)
    try:
        require({p.name for p in volume.iterdir() if not p.name.startswith('.')} == set(POSITIONS),
                'DMG 应仅显示 Islet.app 及应用程序快捷方式')
        require(os.readlink(volume / 'Applications') == '/Applications', '应用程序快捷方式错误')
        with DSStore.open(str(volume / '.DS_Store'), 'r') as layout:
            require(all(layout[name]['Iloc'] == point for name, point in POSITIONS.items()), '拖动图标位置错误')
            require(layout['.']['icvp']['backgroundType'] == 2 and (volume / '.background.tiff').is_file(),
                    '安装指引背景缺失')
        run('ditto', volume / 'Islet.app', copy)
    finally:
        run('hdiutil', 'detach', '-quiet', volume)
    require(verify_signature(copy) == hashes['manager'], '拖出后管理器签名不匹配')
    require(info(copy).get('IsletEmbeddedKernels') is True, '未启用内置内核布局')
    for name in BUNDLES.values():
        require(verify_signature(copy / 'Contents/Helpers' / name) == hashes[name], f'内核签名变化 {name}')
    print('PASS 镜像、访达布局、应用程序快捷方式、安装副本和三个原始内核签名')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('zip', type=Path)
    parser.add_argument('--sha256', help='下载 ZIP 的预期 SHA-256，由 GitHub 附件元数据提供')
    parser.add_argument('--manager', type=Path, help='仅补发旧 ZIP 的 DMG 时，指定支持内置内核的同版本管理器')
    parser.add_argument('--out', type=Path, help='默认输出到 ZIP 所在目录')
    args = parser.parse_args()
    archive = args.zip.resolve()
    require(archive.name == STEM + '.zip' and archive.is_file(), '需要 Islet 双内核 arm64 ZIP')
    if args.sha256:
        require(digest(archive) == args.sha256, '原 ZIP 的 SHA-256 不匹配')
    output = (args.out or archive.parent).resolve()
    output.mkdir(parents=True, exist_ok=True)
    name = STEM + '.dmg'
    with tempfile.TemporaryDirectory(prefix='islet-image-') as scratch:
        work = Path(scratch)
        run('ditto', '-x', '-k', archive, work / 'original')
        app, hashes = assemble(work / 'original/Islet', work, args.manager)
        run('xcrun', 'swift', HERE / 'DMGBackground.swift', work)
        # 镜像先在目标文件系统内的独立临时目录生成。验收全部通过才原子替换旧成品，
        # 不会把中断的压缩文件当成成功构建上传到 GitHub。
        with tempfile.TemporaryDirectory(prefix='.islet-dmg-', dir=output) as stage:
            image = Path(stage) / name
            dmgbuild.build_dmg(str(image), 'Islet ' + info(app)['CFBundleShortVersionString'], settings={
                'files': [str(app)], 'symlinks': {'Applications': '/Applications'},
                'icon': str(app / 'Contents/Resources/Islet.icns'),
                'background': str(work / 'install.png'), 'icon_locations': POSITIONS,
                'window_rect': ((180, 160), (620, 354)), 'icon_size': 108, 'text_size': 14,
                # 与目标 Mac 同用 APFS，避免从 HFS+ 拖出可执行文件时合成 FinderInfo。
                # 只读压缩会折叠空闲空间，保留 APFS 容器的预留空间无需二次缩容。
                'default_view': 'icon-view', 'format': 'UDZO', 'filesystem': 'APFS', 'shrink': False,
            })
            verify_image(image, work, hashes)
            checksum = image.with_suffix('.dmg.sha256')
            checksum.write_text(f'{digest(image)}  {name}\n', encoding='ascii')
            image.replace(output / name)
            checksum.replace(output / checksum.name)
    print('已生成', output / name, '及独立 SHA-256 校验文件')


if __name__ == '__main__':
    main()
