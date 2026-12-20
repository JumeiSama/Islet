"""在固定版本 Chromium 源码上增加三个接口权限，并独立命名 macOS 应用。"""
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
for file, data in changes.items():
    file.write_text(data)
    print(file.relative_to(src))
