import Foundation
import Darwin

// Firefox 的指纹防护由 Gecko 实现。只在 Islet 创建的独立目录里设置浏览器偏好，
// 不安装扩展、修改系统 Firefox 或向访问的网页注入脚本。
struct FirefoxPrivacy: Codable, Equatable {
    enum CPU: Int, Codable { case tiered = 8, four = 4, two = 2 }
    enum Graphics: String, Codable { case limited, disabled }
    enum SampleRate: Int, Codable { case standard = 44100, video = 48000 }
    // 旧环境没有采样率字段。用可选值保留解码兼容，统一从此处生成界面值、偏好和检测预期。
    var sampleRate: SampleRate?
    var effectiveRate: SampleRate {
        get { sampleRate ?? .standard }
        set { sampleRate = newValue }
    }
    var guardCanvas = false
    var blockAudio = false
    // 可选值让 0.6 的资料库继续按原设置打开。只有新编译的常规 IsletGecko
    // 识别此偏好；始终显式写回 false，使取消勾选后旧目录也能恢复。
    var blockOffline: Bool?
    var graphics = Graphics.limited
    var cpu = CPU.tiered
    var blockRTC = false
    var blockNotifications = false
    // 使用可选字段兼容 0.4 的环境文件。首次打开旧配置时不会自动关闭更多接口。
    var blockGPU: Bool?
    var blockLocation: Bool?
    var blockMedia: Bool?
    // 分开控制手柄和媒体输出，用户可以只关闭设备入口，继续使用正常音视频播放。
    // 旧版 JSON 缺少这两项时维持原有行为。
    var blockGamepads: Bool?
    var blockAudioOutput: Bool?
    var mediaDisabled: Bool { blockMedia == true }
    func rtcDisabled(proxied:Bool) -> Bool {
        // Gecko 的 HasUserMediaSupport 以“媒体设备或 WebRTC 任一开启”为条件。
        // 统一实际状态供界面、写入偏好和检测页使用，避免关掉媒体开关后仍可枚举。
        blockRTC || proxied || mediaDisabled
    }

    static let strict = FirefoxPrivacy(guardCanvas:true,blockAudio:true,graphics:.disabled,
                                       cpu:.two,blockRTC:true,blockNotifications:true,
                                       blockGPU:true,blockLocation:true,blockMedia:true,
                                       blockGamepads:true,blockAudioOutput:true)
    func preferences(profile:Profile, port:Int32?) -> [String:Any] {
        // 仅启用 Firefox 自带的 FPP，不启用会强制 UTC 的全局 RFP。
        // 保留默认图形保护，再按选择限制主动读取。禁用 Web Audio 时两个音频上下文一起关闭。
        // 162 的快速路径主要处理图片编码，2D 的 getImageData 走完整像素保护。
        // 只选择后者，确保导出与直接回读都经过浏览器自带的隐私处理。
        var targets = ["+CanvasRandomization","-EfficientCanvasRandomization","+AudioContext","+AudioSampleRate",
                       "+WebGLRenderInfo","+WebGLRenderCapability"]
        if guardCanvas {
            targets += ["+CanvasImageExtractionPrompt","+CanvasExtractionBeforeUserInputIsBlocked",
                        "+CanvasExtractionFromThirdPartiesIsBlocked"]
        }
        if cpu != .tiered {
            // Firefox 的默认分档会覆盖更低的并发上限。只有用户选择 2 或 4 时使用更低的原生上限。
            targets.append("-NavigatorHWConcurrencyTiered")
        }
        let language = profile.language.isEmpty
            ? Locale.preferredLanguages.joined(separator:", ")
            : profile.language + ", " + String(profile.language.prefix(while: { $0 != "-" }))
        // 启动前已校验输入。关闭设置时仍写回零值，覆盖 Gecko 持久化的旧偏好。
        let device = profile.activeDevice
        let memory = (try? device.validatedMiB()) ?? 0
        let fp = profile.fingerprint
        let theme = fp.theme == .system ? 2 : (fp.theme == .light ? 1 : 0)
        return [
            "privacy.fingerprintingProtection":true,
            "privacy.fingerprintingProtection.overrides":targets.joined(separator:","),
            "dom.webaudio.enabled":!blockAudio,
            "islet.privacy.blockOfflineAudio":profile.browser == .isletGecko && blockOffline == true,
            // cubeb 的强制采样率优先于原生指纹保护。显式写回 0 才能在切回
            // 44.1 kHz 时清除上次的覆盖，让 Gecko 的 AudioSampleRate 接管。
            "media.cubeb.force_sample_rate":!blockAudio && effectiveRate == .video ? 48000 : 0,
            "dom.maxHardwareConcurrency":cpu.rawValue,
            "webgl.disabled":graphics == .disabled,
            "webgl.enable-debug-renderer-info":!device.gpu.isEmpty,
            "webgl.islet.virtualModel":device.gpu,
            "dom.islet.memoryEnabled":memory > 0,
            "dom.islet.memoryMiB":memory,
            "dom.islet.noiseDBFS":device.noise.rawValue,
            "dom.webnotifications.enabled":!blockNotifications,
            "media.peerconnection.enabled":!rtcDisabled(proxied:port != nil),
            "media.navigator.enabled":!mediaDisabled,
            // 在 Gecko 的接口绑定层关闭定位，不改系统定位权限，也不给网页提供替代坐标。
            // 同一目录重开时 user.js 会合并进 prefs.js，故取消保护也须显式还原。
            "geo.enabled":blockLocation != true,
            "dom.gamepad.enabled":blockGamepads != true,
            "media.setsinkid.enabled":blockAudioOutput != true,
            "dom.webgpu.enabled":blockGPU != true,
            "intl.accept_languages":language,
            "layout.css.devPixelsPerPx":fp.scale.isEmpty ? "-1.0" : fp.scale,
            "layout.css.prefers-color-scheme.content-override":theme,
            // 每次启动均覆盖受管理项，避免断开代理后仍引用上一次的临时端口。
            "network.proxy.type":port == nil ? 5 : 1,
            "network.proxy.http":port == nil ? "" : "127.0.0.1",
            "network.proxy.http_port":Int(port ?? 0),
            "network.proxy.ssl":port == nil ? "" : "127.0.0.1",
            "network.proxy.ssl_port":Int(port ?? 0),
            "network.proxy.no_proxies_on":"",
            "network.proxy.failover_direct":false,
            "network.dns.disablePrefetch":true,
            "network.prefetch-next":false,
            "network.http.http3.enable":port == nil,
            "browser.startup.homepage_override.mstone":"ignore",
            "browser.startup.page":0,
            "browser.shell.checkDefaultBrowser":false,
            "browser.aboutwelcome.enabled":false,
            "datareporting.policy.dataSubmissionEnabled":false
        ]
    }

