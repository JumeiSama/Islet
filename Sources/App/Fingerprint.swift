import Foundation

// 只把已知且可解释的浏览器设置映射到启动参数。界面、启动器和本地检查页共享这份清单，
// 添加一个权限时无需让用户填写 Chromium 参数，也不会把订阅里的任意内容变成开关。
enum Protection: String, CaseIterable, Codable {
    case canvas, webgl, fonts, pressure, peripherals, xr, capture, notifications, prompts, rtc
    case casting, audioOutput, eyeDropper, sharing

    // Blink 只解析一次同名参数，必须把所有运行时特性合并到同一项。
    var blinkFeatures: [String] {
        switch self {
        case .fonts: return ["FontAccess"]
        case .pressure: return ["ComputePressure"]
        case .peripherals: return ["WebBluetooth","WebHID","WebUSB","Serial"]
        case .xr: return ["WebXR"]
        case .capture: return ["GetDisplayMedia"]
        // 投屏有两条独立入口，普通媒体元素的 remote 与 navigator.presentation
        // 都关闭后才算通过。AudioOutputDevices 只覆盖媒体元素，不影响 Web Audio。
        case .casting: return ["Presentation","RemotePlayback"]
        case .audioOutput: return ["AudioOutputDevices"]
        case .eyeDropper: return ["EyeDropperAPI"]
        case .sharing: return ["WebShare"]
        default: return []
        }
    }
    var verifiable: Bool {
        // 不发权限请求、不建立网络连接。仅看到 WebRTC 对象不能推断其网络策略。
        self != .rtc && self != .prompts
    }

    // 默认不封锁任何新接口。常用组合保留地图、图像编辑、会议及屏幕共享功能。
    static let basic: Set<Protection> = [.fonts, .peripherals, .xr, .pressure, .rtc]
    static let strict = Set(Protection.allCases)
}

struct Fingerprint: Codable, Equatable {
    enum Theme: String, Codable { case system, light, dark }
    static let scales = ["1", "1.25", "1.5", "1.75", "2", "2.5", "3"]
    var scale = ""
    var theme = Theme.system
    var userAgent = ""
    var blocked = Set<Protection>()
    var disableWebGL2: Bool?
    // 三项均为独立的接口开关。只在自编译的 Chromium 上请求，其他 Chromium
    // 不识别 Islet 的 Blink 特性，不能将它们标成受保护。
    var blockDebugRenderer: Bool?
    var blockDeviceMemory: Bool?
    var blockOfflineAudio: Bool?
    // 独立于禁止弹窗。前者只影响定位，且应覆盖已获授权的网站，后者仍适用于其他权限。
    var blockLocation: Bool?
    var blockWebGPU: Bool?

    func checkCapabilities(of binary: URL) throws {
        guard blockLocation == true || blockDeviceMemory == true else { return }
        // 旧版内核会忽略新增开关。只有本次实际选中的内核提供相应能力时才允许启动，
        // 包括跟随更新、固定到旧版以及手工回退的情况。资源随后与整个应用一起签名。
        guard Self.hasPrivacyRevision2(binary) else {
            throw Problem("选中的 IsletChromium 不支持完整内存保护或独立定位限制。请在基本信息中选择新版随包内核。")
        }
    }
    static func hasPrivacyRevision2(_ binary: URL?) -> Bool {
        guard let binary else { return false }
        let marker = binary.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/IsletPrivacyRevision")
        return (try? Data(contentsOf:marker)) == Data("2".utf8)
    }

    func validate() throws {
        guard scale.isEmpty || Self.scales.contains(scale) else { throw Problem("请选择列表中的像素比。") }
        // UA 同时是 HTTP 请求头。仅接受单行可打印 ASCII，禁止换行、NUL 与制表符。
        guard userAgent.utf8.count <= 512, userAgent.utf8.allSatisfy({ (32...126).contains($0) }),
              userAgent == userAgent.trimmed else {
            throw Problem("User-Agent 仅支持单行可打印英文字符，最多 512 字节，首尾不能有空格。")
        }
    }

