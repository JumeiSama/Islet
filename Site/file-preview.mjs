// 给本机验收生成可直接双击的副本。浏览器默认不允许 file:// 跨文件载入 ES
// 模块，所以仅在这份副本中内嵌 Vite 的单一模块。无需开启服务器或更改安全设置。
import assert from 'node:assert/strict'
import { mkdir, readdir, readFile, writeFile, unlink } from 'node:fs/promises'
import { chromium } from 'playwright-core'

const root = new URL('../.build/site-preview/', import.meta.url)
const assets = new URL('assets/', root)
const entry = new URL('index.html', root)
const scripts = (await readdir(assets)).filter(name => name.endsWith('.js'))
assert.equal(scripts.length, 1, '本地预览需要单一模块')
const original = await readFile(entry, 'utf8')
const code = await readFile(new URL(scripts[0], assets), 'utf8')
const scriptTag = '<script type="module" crossorigin src="./assets/' + scripts[0] + '"></script>'
assert.ok(original.includes(scriptTag))
const html = original.replace(scriptTag, () =>
  '<script type="module">' + code.replace(/<\/script/gi, '<\\/script') + '</script>')
  .replace('<link rel="stylesheet" crossorigin ', '<link rel="stylesheet" ')
// file:// 没有目录索引。只改本机副本的相对链接，保留线上 canonical 和下载地址。
// 指南只含 HTML 与共享样式，不重复打包 JS，也不依赖另一次官网构建的旧输出。
const fileLinks = text => text.replace(/href="(\.\.?\/(?:browser-[a-z]+\/)?)(#[^"]*)?"/g,
  (_, folder, hash) => 'href="' + folder + 'index.html' + (hash || '') + '"')
const style = html.match(/<link rel="stylesheet" href="\.\/(assets\/[^"]+\.css)"/)?.[1]
assert.ok(style, '未找到官网样式文件')
const guides = [...html.matchAll(/href="\.\/(browser-[a-z]+)\/"/g)].map(match => match[1])
assert.equal(new Set(guides).size, 3)
for (const name of guides) {
  const source = await readFile(new URL('./' + name + '/index.html', import.meta.url), 'utf8')
  const folder = new URL(name + '/', root)
  await mkdir(folder, { recursive: true })
  await writeFile(new URL('index.html', folder), fileLinks(source).replace('../src/site.css', '../' + style))
}
await writeFile(entry, fileLinks(html))
await unlink(new URL(scripts[0], assets))

// 用实际 file:// 地址核对主要交互，同时保证预览本身不会请求 GitHub 或其他服务。
const browser = await chromium.launch({ channel: 'chrome' })
try {
  for (const [width, height, scheme] of [[1440, 960, 'light'], [375, 812, 'dark']]) {
    const page = await browser.newPage({ viewport: { width, height }, colorScheme: scheme })
    page.setDefaultTimeout(8000)
    const errors = []
    page.on('request', req => { if (/^https?:/.test(req.url())) errors.push(req.url()) })
    page.on('pageerror', error => errors.push(error.message))
    await page.goto(entry.href, { waitUntil: 'networkidle' })
    await page.getByRole('button', { name: '雾蓝' }).click()
    await page.waitForFunction(() => document.querySelector('#workspace-img').currentSrc.endsWith('/home-blue.png'))
    await page.locator('#tour-controls').getByText('备份').click()
    await page.waitForFunction(() => document.querySelector('#tour-shot').currentSrc.endsWith('/tool-backup.png'))
    await page.getByRole('switch', { name: '深色预览' }).click()
    await page.waitForFunction(() => document.querySelector('#tour-shot').currentSrc.endsWith('/tool-backup-dark.png'))
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width)
    const version = await page.locator('#get h2').innerText()
    assert.equal(version, '下载 Islet 0.10.0')
    assert.equal(await page.locator('#downloads a[href*="/v0.10.0/"]').count(), 2)
    for (const name of guides) {
      await page.locator('#guides a[href*="' + name + '"]').click()
      await page.waitForURL('**/' + name + '/index.html')
      assert.equal(await page.locator('article h1').count(), 1)
      assert.equal(await page.evaluate(() => getComputedStyle(document.body).getPropertyValue('--sea').trim() !== ''), true)
      assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width)
      await page.locator('header .source').click()
      await page.waitForURL('**/index.html#get')
      assert.equal(await page.locator('#get h2').innerText(), version)
    }
    assert.deepEqual(errors, [])
    await page.close()
    console.log('PASS file://', width, scheme)
  }
} finally {
  await browser.close()
}
