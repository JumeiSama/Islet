# AdsPower 本机安装包分析与 Islet 设计

分析对象为本机的 `/Applications/AdsPower Global.app`，应用版本 8.9.23。运行 `/usr/bin/python3 scripts/inspect_adspower.py` 可复核以下静态信息。脚本仅用 Python 标准库读取安装包，支持传入另一个应用路径。无需启动 AdsPower、登录或访问用户数据。

## 安装包中能直接确认的内容

| 证据 | 观察 | Islet 的取舍 |
| --- | --- | --- |
| 应用和框架的 Info.plist | 外壳使用 Electron 35.4.0。归档内 package.json 指向 dist/main.js | 用 SwiftUI 和 AppKit 实现管理窗口 |
| app.asar 中的 dist/static/browser/arm64/chrome.zip | 大小为 371,846,400 字节。ZIP 中央目录共 922 项，含 SunBrowser.app、ChromeDriver、GPU 和 Renderer 等辅助程序，框架路径含 153.0.8010.27 | 启动本机安装的浏览器，独立维护用户目录。不使用包内的浏览器、驱动或其他程序 |
| package.json 与模块目录 | 直接依赖包含 puppeteer-core、electron-store、tree-kill 等。归档中有 HTTP、HTTPS 和 SOCKS 相关代理模块，以及两个 SQLite 原生模块 | 本地索引记录环境和节点，Foundation.Process 持有启动的子进程，按环境建立独立的 Mihomo |
| 主进程入口的字面量检查 | 在该入口中，脚本列出的 5 个 Chromium 参数均无明文命中 | 不能据此确认 AdsPower 实际如何传参、做指纹处理或路由流量 |

这里的版本号只对应随安装包交付的组件，运行时另行下载的版本可能不同。没有反混淆主进程、反编译 SunBrowser、读取用户配置或截取会话。依赖名称只说明包内存在相关组件，无法证明具体调用关系。

## 从公开工作流到实现

[AdsPower 创建环境说明](https://help.adspower.com/docs/creating_browser_profiles)介绍了保存代理、绑定环境和检测连接。[启停说明](https://help.adspower.com/docs/opening_closing_browser_profiles)展示了单环境启动、起始页与集中关闭操作。Islet 保留这些交互，并采用下列独立实现。

1. 从 Clash 配置提取内联节点。通过字段白名单后允许勾选，校验失败显示行号。同名节点有不同凭据时保留各自的 UUID。
2. 用独立的浏览器用户目录存储每个环境的状态。目录设计依据 [Chromium 用户数据目录说明](https://chromium.googlesource.com/chromium/src/+/main/docs/user_data_dir.md)。
3. 启动绑定了节点的环境时，以标准输入把单节点配置传给专属 Mihomo。规则固定为 `MATCH,islet-out`。节点字段参照 [Mihomo 代理配置](https://wiki.metacubex.one/config/proxies/)，仅接收项目支持的子集。
4. 内核启动后先核验该子进程在 127.0.0.1 上拥有对应 TCP 监听，再给浏览器传递本地代理地址。端口争用、缺少绑定、内核启动失败时终止本次启动。浏览器退出会回收内核，反向故障时停止对应浏览器。
5. 首页留空时显示本地检测页。页面读取语言、时区、窗口、屏幕像素比、WebGL、逻辑处理器数量和 User-Agent，不请求外部接口。

```text
Islet
 ├─ 环境 A → Chrome 用户目录 A → 127.0.0.1:端口 A → Mihomo A → 节点 A
 ├─ 环境 B → Chrome 用户目录 B → 127.0.0.1:端口 B → Mihomo B → 节点 B
 └─ 未绑定 → Chrome 独立目录   → 系统网络
```

## 已验证范围

使用本机 Chrome 159.0.8154.110 的无头模式、Mihomo v1.19.35、临时目录和两个独立的本地 HTTP 代理替身。测试站点为 islet.invalid，两个替身只返回测试内容。

- 验证不同浏览器分别收到 A 和 B 的响应标识，网页读到 fr-FR / Europe/London 和 ja-JP / Asia/Tokyo。
- 同源页面首次打开时没有存储标记，各自重开后能分别读取原来的 localStorage。A 环境关闭 WebGL 后，测试页创建上下文失败。
- 模拟内核退出，管理器联动停止浏览器。另一次独立测试关闭 A 的监听后，使用原代理地址请求得到 ERR_PROXY_CONNECTION_FAILED，B 仍在监听。
- 10 类样本通过内置内核的 `-t`，包括带 WebSocket 路径的 VLESS。此前默认 JSON 序列化将斜杠转义，导致该版本 Mihomo 报 YAML 转义错误，现使用 `.withoutEscapingSlashes`。
- 代理池主动检测通过本地 HTTP 204 替身验证，测试构建不会向生产检测地址发请求。未用真实订阅、第三方代理或真实钥匙串做端到端测试。

普通 Chrome 的语言、窗口、时区和隐私选项受版本和操作系统限制。不同用户目录仍使用同一套操作系统、硬件和浏览器实现，不能保证设备指纹彼此不同。本段记录早期的 Chrome 验证。0.5.0 加入了独立编译的 [IsletGecko](IsletGecko.md)，采用 Mozilla 原生防护。仍未实现云同步或自定义音频噪声。

## Islet 0.3.0 指纹验证补充

在本机 Chrome 159.0.8154.110 上，使用临时用户目录完成两轮核验。

1. 自动测试以无头 Chrome 加载本地检测文件。13 项期望全部匹配，未把无头模式的窗口外框纳入断言。随后在同一目录恢复常规设置，验证 Canvas 重新允许读取，并用错误的颜色期望验证差异标记。
2. 可见窗口测试使用 1280 × 800 外框、1.5 倍像素比、浅色偏好、fr-FR、Europe/Paris 和测试 UA。通过本机回环服务器加载随包检测页的临时副本，临时副本只增加汇总结果回传。14 项对照均符合预期，实测 HTTP 请求头为 `User-Agent: Islet-Test/0.3` 与 `Accept-Language: fr-FR,fr;q=0.9`。正式页的内容安全策略保持禁止网络连接。

上述数据只代表该版本及这组设置。没有测试第三方检测站，也没有验证其他浏览器的全部启动开关。WebRTC 只测试了启动参数保留逻辑，没有测试真实通话。新的权限弹窗拒绝策略未通过实际定位或摄像头请求验证。
