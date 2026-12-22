import Foundation
import CryptoKit

// 自编译版本用版本号和构建序号共同排序。例如同一上游版本的安全修复
// 可以从 r1 升到 r2，不必伪造 Mozilla 或 Chromium 的版本号。
struct KernelRelease: Codable, Equatable {
    let browser: Browser
    let version:String
    let revision:Int
    let sha256:String
    let bytes:Int
    var label:String { "\(version) · r\(revision)" }
    var filename:String { "\(browser.rawValue)-\(version)-r\(revision)-arm64.zip" }
    var valid:Bool {
        KernelFeed.browsers.contains(browser) && revision > 0 && (1...900_000_000).contains(bytes)
            && sha256.range(of:#"\A[a-f0-9]{64}\z"#,options:.regularExpression) != nil
            && version.range(of:#"\A[0-9]{1,8}(\.[0-9]{1,8}){1,3}\z"#,options:.regularExpression) != nil
    }
    func newer(than other:Self) -> Bool {
        guard let first = ReleaseNumber(version), let second = ReleaseNumber(other.version) else { return false }
        return first > second || (first == second && revision > other.revision)
    }
    func application(_ storage:Storage) -> URL {
        storage.root.appendingPathComponent("Kernels/\(sha256)/\(browser.rawValue).app")
    }
    func executable(_ storage:Storage) -> URL {
        application(storage).appendingPathComponent("Contents/MacOS/" + (browser.isGecko ? "firefox" : browser.rawValue))
    }
}

// 安装的版本永不就地覆盖。active 为 nil 表示使用随包内核，可在回退后
// 继续保留已下载版本。仅在用户明确恢复更新后解除暂停，避免反复升级。
struct KernelTrack: Codable {
    var installed:[KernelRelease] = []
    var active:KernelRelease?
    var automatic = false
    var checked:Date?
    var message:String?
}

enum KernelFeed {
    static let browsers:[Browser] = [.isletGecko,.isletChromium]
    // 让默认地址跟随正式发行版，避免客户端固定到某个旧标签。每个正式版
    // 都要同时附上清单和两份内核包。即使下载时版本切换，仍须通过签名和摘要校验。
    static let online = URL(string:"https://github.com/JumeiSama/Islet/releases/latest/download/")!
    // 任何镜像都只能托管同一发布公钥签名的内容。拒绝带凭据或令牌的
    // 地址，避免把它们写进普通配置文件或错误信息。
    static func remote(_ text:String) throws -> URL {
        guard let components = URLComponents(string:text.trimmed), components.scheme?.lowercased() == "https",
              components.host?.isEmpty == false, components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil, let url = components.url else {
            throw Problem("请填写不含账号、查询参数或片段的 HTTPS 目录。")
        }
        return url
    }
    static func version(binary:URL?) -> String? {
        guard let url = binary?.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Info.plist"),
              let bytes = try? Data(contentsOf:url), let dict = try? PropertyListSerialization.propertyList(from:bytes,format:nil) as? [String:Any] else { return nil }
        return dict["CFBundleShortVersionString"] as? String
    }
    static func parse(_ data:Data) throws -> [KernelRelease] {
        struct Envelope:Decodable { let payload:Data; let signature:Data }
        #if ISLET_TESTS
        let keyFile = URL(fileURLWithPath:"Resources/KernelFeed.pub")
        #else
        guard let keyFile = Bundle.main.url(forResource:"KernelFeed",withExtension:"pub") else { throw Problem("找不到更新公钥。") }
        #endif
        // 先认证原始载荷，再解析版本。清单不能指定下载服务器或任意文件路径。
        guard data.count <= 65536, let envelope = try? JSONDecoder().decode(Envelope.self,from:data),
              let raw = Data(base64Encoded:try Data(contentsOf:keyFile)),
              try Curve25519.Signing.PublicKey(rawRepresentation:raw).isValidSignature(envelope.signature,for:envelope.payload),
              let items = try? JSONDecoder().decode([KernelRelease].self,from:envelope.payload),
              !items.isEmpty, items.allSatisfy(\.valid), Set(items.map(\.browser)).count == items.count
        else { throw Problem("内核清单签名或格式无效，未应用更新。") }
        return items
    }
    private static func fetch(_ url:URL, limit:Int) async throws -> URL {
        if url.isFileURL { return url }
        guard url.scheme?.lowercased() == "https" else { throw Problem("更新源需要 HTTPS。") }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 1800
        let session = URLSession(configuration:config)
        defer { session.finishTasksAndInvalidate() }
        let request = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:120)
        let (temp,response) = try await session.download(for:request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url?.scheme == "https",
              try temp.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? Int.max <= limit else {
            try? FileManager.default.removeItem(at:temp)
            throw Problem("更新源未提供有效文件，请检查发布状态或使用本地更新目录。")
        }
        return temp
    }
    static func releases(_ base:URL) async throws -> [KernelRelease] {
        let file = try await fetch(base.appendingPathComponent("catalog.json"),limit:65536)
        defer { if !base.isFileURL { try? FileManager.default.removeItem(at:file) } }
        let attributes = try file.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
              (attributes.fileSize ?? Int.max) <= 65536 else { throw Problem("清单过大或类型无效。") }
        return try parse(Data(contentsOf:file))
    }
    private static func run(_ tool:String, _ args:[String]) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath:tool)
        task.arguments = args
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run(); task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw Problem("内核解包、架构或签名验证失败。") }
    }
    static func verify(_ release:KernelRelease, app:URL) throws {
        let exe = release.browser.isGecko ? "firefox" : "IsletChromium"
        let binary = app.appendingPathComponent("Contents/MacOS/"+exe)
        let bundle = release.browser.isGecko ? "org.mozilla.isletgecko" : "local.islet.chromium"
        let info = try Data(contentsOf:app.appendingPathComponent("Contents/Info.plist"))
        guard release.valid, let dict = try PropertyListSerialization.propertyList(from:info,format:nil) as? [String:Any],
              dict["CFBundleIdentifier"] as? String == bundle, dict["CFBundleExecutable"] as? String == exe,
              version(binary:binary) == release.version, FileManager.default.isExecutableFile(atPath:binary.path),
              !FileManager.default.fileExists(atPath:app.appendingPathComponent("Contents/Resources/IsletSource/QA").path)
        else { throw Problem("包内内核标识或版本不匹配。") }
        try run("/usr/bin/lipo",["-verify_arch","arm64",binary.path])
        try run("/usr/bin/codesign",["--verify","--strict","--deep",app.path])
    }
    static func install(_ release:KernelRelease, base:URL, storage:Storage) async throws {
        guard release.valid else { throw Problem("版本信息无效。") }
        let file = try await fetch(base.appendingPathComponent(release.filename),limit:release.bytes)
        let fm = FileManager.default
        defer { if !base.isFileURL { try? fm.removeItem(at:file) } }
        let root = storage.root.appendingPathComponent("Kernels")
        // 将本地源也复制到私有临时目录，防止外部文件在校验和解压之间被替换。
        let stage = root.appendingPathComponent(".prepare-"+UUID().uuidString)
        try storage.prepare(stage)
        defer { try? fm.removeItem(at:stage) }
        let zip = stage.appendingPathComponent("payload.zip")
        let attributes = try file.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
              attributes.fileSize == release.bytes else { throw Problem("包大小或类型不符。") }
        try fm.copyItem(at:file,to:zip)
        let hash = SHA256.hash(data:try Data(contentsOf:zip,options:.mappedIfSafe)).map { String(format:"%02x",$0) }.joined()
        guard hash == release.sha256 else { throw Problem("内核包摘要不符，保留当前版本。") }
        let dest = release.application(storage)
        if fm.fileExists(atPath:dest.path) { try verify(release,app:dest); return }
        let extracted = stage.appendingPathComponent("extracted")
        try run("/usr/bin/ditto",["-x","-k",zip.path,extracted.path])
        let app = extracted.appendingPathComponent(dest.lastPathComponent)
        try verify(release,app:app)
        try storage.prepare(dest.deletingLastPathComponent())
        try fm.moveItem(at:app,to:dest)
    }
}