    func arguments(proxied: Bool, custom:Bool = false) -> [String] {
        var result = [String]()
        if !scale.isEmpty { result.append("--force-device-scale-factor=\(scale)") }
        if !userAgent.isEmpty { result.append("--user-agent=\(userAgent)") }
        // 同名启动参数仅最后一项有效，合并主题和显卡适配器设置以免覆盖。
        var settings = [String]()
        if theme != .system { settings.append("preferredColorScheme=\(theme == .dark ? 0 : 1)") }
        if custom && blockWebGPU == true { settings.append("webGPUEnabled=false") }
        if !settings.isEmpty { result.append("--blink-settings=" + settings.joined(separator:",")) }
        if blocked.contains(.canvas) { result.append("--disable-reading-from-canvas") }
        if blocked.contains(.webgl) { result.append("--disable-webgl") }
        else if disableWebGL2 == true { result.append("--disable-webgl2") }
        if blocked.contains(.notifications) { result.append("--disable-notifications") }
        // Chromium 在权限管理器拒绝新请求，已授权站点不走这一分支。它仍会暴露
        // geolocation，而且 Permissions.query 可能返回 prompt，不能声称 geo=off。
        if blocked.contains(.prompts) { result.append("--deny-permission-prompts") }
        if proxied || blocked.contains(.rtc) {
            // 绑定代理时保留旧版的约束，用户关闭额外保护也不会削弱原有策略。
            result.append("--force-webrtc-ip-handling-policy=disable_non_proxied_udp")
        }
        var features = Protection.allCases.filter(blocked.contains).flatMap(\.blinkFeatures)
        if custom {
            if blockDebugRenderer == true { features.append("IsletRendererInfo") }
            if blockDeviceMemory == true {
                features.append("IsletDeviceMemory")
                result.append("--islet-block-memory-hints")
            }
            if blockLocation == true { result.append("--islet-block-geolocation") }
            if blockOfflineAudio == true { features.append("IsletOfflineAudio") }
        }
        if !features.isEmpty { result.append("--disable-blink-features=" + features.joined(separator:",")) }
        return result
    }
}

// 配置只保存原始型号。切换环境时重新解析，避免缓存的旧厂商或旧设备 ID 串入新环境。
struct GPUIdentity {
    let vendor: String
    let architecture: String
    let device: String
    let representative: Bool

    init(_ model: String) {
        let match = model.withCString { ISMatchGPU($0) }
        vendor = String(cString:match.vendor)
        architecture = String(cString:match.architecture)
        device = String(cString:match.device)
        representative = match.representative
    }

    var summary: String {
        if vendor.isEmpty { return "未收录该型号，厂商、架构和设备 ID 留空" }
        let id = device.isEmpty ? "无统一 PCI ID" : device + (representative ? "（参考 ID）" : "")
        return [vendor, architecture, id].joined(separator:" · ")
    }
}

extension Profile {
    // 普通浏览只读取 virtualDevice。禁用接口和设置数值发生冲突时让用户
    // 明确选择，不能悄悄解除既有保护，也不能让填好的值静默失效。
    var activeDevice: KernelSettings {
        KernelFeed.browsers.contains(browser) ? browsingDevice.normalized : KernelSettings()
    }
    func validateBrowsingDevice() throws {
        _ = try virtualDevice?.normalized.validatedMiB()
        let device = activeDevice
        let glOff = browser.isGecko ? firefoxPrivacy.graphics == .disabled :
            (fingerprint.blocked.contains(.webgl) || fingerprint.blockDebugRenderer == true)
        let audioOff = browser.isGecko ? (firefoxPrivacy.blockAudio || firefoxPrivacy.blockOffline == true) :
            fingerprint.blockOfflineAudio == true
        if !device.gpu.isEmpty && glOff {
            throw Problem("请在「隐私保护」中允许 WebGL 和调试信息，或清空 GPU 型号。")
        }
        if !device.memory.isEmpty && browser == .isletChromium && fingerprint.blockDeviceMemory == true {
            throw Problem("请取消禁用设备内存，或清空内存容量。")
        }
        if device.noise != .off && audioOff {
            throw Problem("请在「隐私保护」中允许离线音频，或关闭加噪。")
        }
    }
    // 内核能力随应用签名。上游版本号相同的 r2 与 r3 可以并存，
    // 用独立标记区分功能，避免回退后错误地断言两个图形接口会返回相同型号。
    private static func supports(_ feature:String, in binary:URL?) -> Bool {
        guard let binary else { return false }
        let marker = binary.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/" + feature)
        return (try? Data(contentsOf:marker)) == Data("1".utf8)
    }
    static func supportsVirtualDevice(_ binary:URL?) -> Bool {
        supports("IsletVirtualDevice", in:binary)
    }
    static func supportsGPUModel(_ binary:URL?) -> Bool {
        supports("IsletGPUModel", in:binary)
    }
    static func supportsGPUIdentity(_ binary:URL?) -> Bool {
        supports("IsletGPUIdentity", in:binary)
    }
    static func supportsShutdownQoS(_ binary: URL?) -> Bool {
        supports("IsletShutdownQoS", in:binary)
    }
    var webGPUBlocked: Bool {
        (browser.isGecko ? firefoxPrivacy.blockGPU : fingerprint.blockWebGPU) == true
    }
    func checkDeviceSupport(_ binary: URL) throws {
        if (activeDevice != KernelSettings() || useExitLocation == true) && !Self.supportsVirtualDevice(binary) {
            throw Problem("当前内核不支持虚拟设备或出口定位。请在基本信息中选择新版随包内核。")
        }
        // 已关闭 WebGPU 的旧环境仍可使用 r3 的 WebGL 型号，无需为此强制更新。
        if !activeDevice.gpu.isEmpty && (!Self.supportsGPUModel(binary) ||
            (!webGPUBlocked && !Self.supportsGPUIdentity(binary))) {
            throw Problem("当前内核不支持所需的 GPU 型号联动。请在基本信息中选择随包内核或安装对应的 r4 更新包。")
        }
    }

