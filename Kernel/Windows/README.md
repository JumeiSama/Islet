# Islet Windows x64 自编译内核

只使用专用 Windows 构建账户和空缓存。脚本会下载上游源码和工具依赖，修改专用副本，不会安装浏览器、注册默认程序、签名或发布。不要把现有浏览器、用户资料或他人的 checkout 当作缓存。固定版本供开发验收，分发前须重新核对安全更新、商标、第三方许可、VC 再发行权和签名。

## 一次性准备

- Windows x64、NTFS、支持长路径和符号链接的短英文工作目录。上游文档分别要求至少 40 GB 和 100 GB 空闲空间。双树加对象、工具缓存、打包及临时文件建议预留 400 GB 以上，内存 32–64 GB，另给 runner 临时卷留足打包空间。并发默认 8，可用 `--jobs 4` 降低峰值。全编可能耗时数小时至数十小时。
- 安装原生 x64 Python 3.12、Git for Windows、curl.exe、tar.exe、Windows PowerShell。均应在运行账户的 PATH 中可用。用专门的干净账户，避免继承其他构建配置。普通 GitHub `windows-2022` 可运行下面的 Python 单测，完整双内核需自托管工具链和磁盘。
- Gecko 使用 Firefox 162.0.1 官方归档，下载地址和 SHA-512 在 build.py。按源码 `docs/setup/windows_build.md` 配置 MozillaBuild 4.x、Rust MSVC x64、Visual C++ 和 x64 Redistributable 开发文件。按 `python/mach/docs/windows-usage-outside-mozillabuild.md` 配置原生 Python，加入 MozillaBuild 的 bin。先准备源码，再在同一账户的 MozillaBuild shell 中进入 `/d/ik/gecko/src` 执行 `./mach bootstrap --application-choice browser`，使用完整桌面编译工具链，保留脚本提供的 mozconfig。确保 clang-cl、WASI、cbindgen、NSIS 等上游工具可用。工作流假设上述环境已准备好。
- Chromium 固定 162.0.8228.0，提交 `9f4260e1b9001cba8c27c9cc0a382a37884d1e24`。按该提交 `docs/windows_build_instructions.md` 安装 VS 2026 ≥18.0、C++ 桌面开发和 ATL/MFC、Windows 11 SDK 10.0.28000.2270、SDK Debugging Tools ≥10.0.26100.3323，另装 7-Zip 并将 7z.exe 加入 PATH。使用上游 C++20 工具链。首次在 cmd.exe 运行以下命令以初始化官方 depot_tools，后续定期人工更新。脚本只对子进程设置本地 VS 工具链和禁用 depot_tools 自动更新。

```bat
git clone https://chromium.googlesource.com/chromium/tools/depot_tools.git D:\depot_tools
set PATH=D:\depot_tools;%PATH%
set DEPOT_TOOLS_WIN_TOOLCHAIN=0
gclient
```

## 构建及复验

在项目根目录用 PowerShell 执行。先运行前四行，完成上述 Gecko bootstrap，再继续。仅构建一个引擎时在准备、构建和复验命令都加 `--engine gecko` 或 `--engine chromium`，无需另一套工具。

```powershell
$env:ISLET_DEPOT_TOOLS = 'D:\depot_tools'
$env:MOZILLABUILD = 'C:\mozilla-build'
python -B Kernel/Windows/test_windows.py
python -B Kernel/Windows/build.py --work D:\ik --prepare
python -B Kernel/Windows/build.py --work D:\ik --output D:\release\build01 --jobs 8
python -B Kernel/Windows/verify.py D:\release\build01
```

缓存目录只能由本脚本独占。换版本、缓存受污染或同步状态不明时改用新目录。输出目录必须尚不存在，与缓存互不嵌套。首次 Gecko 解包校验归档，Chromium 按提交同步 DEPS 并检查 HEAD。增量重用本机缓存，未对整个源树做完整性证明。不要直接套用 Mac 脚本。

- `Kernels/IsletGecko/firefox.exe` 随 mach package 的 obj/dist/firefox 整目录交付，包含 XUL、NSS、VC 运行库、资源包及子进程。独立 basename 与显示名均为 IsletGecko，保留 firefox 文件名。管理器使用 `-no-remote -profile <独立目录>`。默认关闭 `webgl.enable-debug-renderer-info`，在专用资料的 user.js 写入 `user_pref("islet.privacy.blockOfflineAudio", true);` 可关闭离线音频，默认 false。
- `Kernels/IsletChromium/chrome.exe` 来自 mini_installer_archive 的 chrome.7z，保留 Chrome-bin 下的版本目录、程序集 manifest、DLL、ICU 和 Locales。管理器始终显式传 `--user-data-dir=<独立目录>`。可选 `--disable-blink-features=IsletDeviceMemory,IsletOfflineAudio,IsletRendererInfo`，仅列要关闭的接口，默认保留。不会改写硬件值或网络请求头。采用独立 Windows 产品路径、应用名及 AppID，仍保留上游图标和部分文案，不提供系统安装器。
- 构建会在发布前检查关键 PE 的 AMD64 标记、依赖、版本资源、默认和限制模式的临时资料本地页面截图。截图只确认能启动并输出 PNG，不证明每项策略生效，也不能替代干净 Windows 机器上的 UI、GPU、系统依赖和多实例测试。浏览器可能自行联网，隔离要求高时在断网测试机复验。仅对可信构建运行复验。加 `--static` 不启动程序，只检查布局、关键架构、Gecko INI 与 sha256.json。摘要用于检测传输损坏，不提供签名认证。

## 手动 CI

使用受信任的专用自托管 runner，标签为 `self-hosted, Windows, X64, islet-kernels`。为 runner 服务账户持久配置 ISLET_KERNEL_WORK、ISLET_DEPOT_TOOLS、MOZILLABUILD 和 PATH，确保使用同一账户的 bootstrap 缓存。重启服务使环境生效。仅允许可信默认分支通过 Actions 手动运行 Windows x64 Islet kernels。工作流串行构建并上传含 Kernels 和摘要的 artifact，保留 7 天。没有定时、PR、推送触发或机器创建步骤。不要把专用 runner 开放给不受信任的代码。
