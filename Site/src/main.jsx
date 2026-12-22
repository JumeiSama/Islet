import React, { useEffect, useState, useSyncExternalStore } from 'react'
import { createPortal } from 'react-dom'
import { createRoot } from 'react-dom/client'
import { GlassButton } from '@/components/liquid-glass/glass-button'
import { GlassTabs } from '@/components/liquid-glass/glass-tabs'
import { Switch } from '@/components/liquid-glass/controls/Switch'

// 页面本身是可阅读、可下载的 HTML。只在需要交互的区域挂载 React，链接由 HTML 统一维护。
const byId = id => document.getElementById(id)
const dark = matchMedia('(prefers-color-scheme: dark)')
function watchTheme(notify) {
  dark.addEventListener('change', notify)
  return () => dark.removeEventListener('change', notify)
}
const useDark = () => useSyncExternalStore(watchTheme, () => dark.matches)

function Icon({ down }) {
  return <svg aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2"
    strokeLinecap="round" strokeLinejoin="round">
    <path d={down ? 'M12 3v12m-5-5 5 5 5-5M4 15v4q0 2 2 2h12q2 0 2-2v-4' : 'M5 12h14m-6-6 6 6-6 6'} />
  </svg>
}

for (const id of ['actions', 'downloads']) {
  const container = byId(id)
  const links = [...container.querySelectorAll('a')].map(a => [a.getAttribute('href'), a.textContent])
  createRoot(container).render(links.map(([url, label], i) =>
    <GlassButton key={url} asChild size="lg" pull={false} material={i ? 'clear' : 'tinted'}
      className={i ? 'bg-white dark:bg-neutral-800' : 'bg-[#006c74] text-white'}
      icon={<Icon down={!i || id === 'downloads'} />} iconPosition={i ? 'end' : 'start'}>
      <a href={url}>{label}</a>
    </GlassButton>
  ))
}

// 解码成功后在同一帧更新截图、原图链接和说明。切换过快时丢弃旧请求。
// 失败时保留上一次成功展示的画面和对应说明，允许用户显式重试。
function useShot(id, link, file, description, copy) {
  const [error, setError] = useState(false)
  const [retrying, retry] = useState({ file: '', count: 0 })
  // 重试只给失败的图片加上缓存标识。换到其他配色后继续使用原有的静态资源地址。
  const attempt = retrying.file === file ? retrying.count : 0
  const [nearby, setNearby] = useState(!copy || !('IntersectionObserver' in window))
  useEffect(() => {
    if (nearby) return
    const observer = new IntersectionObserver(entries => {
      if (entries.some(entry => entry.isIntersecting)) setNearby(true)
    }, { rootMargin: '240px' })
    // 手机上文字和截图可能不在同一屏。滚动到导览标题时就开始解码。
    observer.observe(byId('features'))
    return () => observer.disconnect()
  }, [nearby])
  useEffect(() => {
    if (!nearby) return
    let active = true
    const img = byId(id)
    const preload = new Image()
    const wrapper = byId(link)
    wrapper.setAttribute('aria-busy', 'true')
    setError(false)
    const url = new URL('./' + file + '.png', document.baseURI)
    if (attempt) url.searchParams.set('retry', String(attempt))
    preload.src = url.href
    preload.decode().then(() => {
      if (!active) return
      const changed = img.currentSrc !== preload.src
      img.closest('picture')?.querySelector('source')?.remove()
      img.width = preload.naturalWidth
      img.height = preload.naturalHeight
      img.src = wrapper.href = preload.src
      img.alt = description
      if (copy) {
        const [,, title, text, status] = copy
        byId('tour-copy').querySelector('h3').textContent = title
        byId('tour-copy').querySelector('p').textContent = text
        byId('feature-status').textContent = status
      }
      if (changed && !matchMedia('(prefers-reduced-motion: reduce)').matches && img.animate) {
        img.getAnimations().forEach(animation => animation.cancel())
        img.animate([{ opacity: .86 }, { opacity: 1 }], { duration: 140 })
      }
    }).catch(() => {
      if (active) setError(img.naturalWidth ? '截图加载失败，仍显示上一张。' : '截图加载失败。')
    }).finally(() => {
      if (active) wrapper.removeAttribute('aria-busy')
    })
    return () => { active = false }
  }, [id, link, file, description, copy, attempt, nearby])
  return error && <span role="alert">{error}<button onClick={() => retry({ file, count: attempt + 1 })}>重试</button></span>
}

