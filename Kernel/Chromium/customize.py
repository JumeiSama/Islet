"""在固定提交上应用 IsletChromium 的品牌、浏览设置和 macOS 退出修复。"""
from pathlib import Path
import subprocess
import sys

revision = '9f4260e1b9001cba8c27c9cc0a382a37884d1e24'
src = Path(sys.argv[1]).resolve()
if subprocess.check_output(['git','rev-parse','HEAD'],cwd=src,text=True).strip() != revision:
    raise SystemExit('Chromium 版本不匹配，请先复核上游 API。')
changes = {}
def edit(path, old, new):
    # 先校验每个目标的唯一锚点，再写盘。重复执行不会添加第二份声明。
    file = src / path
    data = changes.get(file, file.read_text())
    if data.count(new) == 1:
        return
    if data.count(old) != 1:
        raise SystemExit(f'源码结构变化，未修改 {path}')
    changes[file] = data.replace(old, new)

brand = 'chrome/app/theme/chromium/BRANDING'
for key in ['PRODUCT_FULLNAME', 'PRODUCT_SHORTNAME','PRODUCT_INSTALLER_FULLNAME','PRODUCT_INSTALLER_SHORTNAME']:
    edit(brand, key+'=Chromium', key+'=IsletChromium')
edit(brand,'MAC_BUNDLE_ID=org.chromium.Chromium','MAC_BUNDLE_ID=local.islet.chromium')
# 上游采用 C++20。只改 macOS 线程进入系统调度队列时的请求等级，保留
# TaskTracker、网络服务写回和 watchdog 的原有判断。先在所有补丁的锚点
# 验证通过后一起写盘，避免上游代码移动时生成只有一半修复的应用。
policy = src / 'base/threading/islet_shutdown_qos.h'
header_text = Path(__file__).with_name('ShutdownQoS.h').read_text()
if not policy.exists() or policy.read_text() != header_text:
    changes[policy] = header_text
apple = 'base/threading/platform_thread_apple.mm'
edit(apple, '#include "base/threading/thread_id_name_manager.h"', '''#include "base/threading/thread_id_name_manager.h"
#if BUILDFLAG(IS_MAC)
#include "base/threading/islet_shutdown_qos.h"
#endif''')
edit(apple, '    pthread_set_qos_class_self_np(*qos_class, 0);', '''#if BUILDFLAG(IS_MAC)
    *qos_class = islet::WorkerQoS(*qos_class, getprogname());
#endif
    pthread_set_qos_class_self_np(*qos_class, 0);''')
main = 'chrome/app/chrome_main.cc'
edit(main, '#include "chrome/app/chrome_main_mac.h"', '''#include "chrome/app/chrome_main_mac.h"
#include "base/threading/islet_shutdown_qos.h"''')
edit(main, '  SetUpBundleOverrides();', '''  SetUpBundleOverrides();
  // A suppressed renderer can otherwise outlive the profile and hold stdio.
  if (!command_line->HasSwitch(switches::kProcessType) &&
      !command_line->HasSwitch(switches::kDisableRendererBackgrounding) &&
      islet::BackgroundQueueStalled()) {
    command_line->AppendSwitch(switches::kDisableRendererBackgrounding);
  }''')
# 与系统 Chromium 使用不同的钥匙串项目，避免新应用请求现有浏览器的凭据。
# 保留上游的随机密钥生成、加密和系统权限校验。名称固定，升级时不要随版本改名。
keychain = 'components/os_crypt/common/keychain_password_mac.mm'
edit(keychain, 'const char kDefaultServiceName[] = "Chromium Safe Storage";',
     'const char kDefaultServiceName[] = "IsletChromium Safe Storage";')
edit(keychain, 'const char kDefaultAccountName[] = "Chromium";',
     'const char kDefaultAccountName[] = "IsletChromium";')
