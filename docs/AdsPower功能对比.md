# Islet v0.9.2（macOS）与 AdsPower 功能对比

Islet 一栏按 0.9.2（构建 14）的工作区代码整理。具体入口和操作见[版本与部署](版本与部署.md)。这里描述代码支持的范围，不作为本版编译、安装或实机验收记录。

AdsPower 一栏沿用此前整理的官方帮助和 Local API 文档链接。本次未重新核对其版本、平台或套餐，也未登录客户端逐项验证。功能名称相近不能说明实现方式、覆盖范围或效果相同。

## 三项重点能力

| 功能 | Islet 常规浏览 | Islet 本机内核测试 | AdsPower 既有资料 |
| --- | --- | --- | --- |
| GPU 型号 | 双内核 WebGL 1、2 渲染器和 WebGPU 适配器、设备的 description 共用自定义型号，无附加前缀 | WebGL 1 和 2 的 RENDERER 会返回带 Islet QA 标记的型号。未修改实际驱动、WebGPU 或调试扩展 | [指纹配置](https://localapi-doc-en.adspower.com/docs/Awy6Dg)包含 WebGL 厂商、渲染器及 WebGPU 选项 |
| 内存容量 | 两个内核都支持安全上下文与 Worker 的设备内存配置，单位为 GiB | 仅顶层测试文档的 Navigator 接口返回设定值。范围为 0.25 至 1024 GiB，须能表示为整数 MiB | [设备内存配置](https://localapi-doc-en.adspower.com/docs/Awy6Dg)提供跟随本机及指定容量档位 |
| 离线音频 | 双内核可在离线渲染时加入三档白噪声，普通网页和导出均生效 | 在 OfflineAudioContext 渲染缓冲区上叠加可复现的白噪声。可选关闭、−72、−54、−36 dBFS，所有通道合计最多 480000 个样本 | [音频配置](https://localapi-doc-en.adspower.com/docs/Awy6Dg)提供音频指纹选项。公开说明不足以确认其算法、强度或覆盖范围与 Islet 一致 |

日常浏览在「指纹参数」下单独配置。独立 QA 和离线演示的输入不会自动用于日常浏览。

专用 QA 测试使用独立内核、临时目录和固定测试文档。关闭后清理目录，环境只保留输入值。管理器执行测试不依赖 Python，也不会把环境的代理或首页传入测试进程。

## 其他能力

| 功能 | Islet 0.9.2 | AdsPower |
| --- | --- | --- |
| 内核与更新 | 原生 Swift 管理器。可选自编译 Gecko 162.0.1、IsletChromium 162.0.8228.0（双内核包）或本机 Chrome、Chromium、Brave、Edge、Firefox 等。常规双内核支持本地或 HTTPS 签名源、自动更新与回退。默认更新源为 GitHub 最新正式版。常规双内核环境可跟随全局、选择随包版或固定已安装版本 | [SunBrowser 和 FlowerBrowser](https://help.adspower.com/docs/creating_browser_profiles)分别基于 Chrome 和 Firefox，支持[版本管理](https://help.adspower.com/docs/personal_settings) |
| 平台 | 面向 Apple 芯片 Mac，管理器要求 macOS 14 或更高版本 | [系统要求](https://help.adspower.com/docs/system_requirements)覆盖 Windows、macOS、Linux，部分功能有平台限制 |
| 环境管理 | 独立目录、分组、标签、备注、筛选排序、启动记录、模板与复制配置。支持批量创建、改名、改绑、依次启停、失败重试和回收恢复。XLSX 或 UTF-8 CSV 按环境 ID 预览更新，仅交换常规配置 | [快速创建多个环境](https://help.adspower.com/docs/creating_browser_profiles)及[批量更新](https://help.adspower.com/docs/Update-Profile-in-bulk) |
| CPU 和 Canvas | Gecko 并发报告上限 2、4、8，支持原生画布保护。Chromium 可限制画布读取。不同协议与权限下结果可能不同 | [指纹配置](https://localapi-doc-en.adspower.com/docs/Awy6Dg)提供 CPU、Canvas 和 WebGL 图像设置 |
| 时区、语言、定位 | 支持代理出口时区与语言，启用出口定位后可向已授权网站提供城市级估算位置 | [浏览器指纹](https://help.adspower.com/docs/browser_fingerprint)描述了时区、语言、地理位置的 IP 匹配 |
| 其他接口 | 提供 WebRTC、媒体设备、通知和屏幕共享等限制。Gecko 增加游戏手柄和音频输出选择开关。Chromium 增加投屏与演示、音频输出选择、取色和系统分享开关。未提供自定义字体、语音列表或 ClientRects 设置 | [参数说明](https://localapi-doc-en.adspower.com/docs/Awy6Dg)列出更多 WebRTC、字体、媒体设备及语音选项 |
| 代理接入 | 按绑定环境运行独立 Mihomo。支持 Clash YAML、HTTPS 订阅、SS 链接和 10 类节点配置解析。只处理内联节点。可一次导入或加密保存订阅地址 | [代理类型](https://help.adspower.com/docs/proxy_types)和[代理列表](https://help.adspower.com/docs/proxy_list)覆盖多种代理、批量添加、检测和编辑。所查资料未确认与 Islet 相同的内置 Mihomo 或 Clash 导入流程 |
| 代理运维 | 可设分组、标签、备注及到期提醒，支持批量测速与改绑环境。可查每个节点最近 12 次 HTTP 204 检测、成功请求平均耗时和绑定环境。定时检查订阅，预览后手动确认更新。源中缺失的节点不会自动删除，到期不会自动断开 | [代理导出更新](https://help.adspower.com/docs/Export-Update-proxies)和[标签管理](https://help.adspower.com/docs/Proxy-tag-Random-proxies) |
| 数据与协作 | 本机钥匙串管理密钥。支持设置快照、加密导出、原环境恢复、目录占用统计和多环境分类清缓存。备份不能迁移登录状态或跨机恢复。没有团队权限、云同步或环境分享 | [同步设置](https://help.adspower.com/docs/global_settings)和[环境分享](https://help.adspower.com/docs/Profile_Sharing) |
| 扩展管理 | 商店收藏、集中分配、最低版本、历史要求、声明权限差异及本地 ZIP 多版本归档。实际安装与授权由浏览器处理。恢复归档版本不会改动已安装扩展 | [扩展中心](https://help.adspower.com/docs/extensions?search=1)支持团队扩展和上传，官方标注限 SunBrowser |
| 自动化 | 本机 API 默认关闭，可查询状态和启停环境。窗口支持布局、尺寸同步和前台控制面板点击、方向键、翻页及短文本联动。没有全局输入录制或流程编辑器 | 提供 [Local API](https://localapi-doc-en.adspower.com/docs/Rdw7Iu)、[RPA](https://help.adspower.com/docs/rpa) 和[窗口同步](https://help.adspower.com/docs/synchronizer)，同步器限特定平台及内核 |

## 如何解读本地检查

- **页面权限**只代表当前来源。检测页读取权限状态和接口是否可见，不主动获取坐标或打开摄像头。主页面与 Worker 的语言、时区、UA 对照也不代表其他网站的判断结果。
- **网络检查**区分配置解析、检测站点可达和实际业务访问。HTTP 204 耗时不代表带宽，解析成功不证明每种协议均能完成公网连接。
- **扩展清点**依据本地版本文件和权限声明。残留文件、实际启用状态与用户授予的权限可能不同，需在浏览器中核对。
- **数据恢复**区分保留原目录的回收站与只保存部分设置的快照。Chromium 可补回缺失的简单书签网址，Gecko 不读取书签与历史共用的数据库。
