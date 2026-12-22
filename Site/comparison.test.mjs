import assert from 'node:assert/strict'
import { readFile, writeFile } from 'node:fs/promises'
import { chromium } from 'playwright-core'
import { pathToFileURL } from 'node:url'
import { resolve } from 'node:path'
// 从报告所在目录读实际交付页面。和 Markdown 原表比较，避免漏列、失效的索引或筛选只改变计数。
const base = pathToFileURL(resolve(process.argv[2] || 'dist/0.10.0') + '/')
const report = new URL('Islet-功能对比与路线.html', base)
const doc = await readFile(new URL('../docs/竞品对比与开发路线.md', import.meta.url), 'utf8')
const refs = [...new Set([...doc.matchAll(/\]\((https:\/\/[^)]+)\)/g)].map((m) => m[1]))]
const evidence = JSON.parse(await readFile(new URL('kernel-provenance.json', base), 'utf8'))
const browser = await chromium.launch({ channel: 'chrome' })
const runs = []
try {
  for (const [width, height, colorScheme, javaScriptEnabled = true] of [
    [1440, 936, 'light'],
    [390, 844, 'dark'],
    [320, 640, 'light'],
    [801, 800, 'dark'],
    [1024, 768, 'dark'],
    [375, 812, 'light', false],
    [1440, 880, 'dark', false],
  ]) {
    const page = await browser.newPage({ viewport: { width, height }, colorScheme, javaScriptEnabled })
    page.setDefaultTimeout(3500)
    const errors = []
    page.on('request', (req) => {
      if (/^https?:/.test(req.url())) errors.push(req.url())
    })
    page.on('pageerror', (err) => errors.push(err.message))
    await page.goto(report.href, { waitUntil: 'load' })
    const checkSize = async () =>
      assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width)
    await checkSize()
    assert.equal(await page.locator('.matrix tbody tr:visible').count(), 19)
    assert.equal(await page.locator('.features tbody tr').count(), 8)
    assert.equal(await page.locator('.kernels tbody tr').count(), 3)
    assert.equal(await page.locator('table[aria-label="版本与证据范围"]').count(), 1)
    const commits = await page.locator('.kernels code').allTextContents()
    assert.deepEqual(
      commits,
      evidence.kernels.map((m) => m.sourceStamp),
    )
    for (const engine of evidence.kernels)
      assert.ok((await page.locator('.kernels').textContent()).includes(engine.version))
    const links = await page.locator('#sources a').evaluateAll((ls) => ls.map((i) => i.href))
    assert.equal(links.length, refs.length)
    assert.deepEqual(links.sort(), [...refs].sort())
    assert.equal(
      await page
        .locator('main')
        .evaluate((m) => m.textContent.includes('%%') || m.textContent.includes('](http')),
      false,
    )
    assert.equal(await page.locator('header img').evaluate((el) => el.naturalWidth > 0), true)
    if (process.env.ISLET_REPORT_PREVIEWS && (width === 1440 || width === 390))
      await page.screenshot({
        path: resolve(process.env.ISLET_REPORT_PREVIEWS, 'report-' + width + '-' + colorScheme + '.png'),
      })
    if (javaScriptEnabled) {
      const cells = page.locator('.matrix').first().locator('tbody tr').first().locator('td:visible')
      const defaults = width > 800 ? 3 : 2
      assert.equal(await cells.count(), defaults)
      await page.getByLabel('GoLogin').focus()
      await page.keyboard.press('Space')
      assert.equal(await cells.count(), defaults + 1)
      for (const option of ['Ant Browser', 'AdsPower', 'Multilogin']) await page.getByLabel(option).check()
      assert.equal(await cells.count(), 5)
      await page.locator('details summary').click()
      await checkSize()
      await page.locator('#category').selectOption({ index: 2 })
      assert.equal(await page.locator('.matrix tbody tr:visible').count(), 6)
      await page.locator('#query').fill('cookie')
      assert.equal(await page.locator('.matrix tbody tr:visible').count(), 1)
      await page.locator('#query').fill('小龙虾')
      assert.equal(await page.locator('.matrix tbody tr:visible').count(), 0)
      assert.equal(await page.locator('#noresults').isVisible(), true)
      await page.getByRole('button', { name: '重置' }).click()
      assert.equal(await page.locator('.matrix tbody tr:visible').count(), 19)
      assert.equal(await cells.count(), defaults)
      assert.equal(await page.locator('#noresults').isVisible(), false)
      for (const x of ['Ant Browser', 'AdsPower']) await page.getByLabel(x).uncheck()
      assert.equal(await cells.count(), 1)
      await page.locator('#query').fill('Orbita')
      assert.equal(await page.locator('.matrix tbody tr:visible').count(), 0)
      await page.getByLabel('GoLogin').check()
      assert.ok((await page.locator('.matrix tbody tr:visible').count()) > 0)
      await page.locator('#reset').click()
      await page.getByRole('link', { name: '内核来源' }).click()
      assert.equal(await page.evaluate(() => location.hash), '#origin')
    } else {
      assert.equal(await page.locator('.controls').isVisible(), false)
      assert.equal(await page.locator('.matrix tbody tr').first().locator('td:visible').count(), 5)
    }
    await checkSize()
    assert.deepEqual(errors, [])
    runs.push({ width, height, colorScheme, javaScriptEnabled, externalRequests: errors.length })
    console.log('PASS comparison report', width, height, colorScheme, javaScriptEnabled)
    await page.close()
  }
  if (process.env.ISLET_REPORT_PREVIEWS)
    await writeFile(
      resolve(process.env.ISLET_REPORT_PREVIEWS, 'report-results.json'),
      JSON.stringify(runs, null, 2) + '\n',
    )
} finally {
  await browser.close()
}
