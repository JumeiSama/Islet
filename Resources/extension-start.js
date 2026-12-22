// Chromium 在首次导航期间异步注册解包扩展，最先到达的网页可能收不到内容脚本。
// 只有明确启用本地扩展且配置了网页首页的环境经过本页。短暂延后首次导航，
// 不触碰扩展源码、网页内容和浏览器调试端口。这个间隔不能保证所有扩展均已就绪。
(() => {
    const link = document.querySelector('#open')
    try {
        // 打开器仅接收完整的 HTTP(S) URL。先解码再按浏览器自身的 URL 语义复核，
        // 不把地址拼入 HTML，不携带来源，不将目标或环境信息写入本地存储。
        const target = new URL(decodeURIComponent(location.hash.slice(1)))
        if (!['http:', 'https:'].includes(target.protocol) || target.username || target.password) {
            throw new Error('Invalid destination')
        }
        link.href = target.href
        link.hidden = false
        const timer = setTimeout(() => location.replace(target.href), 800)
        // 用户立即进入、后退或关闭页面时取消计时，避免向目标发起重复请求。
        addEventListener('pagehide', () => clearTimeout(timer), { once: true })
        link.addEventListener('click', event => {
            event.preventDefault()
            clearTimeout(timer)
            location.replace(target.href)
        })
    } catch {
        document.querySelector('#message').textContent = '无法打开首页，请在环境设置中检查网址。'
    }
})()
