# Islet 屿境浏览器 · 品牌与工作区

[品牌图形](Logo/brand.html) · [六套外观对照](Preview/themes.html) · [外观设置](Preview/theme-settings.png) · [官网预览](../Site/index.html#workspace)

## 标志与配色

三个平行切面之间留出等宽缝隙，代表共用一个管理器、资料各自独立的浏览环境。主标志选用石墨版，应用图标和网站导航保持一致。单色版适合文档、印刷和小尺寸品牌标识。官网的立体展示图由 ImageGen 以几何原稿为参考生成。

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

色彩集中在侧栏、工作区底色、表头和环境标记。环境图案由 UUID 生成，排序、改名后保持稳定，图案可能重复，仍以环境名称为准。主操作始终用海青色 #00757D。批量管理与启动沿用同一海青色系，停止沿用红色系。次级按钮采用实色底，石墨模式适配暗底对比度。

主窗口默认 1120 × 710 点，最小 1000 × 620 点。侧栏宽 208 点，表格行高 66 点。标题、正文和辅助信息分别为 23、13 和 12 点系统字体。沿用 [AdsPower 启停流程](https://help.adspower.com/docs/opening_closing_browser_profiles) 的顶部工具区和行尾启停位置。原生控件使用 SF Symbols。网站图标为自绘 SVG。

本机 Apple Design 技能未附完整 HIG 页面。以下依据技能的 web-build、tokens 和 cross-platform 摘要归纳，未逐页核对 Apple 原文。固定配色、布局尺寸和图形均为项目设计选择。

- sidebars › Best practices 与 toolbars › Best practices　侧栏切换工作区与分组，当前页面的主要操作集中在顶部。
- typography › Using system fonts 与 dark-mode › Best practices　系统字体与系统外观为默认值。网站的外观色板仅切换示例窗口。
- accessibility › Vision 与 Mobility　状态同时使用文字与圆点，窄屏网站点击区域至少 44 × 44 CSS 像素。减少动态效果时关闭平滑滚动与按钮过渡。

## 对比度检查

下表按 sRGB 相对亮度计算，每项均为与 1 的比值。按技能建议统一采用 4.5 的文字下限。界面截图用独立演示资料库渲染。逐张比对六套截图的按钮底色后，确认五种浅色外观的主次按钮各自一致，六种外观的主按钮一致。

| 侧栏 | 背景 | 正文 | 辅助文字 |
|---|---|---:|---:|
| 瓷白 | #F1F3F6 | 13.93 | 5.54 |
| 石墨 | #161B23 | 15.71 | 9.33 |
| 雾蓝 | #DFEAF8 | 12.73 | 5.06 |
| 松绿 | #DDEDE6 | 12.78 | 5.08 |
| 藤紫 | #EAE5F5 | 12.55 | 4.99 |
| 砂金 | #F1E7D9 | 12.66 | 5.04 |

| 界面文字 | 浅色 | 深色 |
|---|---:|---:|
| 主按钮白字 | 5.47 | 5.47 |
| 批量管理与启动 | 5.20 | 7.84 |
| 停止 | 5.31 | 6.58 |
| 内容区正文 | 15.48 | 13.50 |
| 内容区辅助文字 | 6.16 | 8.01 |
| 官网正文，普通底 / 分区底 | 15.12 / 13.93 | 17.01 / 15.15 |
| 官网辅助，普通底 / 分区底 | 6.96 / 6.41 | 10.10 / 9.00 |
| 官网强调，普通底 / 分区底 | 5.92 / 5.46 | 12.23 / 10.89 |

首屏通过隐藏文字后采样 Chrome 渲染的背景，在 320 至 1920 像素的 11 种宽度下取各区最低值。未覆盖全部字体、缩放、系统禁用控件或第三方浏览器。

| 区域 | 浅色 | 深色 |
|---|---:|---:|
| 品牌文字 | 14.22 | 16.04 |
| 导航 | 13.31 | 14.44 |
| 获取 Islet | 12.07 | 11.89 |
| 标题 | 13.60 | 15.07 |
| 说明 | 4.90 | 5.26 |
| 系统要求 | 5.28 | 6.31 |
| 工作区标题 | 13.98 | 16.04 |
| 所选配色 | 5.07 | 5.96 |

## 维护

运行 `bash scripts/design.sh` 可从 `scripts/brand.py` 生成矢量标志，并同步六套图标、原生截图与本地管理器包。静态站点位于 Site，可以在本机直接打开。立体展示图和 Design/Preview 中的网页快照独立维护。官网按钮直接指向 GitHub Releases，版本变化时需同步更新下载地址与网站说明。
