import React, { useEffect, useState, useSyncExternalStore } from 'react'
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
    <GlassButton key={url} asChild size="lg" material={i ? 'clear' : 'tinted'}
      className={i ? '' : 'bg-[#006c76] text-white'}
      icon={<Icon down={!i || id === 'downloads'} />} iconPosition={i ? 'end' : 'start'}>
      <a href={url}>{label}</a>
    </GlassButton>
  ))
}

// 图像解码完成才一起替换大图链接、窗口和替代文本。快速连续切换时丢弃过期请求。
function useShot(id, link, file, description) {
  const [error, setError] = useState(false)
  useEffect(() => {
    let active = true
    const preload = new Image()
    preload.src = './' + file + '.png'
    preload.decode().then(() => {
      if (!active) return
      const img = byId(id)
      // 初次显示由 picture 选日夜图，之后交给预览开关，避免 srcset 抢占手动选择。
      img.src = byId(link).href = preload.src
      img.closest('picture')?.querySelector('source')?.remove()
      img.alt = description
      setError(false)
      if (!matchMedia('(prefers-reduced-motion: reduce)').matches) {
        img.animate([{opacity: 0.76}, {opacity: 1}], {duration: 210})
      }
    }).catch(() => { if (active) setError(true) })
    return () => { active = false }
  }, [id, link, file, description])
  return error && <span role="alert">图片加载失败，请检查网络后重试。</span>
}

const themes = [
  ['瓷白', 'home', '#fff'], ['雾蓝', 'home-blue', '#9fbfe6'], ['松绿', 'home-sage', '#81baa4'],
  ['藤紫', 'home-iris', '#b6a4df'], ['砂金', 'home-sand', '#dcb788'],
]
function Appearance() {
  const system = useDark()
  const [override, setOverride] = useState(null)
  const [color, setColor] = useState(0)
  const graphite = override ?? system
  const [title, file] = graphite ? ['石墨', 'home-dark'] : themes[color]
  const error = useShot('workspace-img', 'full', file, title + '工作区，按组查看七个浏览器环境')
  return <>
    <div className="preview-tools">
      <div className="colors" role="group" aria-label="浅色工作区配色">
        {themes.map(([name, , fill], i) =>
          <button key={name} type="button" aria-label={name} title={name}
            aria-pressed={!graphite && color === i} onClick={() => { setOverride(false); setColor(i) }}>
            <span style={{backgroundColor: fill}} />
          </button>)}
      </div>
      <output>{title}</output>
      <Switch checked={graphite} label="深色预览" labelSide="left" color="#00757d"
        theme={system ? 'dark' : 'light'} onChange={setOverride} />
    </div>
    {error}
  </>
}

const tour = [
  ['editor', '环境', '为每个项目保留登录状态', '每个环境都有独立的浏览器目录。切换项目时，Cookie、历史记录与网站偏好各自保留。'],
  ['network', '代理', '让语言和时区匹配网络出口', '导入 Clash 配置或 HTTPS 订阅，给环境选择代理。开启地区匹配后，启动时可根据出口地区调整语言和时区。'],
  ['batch', '批量', '把常用设置存成模板', '选择模板，一次新建最多 100 个独立环境。已有环境也可以按组筛选，一起修改首页、分组和窗口尺寸。'],
]
const options = tour.map(([value, label]) => ({ value, label }))
function Tour() {
  const [page, select] = useState('editor')
  const [, , title, text] = tour.find(([id]) => id === page)
  const error = useShot('tour-shot', 'tour-link', page + (useDark() ? '-dark' : ''), title + '的设置示例')
  useEffect(() => {
    byId('tour-copy').querySelector('h3').textContent = title
    byId('tour-copy').querySelector('p').textContent = text
  }, [title, text])
  return <>
    <GlassTabs aria-label="功能导览" size="lg" options={options} value={page} onValueChange={select} />
    {error}
  </>
}
createRoot(byId('appearance')).render(<Appearance />)
createRoot(byId('tour-controls')).render(<Tour />)
