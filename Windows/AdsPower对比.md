# Islet Windows 与 AdsPower 功能对照

核对日期为 2026 年 12 月 20 日。Islet 范围为 Windows x64 0.8.0 开发版。AdsPower 一栏来自官方帮助中心，未登录付费团队逐项测试。部分能力受平台、版本和套餐限制。

| 项目 | Islet Windows 当前实现 | AdsPower 官方说明与差异 |
|---|---|---|
| 浏览器与版本 | 管理本机 Edge、Chrome、Firefox、Brave。自编译 IsletGecko 162.0.1 已通过 Windows 整包启停。IsletChromium 仍待产物验收。已实现签名源校验与回退，未开通线上更新源 | [环境创建](https://help.adspower.com/docs/creating_browser_profiles)和[设置](https://help.adspower.com/docs/personal_settings)列出 SunBrowser、FlowerBrowser 的版本选择和下载 |
| 配置与隐私 | 每个环境独立目录，支持网页语言、主题、窗口大小、画布读取限制、WebGL 与媒体权限限制。Gecko 可单独关闭离线音频。没有按代理 IP 自动切换时区、语言和定位，没有自定义 GPU 型号、内存容量、离线音频噪声 | [环境设置](https://help.adspower.com/docs/creating_browser_profiles)另有平台和指纹配置。关闭接口与自定义报告值功能不同 |
| 环境与模板 | 分组、筛选、复制配置、模板存取、应用到同类环境、连续编号批建。模板排除节点凭据和浏览数据 | [模板](https://help.adspower.com/docs/Profile-Templates)可包含代理等配置 |
| 批量管理 | 单次新建 1 至 100 个。可批改分组、首页、窗口尺寸和代理 | 支持 [Excel 和 TXT 导入](https://help.adspower.com/docs/Bulk-Create)及[导出后逐行批量更新](https://help.adspower.com/docs/Update-Profile-in-bulk)，可编辑更多字段 |
| 代理池 | 内置 Mihomo，支持 Clash 内联节点、HTTPS 订阅手动导入、SS 链接、去重预览、单节点连接检测和本机凭据保护 | [代理列表](https://help.adspower.com/docs/proxy_list)和[批量维护](https://help.adspower.com/docs/Export-Update-proxies)还包括采购续费、导出及更新 |
| 扩展 | 本地清单、收藏官方商店链接、分配到环境、最低版本比对、要求历史和安装提醒。安装和更新由用户在浏览器内确认 | [扩展管理](https://help.adspower.com/docs/extensions)支持 SunBrowser 的团队云端托管、ZIP 和商店导入。个人扩展需手动更新 |
| 多窗口 | 一次或持续同步主窗口尺寸，离开页面停止。未提供操作广播 | [同步器](https://help.adspower.com/docs/synchronizer)支持 Windows 和 macOS 的 SunBrowser 窗口操作同步 |
| 恢复与协作 | 本机单用户，移除环境保留资料目录。无云端备份、共享授权和团队审计 | 有[回收站](https://help.adspower.com/docs/trash)、[缓存备份](https://help.adspower.com/docs/Cache-Data)、[环境分享](https://help.adspower.com/docs/Profile_Sharing)、[成员权限](https://help.adspower.com/docs/members)及[操作日志](https://help.adspower.com/docs/action_logs) |
| 集成 | Swift 进程通过标准输入输出服务本地管理器，未对外开放 API | 提供 [Local API](https://help.adspower.com/docs/api) 与 [RPA](https://help.adspower.com/docs/rpa) |

## 与 macOS 版的主要差距

Windows 目前复用 Swift 的版本排序、扩展规则和工作区业务进程。平台启动、代理导入、凭据保护和界面使用 C#。Mac 版已有的自编译内核应用包无法直接复用，Windows 版还缺少出口地区匹配、CPU 并发上限、采样率选择、部分隐私开关及内核专用本机测试。两端没有共用资料库，不能直接复制带钥匙串或 DPAPI 密文的节点库。

## 验收依据与发布条件

[Gecko 构建](https://github.com/JumeiSama/Islet/actions/runs/50657438992)已完成产品名、架构、版本、启动截图和摘要检查。[首轮整包验证](https://github.com/JumeiSama/Islet/actions/runs/50670296988)在另一台 Windows Server 2022 主机运行，实际启动并停止 IsletGecko、Edge、Chrome 和 Firefox，并测试 Mihomo 回环 HTTP 转发。系统 Chrome 的成功记录不能证明 IsletChromium 通过验收。

发布前仍需取得 Windows IsletChromium 成品并通过双内核整包验证，补测签名更新和实际回退，核对第三方许可及发布者签名，并在 Windows 10、11 桌面复查界面和依赖。
