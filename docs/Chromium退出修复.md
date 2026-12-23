# IsletChromium 退出修复与验证

[Islet 0.10.0 构建 17 预发布版](https://github.com/JumeiSama/Islet/releases/tag/v0.10.0-build.17)提供完整的退出修复，需使用该版的双内核包。正式版构建 16 和原始 r4 更新包不含本次完整修复。两版沿用同一 Chromium 162.0.8228.0 上游提交，单看浏览器版本号无法判断是否包含修复。

[下载构建 17 双内核 DMG](https://github.com/JumeiSama/Islet/releases/download/v0.10.0-build.17/Islet-Dual-macOS-arm64.dmg) · [DMG 校验值](https://github.com/JumeiSama/Islet/releases/download/v0.10.0-build.17/Islet-Dual-macOS-arm64.dmg.sha256) · [双内核 ZIP](https://github.com/JumeiSama/Islet/releases/download/v0.10.0-build.17/Islet-Dual-macOS-arm64.zip) · [ZIP 校验值](https://github.com/JumeiSama/Islet/releases/download/v0.10.0-build.17/SHA256SUMS.txt) · [三轮成品测试](https://github.com/JumeiSama/Islet/releases/download/v0.10.0-build.17/Islet-Dual-macOS-arm64.tests.json) · [内核来源核对](https://github.com/JumeiSama/Islet/releases/download/v0.10.0-build.17/kernel-provenance.json)

## 对日常使用的影响

- **浏览**　复现时页面已经显示，命令行也已输出正确的 DOM。问题出现在结束进程阶段。高负载时隐藏的渲染器还可能迟迟无法处理关闭通知。启动时若系统后台队列在 50 毫秒内没有响应，本次运行会保留隐藏渲染器的调度机会。后台工作量与耗电可能增加。没有更改站点权限、浏览器沙箱、网页定时器或代理规则。
- **Cookie 和网站数据**　旧版超时样本中，重开仍能读到持久 Cookie，不能据超时断定数据已经丢失。旧管理器的四秒强制终止可能打断网络服务和存储写回。遇到异常退出提示时，请重开原环境核对最近的操作及登录状态。默认设置下，测试站的会话 Cookie 会随会话结束而消失。恢复上次会话、站点自行注销、有效期和钥匙串权限也会影响登录。
- **停止环境**　管理器只通知自己启动的主进程。重复停止、批量停止和退出管理器共用同一次清理。浏览器还在运行时请处理离开页面或保存提示。看到「等待回收」时，环境暂时不可重启、编辑、备份或维护。关联的辅助进程结束后会继续回收代理。异常退出会提示核对资料，批量操作和本机 API 同样报告失败。
- **升级与回退**　先停止旧环境，备份资料库并保留原钥匙串和原应用。使用 DMG 时将 Islet 拖到「应用程序」，推出磁盘后打开已安装的 Islet。使用 ZIP 时完整解压，保持各应用同级，打开 Islet.app。在环境编辑器中选「随包版」，通过内核信息中的「有序退出」确认实际选用的版本。全局已激活的旧内核、环境单独固定的 r4 均不会被强行替换。旧版只获得管理器侧保护，其独立命令行仍可能超时。自动检查会跳过低于随包修订的同版本旧清单。

## 根因和处理

上游固定在 `9f4260e1b9001cba8c27c9cc0a382a37884d1e24`。在复现机器上，后台 QoS 线程可长时间得不到调度。采样显示工作线程在设置最低调度等级时停留，尚未进入能够提升关机任务优先级的工作循环。浏览器等待网络服务清理和线程池完成，最终由内核自己的看门狗以状态 2 退出。另有主进程已退出、渲染器仍持有输出管道的样本，两种情况需要分别检查。

1. C++17 共用策略位于 `Kernel/Chromium/ShutdownQoS.h`。仅浏览器和通用 Helper 的最低线程等级由 Background 调到 Utility。渲染器的进程级策略单独按启动时队列探针决定。保留原有写回顺序和看门狗。
2. 管理器在请求停止前确认 IsletChromium 已安装目标信号的处理器。修复版用 SIGINT 进入常规退出，最多等待 32 秒。旧版仍用 SIGTERM 进入会话结束路径，最多等待 16 秒。到达时限后仍存活的 Chromium 继续持有会话，不由管理器强杀。辅助进程按 PID、创建时间和独占进程组只读跟踪，不向整个进程组广播。
3. 主进程退出码、资料锁、残留进程、数据库完整性和真实重开请求分开检查。CLI 使用临时文件保存输出，避免子进程继承管道导致误报。

## 两种构建来源

- `gn-source` 是完整 Chromium 源码路线。上游使用 **C++20**，定制脚本改动 macOS 的线程类型映射和浏览器启动参数。源码中的 Chromium 目标修订为 r5。需要完整检出、GN 编译和成品验收后才可用于新发布。
- `r4-local-relink` 是本地验证版。**C++17** 入口和仅链接到本应用的调度兼容库复用固定 SHA-256 的 r4 Framework。脚本先校验原始 ZIP，再重链主程序和通用 Helper，重新做本机 ad hoc 签名。没有完整重编 Chromium，未获 Apple 公证，也没有对应的公开签名更新清单。内核信息会额外显示「本地重链验证版」。Gecko 和独立 QA 保持不变。

## 复测

以下命令在项目根目录执行。OUTPUT 必须指向不存在的新目录，ARCHIVE 为原始 r4 内核 ZIP。脚本会校验固定摘要。测试创建临时资料和回环测试站，不使用真实账号，测试钥匙串参数不会进入管理器发布版。普通窗口用例需要已登录的 macOS 图形会话。

```bash
bash Kernel/Chromium/LocalBuild/relink.sh "$ARCHIVE" "$OUTPUT"
APP="$OUTPUT/IsletChromium.app"
python3 -B Kernel/Chromium/smoke.py "$APP"
python3 -B Kernel/Chromium/smoke.py "$APP" --managed-exit
python3 -B Tests/chromium_shutdown.py "$APP" --rounds 3
```

在独立项目副本的 dist 下放置候选 Chromium、常规 Gecko、Gecko-QA 和原始 KernelChannel 后，可单独运行管理器专项或完整验收。签名安装用例会测试旧版的真实安装与回退。验证候选双内核包时省略更新目录，避免把旧版清单当作当前候选的发布证明。

```bash
bash scripts/build.sh test --shutdown
ISLET_VERIFY_FEED=1 bash scripts/build.sh test > manager.log
swift test
bash scripts/build.sh
ISLET_INCLUDE_CHROMIUM=1 python3 -B scripts/archive.py
python3 -B Tests/verify_package.py dist/Islet-Dual-macOS-arm64.zip manager.log
```

专项使用五条路径，包括 CLI、管理器常规退出、macOS 应用退出、系统会话结束信号和普通窗口连续导航。每条路径都用相同目录写入并重开。连续导航用例经过 12 个文档，验证 96 条脚本 Cookie 和 1 条反复更新的 HttpOnly Cookie。其他用例核对服务器、脚本、会话 Cookie 和 localStorage。测试结果只覆盖这些合成场景。
