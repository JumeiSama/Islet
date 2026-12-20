# Islet 的 Windows 移植评估

> 以下为移植前的技术评估。独立 Windows 分支已完成管理器、Mihomo 和 Gecko 验收，Chromium 构建暂停。0.8.0 正式发行仅包含 macOS。

**Swift 业务代码可以移植。当前 macOS 应用不能直接编译为可用的 Windows 桌面程序。** Swift 官方提供 Windows 工具链，SwiftUI 和 AppKit 没有 Windows 目标。本项目的启动器、钥匙串、窗口管理及内核发行流程均依赖 macOS。

## 已经拆出的代码

`Package.swift` 中的 IsletShared 只依赖 Swift 标准库与 Foundation。它导出版本比较、商店收藏、扩展清单记录、最低版本判断及历史要求。macOS 管理器和 SwiftPM 测试使用相同的源文件。独立测试直接导入公开接口，覆盖 1.9 与 1.10、尾零、非法版本、多个旧目录、停用状态、历史限制和 JSON 往返。

在本次 Mac 上，四个 SwiftPM 测试通过，并以 x86_64-unknown-windows-msvc 为目标完成语法解析。语法解析不包含 Windows SDK 类型检查、链接或运行。当前机器没有 Windows 运行环境，未生成 EXE 或 MSI。

## 按模块处理

| 模块 | 当前依赖 | Windows 建议 |
| --- | --- | --- |
| 环境与模板 | Model.swift、Workspace.swift 与 Store、Profile 关联 | 继续剥离纯数据模型与校验。单独测试路径、时区名和旧版 JSON 兼容性 |
| 原生界面 | Main、Views、Editor、ManagementViews、WorkspaceViews 使用 SwiftUI 和 AppKit | 保留 Mac 界面，Windows 采用 C# 和 WinUI 3 重写界面，通过带版本号的本地标准输入输出协议调用独立 Swift 进程 |
| 进程和端口 | Runtime、Ports.c 使用 Darwin、libproc、Unix 文件锁 | 使用 Windows Job Objects 管理子进程，用 GetExtendedTcpTable 核对监听进程，另行实现单实例与目录锁 |
| 凭据和更新 | Security、CryptoKit、钥匙串、ditto、codesign、lipo | 使用 DPAPI 保护本地密钥，选用经维护的跨平台签名库验证清单，使用 Windows 平台签名验证。Mac 的密文与钥匙串不能靠复制目录迁移 |
| 代理和浏览器 | libyaml、Mihomo、Firefox 和 Chromium 的 macOS 可执行文件 | 准备对应架构的 Windows 二进制和依赖。先验证系统浏览器，再分别构建 Windows 版内核，签名清单区分平台和架构 |
| 扩展和窗口 | macOS 的 External Extensions、ApplicationServices | 重新验证 Windows 的安装范围与策略，防止系统级配置误影响个人浏览器。窗口管理改用 Windows API |

## 建议的第一个可验收版本

先在具备 Swift 和 Windows SDK 的干净 Windows x64 机器上，于项目根目录执行 `swift test --scratch-path .build/windows`。下一步才接入独立配置读写、一个本机浏览器的启停和进程回收。建议以能建两个独立环境、重开后保留配置、退出后无残留进程作为首个桌面版本验收条件。暂不共用 Mac 的真实资料库或密钥。

## 官方资料

- [Swift 在 Windows 上的安装说明](https://www.swift.org/install/windows/)
- [Apple SwiftUI](https://developer.apple.com/documentation/swiftui) 与 [AppKit](https://developer.apple.com/documentation/appkit)
- [Microsoft WinUI 3](https://learn.microsoft.com/en-us/windows/apps/winui/winui3/) 与 [Job Objects](https://learn.microsoft.com/en-us/windows/win32/procthread/job-objects)
- [GetExtendedTcpTable](https://learn.microsoft.com/en-us/windows/win32/api/iphlpapi/nf-iphlpapi-getextendedtcptable)、[DPAPI](https://learn.microsoft.com/en-us/windows/win32/api/dpapi/nf-dpapi-cryptprotectdata) 与 [SignTool](https://learn.microsoft.com/en-us/windows/win32/seccrypto/signtool)
- [Chrome 官方扩展分发方式](https://developer.chrome.com/docs/extensions/how-to/distribute/install-extensions)
