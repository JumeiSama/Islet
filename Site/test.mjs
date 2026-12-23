// 只访问本地成品。用系统 Chrome 检查 WebGL 交互，不下载或打开 Mac 安装包。
import assert from 'node:assert/strict'
import { chromium } from 'playwright-core'
import { preview } from 'vite'
import { fileURLToPath } from 'node:url'
import { readFile } from 'node:fs/promises'

// 版本真值来自发布用 Info.plist。把静态 HTML、增强后的按钮、结构化数据与 README
// 逐项对照，避免局部换版后用户下载到其他版本或用错校验文件。
const plist = await readFile(new URL('../Resources/Info.plist', import.meta.url), 'utf8')
const version = plist.match(/<key>CFBundleShortVersionString<\/key>\s*<string>([0-9.]+)<\/string>/)?.[1]
assert.ok(version)
const readme = await readFile(new URL('../README.md', import.meta.url), 'utf8')
const releases = 'https://github.com/JumeiSama/Islet/releases/'
const download = releases + 'download/v' + version + '/'
const notes = releases + 'tag/v' + version
const downloads = ['Islet-Dual-macOS-arm64.zip', 'Islet-macOS-arm64.zip'].map(file => download + file)
// 两个渠道使用相同文件名，校验时必须比对完整路径。预发布入口独立于正式版主按钮，
// 这样手动试用退出修复的用户不会拿正式版的校验文件核对构建 17。
const previewTag = 'v0.10.0-build.17'
const previewBase = releases + 'download/' + previewTag + '/'
const previewDMG = previewBase + 'Islet-Dual-macOS-arm64.dmg'
const previewLinks = [previewDMG, previewBase + 'Islet-Dual-macOS-arm64.zip', previewDMG + '.sha256',
  previewBase + 'SHA256SUMS.txt', releases + 'tag/' + previewTag]

const browser = await chromium.launch({ channel: 'chrome' })
const server = await preview({ preview: { host: '127.0.0.1', port: 0, open: false } })
const url = server.resolvedUrls.local[0]

async function check(width, height, { dark = false, reduce = false, zoom = false, js = true } = {}) {
  const page = await browser.newPage({
    viewport: { width, height }, javaScriptEnabled: js,
    colorScheme: dark ? 'dark' : 'light', reducedMotion: reduce ? 'reduce' : 'no-preference',
  })
  const errors = []
  const assets = []
  page.setDefaultTimeout(8000)
  page.on('pageerror', error => errors.push(error.message))
  page.on('response', response => {
    if (response.url().endsWith('.png')) assets.push(response.url())
    if (response.status() >= 400) errors.push(response.url())
  })
  await page.goto(url, { waitUntil: 'networkidle' })
  if (zoom) await page.addStyleTag({ content: ':root {font-size:135% !important}' })
  assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width)
  if (width <= 390) {
    const phrase = page.locator('h1 span').last()
    assert.equal(await phrase.innerText(), '管理多个浏览环境')
    assert.equal(await phrase.evaluate(e => e.offsetHeight <= parseFloat(getComputedStyle(e).lineHeight) + 1), true)
  }
  assert.equal(await page.locator('#downloads a[href$=".zip"]').count(), 2)
  assert.equal(await page.locator('#actions a').count(), 2)
  assert.equal(await page.locator('a[href*="v0.8.1"]').count(), 0)
  assert.deepEqual(await page.locator('#downloads a').evaluateAll(items => items.map(a => a.href)), downloads)
  assert.deepEqual(await page.locator('#chromium-preview a').evaluateAll(items => items.map(a => a.href)), previewLinks)
  assert.match(await page.locator('#chromium-preview').innerText(), /构建 17 预发布版/)
  for (const link of previewLinks) assert.ok(readme.includes('(' + link + ')'), 'README 缺少预发布链接 ' + link)
  assert.match(await page.locator('#preview-downloads a').first().innerText(), /双内核 DMG/)
  assert.match(await page.locator('#chromium-preview p').innerText(), /拖到「应用程序」/)
  assert.ok((await page.locator('.intro small').textContent()).includes('Islet ' + version))
  assert.equal(await page.locator('.workspace-bar h2 span').textContent(), version)
  assert.equal(await page.locator('#workspace-img').evaluate(img => img.complete && img.naturalWidth > 1000), true)
  if (width >= 1000) assert.ok((await page.locator('#full').boundingBox()).y < height * .46, '首屏截图位置过低')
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
    await tour('tool-groups')
    assert.match(await page.locator('#feature-status').innerText(), /代理池 → 代理组/)
    assert.equal(await page.locator('#tour-link').evaluate(a => a.href === a.querySelector('img').currentSrc), true)
    await page.keyboard.press('ArrowRight')
    await tour('batch')
    assert.match(await page.locator('#feature-status').innerText(), /浏览器环境 → 批量管理/)
    await page.locator('#tour-controls').getByText('环境').click()
    await tour('editor')
    assert.match(await page.locator('#feature-status').innerText(), /浏览器环境 → 新建环境/)
    await page.locator('#tour-controls').getByText('备份').click()
    await tour('tool-backup')
    assert.match(await page.locator('#tour-copy p').innerText(), /核对新名称和磁盘容量/)
    assert.match(await page.locator('#feature-status').innerText(), /数据管理 → 环境备份与恢复/)
    await page.locator('#tour-controls').getByText('扩展').click()
    await tour('tool-packages')
    await toggle.click()
    await shot('home-dark')
    await tour('tool-packages-dark')
    assert.match(await page.locator('#feature-status').innerText(), /扩展中心 → 本地扩展/)
    assert.match(await page.locator('#tour-copy h3').innerText(), /扩展/)
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width)
    await page.locator('summary').first().click()
    assert.equal(await page.locator('details[open]').count(), 1)
    await page.locator('nav a[href="#get"]').click()
    await page.waitForURL('**/#get')
  }
  if (!js) {
    assert.equal(await page.locator('#full').evaluate(a => a.href === a.querySelector('img').currentSrc), true,
      '脚本关闭时原图链接必须仍指向当前图片')
    await page.locator('summary').last().click()
    assert.equal(await page.locator('details[open]').count(), 1)
  }
  assert.ok(assets.some(url => /home(-dark)?\.png$/.test(url)))
  assert.deepEqual(errors, [])
  await page.close()
  console.log('PASS', width, height, { dark, reduce, zoom, js })
}

