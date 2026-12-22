# Islet 屿境浏览器 · 品牌与工作区

[品牌图形](Logo/brand.html) · [六套外观对照](Preview/themes.html) · [外观设置](Preview/theme-settings.png) · [官网预览](https://jumeisama.github.io/Islet/#workspace)

## 标志与配色

三个平行切面之间留出等宽缝隙，代表共用一个管理器、资料各自独立的浏览环境。主标志选用石墨版，应用图标和网站导航保持一致。单色版适合文档、印刷和小尺寸品牌标识。官网把[海湾矢量插画](../Site/src/bay.svg)退至页脚，首屏突出真实工作区。细节与验收见[界面复检](界面复检.md)。

| 外观 | SVG | 1024 像素 PNG | macOS ICNS | 工作区预览 |
|---|---|---|---|---|
| 瓷白 | [向量](Logo/Islet-white.svg) | [图像](Logo/Islet-white.png) | [图标](Logo/Islet-white.icns) | [窗口](../Site/home.png) |
| 石墨 | [向量](Logo/Islet.svg) | [图像](Logo/Islet.png) | [图标](Logo/Islet.icns) | [窗口](../Site/home-dark.png) |
| 雾蓝 | [向量](Logo/Islet-blue.svg) | [图像](Logo/Islet-blue.png) | [图标](Logo/Islet-blue.icns) | [窗口](../Site/home-blue.png) |
| 松绿 | [向量](Logo/Islet-sage.svg) | [图像](Logo/Islet-sage.png) | [图标](Logo/Islet-sage.icns) | [窗口](../Site/home-sage.png) |
| 藤紫 | [向量](Logo/Islet-iris.svg) | [图像](Logo/Islet-iris.png) | [图标](Logo/Islet-iris.icns) | [窗口](../Site/home-iris.png) |
| 砂金 | [向量](Logo/Islet-sand.svg) | [图像](Logo/Islet-sand.png) | [图标](Logo/Islet-sand.icns) | [窗口](../Site/home-sand.png) |

[单色 SVG](Logo/Islet-mono.svg) 的三个图形可统一替换填充色。深色背景上使用白色。

## 原生界面

默认跟随系统。可在「本机设置 → 工作区外观」或侧栏下方半圆菜单中选择六种固定外观。AppStorage 在本机记住上次选择，切换工作区不会改变 Dock 图标、系统外观、浏览器网页配色或环境数据。

环境标记按 UUID 生成，操作颜色独立于外观。主操作为海青色，停止为红色。运行状态同时使用文字与圆点。主窗口默认 1120 × 710 点，最小 1000 × 620 点。侧栏宽 208 点，环境行高 64 点。

[控件实现](../Sources/App/Controls.swift)集中管理按钮、开关、分段选择与面板。macOS 26 起，操作按钮使用系统玻璃材质。启用「减少透明度」或使用旧版系统时切换至同尺寸实色按钮。按压和释放用 120 毫秒，悬停底色用 150 毫秒，开启「减少动态效果」后保留亮度反馈。选择环境和选择部署目标仍用复选框，布尔设置使用系统开关。

## 官网与交互

- [浅色桌面](Preview/light1440.png) · [深色桌面](Preview/dark1440.png) · [浅色手机](Preview/light390.png) · [深色手机](Preview/dark390.png)
- 页面标题、导航、下载、截图和问答由静态 HTML 提供。React 负责增强交互。外观切换同时作用于工作区和功能导览截图，回到浅色会恢复上次选择的配色。
- 按钮、分段和拖动开关取自 [Liquid Glass UI](https://github.com/bilalgursen/liquid-glass/tree/eb79ea775ff7f099145a2731c4468dc756337fbf/src/components/liquid-glass)。对应代码原样保存在 Site/src/components/liquid-glass，附 [MIT 许可](../Site/liquid-glass-LICENSE.txt)。升级时同步检查 UI SDK 依赖版本。玻璃折射需要浏览器支持 WebGL 2。不支持时，预览开关使用原生复选框。
- 网站通过系统外观适配深色与浅色，关闭脚本后下载链接和问答仍然可用。启用减少动态效果后，页面滚动和预览图替换不播放过渡。

## 维护与验收

运行 `bash scripts/design.sh` 生成图标、管理器和演示窗口。只更新截图时依次执行 `./scripts/build.sh render` 和 `bash scripts/sync-previews.sh`，原始图标保持不变。测试程序使用独立资料库，离屏渲染时使用减少透明度外观，避免依赖窗口服务器实时合成。

在 Site 目录执行 `npm ci` 后使用 `npm run dev` 本地预览，或执行 `npm test` 构建并用已安装的 Google Chrome 运行交互测试。覆盖手机横竖屏、平板、桌面、放大文字、深色、减少动态效果及无脚本场景。测试会检查切换配色、大图链接、键盘和拖动操作。

`ISLET_PREVIEWS=1 npm test` 同步本目录中的亮暗色桌面及手机截图。执行 `npm run preview:file` 可生成 `.build/site-preview/index.html`，保留整个目录后可双击打开。`npm run build` 的输出在项目根目录下的 `.build/pages`。只把该目录发布到 gh-pages。更新下载版本时同时检查首页、README 和 GitHub 附件名称。
