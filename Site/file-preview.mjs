// 给本机验收生成可直接双击的副本。浏览器默认不允许 file:// 跨文件载入 ES
// 模块，所以仅在这份副本中内嵌 Vite 的单一模块。无需开启服务器或更改安全设置。
import assert from 'node:assert/strict'
import { readdir, readFile, writeFile, unlink } from 'node:fs/promises'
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
await writeFile(entry, html)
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
    assert.equal(await page.locator('#downloads a[href*="/v0.9.3/"]').count(), 2)
    assert.deepEqual(errors, [])
    await page.close()
    console.log('PASS file://', width, scheme)
  }
} finally {
  await browser.close()
}