blink = 'third_party/blink/renderer/'
flags = blink + 'platform/runtime_enabled_features.json5'
# 默认不变。使用 Blink 自带的绑定生成器来控制暴露范围，不产生虚构的硬件数值，
# 不拦截网页脚本，也不改变任何已经完成的音频计算。
anchor = '    {\n      // When enabled, cross-context access from an isolated world'
features = ''.join('    {\n      name: "Islet'+name+'",\n      status: "stable",\n    },\n'
                   for name in ['DeviceMemory','OfflineAudio','RendererInfo'])
edit(flags,anchor,features+anchor)
edit(blink+'core/frame/navigator_device_memory.idl',
     '[MeasureAs=NavigatorDeviceMemory,SecureContext]',
     '[MeasureAs=NavigatorDeviceMemory, RuntimeEnabled=IsletDeviceMemory, SecureContext]')
edit(blink+'modules/webaudio/offline_audio_context.idl',
     '    Exposed=Window\n] interface OfflineAudioContext',
     '    Exposed=Window,\n    RuntimeEnabled=IsletOfflineAudio\n] interface OfflineAudioContext')
gl = blink + 'modules/webgl/webgl_debug_renderer_info.cc'
edit(gl, '\nnamespace blink {', '\n#include "third_party/blink/renderer/platform/runtime_enabled_features.h"\n\nnamespace blink {')
edit(gl, '  return true;', '''  // Disable only the debug extension. Normal WebGL rendering stays available.
  return RuntimeEnabledFeatures::IsletRendererInfoEnabled();''')
# JS 属性和 HTTP Client Hints 由不同进程提供。只关 Navigator 的属性仍会让
# Accept-CH 网站从主文档及图片等后续请求取得容量，故两处同时停发，保留其他协商结果。
hints = 'content/browser/client_hints/client_hints.cc'
edit(hints, '  blink::ApproximatedDeviceMemory::Initialize();', '''  if (base::CommandLine::ForCurrentProcess()->HasSwitch(
          "islet-block-memory-hints")) {
    return;
  }
  blink::ApproximatedDeviceMemory::Initialize();''')
fetch = blink + 'core/loader/frame_fetch_context.cc'
for hint in ['kDeviceMemory_DEPRECATED', 'kDeviceMemory']:
    old = f'''  if (ShouldSendClientHint(*policy, resource_origin,
                           WebClientHintsType::{hint},
                           hints_preferences)) {{'''
    edit(fetch, old, f'''  if (RuntimeEnabledFeatures::IsletDeviceMemoryEnabled() &&
      ShouldSendClientHint(*policy, resource_origin,
                           WebClientHintsType::{hint},
                           hints_preferences)) {{''')

# 在权限查询和实际定位请求共用的浏览器进程入口拒绝定位。旧的站点授权保留在
# 原资料目录，关掉此开关重启后仍按系统和网站权限处理。相机、录音等权限不受影响。
permission = 'components/permissions/permission_context_base.cc'
edit(permission, '#include "base/functional/bind.h"', '''#include "base/command_line.h"
#include "base/functional/bind.h"''')
anchor = '  if (!IsPermissionAvailableToOrigins(requesting_origin, embedding_origin)) {'
edit(permission, anchor, '''  if (content_settings_type_ == content_settings::GeolocationContentSettingsType() &&
      base::CommandLine::ForCurrentProcess()->HasSwitch("islet-block-geolocation")) {
    return content::PermissionResult(
        PermissionStatus::DENIED, content::PermissionStatusSource::UNSPECIFIED);
  }

''' + anchor)


# 在固定的 macOS 构建上显式传递三个参数，避免将任意管理器参数透传到沙箱。
process = 'content/browser/renderer_host/render_process_host_impl.cc'
edit(process, '  static const char* const kSwitchNames[] = {', '''  static const char* const kSwitchNames[] = {
      "islet-virtual-gpu",
      "islet-virtual-memory-mib",
      "islet-offline-noise-dbfs",''')