extension Library {
    func updateSource() throws -> URL {
        if let localFeed { return URL(fileURLWithPath:localFeed,isDirectory:true) }
        if let remoteFeed { return try KernelFeed.remote(remoteFeed) }
        return KernelFeed.online
    }
    mutating func setTrack(_ track:KernelTrack, for browser:Browser) {
        if engines == nil { engines = [:] }
        engines?[browser.rawValue] = track
    }
}

extension Store {
    // 使用前先检查完整清单，验证失败时保留原设置。仅在来源真正切换后
    // 清空限频时间，不重置当前内核、历史版本或用户的自动更新选择。
    func changeSource(_ base:URL) async throws {
        guard !closing, updating == nil else { throw Problem("请稍后重试。") }
        if !base.isFileURL { _ = try KernelFeed.remote(base.absoluteString) }
        _ = try await KernelFeed.releases(base)
        guard !closing, updating == nil else { throw Problem("正在更新，请稍后再试。") }
        try update { lib in
            lib.localFeed = base.isFileURL ? base.path : nil
            lib.remoteFeed = base.isFileURL || base == KernelFeed.online ? nil : base.absoluteString
            for browser in KernelFeed.browsers {
                var state = lib.engines?[browser.rawValue] ?? KernelTrack()
                state.message = nil
                state.checked = nil
                lib.setTrack(state,for:browser)
            }
        }
    }
    func track(_ b:Browser) -> KernelTrack { library.engines?[b.rawValue] ?? KernelTrack() }
    func binaryFor(_ b:Browser) -> URL? {
        let current = track(b)
        guard let active = current.active else { return b.binary }
        guard active.browser == b, active.valid, current.installed.contains(active),
              FileManager.default.isExecutableFile(atPath:active.executable(storage).path) else { return nil }
        return active.executable(storage)
    }
    func inUse(_ browser:Browser) -> Bool {
        library.profiles.contains { $0.browser == browser && states[$0.id] != nil }
    }
    func setAutomatic(_ browser:Browser,_ enabled:Bool) throws {
        guard KernelFeed.browsers.contains(browser), updating == nil else { throw Problem("内核不支持或正在检查。") }
        var state = track(browser)
        state.automatic = enabled
        state.checked = nil
        try update { $0.setTrack(state,for:browser) }
    }
    func activate(_ b:Browser,_ item:KernelRelease?) async throws {
        guard KernelFeed.browsers.contains(b), !closing, updating == nil, !inUse(b) else { throw Problem("请先停止使用此内核的环境。") }
        updating = b
        defer { updating = nil }
        var state = track(b)
        if let item {
            guard item.valid, item.browser == b, state.installed.contains(item) else { throw Problem("版本不在已安装清单中。") }
            let app = item.application(storage)
            try await Task.detached { try KernelFeed.verify(item,app:app) }.value
        } else if b.binary == nil { throw Problem("没有可用的随包版本。") }
        guard !closing, !inUse(b) else { throw Problem("内核正在使用，未切换版本。") }
        state.active = item
        state.automatic = false
        state.message = "已切换版本并暂停自动更新。"
        try update { $0.setTrack(state,for:b) }
    }