// 不提供 WebGL 的设备仍要有可用的原生开关。先模拟失败，再让较早的一次
// 请求晚于新请求完成，检查图片、导览标题、操作入口和原图链接不会各自错位。
async function degradedGraphics() {
  const page = await browser.newPage({ viewport: { width: 390, height: 844 }, reducedMotion: 'reduce' })
  const errors = []
  page.on('pageerror', error => errors.push(error.message))
  page.setDefaultTimeout(8000)
  await page.addInitScript(() => {
    const getContext = HTMLCanvasElement.prototype.getContext
    HTMLCanvasElement.prototype.getContext = function (name, ...args) {
      return name === 'webgl2' ? null : getContext.call(this, name, ...args)
    }
  })
  const shown = (id, file) => page.waitForFunction(([id, file]) => {
    const link = document.getElementById(id)
    const img = link.querySelector('img')
    return !link.hasAttribute('aria-busy') && new URL(img.currentSrc).pathname.endsWith('/' + file + '.png') &&
      img.currentSrc === link.href && img.naturalWidth > 1000
  }, [id, file])
  await page.goto(url, { waitUntil: 'networkidle' })
  const toggle = page.getByRole('switch', { name: '深色预览' })
  assert.equal(await toggle.evaluate(el => el.type), 'checkbox')
  await toggle.click()
  await shown('full', 'home-dark')
  await toggle.press('Space')
  await shown('full', 'home')
  const choose = name => page.getByRole('button', { name }).click()
  const tab = name => page.locator('#tour-controls').getByText(name).click()
  await page.route('**/home-sage.png', route => route.abort(), { times: 1 })
  await choose('松绿')
  await page.locator('#appearance [role=alert]').waitFor()
  await shown('full', 'home')
  assert.match(await page.locator('#workspace-img').getAttribute('alt'), /瓷白/)
  await page.locator('#appearance').getByText('重试').click()
  await shown('full', 'home-sage')
  assert.match(await page.locator('#workspace-img').getAttribute('alt'), /松绿/)
  await choose('雾蓝')
  await shown('full', 'home-blue')
  assert.ok((await page.locator('#full').getAttribute('href')).endsWith('home-blue.png'))
  await page.route('**/tool-groups.png', route => route.abort(), { times: 1 })
  await tab('代理')
  await page.locator('#tour-controls [role=alert]').waitFor()
  await shown('tour-link', 'editor')
  assert.match(await page.locator('#feature-status').innerText(), /浏览器环境 → 新建环境/)
  await page.locator('#tour-controls').getByText('重试').click()
  await shown('tour-link', 'tool-groups')
  assert.match(await page.locator('#feature-status').innerText(), /代理池 → 代理组/)
  let release
  const delayed = new Promise(resolve => { release = resolve })
  await page.route('**/tool-backup.png', async route => {
    await delayed
    await route.continue()
  }, { times: 1 })
  const pending = page.waitForRequest('**/tool-backup.png')
  await tab('备份')
  await pending
  await tab('扩展')
  await shown('tour-link', 'tool-packages')
  const arrived = page.waitForResponse('**/tool-backup.png')
  release()
  await (await arrived).finished()
  await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))))
  await shown('tour-link', 'tool-packages')
  assert.match(await page.locator('#tour-copy h3').innerText(), /扩展/)
  assert.equal(await page.locator('[role=alert]').count(), 0)
  assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), 390)
  assert.deepEqual(errors, [])
  await page.close()
  console.log('PASS WebGL2 不可用时的点按和空格操作、两处截图失败重试、并发切换和文案同步')
}

