# Islet Windows x64 自编译内核

只使用专用 Windows 构建账户和空缓存。脚本会下载上游源码和工具依赖，修改专用副本，不会安装浏览器、注册默认程序、签名或发布。不要把现有浏览器、用户资料或他人的 checkout 当作缓存。固定版本供开发验收，分发前须重新核对安全更新、商标、第三方许可、VC 再发行权和签名。

## 一次性准备

- Windows x64、NTFS、支持长路径和符号链接的短英文工作目录。上游文档分别要求至少 40 GB 和 100 GB 空闲空间。双树加对象、工具缓存、打包及临时文件建议预留 400 GB 以上，内存 32–64 GB，另给 runner 临时卷留足打包空间。并发默认 8，可用 `--jobs 4` 降低峰值。全编可能耗时数小时至数十小时。
- 安装原生 x64 Python 3.12、Git for Windows、curl.exe、tar.exe、Windows PowerShell。均应在运行账户的 PATH 中可用。用专门的干净账户，避免继承其他构建配置。普通 GitHub `windows-2022` 已成功构建 Gecko。Chromium 需 VS 2026，可使用专用主机或下述分段构建。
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

## 分机编译与整包复验

`windows-hosted-kernels.yml` 分别使用 Windows Server 2022 和 Windows Server 2025 VS 2026 的临时机器。构建脚本会在该临时环境安装 MozillaBuild 或 Windows SDK。临时盘容量、下载和单个作业时长会影响结果。工具链安装成功或因引擎筛选而跳过的作业不能作为内核验收依据。只有各自生成的 `Tested-Windows-x64-gecko` 和 `Tested-Windows-x64-chromium` 才能用于下列合并。

将两个受信任构建的产物分别解压到独立目录，各目录须含 Kernels 和 sha256.json。另准备通过 WinUI 验收的管理器 ZIP，摘要取自对应工作流日志。验收机须已安装 Firefox 和 Edge 或 Chrome，确保可同时复测系统浏览器。

```powershell
python -B Kernel/Windows/bundle.py --manager D:\input\Islet-Windows-x64.zip --manager-sha256 $env:ISLET_MANAGER_SHA256 --gecko D:\input\gecko --chromium D:\input\chromium --output D:\release\dual
```

合并前检查管理器、内核结构和随附源码补丁。移动到整包路径后复测内核启动截图，再调用管理器的独立环境自检。缺任一自定义内核启停记录、Mihomo 回环测试失败或内核文件发生变化均中止。输出独立 ZIP、验收报告和 SHA-256 清单，不创建标签或发布 Release。

## Chromium 分段构建

`windows-chromium.yml` 与 `windows-chromium-segment.yml` 使用临时的 Windows Server 2025 VS 2026 主机。第一段编译一小批对象，下一段只接受本次工作流前序作业输出的缓存摘要。每段重新同步指定提交，重新生成 GN 构建图，使用上游 Ninja 枚举实际目标，Siso 完成各批次并写回依赖状态。中间缓存只含目标文件和 Siso 元数据。缺失、损坏、没有进展或超出缓存预算均会终止操作。

每轮最多九段，后续作业只在前段正常输出中间摘要时继续。临时主机的计时、工具链差异和重编译量仍可能影响构建。最后必须成功构建原生归档目标并执行浏览器验收。中间缓存不可当作发行包。只有 `Tested-Windows-x64-chromium` 可以交给整包工作流。该流程不公开 Release。
