# Islet 屿境浏览器 · Mac 指纹浏览器

Islet 在一台 Mac 上为不同账号和项目建立独立浏览环境，分别保存 Cookie、历史记录和书签。每个环境可以选择浏览器内核、绑定代理，也可以在本机检测浏览器指纹。

**Islet is a fingerprint browser and browser profile manager for macOS.** Each profile has its own local browser data, privacy settings and optional proxy.

[官网](https://jumeisama.github.io/Islet/) · [浏览器指纹检测](https://jumeisama.github.io/Islet/browser-fingerprint/) · [多账号与 Cookie 隔离](https://jumeisama.github.io/Islet/browser-profiles/) · [独立代理与 Clash 订阅](https://jumeisama.github.io/Islet/browser-proxy/)

## 下载 Islet 0.10.0

**Apple 芯片 Mac · macOS 14 或更高版本**　应用采用本机临时签名（ad hoc），未经 Apple 公证。请先核对下载来源和所选安装包的 SHA-256。

| 安装包 | 版本与安装方式 |
| --- | --- |
| [下载双内核 DMG](https://github.com/JumeiSama/Islet/releases/download/v0.10.0-build.17/Islet-Dual-macOS-arm64.dmg) · [DMG 校验值](https://github.com/JumeiSama/Islet/releases/download/v0.10.0-build.17/Islet-Dual-macOS-arm64.dmg.sha256) | **构建 17 预发布版**，含 Chromium 退出修复。打开镜像，将 **Islet 拖到「应用程序」** |
| [双内核 ZIP](https://github.com/JumeiSama/Islet/releases/download/v0.10.0-build.17/Islet-Dual-macOS-arm64.zip) · [ZIP 校验值](https://github.com/JumeiSama/Islet/releases/download/v0.10.0-build.17/SHA256SUMS.txt) | 构建 17 预发布版，含相同内核。解压后保留整个文件夹 |
| [正式版双内核 ZIP](https://github.com/JumeiSama/Islet/releases/download/v0.10.0/Islet-Dual-macOS-arm64.zip) · [仅下载管理器](https://github.com/JumeiSama/Islet/releases/download/v0.10.0/Islet-macOS-arm64.zip) | 构建 16 正式版。管理器独立包需自备兼容浏览器 |

**安装 DMG**　复制完成后推出磁盘，从「应用程序」打开 Islet。IsletChromium、IsletGecko、独立 Gecko QA 和 Mihomo 都已放入应用内，无需逐个安装。使用双内核 ZIP 时请在本地新目录完整解压，打开其中的 `Islet.app`。详见[安装与升级指南](docs/版本与部署.md)。

**从旧版升级**　先停止环境、退出管理器，备份整个 `~/Library/Application Support/Islet/`，保留原应用与钥匙串。若原来使用 ZIP，请在安装后确认启动的是「应用程序」里的新副本，避免交替写入同一资料库。

**构建 17**　已有环境请为 IsletChromium 选择「随包版」，确认内核信息显示「有序退出」和「本地重链验证版」。Chromium 基于 r4 框架重新链接，仅供手动下载。只升级管理器或继续锁定旧内核只能获得部分修复。

[预发布说明](https://github.com/JumeiSama/Islet/releases/tag/v0.10.0-build.17) · [修复原理与复测](docs/Chromium退出修复.md) · [ZIP 三轮成品测试](https://github.com/JumeiSama/Islet/releases/download/v0.10.0-build.17/Islet-Dual-macOS-arm64.tests.json)

[正式版说明](https://github.com/JumeiSama/Islet/releases/tag/v0.10.0) · [正式版校验文件](https://github.com/JumeiSama/Islet/releases/download/v0.10.0/SHA256SUMS.txt) · [正式版源码](https://github.com/JumeiSama/Islet/releases/download/v0.10.0/Islet-source.zip) · [正式版成品测试](https://github.com/JumeiSama/Islet/releases/download/v0.10.0/Islet-Dual-macOS-arm64.tests.json) · [最新正式版](https://github.com/JumeiSama/Islet/releases/latest) · [历史版本](https://github.com/JumeiSama/Islet/releases)

![Islet 0.10.0 工作区，按环境查看内核、网络出口和运行状态](docs/环境列表.png)

## 浏览器环境管理

[在线预览六套外观](https://jumeisama.github.io/Islet/#workspace) · [品牌图形](Design/Preview/logo.png) · [设计说明](Design/README.md) · [外观对照](Design/Preview/themes.png)

在「本机设置 → 工作区外观」或侧栏底部的半圆菜单中选择跟随系统、瓷白、石墨、雾蓝、松绿、藤紫或砂金。设置保存在本机。

侧栏可按分组查看环境。点击当前分组后新建环境会自动带入分组。可用 ⌘F 搜索，⌘N 新建环境，⌃⌘S 切换侧栏。勾选已停止的环境后点「修改所选」可直接进入批量修改，当前列表中不可见的环境会从主表选择中移除。

## 0.10.0 工作区与数据管理

[安装与升级](docs/版本与部署.md) · [数据管理](docs/数据管理.md) · [本机 API](docs/本机API.md) · [双内核来源与更新](docs/内核来源与更新.md) · [五款产品对比与后续路线](docs/竞品对比与开发路线.md) · [界面复检](Design/界面复检.md)

- **环境备份与恢复**可将多个已停止的环境加密保存为 `.isletenv`，恢复前可预览同名处理、锁定版本、代理组和磁盘容量。恢复时创建新副本，保留已有环境，重新映射代理和扩展分配。浏览器安全存储和网站策略可能要求重新登录。
- **Cookie 管理**按完整域统计和清除，支持导出当前筛选的统计。无需显示 Cookie 原值。**默认书签**支持共享页、按环境分配、新环境继承、Chromium 书签栏增量合并和 Gecko 手动导入 HTML。
- **代理组**支持优先级、保持上次成功或启动轮换。启动前逐个检测，无可用出口则阻止启动。可选运行期故障切换，启用地区匹配时固定出口。
- **本地扩展**可为 IsletChromium 选择 Manifest V3 归档，确认后批量启用、更新、停用、回退或撤销。恢复的本地包默认停用。其他浏览器沿用商店流程。
- **本机 API**增加受限配置编辑与回收。**兼容性提示**按所选内核判断设置冲突和已知能力。内核名旁的信息按钮显示上游版本和提交。

![恢复前预览环境名称、锁定版本与磁盘容量](docs/恢复清单.png)

## 日常浏览设置

在「基本信息」选择随包 IsletGecko 或 IsletChromium，打开「指纹参数 → 日常浏览 · 虚拟设备」。每个环境单独保存，保存后重启环境。旧版「内核 QA」和「离线演示」的值不会自动启用。若曾关闭相应接口，先到「隐私保护」取消禁用。选择「恢复内核默认值」并重启可撤销设置。

| 设置 | 网页能读到的结果 |
| --- | --- |
| GPU 型号 | WebGL 1、2 的渲染器和已启用的调试扩展直接返回所填型号。WebGPU 的 `adapter.info.description` 与 `device.adapterInfo.description` 同步使用该型号。同时匹配 WebGPU 的 `vendor`、`architecture` 和 `device`，不改变物理驱动及运算能力 |
| 内存容量 | 安全上下文和专用 Worker 的 `navigator.deviceMemory` 返回指定 GiB 数。可填 0.25 至 1024，须能精确换算为整数 MiB。Chromium 的设备内存请求头沿用同一报告值 |
| 离线音频加噪 | `OfflineAudioContext` 在渲染阶段加入 −72、−54 或 −36 dBFS 白噪声。每次渲染独立生成，读取同一结果不会重复叠加。导出的音频也会包含噪声，实时播放不变 |

**升级已有环境**　请选用 0.9.3 或 0.10.0 随包的常规 r4 内核，也可以使用对应 r4 更新包。已锁定到 r3 的环境仍可在禁用 WebGPU 时自定义 WebGL 型号。允许 WebGPU 后，在「指纹参数 → 日常浏览 · 虚拟设备」输入型号，点「保存并检测」查看实测结果。清空并重启可恢复上游默认值。

**如何填写型号**　目录含 180 个条目，覆盖部分 GeForce GTX / RTX、Radeon RX、Intel Arc 和 Apple M 系列。可输入 `NVIDIA GeForce RTX 4090` 或 `RTX 4090`，匹配结果均为 `nvidia · lovelace · 0x2684`。大小写、空格和连字符不影响查找。请保留 Ti、Super 和 Laptop GPU 等后缀。不要粘贴整段驱动或 ANGLE 描述。

- 50 个条目有多个候选 ID，使用界面标注的固定参考值。Apple M 系列返回 `apple`、`metal-3`，设备 ID 留空。未收录或品牌冲突的型号仅返回所填描述，三个附加字段留空。
- 匹配范围限于 WebGPU 的标准信息字段。设备特性、限制、物理性能和 WebGL 厂商字段不会随之变化。
- 正常使用时 IsletChromium 通过 macOS 钥匙串保护本地数据。首次启动或内核签名变更后，系统可能请求授权访问 `IsletChromium Safe Storage`。只在确认启动来源后决定是否授权，不要删除该条目。自动回归测试仅使用隔离的临时钥匙串。

![日常浏览虚拟设备设置](docs/日常浏览.png)

自定义组合可能让浏览器更容易被区分。型号是网页可见文本，也可能出现在进程参数或偏好文件中，请勿输入个人资料。

在「代理地区」勾选「向已获定位授权的网站提供出口 IP 估算位置」。自编译内核按本次启动查询到的 0.1° 网格中心提供位置，报告精度 50 公里，实际误差可能更大。网站仍需获得定位授权。仅勾选显示坐标不会改变网页定位。

在「窗口同步」选择一个源和至少一个目标，开启「键鼠同步」。保持 Islet 在前台，使用面板的点击区、方向键、短文本、翻页按钮或滚轮。点击按整个窗口比例映射，避开上方 96 点和边缘。请先将各窗口尺寸、网页和焦点对齐，每个环境只保留一个标准窗口。切出管理器会停止联动。请勿发送密码或验证码。需要 macOS 辅助功能权限。当前只验证了事件内容、坐标与目标检查，未在两个真实窗口上验收。

## 常用入口

[安装、升级与操作指南](docs/版本与部署.md) · [与 AdsPower 的功能对比及证据范围](docs/AdsPower功能对比.md) · [Windows 移植评估](docs/Windows移植评估.md)

| 要做的事 | 从哪里开始 | 操作前须知 |
| --- | --- | --- |
| 整理环境 | 「基本信息」填写标签和备注，在主表「筛选」中按浏览器、网络出口或标签缩小范围 | 可按名称、最近启动或启动次数排序，切换可见列和名称下方的内容。旧环境没有的次数不会补算 |
| 批量改名、改绑与启停 | 勾选环境，点「修改所选」「启动所选」或「停止所选」 | 启停依次执行。「工具 → 最近批量任务」可取消后续任务或重试失败项 |
| 导入和导出表格 | 「浏览器环境 → 工具 → 表格导入与导出」支持 XLSX、UTF-8 CSV | 先导出模板，按 ID 更新，预览后确认。导出包含所有未移入回收站的环境，首页、备注和代理名是明文 |
| 恢复误删或改错的设置 | 「工具 → 回收站」恢复原环境。「工具 → 设置快照与缓存」创建快照、导出 `.isletbackup`。「工具 → 空间统计与批量清理」按类别清理多个已停止环境的缓存 | 设置快照依赖本机原资料库、原环境、钥匙串和密码。要创建独立环境副本，请使用「环境备份与恢复」 |
| 维护代理 | 「代理池 → 订阅与维护」保存 HTTPS 订阅、预览差异、设置到期提醒或批量测速。「节点与测速 → 记录」列出绑定环境和最近 12 次检测 | 定时检查只记录结果。替换节点要手动确认，源中缺失的节点保留 |
| 指定内核、检查扩展 | 「基本信息 → 内核版本」按环境选择。「扩展中心 → 版本与权限」核对声明变化或归档 ZIP | 固定版本缺失会阻止启动。切换归档不会改变部署，需到「本地扩展」确认版本及目标 |
| 管理多个窗口 | 「窗口同步 → 排列与联动」选择屏幕、排列方式和窗口顺序 | 支持网格、层叠、自定义、停靠、撤销上次排列和悬浮窗。键鼠同步在窗口同步主面板单独开启 |
| 接入本机工具 | 「浏览器环境 → 工具 → 本机 API」按需开启 | 默认关闭。开启后默认只读，启停和配置编辑单独授权。关闭面板后服务仍可运行 |
| 核对网页权限和出口地区 | 「代理地区 → 查询一次并对照」或「保存并检测」 | 前者通过代理请求外部地区服务，后者打开本地检测页。出口定位需另外启用，检测结果仅适用于当前页面与内核 |

升级前先停止环境、退出旧管理器并备份完整资料库，保留原钥匙串。界面截图用独立的合成数据生成。日常浏览、离线演示和专用 QA 测试的作用范围见下文。

## 工作区外观与操作

- macOS 26 及以上使用原生 Liquid Glass 操作按钮。macOS 14、15 或开启「减少透明度」时使用实色按钮。
- 分段按钮获得焦点后可用左右键切换，开启「减少动态效果」后停用缩放与位移。批量选择使用复选框。

## 在这台 Mac 上使用

1. 解压 ZIP 后打开 `Islet.app`。使用双内核版时，请完整保留 `Islet` 文件夹，让 `Islet.app`、`IsletGecko.app`、`IsletChromium.app` 和 `Gecko-QA` 位于同一目录。切勿合并两个同名的 Gecko 应用。管理器独立包可搭配已安装的 Google Chrome、Chromium、Brave、Microsoft Edge、Firefox 或 Firefox Developer Edition 使用。
2. 在「代理池」点「导入代理」，选择 Clash YAML 文件，粘贴配置，或切换到「HTTPS 订阅」粘贴最终地址。点「解析预览」，核对并勾选要保存的节点。首次保存时可能出现钥匙串授权提示。
3. 点节点旁的「检测连接」可手动验证。程序通过临时 Mihomo 向 `https://www.gstatic.com/generate_204` 发一次请求。页面展示整次请求耗时，目标站点不可达时也会失败。这个操作不会启动浏览器。
4. 点击该行的加号新建绑定环境。也可以在「浏览器环境」中编辑已有环境，从下拉菜单选节点。填写名称，按需调整「指纹参数」和「隐私保护」。
5. 保存后点击「启动」。首页留空时会打开本地环境检测页。管理器显示的 127.0.0.1 端口是浏览器的本地入口。点击「停止」关闭该环境，关闭管理器时可确认停止全部环境。

![代理池演示数据](docs/代理池.png)

图中为测试数据。初次打开只提供一个使用系统网络的「本地工作区」。[示例配置](examples/clash.yaml)用于验证格式，未提供可上网的代理服务。

## 批量管理、扩展与窗口

- 在「浏览器环境 → 批量管理」设置前缀、起始编号和数量。每次新建 1 到 100 个空环境，可选择浏览器、分组、首页和尺寸。创建时按去除首尾空白及忽略大小写后的名称检查重复项。
- 修改时可搜索已停止的环境，按住 ⌘ 多选，或全选当前结果。批量面板会保留隐藏的选择，请核对总数。只写入勾选的分组、首页、尺寸、标签、备注、名称或代理。勾选标签会替换整组标签，改回系统网络会关闭自动地区查询。
- 「扩展中心」从 Gecko 的用户扩展清单、Chromium 的 Default 扩展目录读取信息。Chromium 目录可能有多个旧版本，本地文件不代表启用状态。商店收藏记录名称、标识与内核类别，标签与权限对比记录另存于本机。选择已停止的环境打开商店或管理页，在浏览器内完成安装、权限确认、停用或移除。商店和扩展兼容性依赖实际内核。
- 「窗口同步」可将源窗口大小一次或持续同步到其他运行中的环境。仅控制 Islet 启动的浏览器主窗口，离开面板即停止，不监听其他应用输入。需要 macOS 辅助功能权限，未授权时不执行。

![批量新建](docs/批量管理.png)
![扩展清单](docs/扩展中心.png)

## IsletGecko 与 Firefox 的图形、音频和硬件隐私

在「新建环境 → 基本信息 → 浏览器」选 IsletGecko、Firefox Developer Edition 或 Firefox。原有 Chrome 环境请在菜单中选「复制配置（不复制数据）」再换浏览器。已初始化的目录不能在两类浏览器之间混用。Chrome 的 User-Agent 和专用开关不会注入 Firefox。

在「隐私保护」中选择基础或严格模式，也能逐项调整。常规 IsletGecko 还可单独禁用离线音频接口，保留实时音频。

![Firefox 隐私保护](docs/Firefox隐私保护.png)

| 项目 | 基础 | 严格 |
| --- | --- | --- |
| Canvas | 使用 Firefox 原生指纹保护，普通绘制仍可用 | 额外限制用户交互前和第三方读取。可能出现授权提示，导出图片可能受影响 |
| AudioContext | 保留实时和离线音频，实时默认采样率可选 44.1 或 48 kHz | 关闭实时和离线音频上下文，音频编辑与部分播放功能可能受影响 |
| WebGL | 保留渲染并禁用调试渲染器信息扩展 | 禁用 WebGL 和 WebGL 2，可能影响 3D 与地图 |
| CPU | 浏览器分档，网页报告最多 8 | 网页报告最多 2。也可单选最多 4。不会限制实际 CPU 调度 |
| 内存 | 检查网页是否无法读取 deviceMemory | IsletGecko 可在「指纹参数」单独指定容量 |
| WebGPU、定位、媒体设备 | 可分别限制。禁用媒体设备时同时禁用屏幕共享与 WebRTC | 三项均禁用 |
| 游戏手柄与音频输出选择 | 可分别限制游戏手柄与媒体元素切换扬声器的接口 | 两项均关闭。输出选择开关本身不会静音 |
| WebRTC 与通知 | 绑定代理时禁用 WebRTC | 禁用 WebRTC 和网页通知 |

本项目使用 [Mozilla 内置指纹保护](https://support.mozilla.org/en-US/kb/firefox-protection-against-fingerprinting) 和受管理的偏好设置，不计算设备身份哈希，也不修改第三方网页脚本。Firefox 只读写 Islet 的专属目录。Islet 每次启动都会重新生成其中的 `user.js`，不要手工修改这个文件。遇到未带 Islet 标记的文件将终止启动。Firefox 升级可能改变底层设置，请用「保存并检测」按需复核。

## 根据代理出口匹配地区

![地区匹配](docs/代理地区.png)

在「代理地区」可先点「查询一次并对照」。管理器为选中节点启动临时 Mihomo，经该节点向 ipwho.is 查询地区、估算坐标、时区并推断语言。无需启动浏览器，切换节点或离开页面即清除结果。单独限制网页定位不需要节点，也不会触发查询。

如需每次启动时查询，请按以下步骤设置。

1. 在 Chrome、IsletGecko 或 Firefox 环境绑定节点。打开「代理地区」，按需勾选自动时区、自动语言或显示估算坐标。默认全部关闭。
2. 点击「保存并检测」或启动。Islet 先核实该环境专属的 Mihomo 监听，随后只通过这个端口请求 [ipwho.is 地区服务](https://ipwhois.io/documentation)，默认请求成功状态、国家代码和时区标识。勾选显示坐标后会额外请求经纬度，结果保留两位小数，显示在「网络出口」下方，关闭环境后清除。出口定位需另行勾选。服务提供方能看到出口公网 IP，Islet 不保存该 IP。
3. 查询以启动时的出口为准，运行中不会自动刷新。语言从国家或地区推断，不能确定个人语言。多语言地区或与语言不符的节点可只开启时区匹配。取消后恢复原来的手动设置。遇到限流、无效响应、缺少节点或超时会取消启动，不使用直连重试。

自动匹配只影响当前启动副本。Firefox 与 Chrome 自己的配置文件、历史或进程参数可能包含语言和时区值。轮换出口的代理在查询后可能换 IP。

## 自编译 Chromium

[IsletChromium 构建说明](Kernel/Chromium/README.md)列出专用开关和源码版本。只有实际安装同名自编译应用才能启动对应环境，管理器不会自动切换到系统 Chrome。

## Chromium 指纹参数与隐私保护

停用环境后，通过「… → 编辑环境」修改配置。也可从代理池新建环境。配置只对该环境生效，复制配置不复制浏览记录。

![指纹参数](docs/指纹参数.png)

- **指纹参数**可选首选语言、时区、窗口大小、设备像素比和网页颜色偏好。可单独禁用 WebGL 2，隐私保护中的全局 WebGL 禁用开关优先。User-Agent 留空使用浏览器默认值，支持 512 字节以内的单行可打印 ASCII。自定义值可能出现在本地进程参数、浏览历史和网站请求头中，请勿填写任何凭据。
- **隐私保护**提供默认、基础保护、全部开启三种组合，也可单独调整。基础保护限制本地字体枚举、CPU 压力监测、蓝牙与 USB 等外设、WebXR 和 WebRTC 非代理 UDP。环境绑定节点时保留 WebRTC 网络限制，选择默认也不会解除这项代理保护。
- **全部开启**额外限制 Canvas 像素读取、WebGL、网页屏幕捕获、网页通知、投屏与演示、媒体元素输出选择、屏幕取色和系统分享，并拒绝新的权限弹窗。可能影响图片导出、地图、会议和定位功能。普通 Chromium 的「代理地区」与「隐私保护」共用拒绝新弹窗的开关，也会影响相机、麦克风等新请求。已有授权需在浏览器内撤销。限制字体枚举也不影响网页正常使用 CSS 字体。

- **常规 IsletChromium** 还可分别限制调试渲染器信息、设备内存接口和离线音频。专用开关需要对应的自编译内核。关闭接口不会向网站提供指定的显卡型号、内存容量或音频样本。

![隐私保护](docs/隐私保护.png)

## 本地检测页

点「保存并检测」，或从已停止环境的「…」菜单选择「启动并检测指纹」。本次只打开随应用提供的本地文件，保存的自定义首页保持原样。页面将期望值和实测值逐项比较，调整窗口大小或网页缩放后可重新检查。检测页不上传结果、不发起权限申请，也不检测公网 IP。若已开启启动时地区查询，管理器仍会在打开页面前通过代理访问地区服务。

| 检测范围 | 说明 |
| --- | --- |
| Chromium 对照 | 语言、时区、窗口外框、像素比、颜色偏好、UA，以及 Canvas、WebGL 两版合计、本地字体、外设合计、WebXR、CPU 压力、屏幕捕获、通知、投屏与远程播放、媒体元素输出选择、取色与系统分享等访问限制。只对照明确指定的项目 |
| Firefox 对照 | 检查明确选择的地区和显示参数、CPU 上限、设备内存接口、WebGL 调试扩展或上下文、Canvas 读取结果、实时默认采样率、专用 Worker 的硬件读数，以及选中禁用的音频上下文、WebGPU、网页定位、媒体设备与枚举、屏幕共享、游戏手柄、媒体元素输出选择、WebRTC 和通知接口 |
| 权限与一致性 | 查询本地页的安全上下文及定位、相机、麦克风、通知权限状态。比较首选语言与语言列表首项，以及主页面与临时 Worker 的语言、时区、UA。一致性诊断独立展示，无法确认时显示「未验证」 |
| 边界 | 只对照网页实际可读的结果。画布回读变化无法证明变化原因。音频接口存在不代表音频数据已受保护。无头浏览器的窗口外框可能为 0 × 0 |
| 不做推断 | 接口不可用可能来自内核本身。检测页无法从 WebRTC 对象判断 UDP 策略，也不会主动申请定位、相机或麦克风权限 |

调整窗口和缩放不会改变物理屏幕，设置 UA 不会对应修改客户端提示、系统和 CPU。下方的独立内核验收与离线波形演示使用不同字段。不同内核版本可能忽略部分开关，请以网页实测结果为准。

[IsletGecko 严格模式检测示例](docs/IsletGecko检测示例.png) · [查看 Firefox 检测样例](docs/Firefox检测示例.png) · [自维护 Chromium 内核评估](docs/自定义内核评估.md)

## 每个环境的 Gecko 内核测试

在停止的环境行点击「… → 内核测试」，或在新建、编辑环境时切换到「内核 QA」。输入 GPU 型号、内存容量和离线噪声档位。点「运行内核测试」可立即核对实际 API 返回值。点「保存环境」才会将输入写入当前环境。复制环境会复制设置，后续可独立修改。要清空某一环境，点击「恢复默认」后保存。

![环境内核测试](docs/内核测试.png)

此处始终启动独立的 Gecko QA 内核，使用全新临时目录和专用本地文件。普通启动以及「保存并检测」仍采用环境本身的浏览器、网络与隐私配置。三项测试设置只对专用本地文件生效，不传入普通网页。测试结果仅在当前窗口显示。详情见[内核验收说明](docs/Gecko-QA.md)。

## 离线实验

打开「编辑环境 → 离线演示」，填好参数后点「保存并检测」。GPU 型号与内存容量以手动输入的样例显示，不参加实测一致性统计，不改变网站读取的硬件值。GPU 型号最多 80 个字符，内存范围为 0.25 至 1024 GiB，支持两位小数。留空可隐藏对应字段。

白噪声可以关闭或选择 −72、−54、−36 dBFS。检测页用 OfflineAudioContext 同步渲染两路 1 秒、48 kHz 的 440 Hz 测试音，只在其中一路添加白噪声。波形展示前 300 帧，差值单独缩放。噪声均方根和信噪比来自两路完整的渲染结果，重新检测会有轻微波动。实验不播放音频，不接触其他网页的音频数据。禁用 Web Audio 时保留参数并提示未运行。

实验设置随环境保存在本机。打开检测页时值会出现在本地文件地址片段中，可能保留在浏览历史中，请勿填写敏感信息。自定义首页与浏览器偏好不接收这些参数。「清空实验设置」并保存后，新打开的检测页不再显示实验。

[设置界面](docs/离线实验设置.png) · [波形及测量结果](docs/离线实验示例.png)

本机 IsletGecko 162.0.1 基础模式下，本地文件页曾出现 Canvas 像素回读不变的情况，回环 HTTP 测试则观察到变化。检测页会保留这项差异，两种页面的结果不可互相替代。

## 导入范围

- 支持 UTF-8 编码的 Clash YAML 或 JSON、SS 链接列表及其 Base64 包装。「导入代理」中的 HTTPS 订阅只获取一次，不保存地址。重复导入跳过完全相同的节点，凭据变化时作为新项处理。需要保留绑定并预览后续变化时，改用「订阅与维护 → 订阅源」。两种方式均不跟随重定向。
- 识别 HTTP、SOCKS5、SS、SSR、Trojan、VMess、VLESS、Hysteria2、TUIC、AnyTLS 的常用字段。支持单个映射模板合并。扩展字段以 [Clash.swift](Sources/Core/Clash.swift) 的白名单为准。跳过 TLS 证书校验的节点默认不选中。
- 每份最多 4 MiB、2,000 个节点，整个代理池最多 5,000 个节点。只导入 `proxies` 内联节点，忽略规则、策略组、脚本、DNS、TUN 和控制端口。只有 `proxy-providers` 的文件需要先导出含实际节点的 YAML。
- 不读取 Clash Verge 或 AdsPower 的账号、订阅和浏览数据。没有修改系统代理。浏览器自身的回环访问例外、系统 DNS、其他应用和已有系统级隧道仍可能独立工作。应用不提供全系统流量隔离。

## 数据与恢复

资料库位于 `~/Library/Application Support/Islet/`，可从「本机设置」打开。

| 路径 | 内容 |
| --- | --- |
| library.json | 环境与回收站记录、标签、备注、首页、节点元数据、订阅别名、扩展分配和权限记录等。完整节点和保存的订阅地址加密存放 |
| Profiles/环境 UUID | 独立浏览器目录。移入应用内回收站仍保留原目录，手动移到系统废纸篓后才移出 |
| Snapshots/环境 UUID | 加密设置快照及每日快照开关 |
| AddonArchives/ | 本地归档的扩展 ZIP 原包 |
| ManagedAddons/ | 已授权本地扩展的按环境展开副本，启动时由已核验的归档生成 |
| Kernels/ | 经内核管理安装的版本 |
| Runtime/临时 UUID | 每个内核独享的运行目录，正常停止后回收 |

节点与订阅的加密密钥保存于本机钥匙串 `local.islet.browser`，仅复制索引无法在另一台设备恢复节点。快照使用独立的钥匙串条目 `local.islet.browser.history`，重新创建同名资料库或同名环境不能恢复原快照。请保留原始订阅，首页勿填写含敏感令牌的 URL。内核从标准输入读取配置。回环代理未配置本机访问认证，运行期间同一台计算机的其他进程也可能连接该端口。

管理器异常退出后，若浏览器仍占用对应目录，请先正常退出该窗口所属的浏览器实例。若提示内核无法监听，检查节点参数和包内 Helpers/mihomo 是否完整。程序不自动改用系统网络重试已绑定的环境。

## 从源码构建

管理器用 Swift、SwiftUI 与 AppKit 编写，使用 libyaml 解析配置，少量 C 代码连接 Darwin 套接字和进程接口。GPU 型号表和基于系统 SQLite 的站点统计使用 **C++17**。自编译内核使用上游 **C++20**，Gecko 还依赖 Rust。每个绑定代理的浏览器环境有独立的 Mihomo 进程，未绑定的环境使用系统网络。

编译内核可参阅 [IsletGecko 构建说明](docs/IsletGecko.md)及 [IsletChromium 构建说明](Kernel/Chromium/README.md)。管理器需要 Apple Silicon Mac、Xcode 开发工具、Swift 编译器和 Python 3。测试还需安装 Google Chrome，若无 Firefox 或 IsletGecko 会跳过对应的集成测试。首次构建会下载并核验 Mihomo 与 libyaml，已有通过 SHA-256 校验的 `.build/deps` 缓存时可离线构建。

```sh
./scripts/build.sh test
./scripts/build.sh render
./scripts/build.sh
open dist/Islet.app
```

- `test` 在临时目录中运行旧环境迁移、Firefox 严格模式与恢复、模拟代理地区、指纹对照与差异提示、解析、加密、配置生成、Mihomo 校验、Chrome 双路代理、同源存储隔离、代理检测及故障回收测试。另有表格、批量操作、订阅维护、快照、窗口布局、代理组、站点维护、本地扩展和跨库恢复测试。`./scripts/build.sh test --data-tools` 可单独运行数据与扩展回归。
- `render` 使用模拟数据渲染界面到 `.build/`，无需真实节点。
- 先构建常规内核，再执行 `./Kernel/QA/build.sh` 生成专用测试内核。两者打包后可通过 `python3 scripts/archive.py` 生成带有独立浏览器和源码的 `dist/Islet-Gecko-macOS-arm64.zip`。如已另行构建 IsletChromium，可用 `ISLET_INCLUDE_CHROMIUM=1 python3 scripts/archive.py` 同时生成双内核 ZIP、单应用 DMG 和 `.dmg.sha256`，见[DMG 打包与自动发布](docs/DMG发布.md)。默认管理器构建生成应用及 `dist/Islet-macOS-arm64.zip`。应用仅做本机 ad hoc 签名，未做 Apple 公证。
- 为保留旧管理器和压缩包，可对构建和打包两条命令都设置 `ISLET_DIST_DIR=dist/0.10.0`。内核默认从 `dist/` 读取，可另设 `ISLET_KERNEL_DIR`。来源核验方法见[内核来源与更新](docs/内核来源与更新.md)。
- [本机 AdsPower 分析与验证范围](docs/AdsPower分析.md)说明了参考依据与未覆盖的功能。Islet 使用自编译 Gecko、Chromium 或已安装的浏览器，没有移植 SunBrowser 的专有指纹实现。

## 复核发行包与离线报告

在项目根目录执行。先对当前源码完成一次完整回归，将全部输出保存到下方的测试日志。双内核包、管理器和内置源码必须来自同一次构建。提供 `dist/KernelChannel` 时，会进一步对照签名清单和两个原始内核包。缺少该目录可省略最后一个参数，报告会标明未核对修订号。

```sh
./scripts/build.sh test > .build/acceptance.log 2>&1
python3 Tests/verify_package.py dist/0.10.0/Islet-Dual-macOS-arm64.zip .build/acceptance.log dist/KernelChannel
python3 scripts/comparison.py dist/0.10.0
node Site/comparison.test.mjs dist/0.10.0
```

成品检查使用独立临时目录，检查管理器实际部署下限、签名、内核元数据与普通页面行为。Chromium 会分别检查管理器的正常退出流程和命令行 `--dump-dom`。两者均须正常退出。若命令行检查失败，会保留已有检查结果并以非零状态退出，验收 JSON 中的 `passed` 为 `false`。

可交互报告从[功能对比文档](docs/竞品对比与开发路线.md)、应用版本和成品 `kernel-provenance.json` 生成，不重新联网采集资料。依赖更新时先重核原文与日期。报告测试需要在 `Site/` 下执行过 `npm ci`，并安装 Google Chrome。测试核对产品切换、筛选、引用、提交标记、窄屏、无脚本与离线访问。

## 依赖

[构建脚本](scripts/build.sh)锁定下载地址与 SHA-256。内置的 [Mihomo v1.19.35](https://github.com/MetaCubeX/mihomo/tree/v1.19.35) 作为独立进程运行，附 [GPLv3 文本](licenses/Mihomo-GPL-3.0.txt)。[libyaml 0.2.5](https://github.com/yaml/libyaml/tree/0.2.5) 静态链接，附 [MIT 文本](licenses/LibYAML-MIT.txt)。源码包包含本项目的自有源码和构建脚本，第三方依赖由脚本获取。