    static func ensureUnlocked(_ directory: URL) throws {
        // macOS 上 Firefox 在 .parentlock 使用 POSIX 记录锁。只查询冲突，
        // 不删除锁文件，也不因上次退出留下零字节文件就永久拒绝重开。
        let path = directory.appendingPathComponent(".parentlock").path
        let fd = Darwin.open(path,O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            guard errno == ENOENT else { throw Problem("无法检查 Firefox 资料目录。") }
            return
        }
        defer { close(fd) }
        var request = flock()
        request.l_type = Int16(F_WRLCK)
        request.l_whence = Int16(SEEK_SET)
        guard fcntl(fd,F_GETLK,&request) == 0, request.l_type == F_UNLCK else {
            throw Problem("Firefox 仍在使用这个环境，请先退出对应浏览器。")
        }
    }

    static func prepare(_ directory: URL, values:[String:Any]) throws {
        try ensureUnlocked(directory)
        let target = directory.appendingPathComponent("user.js")
        let header = "// Islet managed preferences v1\n"
        if FileManager.default.fileExists(atPath:target.path) {
            let attributes = try FileManager.default.attributesOfItem(atPath:target.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let old = try? String(contentsOf:target,encoding:.utf8), old.hasPrefix(header) else {
                throw Problem("发现非 Islet 管理的 Firefox user.js，已取消启动。")
            }
        }
        // Firefox 的偏好文件有自己的字符串转义规则。使用 JSON 编码固定键与标量，
        // 不拼接用户文本或代理凭据。写入失败不能继续启动到旧端口。
        func literal(_ value:Any) throws -> String {
            let data = try JSONSerialization.data(withJSONObject:value,options:[.fragmentsAllowed,.withoutEscapingSlashes])
            return String(decoding:data,as:UTF8.self)
        }
        var output = header
        for key in values.keys.sorted() {
            output += "user_pref(\(try literal(key)), \(try literal(values[key]!)));\n"
        }
        try Data(output.utf8).write(to:target,options:.atomic)
    }
}

extension Profile {
    var firefoxPrivacy: FirefoxPrivacy {
        get { gecko ?? FirefoxPrivacy() }
        set { gecko = newValue }
    }
}