    // 地区页与隐私页共用同一个设置，切换内核时各自保留原选择。
    // 自编译 Chromium 有单独的定位权限限制，普通 Chromium 才共用全部弹窗开关。
    var rejectLocationRequests: Bool {
        get {
            if browser.isGecko { return firefoxPrivacy.blockLocation == true }
            if browser == .isletChromium { return fingerprint.blockLocation == true }
            return fingerprint.blocked.contains(.prompts)
        }
        set {
            if browser.isGecko { firefoxPrivacy.blockLocation = newValue }
            else if browser == .isletChromium { fingerprint.blockLocation = newValue }
            else if newValue { fingerprint.blocked.insert(.prompts) }
            else { fingerprint.blocked.remove(.prompts) }
        }
    }

    // 老资料库只保存了 disableWebGL。按需映射，无需首次启动就重写资料库。
    // WebGL 单独写回原字段以避免出现同一选项两套互相矛盾的持久值。
    var fingerprint: Fingerprint {
        get {
            var result = fingerprintOptions ?? Fingerprint()
            if disableWebGL == true { result.blocked.insert(.webgl) }
            return result
        }
        set {
            var options = newValue
            disableWebGL = options.blocked.remove(.webgl) != nil
            fingerprintOptions = options == Fingerprint() ? nil : options
        }
    }

