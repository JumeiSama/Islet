"""从评估文档与已核验的成品元数据生成可离线筛选的单文件报告。

使用示例见 README。只读取源文档、版本声明、图标和核验 JSON，不读取环境资料。
"""
import argparse
import base64
import html
import json
from pathlib import Path
import plistlib
import re


ROOT = Path(__file__).resolve().parents[1]
URL_PATTERN = r'\[([^]]+)\]\((https://[^)]+)\)'


def inline(value):
    """只接受报告中用到的链接、粗体和行内代码。先转义输入，拒绝混入 HTML。"""
    text = html.escape(value)
    text = re.sub(URL_PATTERN, r'<a href="\2" target="_blank" rel="noreferrer">\1</a>', text)
    text = re.sub(r'\*\*([^*]+)\*\*', r'<strong>\1</strong>', text)
    return re.sub(r'\x60([^\x60]+)\x60', r'<code>\1</code>', text)


def cells(block):
    rows = [[cell.strip() for cell in row.strip().strip('|').split('|')]
            for row in block.splitlines() if not row.startswith('| ---')]
    if any(len(row) != len(rows[0]) for row in rows):
        raise ValueError('文档表格列数不一致，请检查竖线和空单元格。')
    return rows


def render_table(rows, label, kind=''):
    """在窄屏单列视图中重复产品名。隐藏相邻列时“同左”必须展开为明确的说明。"""
    header = rows[0]
    parts = [f'<table class="{kind}" aria-label="{html.escape(label)}"><thead><tr>']
    parts.extend('<th scope="col">' + inline(cell) + '</th>' for cell in header)
    parts.append('</tr></thead><tbody>')
    for row in rows[1:]:
        parts.append('<tr><th scope="row">' + inline(row[0]) + '</th>')
        previous = ''
        for key, value in zip(header[1:], row[1:]):
            if value == '同左':
                value = previous
            parts.append(f'<td data-label="{html.escape(key)}">{inline(value)}</td>')
            previous = value
        parts.append('</tr>')
    parts.append('</tbody></table>')
    return ''.join(parts)


def kernel_table(proof):
    # 报告展示已经核验的元数据，不代替 verify-kernel-provenance.swift。
    pins = json.loads((ROOT / 'Kernel/upstream.json').read_text())
    rows = [['应用', '上游版本', '构建记录', '上游提交']]
    apps = sorted((x['bundle'], x['qa']) for x in proof['kernels'])
    if apps != [('Gecko-QA/IsletGecko.app', True), ('IsletChromium.app', False), ('IsletGecko.app', False)]:
        raise ValueError('需要两套常规内核与一套独立 QA 构建。')
    for item in proof['kernels']:
        app = Path(item['bundle']).stem
        pin = pins[app]
        if not item['strictCodeSignature'] or any(item[k] != pin[k] for k in ('version', 'sourceStamp', 'sourceURL')):
            raise ValueError('成品核验结果与固定来源不符。')
        label = 'Gecko QA' if item['qa'] else app
        if not item['qa'] and proof['verifiedSignedChannel']:
            if not item.get('matchedChannelArchive') or item['expectedRevision'] != pin['revision']:
                raise ValueError('常规内核与签名清单的修订号不匹配。')
            label += ' r' + str(item['expectedRevision'])
        if app == 'IsletChromium':
            record = item['scmRevision'].split('-', 1)[-1]
            if not record.startswith('refs/heads/main@'):
                raise ValueError('Chromium 上游分支已更换，请同步更新报告中的渠道说明。')
            link = '[查看提交](' + item['sourceURL'] + ')'
            brand = 'Chromium '
        else:
            # Firefox 的来源 URL 是大型源码压缩包，报告指向上级目录以免误点击下载。
            record = item['buildID']
            link = '[查看源码目录](' + item['sourceURL'].rsplit('/', 1)[0] + '/)'
            brand = 'Firefox '
        rows.append([label, brand + item['version'], record, f"`{item['sourceStamp']}` {link}"])
    return render_table(rows, '内核来源', 'kernels')