# 使用 Chromium 原有的设备内存抽象。容量仅用于 Web API 报告，不影响
# 系统资源探测及分配器。未设置或越界时完全保留上游的分档计算。
memory = 'third_party/blink/common/device_memory/approximated_device_memory.cc'
edit(memory, '#include "base/byte_size.h"', '''#include "base/byte_size.h"
#include "base/command_line.h"
#include "base/strings/string_number_conversions.h"''')
edit(memory, '  return approximated_device_memory_gb_;', '''  static const unsigned virtual_mib = []() -> unsigned {
    unsigned mib = 0;
    const auto value = base::CommandLine::ForCurrentProcess()
                           ->GetSwitchValueASCII("islet-virtual-memory-mib");
    return base::StringToUint(value, &mib) && mib >= 256 && mib <= 1048576
               ? mib : 0u;
  }();
  return virtual_mib ? virtual_mib / 1024.0f : approximated_device_memory_gb_;''')

# 从 r2 的开发树增量构建时，只迁移两处完整匹配的旧表达式。
# 不覆盖开发者的其他修改。全新的上游源码和已应用的 r3 无需迁移。
webgl = blink+'modules/webgl/webgl_rendering_context_base.cc'
previous = 'String::FromUtf8("Islet Virtual / " + model)'
current = 'String::FromUtf8(model)'
gl_source = (src / webgl).read_text()
if gl_source.count(previous) == 2:
    changes[src / webgl] = gl_source.replace(previous, current)

# 用 UTF-8 读取环境型号。扩展未启用时保留浏览器原来的参数校验。
edit(webgl, '#include "base/bit_cast.h"', '''#include "base/bit_cast.h"
#include "base/command_line.h"''')
edit(webgl, '    case GL_RENDERER:\n      return WebGLAny(script_state, String("WebKit WebGL"));', '''    case GL_RENDERER: {
      const auto model = base::CommandLine::ForCurrentProcess()
                             ->GetSwitchValueNative("islet-virtual-gpu");
      if (!model.empty() && model.size() <= 240) {
        return WebGLAny(script_state, String::FromUtf8(model));
      }
      return WebGLAny(script_state, String("WebKit WebGL"));
    }''')
edit(webgl, '''      if (ExtensionEnabled(kWebGLDebugRendererInfoName)) {
        return WebGLAny(script_state,
                        String(ContextGL()->GetString(GL_RENDERER)));''', '''      if (ExtensionEnabled(kWebGLDebugRendererInfoName)) {
        const auto model = base::CommandLine::ForCurrentProcess()
                               ->GetSwitchValueNative("islet-virtual-gpu");
        if (!model.empty() && model.size() <= 240) {
          return WebGLAny(script_state, String::FromUtf8(model));
        }
        return WebGLAny(script_state,
                        String(ContextGL()->GetString(GL_RENDERER)));''')

# 在 Web 绑定使用的描述对象上设置名称。适配器与设备都构造此对象，
# 因而主线程与 Worker 遵循同一规则。Dawn 仍使用物理设备的能力和驱动。
webgpu = blink+'modules/webgpu/gpu_adapter_info.cc'
anchor = '#include "third_party/blink/renderer/modules/webgpu/gpu_memory_heap_info.h"'
edit(webgpu, anchor, '#include "base/command_line.h"\n'+anchor)
# r3 已经有完整的 description 逻辑。对其和全新检出使用相同的迁移步骤，
# 每次按内容比较公共头文件，以便修订型号表时只重编依赖的源文件。
header = src / (blink+'modules/webgpu/islet_gpu.h')
catalog = (Path(__file__).resolve().parents[1] / 'IsletGPU.h').read_text()
if not header.exists() or header.read_text() != catalog:
    changes[header] = catalog
