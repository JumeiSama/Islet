# Islet Windows x64 开发版

WinUI 3 管理器使用 .NET 8 自包含部署。Swift 业务进程、Swift 运行库和 Mihomo 1.19.35 随管理器打包。首次默认环境使用本机 Edge。独立管理器包需本机安装 Edge、Chrome、Firefox 或 Brave。带 Gecko 的整包还可在新建环境时选择 IsletGecko 162.0.1。各包均以实际随附的 Kernels 目录为准。

## 使用

1. 将 ZIP 完整解压到本机可写目录，在 Islet 文件夹内运行 Islet.exe。保留 bridge、组件 DLL、资源文件、授权文本和公钥。应用最低目标为 Windows 10 2004 x64，实际测试系统以验收记录为准。
2. 在「浏览器环境」新建工作区，按需选择浏览器和语言。更换浏览器请新建环境，避免混用不同资料格式。可批量创建 1 至 100 个环境，或修改已停止环境的分组、主页、窗口尺寸和代理。
3. 在「代理池」从文件、剪贴板或 HTTPS 手动导入。支持 Clash YAML 的内联 proxies、SS 链接和相应 Base64 文本，限 4 MiB、最多 2000 项。仅导入支持的节点字段，预览时核对跳过和重复的记录。复杂传输、外部插件、规则、DNS 和订阅地址不导入。连接检测会经过所选节点访问 www.gstatic.com。
4. 在「扩展中心」收藏官方商店链接，分配环境及最低版本要求。用户在浏览器中确认安装，版本历史只管理要求。窗口同步范围为 Islet 启动的主窗口尺寸。
5. 在「内核管理」查看安装状态。自编译包和签名更新源的制作方式见[构建说明](../Kernel/Windows/README.md)与[更新清单](KernelFeed.md)。本开发版未预置线上源。

工作区位于 `%LOCALAPPDATA%\Islet`。环境列表保存在 workspace.json，代理凭据由当前 Windows 用户的 DPAPI 保护。移除环境保留本机浏览器目录。备份前先退出应用，勿将资料目录、节点库或订阅地址上传到仓库。程序未使用发布者证书签名。

## 各内核的隐私设置

- Firefox 与 IsletGecko 可限制画布读取、WebGL、WebGPU、媒体设备、WebRTC、定位、通知和 Web Audio。禁用媒体设备时也会关闭 WebRTC。IsletGecko 还可单独禁用离线音频，保留实时音频。
- Chromium 系列可限制画布读取、WebGL 或 WebGL 2、权限提示、定位和通知，限制 WebRTC 时阻止非代理 UDP。只有自编译 IsletChromium 识别渲染器信息、内存接口和离线音频的独立禁用参数，仍待 Windows 成品验收。
- 这些选项是浏览器接口限制。它们不会指定设备型号、容量或叠加音频噪声。切换选项后重新启动该环境生效。个别网站可能因依赖被限制的功能而无法运行。

## 构建与验收

在已安装 Visual Studio 2022、Windows SDK、.NET 8 SDK、Swift 6.3.2 和 Python 的 Windows x64 机器上，从仓库根目录运行 PowerShell。使用干净工作副本，避免混入旧版本的依赖。完整的资源收集和打包命令见 [Windows CI](../.github/workflows/windows.yml)。

```powershell
./Windows/Bridge.ps1
python -B Kernel/Windows/test_windows.py
dotnet publish Windows/Islet.csproj -c Release -r win-x64 -p:Platform=x64 -o "$PWD/out" --self-contained true
./Windows/FetchMihomo.ps1 -Destination "$PWD/out"
Copy-Item bridge out/bridge -Recurse
```

Swift 包测试覆盖工作区业务校验和扩展策略。WinUI 以独立进程调用 IsletBridge.exe，通过 UTF-8 JSON 交换配置。代理、进程、窗口、凭据和内核安装由 Windows 代码负责。

在解压后的 Islet 目录内运行以下命令复验。测试使用临时资料、合成代理和本机回环转发，并启动检测到的浏览器。验收机须安装 Firefox 和 Edge 或 Chrome。浏览器可能进行自身的后台联网。

```powershell
$app = Start-Process .\Islet.exe -ArgumentList '--self-test' -Wait -PassThru
Get-Content .\self-test.log
if ($app.ExitCode -ne 0) { throw "Islet self-test failed" }
```

测试验证七页完成布局，不覆盖所有按钮和显示缩放比例。内核包结构单测不验证 Windows 自编译浏览器的实际行为。详见[功能对照](AdsPower对比.md)。

[Mihomo 1.19.35 上游源代码](https://github.com/MetaCubeX/mihomo/tree/v1.19.35)及 [GPL 3.0 文本](../licenses/Mihomo-GPL-3.0.txt)。
