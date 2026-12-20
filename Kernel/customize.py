"""给 162.0.1 的官方源码应用可复核的 Gecko 隐私默认值和独立产品名称。"""
from pathlib import Path
import sys

root = Path(sys.argv[1])
if (root / "browser/config/version.txt").read_text().strip() != "162.0.1":
    raise RuntimeError("请先核对 Mozilla 版本与保护目标，再适配新的源码。")
pending = {}


def replace(path, old, new, count=1):
    # 拒绝不匹配的上游结构。先完成全部匹配再写盘，避免静默生成只有部分防护的包。
    file = root / path
    source = pending[file] if file in pending else file.read_text()
    if source.count(old) == 0 and source.count(new) == count:
        return
    if source.count(old) != count:
        raise RuntimeError(f"源码与预期不符 {file} {old!r}")
    pending[file] = source.replace(old, new)


# 进入 Gecko 构建的静态首选项生成阶段，默认值在创建用户目录之前就已确定。
# 采用 Mozilla 原生隐私能力，保持同一引擎内页面和 Worker 的策略来源一致。
prefs = "modules/libpref/init/StaticPrefList.yaml"
for name, typ, old, new in [
    ("privacy.fingerprintingProtection", "RelaxedAtomicBool", "false", "true"),
    ("webgl.enable-debug-renderer-info", "RelaxedAtomicBool", "true", "false"),
    ("dom.maxHardwareConcurrency", "RelaxedAtomicUint32", "128", "8"),
]:
    prefix = f"- name: {name}\n  type: {typ}\n  value: "
    replace(prefs, prefix + old + "\n", prefix + new + "\n")

# RFPTargetsDefault.inc 是构建时的输入文件，保留上游原有画布保护，并启用音频、
# 图形和第三方画布访问限制。不设置全局 RFP，避免覆盖用户选定的语言和时区。
targets = "toolkit/components/resistfingerprinting/RFPTargetsDefault.inc"
head = "DESKTOP_DEFAULT(CanvasRandomization)\n"
features = "".join(f"DESKTOP_DEFAULT({name})\n" for name in [
    "AudioSampleRate", "AudioContext", "WebGLRenderCapability", "WebGLRenderInfo",
    "CanvasExtractionFromThirdPartiesIsBlocked", "MediaDevices", "DeviceSensors",
])
if head + features not in (root / targets).read_text():
    replace(targets, head, head + features)
# 在 162 的 GetImageData 实现中，只有完整的 CanvasRandomization 路径
# 处理直接像素回读。保留它并移除优先级更高的快速路径，避免两者同时启用。
replace(targets, features + "DESKTOP_DEFAULT(EfficientCanvasRandomization)\n",
        features + "// IsletGecko uses CanvasRandomization for 2D readback.\n")

# 常规版仅控制接口可用性，原有 Web Audio 总开关仍优先。Window 的绑定在
# 主线程初始化，读取独立资料目录的偏好即可，不修改已渲染的音频或播放器。
replace("dom/webidl/OfflineAudioContext.webidl",
        ' Exposed=Window]\ninterface OfflineAudioContext',
        ' Func="mozilla::dom::AudioContext::IsletOfflineEnabled",\n Exposed=Window]\ninterface OfflineAudioContext')
replace("dom/media/webaudio/AudioContext.h",
        "  typedef uint64_t AudioContextId;\n\n  NS_DECL_ISUPPORTS_INHERITED",
        "  typedef uint64_t AudioContextId;\n"
        "  static bool IsletOfflineEnabled(JSContext*, JSObject*);\n\n"
        "  NS_DECL_ISUPPORTS_INHERITED")
anchor = ("/* static */\nalready_AddRefed<AudioContext> AudioContext::Constructor(\n"
          "    const GlobalObject& aGlobal, const AudioContextOptions& aOptions,")
# 新代码包含原定位行，显式检查标记，重复构建不能生成第二份函数体。
cpp = "dom/media/webaudio/AudioContext.cpp"
if "bool AudioContext::IsletOfflineEnabled(" not in (root / cpp).read_text():
    replace(cpp, anchor,
            "// Window-only binding. Leave real-time playback and the master Web Audio pref intact.\n"
            "/* static */ bool AudioContext::IsletOfflineEnabled(JSContext*, JSObject*) {\n"
            "  MOZ_ASSERT(NS_IsMainThread());\n"
            '  return !Preferences::GetBool("islet.privacy.blockOfflineAudio", false);\n'
            "}\n\n" + anchor)

# 使用 unofficial 资源，隔离应用名、macOS 标识与自动更新渠道。
brand = "browser/branding/unofficial/"
replace(brand+"configure.sh", "MOZ_APP_DISPLAYNAME=Nightly", "MOZ_APP_DISPLAYNAME=IsletGecko")
replace(brand+"configure.sh", "MOZ_MACBUNDLE_ID=nightlyunofficial", "MOZ_MACBUNDLE_ID=isletgecko")
for key in ["shorter", "short", "shortcut", "full"]:
    prefix = f"-brand-{key}-name = "
    replace(brand+"locales/en-US/brand.ftl", prefix+"Nightly", prefix+"IsletGecko")
replace(brand+"locales/en-US/brand.ftl", "-brand-product-name = Firefox", "-brand-product-name = IsletGecko")
replace(brand+"locales/en-US/brand.properties", "=Nightly", "=IsletGecko", 3)
# 新 Xcode 不再打印 LD_PRINT_OPTIONS 的旧提示。只在 Darwin 上再用 -v
# 验证 Apple 链接器标识，避免把普通的编译失败误判为成功。
replace("build/moz.configure/toolchain.configure",
        'if retcode == 1 and "Logging ld64 options" in stderr:',
        '''if retcode == 1 and ("Logging ld64 options" in stderr or (
                target.kernel == "Darwin" and "ld: unknown options: --version" in stderr
                and "PROGRAM:ld PROJECT:ld-" in get_cmd_output(
                    *(cmd_base + linker_flag + ["-Wl,-v"] + toolchain_flags), env=env)[2]
            )):''')
for file, data in pending.items():
    file.write_text(data)
    print(file.relative_to(root))
