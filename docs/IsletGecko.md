# IsletGecko 本地开发版

[双内核的来源、修订和成品核验](内核来源与更新.md) · [安装与升级](版本与部署.md)

在 Apple Silicon Mac 上使用 Islet 0.9.3 或 0.10.0 开发版时，把 `IsletGecko.app` 和 `Islet.app` 放在同一目录。打开管理器，选择「新建环境 → 浏览器 → IsletGecko」。也可复制已有环境的配置再改浏览器。旧环境的数据目录继续使用原来的浏览器。

**这是开发构建，未公证。** 内核自身不执行更新。可在管理器的「内核管理」选择已签名的更新来源，启用自动更新或手动回退。不建议用来处理敏感业务。版本固定为 162.0.1，升级需要维护者重新选定上游源码、复核定制内容、构建和验收。使用英文浏览器界面。地区设置作用于网页语言和浏览器进程时区。管理器只在用户选择自动匹配且绑定代理后才查询出口地区。

## 自定义范围

0.7.0 新增「隐私保护 → 单独禁用离线音频」。常规版在 WebIDL 初始化时同时检查 Web Audio 总开关和独立环境的离线接口偏好，禁用后网页无法创建 OfflineAudioContext，实时 AudioContext 仍可用。此项默认关闭。要恢复，取消勾选并重启该环境。请使用与管理器同包的常规内核，旧版不会识别这项偏好。

- [Mozilla 162.0.1 源码](https://archive.mozilla.org/pub/firefox/releases/162.0.1/source/firefox-162.0.1.source.tar.xz)经 [SHA-512](https://archive.mozilla.org/pub/firefox/releases/162.0.1/SHA512SUMS) 校验。浏览器基于 Gecko 和 SpiderMonkey，采用 unofficial 品牌资源和独立应用名。上游许可见内核的 `about:license`。
- `Kernel/customize.py` 调整静态首选项、原生指纹防护目标、品牌文本和 Darwin 链接器识别。浏览器与管理器相互独立。管理器用 Swift 写入各环境的偏好文件，定制脚本修改 Gecko 的 WebIDL 和 AudioContext 源码，沿用上游 C++20 和 Rust 工具链。
- 静态默认值启用浏览器指纹保护，关闭 WebGL 调试渲染器信息，限制 CPU 并发报告上限。桌面保护目标包含完整 Canvas 回读保护、第三方画布读取限制、Web Audio、WebGL、媒体设备和传感器保护。保护效果受网站权限和上游兼容性例外影响。
- 「基础」使用原生 Canvas 像素保护。实时音频默认采样率可选 44.1 或 48 kHz。网页自行给构造函数传入采样率、离线渲染和物理设备采样率不在该设置范围内。「严格」额外限制用户交互前的画布读取，禁用实时与离线 Web Audio、WebGL 两版、WebGPU、网页定位、媒体设备、屏幕共享、WebRTC 和网页通知。
- 并发报告有最多 2、4、8 三档。默认不提供 `navigator.deviceMemory`。常规版使用 `Kernel/gecko-device.patch` 让 WebGL 1、2 和 WebGPU 的 description 使用同一个环境型号，通过共享的 `Kernel/IsletGPU.h` 自动匹配 WebGPU 厂商、架构及设备 ID，并加入安全上下文内存报告和离线渲染加噪。通过 `Kernel/gecko-region.patch` 在授权后提供可选的出口 IP 估算定位。设备访问限制和像素读回变化都不构成匿名保证。

## 从源码复现

使用 Xcode、Homebrew LLVM 22、GNU make、Python 3、Rust 和 Cargo。参阅 [Mozilla macOS 构建说明](https://firefox-source-docs.mozilla.org/setup/macos_build.html) 和 [mozconfig](https://firefox-source-docs.mozilla.org/build/buildsystem/mozconfigs.html)。本机构建使用 Xcode 27.3 SDK、LLVM 22.1.8、WASI SDK 34 和 cbindgen 0.29.4。准备脚本校验源码和 WASI SDK，独立安装构建用 cbindgen。默认将源码树放在系统临时目录，路径记录在 `.build/gecko-dir`。需要长期保留时，首次准备前将 `ISLET_GECKO_ROOT` 指向不含空格的全新专用绝对路径。

从项目根目录运行下列命令。也可将应用内 `Contents/Resources/IsletSource` 的脚本和 mozconfig 放到新目录的 `Kernel/`，本文放到 `docs/`，执行前三步复现内核。

```sh
./Kernel/prepare.sh
./Kernel/compile.sh
./Kernel/package.sh
python3 Tests/kernel_smoke.py "$PWD/dist/IsletGecko.app/Contents/MacOS/firefox"
./scripts/build.sh test
./scripts/build.sh
```

首次完整编译耗时较长。默认 8 个并行作业，可通过 `ISLET_JOBS` 调整。再次执行编译可复用对象目录。构建和打包日志位于构建根目录中的 `build.log` 与 `package.log`。开发版关闭优化、调试符号、更新器、崩溃上报和 EME，并保留 WASI 沙箱。受 DRM 保护的内容可能无法播放。

## 验收边界

1. `Tests/kernel_smoke.py` 的默认组在新目录启动成品，不注入管理器的指纹防护目标。之后用另一个临时目录验证严格、恢复、再次严格三次启动。只在回环地址接收结果，不采集图像或音频样本。
2. `./scripts/build.sh test` 在检测到成品时增加 IsletGecko 真实浏览器测试，通过本地模拟代理核对网页首选语言、时区、CPU、设备内存、Canvas、WebGL 和音频采样率。测试不依赖用户的订阅或登录状态。
3. 在项目根目录运行 `python3 scripts/archive.py` 可生成含管理器、浏览器、说明及源码的 ZIP。
4. 上述测试无法覆盖所有站点兼容性、长时间运行和跨版本更新。检测页把未知值单独标注，不能根据 WebGL 创建失败断言调试扩展保护成功。
