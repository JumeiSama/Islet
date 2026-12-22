import { defineConfig } from 'vite'
import tailwindcss from '@tailwindcss/vite'
import { fileURLToPath } from 'node:url'
import { copyFileSync, mkdirSync, writeFileSync } from 'node:fs'
import { resolve } from 'node:path'

const root = fileURLToPath(new URL('.', import.meta.url))
const local = process.env.ISLET_FILE_PREVIEW === '1'
const output = resolve(root, local ? '../.build/site-preview' : '../.build/pages')
export default defineConfig({
  base: './',
  resolve: { alias: { '@': resolve(root, 'src') } },
  build: {
    license: { fileName: 'licenses.md' }, outDir: output, emptyOutDir: true,
    // 只在本机双击预览时关闭分块。公开站点继续按需下载材质运行库。
    rolldownOptions: local ? { output: { codeSplitting: false } } : {
      // 官网保留三个稳定的目录网址，关闭 JavaScript 也能直接访问各页。
      // 本机预览只有一个 JS 入口，三篇纯静态指南由 file-preview.mjs 复用其样式。
      input: ['index.html', 'browser-fingerprint/index.html', 'browser-profiles/index.html',
        'browser-proxy/index.html'].map(file => resolve(root, file)),
    },
  },
  plugins: [
    tailwindcss(),
    {
      name: 'islet-pages',
      // 动态切换的截图保持稳定网址，兼容旧的外链、OG 预览和没有 JS 的页面。
      writeBundle() {
        mkdirSync(output, { recursive: true })
        const views = ['home', 'home-dark', 'home-sage', 'home-iris', 'home-sand', 'home-blue',
          'editor', 'editor-dark', 'network', 'network-dark', 'batch', 'batch-dark',
          ...['groups', 'backup', 'packages'].flatMap(panel => ['tool-' + panel, 'tool-' + panel + '-dark'])]
        const files = ['islet.svg', 'prism.png', 'robots.txt', 'sitemap.xml', 'liquid-glass-LICENSE.txt',
          ...views.map(name => name + '.png')]
        for (const file of files) copyFileSync(resolve(root, file), resolve(output, file))
        writeFileSync(resolve(output, '.nojekyll'), '')
      },
    },
  ],
})
