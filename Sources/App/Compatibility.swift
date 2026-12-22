import Foundation

/// 将“配置本身有冲突”“机器上缺少内核”和“需要打开浏览器核对”区分开。
/// 报告与启动路径共享能力标记和验证逻辑，不能用浏览器名称或上游版本猜测补丁。
struct Compatibility {
    enum Level { case ready, review, missing, incompatible }
    let level: Level
    let title: String
    let detail: String

    static func inspect(_ p: Profile, binary: URL?, resolutionError: String? = nil) -> Self {
        // 名称还没填也应能检查指纹。其余设置仍走实际保存时的校验，包含地区和权限互斥。
        var draft = p
        if draft.name.trimmed.isEmpty { draft.name = "预览" }
        do { try draft.validate() } catch {
            return Self(level: .incompatible, title: "配置冲突", detail: error.localizedDescription)
        }
        guard let binary else {
            return Self(
                level: .missing, title: "内核不可用",
                detail: resolutionError ?? "未找到 \(p.browser.rawValue)。可先保存配置，安装后再检测。")
        }
        let version = KernelFeed.version(binary: binary) ?? "版本未识别"
        let name = "\(p.browser.rawValue) \(version)"
        do {
            try p.checkDeviceSupport(binary)
            if p.browser == .isletChromium { try p.fingerprint.checkCapabilities(of: binary) }
        } catch {
            return Self(level: .incompatible, title: "所选内核不支持", detail: error.localizedDescription)
        }
        if !KernelFeed.browsers.contains(p.browser) {
            var ignored = [String]()
            if let device = p.virtualDevice, device.normalized != KernelSettings() { ignored.append("虚拟设备") }
            if p.browser.isGecko {
                if p.firefoxPrivacy.blockOffline == true && !p.firefoxPrivacy.blockAudio { ignored.append("独立离线音频限制") }
            } else {
                let fp = p.fingerprint
                if [fp.blockDebugRenderer, fp.blockDeviceMemory, fp.blockOfflineAudio, fp.blockLocation, fp.blockWebGPU]
                    .contains(true)
                {
                    ignored.append("IsletChromium 专用开关")
                }
            }
            let detail = ignored.isEmpty ? "外部浏览器的接口支持随版本变化，请用检测页核对。" : "切换后保留的\(ignored.joined(separator:"、"))设置不会应用。"
            return Self(level: .review, title: name, detail: detail)
        }
        if !p.activeDevice.gpu.isEmpty && !p.webGPUBlocked && GPUIdentity(p.activeDevice.gpu).vendor.isEmpty {
            return Self(level: .review, title: "GPU 型号未收录", detail: "WebGPU 厂商、架构和设备 ID 会留空。可改选已收录的型号。")
        }
        if !Profile.supportsVirtualDevice(binary)
            || (p.browser == .isletChromium && !Fingerprint.hasPrivacyRevision2(binary))
        {
            return Self(level: .review, title: name, detail: "只支持部分专用设置。当前配置可启动，请在检测页核对实际结果。")
        }
        return Self(level: .ready, title: name, detail: "当前设置通过兼容性检查，实际读数请在检测页核对。")
    }
}

extension Store {
    func compatibility(_ p: Profile) -> Compatibility {
        do { return Compatibility.inspect(p, binary: try resolveBrowser(p)) } catch {
            return Compatibility.inspect(p, binary: nil, resolutionError: error.localizedDescription)
        }
    }
}

/// 内核页面与环境编辑器共享同一个读取器，但分别传入全局版本和环境实际锁定的二进制。
/// 这里只显示成品内嵌的构建资料，不从版本号猜测上游提交、Islet 修订号或签名状态。
struct KernelOrigin {
    let upstream: String
    let version: String
    let commit: String?
    let build: String?
    let features: [String]

    static func read(_ browser: Browser, binary: URL?) -> Self? {
        guard KernelFeed.browsers.contains(browser), let binary else { return nil }
        let base = binary.deletingLastPathComponent().deletingLastPathComponent()
        // 打开弹窗时只读取很小的静态元数据，不执行目标内核，也不发起更新请求。
        func metadata(_ relative: String) -> Data? {
            let file = base.appendingPathComponent(relative)
            guard let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]),
                info.isRegularFile == true, info.isSymbolicLink != true, let bytes = info.fileSize, bytes <= 1024 * 1024
            else { return nil }
            return try? Data(contentsOf: file)
        }
        guard let data = metadata("Info.plist"),
            let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            info["CFBundleIdentifier"] as? String == (browser.isGecko ? "org.mozilla.isletgecko" : "local.islet.chromium"),
            let version = info["CFBundleShortVersionString"] as? String, ReleaseNumber(version) != nil
        else { return nil }

        var source: String?
        var build: String?
        if browser.isGecko {
            // Firefox 的 SourceStamp 只取 [App] 段。若元数据版本不同，宁可留空，
            // 避免用户在替换内核后把另一个构建的提交误认为当前来源。
            if let ini = metadata("Resources/application.ini"), let text = String(data: ini, encoding: .utf8) {
                var inApp = false
                var fields = [String: String]()
                for row in text.components(separatedBy: .newlines) {
                    if row.hasPrefix("[") {
                        inApp = row.trimmed == "[App]"
                        continue
                    }
                    let parts = row.split(separator: "=", maxSplits: 1)
                    if inApp && parts.count == 2 { fields[String(parts[0])] = String(parts[1]).trimmed }
                }
                if fields["Version"] == version {
                    source = fields["SourceStamp"]
                    if let value = fields["BuildID"], value.range(of: #"\A[0-9]{14}\z"#, options: .regularExpression) != nil
                    {
                        build = "Build ID " + value
                    }
                }
            }
        } else if let scm = info["SCMRevision"] as? String {
            let parts = scm.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            source = parts.first.map(String.init)
            if parts.count == 2, parts[1].range(of: #"\Arefs/heads/main@\{#[0-9]+\}\z"#, options: .regularExpression) != nil
            {
                build = "main 开发线 · " + parts[1].dropFirst("refs/heads/main@{".count).dropLast()
            }
        }
        let valid = source?.range(of: #"\A[0-9a-f]{40}\z"#, options: .regularExpression) != nil
        var features = [String]()
        if Profile.supportsVirtualDevice(binary) { features.append("虚拟设备与出口定位") }
        if Profile.supportsGPUModel(binary) { features.append("WebGL 型号") }
        if Profile.supportsGPUIdentity(binary) { features.append("WebGPU 型号") }
        if !browser.isGecko && Fingerprint.hasPrivacyRevision2(binary) { features.append("内存与定位限制") }
        if browser == .isletChromium && Profile.supportsShutdownQoS(binary) {
            features.append("有序退出")
            // 本地候选与正式 GN 构建可能使用同一上游提交，不能仅据 SCMRevision
            // 宣称已完整重编或已发布。只将签名包内约定的来源映射为固定文字。
            if metadata("Resources/IsletShutdownBuild") == Data("r4-local-relink".utf8) {
                features.append("本地重链验证版")
            }
        }
        return Self(
            upstream: browser.isGecko ? "Firefox" : "Chromium", version: version,
            commit: valid ? source : nil, build: valid ? build : nil, features: features)
    }
}