// 系统外观决定页面配色。手动选择的预览外观同时作用于首屏和下方演示，
// 从深色切回浅色时记住使用者选过的浅色主题，不写入本地存储或应用偏好。
const themes = [
  ['瓷白', 'home', '#fff'], ['雾蓝', 'home-blue', '#9fbfe6'], ['松绿', 'home-sage', '#81baa4'],
  ['藤紫', 'home-iris', '#b6a4df'], ['砂金', 'home-sand', '#dcb788'],
]
function graphicsAvailable() {
  try {
    const gl = document.createElement('canvas').getContext('webgl2')
    if (!gl) return false
    gl.getExtension('WEBGL_lose_context')?.loseContext()
    return true
  } catch { return false }
}
const useGlassSwitch = graphicsAvailable()
function Appearance() {
  const system = useDark()
  const [override, setOverride] = useState(null)
  const [color, setColor] = useState(0)
  const graphite = override ?? system
  const [title, file] = graphite ? ['石墨', 'home-dark'] : themes[color]
  const error = useShot('workspace-img', 'full', file, title + '工作区中的七个浏览环境、网络出口与运行状态')
  return <>
    <div className="preview-tools">
      <div className="colors" role="group" aria-label="浅色工作区配色">
        {themes.map(([name, , fill], i) =>
          <button key={name} type="button" aria-label={name} title={name}
            aria-pressed={!graphite && color === i} onClick={() => { setOverride(false); setColor(i) }}>
            <span style={{ backgroundColor: fill }} />
          </button>)}
      </div>
      <output>{title}</output>
      {useGlassSwitch ?
        <Switch checked={graphite} label="深色预览" labelSide="left" color="#00757d"
          theme={system ? 'dark' : 'light'} onChange={setOverride} /> :
        <label>深色预览<input type="checkbox" role="switch" checked={graphite}
          onChange={event => setOverride(event.target.checked)} /></label>}
    </div>
    {error}
    {createPortal(<Tour graphite={graphite} />, byId('tour-controls'))}
  </>
}

const stable = '正式版可用 · 编辑界面为开发版预览'
const upcoming = '开发中 · 计划随 0.10.0 提供'
const tour = [
  ['editor', '环境', '为不同项目保留登录状态', '为项目选择浏览器、分组和首页。每个环境独立保存 Cookie、历史记录与偏好。可选随包的 IsletGecko、IsletChromium 或本机已安装的浏览器。', stable],
  ['tool-groups', '代理', '为一个环境准备备用出口', '在代理组中排列节点，启动前逐个检测。所有候选都失败时取消启动。可选运行中自动切换，启用地区匹配的环境会固定本次出口。', upcoming],
  ['batch', '批量', '把常用设置存成模板', '从模板一次创建最多 100 个独立环境。已有环境也可以按组筛选，一起修改首页、标签和窗口尺寸。', stable],
  ['tool-backup', '备份', '一次备份多个已停止的环境', '加密保存所选环境的浏览器目录、配置和关联出口。恢复前核对新名称和磁盘容量，确认后创建副本，保留原环境。换到另一台 Mac 后，部分网站可能需要重新登录。', upcoming],
  ['tool-packages', '扩展', '为选中的环境分配本地扩展', '核对版本、摘要与声明权限，再为已停止的 IsletChromium 环境启用 Manifest V3 扩展。也可停用或回到已归档的版本。', upcoming],
]
const options = tour.map(([value, label]) => ({ value, label }))
function Tour({ graphite }) {
  const [page, select] = useState('editor')
  const item = tour.find(([id]) => id === page)
  const error = useShot('tour-shot', 'tour-link', page + (graphite ? '-dark' : ''), item[2] + '的设置示例', item)
  return <>
    <GlassTabs aria-label="功能导览" size="md" options={options} value={page} onValueChange={select} />
    {error}
  </>
}
createRoot(byId('appearance')).render(<Appearance />)