def build(directory):
    doc = (ROOT / 'docs/竞品对比与开发路线.md').read_text()
    info = plistlib.loads((ROOT / 'Resources/Info.plist').read_bytes())
    version = info['CFBundleShortVersionString']
    logo = base64.b64encode((ROOT / 'Site/islet.svg').read_bytes()).decode()
    proof = json.loads((directory / 'kernel-provenance.json').read_text())
    date = re.search(r'核查日期为 \*\*([^*]+)\*\*', doc)[1]
    sources, features, env, data, work, goals = [cells(t) for t in doc.split('\n\n') if t.startswith('|')]
    matrices = [env, data, work]
    # 产品勾选顺序必须和三张矩阵严格一致，防止调整某一列后展示错误的产品。
    if any(table[0] != env[0] for table in matrices) or env[0][1:] != [
            'Islet ' + version, env[0][2], 'AdsPower', 'GoLogin', 'Multilogin'
    ] or not env[0][2].startswith('Ant Browser '):
        raise ValueError('请同步检查报告版本、产品列和筛选控件顺序。')
    if version not in features[0][2] or len(features) != 9:
        raise ValueError('当前版本与 P0 / P1 交付表不一致。')
    categories = ['环境与浏览器', '代理、数据与扩展', '协作、工作流和发布']
    groups = ''.join(f'<div class="submatrix"><h3>{name}</h3>' + render_table(rows, name, 'matrix') + '</div>'
                     for name, rows in zip(categories, matrices))
    summary = doc.split('## 结论\n\n')[1].split('\n## ')[0]
    todo = doc.split('### 下一批本地功能\n\n')[1].split('## 四、')[0]
    plans = ''.join('<h3>' + inline(line[4:]) + '</h3>' if line.startswith('### ') else
                    '<p>' + inline(re.sub(r'^(\d+\. |- )', '', line)) + '</p>'
                    for line in todo.splitlines() if line.strip())
    evidence = doc.split('## 四、')[1]
    refs = {url for _, url in re.findall(URL_PATTERN, doc)}
    verified = ('常规内核的代码摘要已和签名更新包对照。' if proof['verifiedSignedChannel']
                else '本次未核对签名更新包，不能确认补丁修订号。')
    content = {
        'DATE': html.escape(date), 'VERSION': html.escape(version), 'BUILD': html.escape(info['CFBundleVersion']),
        'PREVIOUS': html.escape(features[0][1].split()[0]), 'ICON': 'data:image/svg+xml;base64,' + logo,
        'MATRIX': groups, 'PLANS': plans, 'VERIFIED': verified,
        'SUMMARY': ''.join('<p>' + inline(line.removeprefix('- ')) + '</p>'
                           for line in summary.splitlines() if line.strip()),
        'EVIDENCE': ''.join('<p>' + inline(line[2:]) + '</p>'
                            for line in evidence.splitlines() if line.startswith('- ')),
        'FEATURES': render_table(features, '八项开发内容', 'features'),
        'SOURCES': render_table(sources, '版本与证据范围'),
        'GOALS': render_table(goals, '发布后的优先工作'),
        'KERNEL': kernel_table(proof),
        'COUNT': str(len(refs)), 'ITEMS': str(sum(len(table) - 1 for table in matrices))
    }
    template = Path(__file__).with_suffix('.html').read_text()
    # 只替换模板中的占位符，不递归处理文档正文。
    output = re.sub(r'%%([A-Z]+)%%', lambda match: content[match[1]], template)
    destination = directory / 'Islet-功能对比与路线.html'
    destination.write_text(output)
    print(destination, content['ITEMS'], '项对比，', content['COUNT'], '条产品资料')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path, help='包含 kernel-provenance.json 的成品目录')
    build(parser.parse_args().directory)
