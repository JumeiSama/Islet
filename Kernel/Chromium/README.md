# IsletChromium 162.0.8228.0

[双内核来源和核验步骤](../../docs/内核来源与更新.md)

本地开发版固定 Chromium 162.0.8228.0 的 main 开发线提交 [9f4260e1](https://chromium.googlesource.com/chromium/src/+/9f4260e1b9001cba8c27c9cc0a382a37884d1e24)，使用上游 C++20 工具链和 Blink 绑定生成器。定制包括独立的应用名称、macOS 标识、独立钥匙串项目及三个接口限制。WebGL 调试扩展、脚本设备内存接口和离线音频可按环境单独关闭，默认不改变。0.9.3 和 0.10.0 随包的常规 r4 内核在禁用内存时还对主文档和子资源停止发送设备内存 Client Hints，并提供独立拒绝网站定位的开关。WebGPU 适配器限制使用 Blink 内置设置。在「指纹参数」可分别设置 WebGL 和 WebGPU 共用的型号、设备内存和离线音频加噪。出口估算位置需单独开启并获得网站定位授权。

使用独立工作目录，按 [Chromium macOS 官方流程](https://chromium.googlesource.com/chromium/src/+/main/docs/mac_build_instructions.md)安装 depot_tools 到该目录的 depot_tools 子目录。将 checkout/src 切到上述修订，执行 gclient sync --nohooks --no-history 同步依赖。源码目录路径不要含空格。将 ISLET_CHROMIUM_ROOT 指向含 depot_tools 和 checkout 的绝对目录，执行项目中的 Kernel/Chromium/build.sh。

Xcode 需包含 Metal 工具链。自动验收只对临时目录使用上游测试钥匙串，常规启动使用独立的 IsletChromium Safe Storage 项目。构建脚本检查版本并应用修改，运行上游 hooks、GN 和 autoninja，签名后执行 smoke.py 验收默认、单项关闭、全部关闭和恢复状态。默认的命令行检查要求每轮 `--dump-dom` 返回正确结果且正常退出。另可用 `python3 Kernel/Chromium/smoke.py <应用路径> --managed-exit` 检查管理器对应的退出方式。它核对相同六组页面结果，新内核用 SIGINT，旧版用 SIGTERM，均只通知主进程并要求正常返回 0。双内核成品验收分别执行两套检查。随后运行 privacy.py，在临时 HTTP 站点验证权限、内存请求头、脚本接口、Worker 和恢复状态。通过后生成 dist/IsletChromium.app 与独立压缩包。使用 ISLET_INCLUDE_CHROMIUM=1 python3 scripts/archive.py 可额外生成双内核版。管理器的本机设置会显示实际检测到的应用，参数单元测试不代表浏览器编译或验收成功。

内核自身不执行更新，Islet 0.8.0 管理器支持签名更新和版本回退。正式分发前需要复核授权、上游安全更新和平台签名。


## 退出调度与资料写回

本分支新增 macOS 线程调度与渲染器响应保护，保留浏览器自身看门狗。构建脚本另执行真实 HTTP 站点写入与重开检查。完整源码路线和本地重链验证版的区别、旧版兼容与复测步骤见[退出修复与验证](../../docs/Chromium退出修复.md)。

## r4 型号目录

定制脚本把 `Kernel/IsletGPU.h` 复制到 Blink WebGPU 模块，供 GPUAdapterInfo 构造函数读取。Gecko 和管理器使用相同文件。仅在用户设置型号后覆盖公开描述和三个关联字段。实际 Dawn 设备选择、限制及驱动配置保持不变。运行 `./scripts/build.sh test` 会使用 C++17 遍历目录。

型号参考 [NVIDIA 支持列表](https://download.nvidia.com/XFree86/Linux-x86_64/580.95.05/README/supportedchips.html)、[libdrm AMD 名称表](https://gitlab.freedesktop.org/mesa/drm/-/blob/main/data/amdgpu.ids) 和 [PCI ID 数据库](https://pci-ids.ucw.cz/read/PC/8086)。架构以锁定源码中 Dawn 的 `src/dawn/gpu_info.json` 和 `GPUInfo_autogen.cpp` 公共名称为准，Apple 采用 Metal 3 类别。目录为固定快照，不进行在线查询。