edit(webgpu, anchor, anchor+'\n#include "third_party/blink/renderer/modules/webgpu/islet_gpu.h"')
r3 = '''      power_preference_(power_preference) {
  // 只在创建对象时转换一次，未指定型号则保留上游描述和隐私默认值。
  const auto model = base::CommandLine::ForCurrentProcess()
                         ->GetSwitchValueNative("islet-virtual-gpu");
  if (!model.empty() && model.size() <= 240) {
    description_ = String::FromUtf8(model);
  }
}'''
r4 = r3.replace('    description_ = String::FromUtf8(model);', '''    description_ = String::FromUtf8(model);
    // 未知型号不混用物理 GPU 的厂商和架构。未配置时保留全部原值。
    const auto match = islet_gpu::Lookup(model);
    vendor_ = String::FromUtf8(match.vendor);
    architecture_ = String::FromUtf8(match.architecture);
    device_ = String::FromUtf8(match.device);''')
old = r3 if r3 in (src / webgpu).read_text() else '      power_preference_(power_preference) {}'
edit(webgpu, old, r4)

audio = blink+'modules/webaudio/offline_audio_destination_handler.cc'
edit(audio, '#include <algorithm>', '''#include <algorithm>
#include <cmath>
#include <random>
#include "base/command_line.h"
#include "base/rand_util.h"
#include "base/strings/string_number_conversions.h"''')
edit(audio, '  while (frames_to_process_ > 0) {', '''  // 每个渲染任务只解析一次档位，恢复暂停后使用新随机序列。
  int db = 0;
  const auto level = base::CommandLine::ForCurrentProcess()
                         ->GetSwitchValueASCII("islet-offline-noise-dbfs");
  const bool enabled = base::StringToInt(level, &db) &&
                       (db == -72 || db == -54 || db == -36);
  const float peak = enabled ? std::sqrt(3.0f) * std::pow(10.0f, db / 20.0f) : 0;
  std::minstd_rand generator(enabled ? static_cast<uint32_t>(base::RandUint64()) : 1u);
  std::uniform_real_distribution<float> noise(-peak, peak);
  while (frames_to_process_ > 0) {''')
edit(audio, '      shared_render_target_->channels()[channel_index]', '''      // 在独立离线总线复制到最终 AudioBuffer 前叠加，保留上游信号，
      // 不修改实时播放线程。只遍历当前块有效部分，末尾不要求 128 帧对齐。
      if (enabled) {
        auto samples = render_bus_->Channel(channel_index)
                           ->MutableSpan().first(frames_available_to_copy);
        for (float& sample : samples) {
          sample += noise(generator);
        }
      }
      shared_render_target_->channels()[channel_index]''')


# 浏览器仍在 GeolocationServiceImpl 审核网站权限。通过系统原有的定位
# 上下文提供本次启动的粗粒度中心，不打开真实传感器，也不触碰授权记录。
location = 'services/device/geolocation/geolocation_context.cc'
edit(location, '#include "base/memory/ptr_util.h"', '''#include "base/environment.h"
#include "base/memory/ptr_util.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/string_split.h"
#include "base/time/time.h"
#include "services/device/public/mojom/geoposition.mojom.h"''')
edit(location, 'GeolocationContext::GeolocationContext() = default;', '''GeolocationContext::GeolocationContext() {
  const auto value = base::Environment().GetVar("ISLET_COARSE_LOCATION");
  if (!value) {
    return;
  }
  const auto pair = base::SplitStringOnce(*value, ',');
  int lat = 0;
  int lon = 0;
  if (!pair || !base::StringToInt(pair->first, &lat) ||
      !base::StringToInt(pair->second, &lon) || lat < -900 || lat > 900 ||
      lon < -1800 || lon > 1800) {
    geoposition_override_ = mojom::GeopositionResult::NewError(
        mojom::GeopositionError::New(
            mojom::GeopositionErrorCode::kPositionUnavailable, "", ""));
    return;
  }
  auto position = mojom::Geoposition::New();
  position->latitude = lat / 10.0;
  position->longitude = lon / 10.0;
  position->is_precise = false;
  position->accuracy = 50000.0;
  position->timestamp = base::Time::Now();
  geoposition_override_ = mojom::GeopositionResult::NewPosition(std::move(position));
}''')

for file, data in changes.items():
    file.write_text(data)
    print(file.relative_to(src))
