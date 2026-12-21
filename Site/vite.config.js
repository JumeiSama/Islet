import { defineConfig } from 'vite'
import tailwindcss from '@tailwindcss/vite'
import { fileURLToPath } from 'node:url'
import { copyFileSync, mkdirSync, writeFileSync } from 'node:fs'
import { resolve } from 'node:path'

const root = fileURLToPath(new URL('.', import.meta.url))
const output = resolve(root, '../.build/pages')
export default defineConfig({
  base: './',
  resolve: { alias: { '@': resolve(root, 'src') } },
  build: {
    license: { fileName: 'licenses.md' }, outDir: output, emptyOutDir: true,
    // 各目录单独输出 index.html。抓取工具和直接打开深层链接的读者无需依赖前端路由。
    rolldownOptions: {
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
          'editor', 'editor-dark', 'network', 'network-dark', 'batch', 'batch-dark']
        const files = ['islet.svg', 'prism.png', 'robots.txt', 'sitemap.xml', 'liquid-glass-LICENSE.txt',
          ...views.map(name => name + '.png')]
        for (const file of files) copyFileSync(resolve(root, file), resolve(output, file))
        writeFileSync(resolve(output, '.nojekyll'), '')
      },
    },
  ],
})