    func inspectionURL(_ file:URL) throws -> URL {
        guard file.isFileURL, var url = URLComponents(url:file,resolvingAgainstBaseURL:false) else {
            throw Problem("环境检测页必须来自本地文件。")
        }
        let fp = fingerprint
        var expected = [("lang", language), ("tz", timezone), ("size", size), ("dpr", fp.scale)]
        if fp.theme != .system { expected.append(("theme",fp.theme.rawValue)) }
        if browser.isGecko {
            let privacy = firefoxPrivacy
            if activeDevice.memory.isEmpty { expected.append(("memory","off")) }
            expected.append(("cpu",String(privacy.cpu.rawValue)))
            if privacy.blockAudio { expected.append(("audio","off")) }
            else {
                expected.append(("audioRate",String(privacy.effectiveRate.rawValue)))
                if browser == .isletGecko && privacy.blockOffline == true { expected.append(("offline","off")) }
            }
            // 基础模式也启用了原生画布保护。这里只验证可观察到的拒绝或读回变化。
            expected.append(("canvas","guarded"))
            expected.append(privacy.graphics == .disabled ? ("webgl","off") : ("debug",activeDevice.gpu.isEmpty ? "off" : "on"))
            if privacy.blockGPU == true { expected.append(("gpu","off")) }
            if privacy.blockLocation == true { expected.append(("geo","off")) }
            if privacy.blockGamepads == true { expected.append(("gamepads","off")) }
            if privacy.blockAudioOutput == true { expected.append(("audioOutput","off")) }
            if privacy.mediaDisabled { expected += [("media","off"),("capture","off"),("enumeration","off")] }
            if privacy.rtcDisabled(proxied:proxy != nil) { expected.append(("rtc","off")) }
            if privacy.blockNotifications { expected.append(("notifications","off")) }
        } else {
            expected.append(("ua",fp.userAgent))
            // 这两项仅提示用户已请求的策略，检测页不据此给出“一致”结论。
            if fp.blocked.contains(.prompts) { expected.append(("promptPolicy","deny")) }
            if proxy != nil || fp.blocked.contains(.rtc) { expected.append(("udpPolicy","restricted")) }
            if browser == .isletChromium {
                if fp.blockDebugRenderer == true && !fp.blocked.contains(.webgl) { expected.append(("debug","off")) }
                if fp.blockDeviceMemory == true { expected.append(("memory","off")) }
                if fp.blockLocation == true { expected.append(("geoPermission","denied")) }
                if fp.blockWebGPU == true { expected.append(("adapter","off")) }
                if fp.blockOfflineAudio == true { expected.append(("offline","off")) }
            }
            if fp.disableWebGL2 == true && !fp.blocked.contains(.webgl) { expected.append(("gl2","off")) }
            for option in Protection.allCases where fp.blocked.contains(option) && option.verifiable {
                expected.append((option.rawValue, "off"))
            }
        }
        let device = activeDevice
        if !device.gpu.isEmpty {
            expected.append(("renderer",device.gpu))
            // 尊重用户已有的 WebGPU 禁用项。只有启用时才申请适配器并核对名称。
            if !webGPUBlocked {
                let match = GPUIdentity(device.gpu)
                expected += [("gpuModel",device.gpu), ("gpuVendor",match.vendor),
                             ("gpuArchitecture",match.architecture), ("gpuDevice",match.device)]
            }
        }
        if !device.memory.isEmpty { expected.append(("memory",device.memory)) }
        if device.noise != .off { expected.append(("noiseDB",String(device.noise.rawValue))) }
        // 仅将实验输入带给随包的离线页面。lab 前缀与原有实测对照字段分离，
        // 同时不计入对照总数。实际禁用 Web Audio 时由检测页报告无法渲染。
        if let lab = experiment {
            try lab.validate()
            expected += [("labGPU",lab.gpu.trimmed), ("labGiB",lab.memory)]
            if lab.noise != .off { expected.append(("labNoise",String(lab.noise.rawValue))) }
        }
        // 只在本地文件的 fragment 附加用户指定的预期值。逐字段转义，尤其不能让
        // UA 中的 +、&、# 在 URLSearchParams 里变为空格、多个字段或新的片段。
        let safe = CharacterSet(charactersIn:"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let parts = try expected.filter { !$0.1.isEmpty || ["gpuVendor","gpuArchitecture","gpuDevice"].contains($0.0) }.map { key, value -> String in
            guard let escaped = value.addingPercentEncoding(withAllowedCharacters:safe) else {
                throw Problem("无法编码检测参数。")
            }
            return key + "=" + escaped
        }
        url.percentEncodedFragment = parts.isEmpty ? nil : parts.joined(separator:"&")
        guard let result = url.url else { throw Problem("无法打开环境检测页。") }
        return result
    }
}

extension Store {
    // 主动预览不启动浏览器、不改环境，也不写入正在运行的会话记录。复用地区查询的
    // 固定地址、超时及字段校验；必须先确认一次性监听端口归本次子进程所有。
    func previewExitRegion(_ id:UUID) async throws -> ProxyRegion {
        try Task.checkCancellation()
        guard !closing, ready, library.hasExit(id) else {
            throw Problem("请检查代理节点与内置 Mihomo 是否可用。")
        }
        pendingRegionPreviews += 1
        defer { pendingRegionPreviews -= 1 }
        let core:CoreProcess
        if let group = library.group(id) {
            core = try await connectGroup(group,pinned:true) { Task.isCancelled }.0
        } else if let node = library.node(id) {
            core = try await CoreProcess.start(binary:binary,root:storage,node:node.plaintext(key()))
        } else { throw Problem("代理不存在。") }
        let result: ProxyRegion
        do {
            try Task.checkCancellation()
            guard !closing, core.active else { throw Problem("代理尚未就绪。") }
            result = try await ProxyRegion.fetch(port:core.port,coordinates:true)
            guard !closing, core.active else { throw Problem("查询期间代理已停止。") }
        } catch {
            await core.stop()
            throw error
        }
        await core.stop()
        try Task.checkCancellation()
        return result
    }
}