// 只在明确请求时更新设计文档，普通测试无需修改仓库。截完整首屏，保留设备实际宽度。
async function previews() {
  for (const width of [1440, 390]) {
    for (const colorScheme of ['light', 'dark']) {
      const height = width === 1440 ? 1000 : 844
      const page = await browser.newPage({ viewport: { width, height }, colorScheme, reducedMotion: 'reduce' })
      await page.goto(url, { waitUntil: 'networkidle' })
      await page.locator('#workspace-img').evaluate(img => img.decode())
      await page.evaluate(() => document.fonts.ready)
      const name = colorScheme + width + '.png'
      const path = fileURLToPath(new URL('../Design/Preview/' + name, import.meta.url))
      await page.screenshot({ path, animations: 'disabled' })
      await page.close()
    }
  }
  // 六种外观的总览也来自同一批原生窗口。校验缩略图与原图一致，
  // 避免 README 里的总览在工作区变化后仍显示旧入口或不同的假数据。
  const gallery = await browser.newPage({ viewport: { width: 1350, height: 720 }, reducedMotion: 'reduce' })
  await gallery.goto(new URL('../Design/Preview/themes.html', import.meta.url).href)
  const complete = await gallery.locator('main a').evaluateAll(async links => {
    await Promise.all(links.map(link => link.querySelector('img').decode()))
    return links.filter(link => link.href === link.querySelector('img').currentSrc).length
  })
  assert.equal(complete, 6)
  await gallery.screenshot({
    path: fileURLToPath(new URL('../Design/Preview/themes.png', import.meta.url)),
    fullPage: true, animations: 'disabled',
  })
  await gallery.close()
  console.log('PASS 官网明暗首屏、移动端与六种工作区外观已同步')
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
  const homeIDs = new Set()
  assert.equal(pages[0], base)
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
      assert.match(title, /指纹浏览器/)
      assert.match(await page.locator('.intro').innerText(), /指纹浏览器/)
      assert.equal(data.softwareVersion, version)
      assert.equal(data.downloadUrl, downloads[0])
      assert.equal(data.releaseNotes, notes)
      assert.equal(data.screenshot, await attr('meta[property="og:image"]'))
      assert.equal(await page.locator('#get h2').innerText(), '下载 Islet ' + version)
      const links = await page.locator('#get a').evaluateAll(items => items.map(item => item.href))
      for (const link of [...downloads, notes, download + 'SHA256SUMS.txt', download + 'Islet-source.zip']) {
        assert.ok(links.includes(link), '下载区缺少 ' + link)
        assert.ok(readme.includes('(' + link + ')'), 'README 缺少 ' + link)
      }
      assert.ok(readme.includes('下载 Islet ' + version))
      assert.doesNotMatch(await page.locator('body').textContent(), /开发版|开发中|尚未发布/)
    } else {
      assert.equal(data['@type'], 'BreadcrumbList')
      assert.equal(data.itemListElement.at(-1).item, address)
    }
    const links = await page.locator('a').evaluateAll(items => items.map(a => a.getAttribute('href')))
    for (const other of pages.filter(item => item !== address)) {
      assert.ok(links.some(href => new URL(href, address).href === other), address + ' → ' + other)
    }
    // 每个锚点都必须有实际目标，避免指南能打开却失去“下载”和“所有指南”的跳转。
    for (const href of links) {
      const target = new URL(href, address)
      if (target.hash && target.origin + target.pathname === address) {
        assert.equal(await page.locator(target.hash).count(), 1, address + ' 缺失锚点 ' + target.hash)
      }
      if (address !== base && target.hash && target.origin + target.pathname === base)
        assert.ok(homeIDs.has(target.hash.slice(1)), '首页缺少 ' + target.hash)
    }
    if (address === base)
      for (const id of await page.locator('[id]').evaluateAll(items => items.map(i => i.id))) homeIDs.add(id)
    for (const width of [320, 390, 768, 1440]) {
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
  await check(390, 844, { js: false, dark: true })
  await degradedGraphics()
  if (process.env.ISLET_PREVIEWS === '1') await previews()
} finally {
  await browser.close()
  await server.close()
}
