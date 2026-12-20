# Islet 0.8.0 与 AdsPower 功能对比

Islet 的环境配置可独立保存、复制和恢复。浏览器日常使用的隐私选项、Gecko 本机内核测试、检测页离线演示分别执行。后两项都不会改变第三方网站的读数。

本机安装的 AdsPower Global 为 8.9.23。下表依据 AdsPower 官方帮助和 Local API 文档列出产品能力，未登录该客户端逐项验收，也未核对特定套餐。不同内核、版本和平台的可用项可能不同。Islet 一栏来自本项目代码与本机回归测试。

## 三项重点能力

| 功能 | Islet 常规浏览 | Islet 本机内核测试 | AdsPower 官方说明 |
| --- | --- | --- | --- |
| GPU 型号 | Gecko 保留渲染并关闭调试扩展，或禁用 WebGL。可独立关闭 WebGPU。IsletChromium 可禁用 WebGL 调试扩展 | WebGL 1 和 2 的 RENDERER 会返回带 Islet QA 标记的型号。未修改实际驱动、WebGPU 或调试扩展 | [指纹配置](https://localapi-doc-en.adspower.com/docs/Awy6Dg)包含 WebGL 厂商、渲染器及 WebGPU 选项 |
| 内存容量 | Gecko 默认不提供 deviceMemory，检测页分别显示主页面和 Worker 的结果。IsletChromium 可关闭脚本内存接口 | 仅顶层测试文档的 Navigator 接口返回设定值。范围为 0.25 至 1024 GiB，须能表示为整数 MiB | [设备内存配置](https://localapi-doc-en.adspower.com/docs/Awy6Dg)提供跟随本机及指定容量档位 |
| 离线音频 | 常规双内核支持单独关闭离线音频接口，保留实时音频 | 在 OfflineAudioContext 渲染缓冲区上叠加可复现的白噪声。可选关闭、−72、−54、−36 dBFS，所有通道合计最多 480000 个样本 | [音频配置](https://localapi-doc-en.adspower.com/docs/Awy6Dg)提供音频指纹选项。公开说明不足以确认其算法、强度或覆盖范围与 Islet 一致 |

**这三项只在 Islet 专用 QA 文件中实测，不能计为与 AdsPower 常规环境功能等价。** 测试使用独立内核、临时目录和固定测试文档。关闭后清理目录，环境只保留输入值。管理器执行测试不依赖 Python，也不会把环境的代理或首页传入测试进程。

## 其他能力

| 功能 | Islet 0.8.0 | AdsPower |
| --- | --- | --- |
| 内核与更新 | 原生 Swift 管理器。可选自编译 Gecko 162.0.1、IsletChromium 162.0.8228.0（双内核包）或本机 Chrome、Chromium、Brave、Edge、Firefox 等。常规双内核支持本地或 HTTPS 签名源、自动更新与回退。默认更新源为 GitHub 最新正式版 | [SunBrowser 和 FlowerBrowser](https://help.adspower.com/docs/creating_browser_profiles)分别基于 Chrome 和 Firefox，支持[版本管理](https://help.adspower.com/docs/personal_settings) |
| 平台 | 当前交付 Apple Silicon Mac | [系统要求](https://help.adspower.com/docs/system_requirements)覆盖 Windows、macOS、Linux，部分功能有平台限制 |
| 环境管理 | 环境独立目录、搜索、分组、复制配置、启动、停止、显示窗口和删除。可保存模板、应用到同类环境并按模板连续编号批量创建，批量修改分组、首页、窗口大小，尚无表格导入 | [快速创建多个环境](https://help.adspower.com/docs/creating_browser_profiles)及[批量更新](https://help.adspower.com/docs/Update-Profile-in-bulk) |
| CPU 和 Canvas | Gecko 并发报告上限 2、4、8，支持原生画布保护。Chromium 可限制画布读取。不同协议与权限下结果可能不同 | [指纹配置](https://localapi-doc-en.adspower.com/docs/Awy6Dg)提供 CPU、Canvas 和 WebGL 图像设置 |
| 时区、语言、定位 | 绑定节点后可分别按出口匹配时区和网页语言，失败时取消启动。Gecko 可关闭网页定位，可按 IP 在管理器显示估算经纬度，不修改网页定位 | [浏览器指纹](https://help.adspower.com/docs/browser_fingerprint)描述了时区、语言、地理位置的 IP 匹配 |
| 其他接口 | 提供 WebRTC、媒体设备、通知、屏幕共享等限制。没有自定义字体列表、语音列表或 ClientRects 设置 | [参数说明](https://localapi-doc-en.adspower.com/docs/Awy6Dg)列出更多 WebRTC、字体、媒体设备及语音选项 |
| 代理接入 | 独立 Mihomo 进程、Clash YAML、HTTPS 订阅、SS 链接、10 类节点配置校验。只导入内联节点，订阅需手动重新导入 | [代理类型](https://help.adspower.com/docs/proxy_types)和[代理列表](https://help.adspower.com/docs/proxy_list)覆盖多种代理、批量添加、检测和编辑。所查资料未确认与 Islet 相同的内置 Mihomo 或 Clash 导入流程 |
| 代理运维 | 可搜索、删除、绑定节点、检查连接和回收异常进程。没有定时刷新或集中改绑 | [代理导出更新](https://help.adspower.com/docs/Export-Update-proxies)和[标签管理](https://help.adspower.com/docs/Proxy-tag-Random-proxies) |
| 数据与协作 | 本地资料库，节点凭据加密，密钥保存在本机钥匙串。没有团队权限、云同步或环境分享 | [同步设置](https://help.adspower.com/docs/global_settings)和[环境分享](https://help.adspower.com/docs/Profile_Sharing) |
| 扩展管理 | 跨环境本地清单、搜索、同类商店收藏与独立管理页。支持集中分配、最低版本与历史要求。Chromium 通过官方商店更新配置部署，Gecko 排队打开商店确认。安装及权限由浏览器确认 | [扩展中心](https://help.adspower.com/docs/extensions?search=1)支持团队扩展和上传，官方标注限 SunBrowser |
| 自动化 | 可一次或持续同步窗口尺寸，无操作广播、外部管理 API 或流程编辑器。QA 命令行仅用于本机验收 | 提供 [Local API](https://localapi-doc-en.adspower.com/docs/Rdw7Iu)、[RPA](https://help.adspower.com/docs/rpa) 和[窗口同步](https://help.adspower.com/docs/synchronizer)，同步器限特定平台及内核 |

## 本轮验收

| 验收项 | 结果 |
| --- | --- |
| 环境 A | WebGL 两版均返回 Islet QA / 测试显卡 A，内存 12.5 GiB，噪声左右声道 −54.03、−54.01 dBFS |
| 环境 B | WebGL 两版均返回 Islet QA / Test GPU B，内存 32 GiB，噪声左右声道 −36.03、−36.01 dBFS |
| 重置与退出 | 清空 A 后恢复默认读数，B 的保存值保持不变。运行中退出可停止测试并回收临时会话 |
| 隔离 | 常规启动参数和偏好保持不变。独立套件验证了子框架、同名文件、关闭状态和本机 HTTP 页面 |
| 覆盖边界 | 本机模拟代理测试未使用真实订阅。10 类节点通过配置校验，不代表已逐一进行公网握手。未做跨平台、第三方网站或长期稳定性验收 |

## 后续优先级

1. 补齐开发者签名、公证和跨版本资料兼容性测试。
2. 再做表格导入、订阅更新预览和失效节点提醒，减少重复配置。
3. 有跨设备需求时再增加加密备份恢复、权限管理和操作审计。