    func checkEngine(_ b:Browser,base override:URL? = nil,automatic:Bool = false) async {
        guard !closing, updating == nil, KernelFeed.browsers.contains(b) else { return }
        var state = track(b)
        if automatic && (!state.automatic || Date().timeIntervalSince(state.checked ?? .distantPast) < 43200) { return }
        updating = b
        defer { updating = nil }
        let storage = self.storage
        do {
            let base = try override ?? library.updateSource()
            let catalog = try await KernelFeed.releases(base)
            guard let item = catalog.first(where:{ $0.browser == b }) else { throw Problem("此更新源没有该内核。") }
            let current = KernelFeed.version(binary:b.binary) ?? "0"
            guard let original = ReleaseNumber(current), let incoming = ReleaseNumber(item.version) else {
                throw Problem("无法确认当前版本，未应用更新。")
            }
            // 0.9.1 随包 Chromium 与公开 r1 的上游版本相同。自动检查不能把新版
            // 的定位和请求头保护换回旧实现。手动回退仍可用，启动时再按环境核对能力。
            let olderPrivacy = automatic && b == .isletChromium && incoming == original && item.revision < 2
                && Fingerprint.hasPrivacyRevision2(b.binary)
            let olderDevice = automatic && incoming == original && item.revision < 2
                && Profile.supportsVirtualDevice(b.binary)
            // r3 新增 WebGPU 型号联动。旧签名清单仍有效，自动更新不能据此
            // 把随包的 r3 换成 r2，用户主动回退仍走原有的版本选择逻辑。
            let olderGPU = automatic && incoming == original && item.revision < 3
                && Profile.supportsGPUModel(b.binary)
            // r4 与 r3 的上游版本号相同，型号和厂商联动需要单独校验。
            let olderIdentity = automatic && incoming == original && item.revision < 4
                && Profile.supportsGPUIdentity(b.binary)
            // 发布源尚为 r4 时也不能把带有退出修复的同版本随包内核降级。
            // 手动回退和环境已锁定的旧版本仍按照用户选择运行。
            let olderShutdown = automatic && b == .isletChromium && incoming == original && item.revision < 5
                && Profile.supportsShutdownQoS(b.binary)
            let allowed = incoming >= original && !olderPrivacy && !olderDevice && !olderGPU && !olderIdentity && !olderShutdown
            // 历史版本只能由用户手动切换，旧清单重放不得触发自动降级。
            if !allowed || state.installed.contains(where:{ $0.newer(than:item) }) {
                state.message = "清单版本低于已知版本，已跳过。"
            } else if state.active == item && binaryFor(b) != nil {
                state.message = "当前已是可用版本。"
            } else {
                if state.installed.contains(where:{ $0.version == item.version && $0.revision == item.revision && $0 != item }) {
                    throw Problem("相同构建编号的摘要发生变化，请核对更新源。")
                }
                try await KernelFeed.install(item,base:base,storage:storage)
                guard !closing else { return }
                if !state.installed.contains(item) { state.installed.insert(item,at:0) }
                // 不关闭正在运行的会话。当前进程继续使用原文件，下次启动再解析新版本。
                state.active = item
                state.message = "已安装 \(item.label)，下次启动生效。"
            }
        } catch { state.message = "更新失败 · " + error.localizedDescription }
        state.checked = Date()
        do { try update { $0.setTrack(state,for:b) } }
        catch { self.error = error.localizedDescription }
    }
    func scheduledChecks() async {
        for b in KernelFeed.browsers {
            await checkEngine(b,automatic:true)
        }
    }
}
