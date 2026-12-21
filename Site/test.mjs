// 只访问本地成品。用系统 Chrome 检查 WebGL 交互，不下载或打开 Mac 安装包。
import assert from 'node:assert/strict'
import { chromium } from 'playwright-core'
import { preview } from 'vite'

const browser = await chromium.launch({ channel: 'chrome' })
const server = await preview({ preview: { host: '127.0.0.1', port: 0, open: false } })
const url = server.resolvedUrls.local[0]

async function check(width, height, { dark = false, reduce = false, zoom = false, js = true } = {}) {
  const page = await browser.newPage({
    viewport: { width, height }, javaScriptEnabled: js,
    colorScheme: dark ? 'dark' : 'light', reducedMotion: reduce ? 'reduce' : 'no-preference',
  })
  const errors = []
  page.setDefaultTimeout(8000)
  page.on('pageerror', error => errors.push(error.message))
  page.on('response', response => {
    if (response.status() >= 400) errors.push(response.url())
  })
  await page.goto(url, { waitUntil: 'networkidle' })
  if (zoom) await page.addStyleTag({ content: ':root {font-size:135% !important}' })
  assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width)
  assert.equal(await page.locator('#downloads a[href$=".zip"]').count(), 2)
  assert.equal(await page.locator('#actions a').count(), 2)
  if (js) {
    // 图片会异步解码。同时检查实际显示的图和点击后打开的原图，避免旧请求覆盖新选择。
    const shot = name => page.waitForFunction(name => {
      const image = document.querySelector('#workspace-img')
      return image.currentSrc.endsWith('/' + name + '.png') &&
        image.currentSrc === document.querySelector('#full').href && image.complete
    }, name)
    const toggle = page.getByRole('switch', { name: '深色预览' })
    await shot(dark ? 'home-dark' : 'home')
    await toggle.click()
    await shot(dark ? 'home' : 'home-dark')
    await toggle.press('Space')
    await shot(dark ? 'home-dark' : 'home')
    const choose = name => page.getByRole('button', { name }).click()
    await choose('雾蓝')
    await shot('home-blue')

    // 真正拖过轨道中点再松开，验证浏览器合成的 click 不会把开关翻回原位。
    await toggle.scrollIntoViewIfNeeded()
    const { x, y, width: track, height: h } = await toggle.boundingBox()
    await page.mouse.move(x + 8, y + h / 2)
    await page.mouse.down()
    await page.mouse.move(x + track - 8, y + h / 2, { steps: 9 })
    await page.mouse.up()
    await shot('home-dark')
    await toggle.click()
    await shot('home-blue')
    for (const name of ['瓷白', '雾蓝', '松绿', '藤紫', '砂金']) await choose(name)
    await shot('home-sand')

    const tour = file => page.waitForFunction(file =>
      document.querySelector('#tour-shot').currentSrc.includes(file), file)
    await page.locator('#tour-controls').getByText('代理').click()
    await tour('network')
    await page.keyboard.press('ArrowRight')
    await tour('batch')
    await page.locator('#tour-controls').getByText('环境').click()
    await tour('editor')
    await page.locator('summary').first().click()
    assert.equal(await page.locator('details[open]').count(), 1)
    await page.locator('nav a[href="#get"]').click()
    await page.waitForURL('**/#get')
  }
  assert.deepEqual(errors, [])
  await page.close()
  console.log('PASS', width, height, { dark, reduce, zoom, js })
}

// 从站点地图逐页检查构建结果。关闭脚本并核对各页自己的规范地址，
// 这样即使预览服务器把遗失的指南回退到首页并返回 200，测试也会报错。
async function checkSearchPages() {
  const base = 'https://jumeisama.github.io/Islet/'
  const page = await browser.newPage({ javaScriptEnabled: false })
  const sitemap = await page.request.get(new URL('sitemap.xml', url).href)
  assert.equal(sitemap.status(), 200)
  const pages = [...(await sitemap.text()).matchAll(/<loc>(.*?)<\/loc>/g)].map(m => m[1])
  assert.equal(new Set(pages).size, 4)
  const titles = new Set(), descriptions = new Set()
  for (const address of pages) {
    assert.ok(address.startsWith(base))
    const response = await page.goto(new URL(address.slice(base.length), url).href)
    assert.equal(response.status(), 200)
    const attr = (selector, name = 'content') => page.locator(selector).getAttribute(name)
    assert.equal(await attr('link[rel=canonical]', 'href'), address)
    assert.equal(await attr('meta[property="og:url"]'), address)
    assert.equal(await page.locator('h1').count(), 1)
    const title = await page.title(), description = await attr('meta[name=description]')
    assert.ok(title && description)
    assert.equal(await attr('meta[property="og:title"]'), title)
    assert.equal(await attr('meta[property="og:description"]'), description)
    titles.add(title)
    descriptions.add(description)
    const data = JSON.parse(await page.locator('script[type="application/ld+json"]').textContent())
    if (address === base) {
      assert.equal(data['@type'], 'SoftwareApplication')
      assert.equal(data.url, address)
      assert.match(await page.locator('h1').innerText(), /指纹浏览器/)
      assert.equal(await page.locator('#downloads a[href*="/releases/latest/download/"]').count(), 2)
    } else {
      assert.equal(data['@type'], 'BreadcrumbList')
      assert.equal(data.itemListElement.at(-1).item, address)
    }
    const links = await page.locator('a').evaluateAll(items => items.map(a => a.getAttribute('href')))
    for (const other of pages.filter(item => item !== address)) {
      assert.ok(links.some(href => new URL(href, address).href === other), address + ' → ' + other)
    }
    for (const width of [320, 768, 1440]) {
      await page.setViewportSize({ width, height: 850 })
      assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width)
    }
  }
  assert.equal(titles.size, pages.length)
  assert.equal(descriptions.size, pages.length)
  await page.close()
  console.log('PASS sitemap, metadata, internal links and static layouts')
}

try {
  await checkSearchPages()
  await check(1440, 900)
  await check(375, 812, { dark: true, reduce: true })
  await check(812, 375)
  await check(768, 1024, { dark: true })
  await check(320, 640, { reduce: true })
  await check(390, 844, { reduce: true, zoom: true })
  await check(1024, 768, { js: false })
} finally {
  await browser.close()
  await server.close()
}
