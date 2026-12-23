import AppKit
import CryptoKit
import Security

struct Problem: LocalizedError {
    var errorDescription: String?
    init(_ reason: String) { errorDescription = reason }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

enum Browser: String, CaseIterable, Codable {
    case isletGecko = "IsletGecko", isletChromium = "IsletChromium"
    case chrome = "Google Chrome", chromium = "Chromium", brave = "Brave Browser", edge = "Microsoft Edge"
    case firefoxDev = "Firefox Developer Edition", firefox = "Firefox"
    var isGecko: Bool { self == .isletGecko || self == .firefox || self == .firefoxDev }

    // DMG 在外层应用签名前写入布局标记。用签名覆盖的标记决定路径，可让旧 ZIP
    // 继续使用同级内核，也避免内置版缺少文件时误启 /Applications 中的旧内核。
    static var embeddedHelpers: URL? {
        guard Bundle.main.object(forInfoDictionaryKey: "IsletEmbeddedKernels") as? Bool == true else { return nil }
        return Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers", isDirectory: true)
    }

    var binary: URL? {
        // 仅支持已知的、用户自主安装的浏览器，不能从订阅或网页指定待执行的程序。
        var roots = [URL(fileURLWithPath: "/Applications"), FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
        // 自编译的应用可以跟随管理器一起移动。生产版不从当前工作目录或配置文件加载程序，
        // 避免用户在不同位置启动 Islet 时误用同名内核。
        if self == .isletGecko || self == .isletChromium {
            #if ISLET_TESTS || ISLET_RENDER
            roots = [URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("dist")]
            #else
            if let helpers = Self.embeddedHelpers {
                roots = [helpers]
            } else {
                roots.insert(Bundle.main.bundleURL.deletingLastPathComponent(),at:0)
            }
            #endif
        }
        for root in roots {
            let url = root.appendingPathComponent("\(rawValue).app/Contents/MacOS/\(isGecko ? "firefox" : rawValue)")
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        return nil
    }
}

// 实验输入不属于浏览器首选项。将它单独建模，防止把检测页的示例值
// 当成真实硬件读数、浏览器参数或 WebGL 已开启的证据。
struct OfflineExperiment: Codable, Equatable {
    enum Noise: Int, Codable, CaseIterable {
        case off = 0, low = -72, medium = -54, high = -36
    }
    var gpu = ""
    var memory = ""
    var noise = Noise.off

    func validate() throws {
        guard gpu.unicodeScalars.count <= 80,
              gpu.rangeOfCharacter(from:.controlCharacters) == nil else {
            throw Problem("模拟 GPU 型号最多 80 个字符，不能含换行或控制字符。")
        }
        // 只接受十进制数，避免本地化数字、指数形式和 JavaScript 的隐式转换产生差异。
        if !memory.isEmpty {
            guard memory.range(of:#"^[0-9]{1,4}(\.[0-9]{1,2})?$"#,options:.regularExpression) != nil,
                  let value = Double(memory), (0.25...1024).contains(value) else {
                throw Problem("模拟内存请填写 0.25 到 1024 之间的 GiB 数值，最多两位小数。")
            }
        }
    }
}

struct Profile: Identifiable, Codable, Equatable {
    var id = UUID()
    var name = ""
    var group = ""
    var browser: Browser = .chrome
    var proxy: UUID?
    var homepage = ""
    var language = ""
    var timezone = ""
    var size = ""
    var openLinks:Bool?
    var disableWebGL: Bool?
    var updated: Date?
    // 可选字段使 0.8 资料库直接解码。内核固定项只保存内置标识或已验证的摘要，绝不接收外部路径。
    var tags: [String]?
    var note: String?
    var launchCount: Int?
    var kernelPin: String?
    static func parseTags(_ text:String) -> [String] {
        var seen = Set<String>()
        return text.components(separatedBy:CharacterSet(charactersIn:",，;；、"))
            .map { $0.trimmed }.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }
    var fingerprintOptions: Fingerprint?
    // 可选字段保证旧版 JSON 无需迁移。未显式启用时不发起任何 IP 地区查询。
    var gecko: FirefoxPrivacy?
    // 旧版配置缺少该字段，默认保持检测页原状。
    var experiment: OfflineExperiment?
    // 可选字段兼容已有资料库，新建和重置后的环境均无测试值。
    var kernelTest: KernelSettings?
    // 与 QA 设置分开存储，升级时不会把以前输入的测试数据暴露给日常访问的网页。
    var virtualDevice: KernelSettings?
    var browsingDevice: KernelSettings {
        get { virtualDevice ?? KernelSettings() }
        set { virtualDevice = newValue == KernelSettings() ? nil : newValue }
    }
    var kernelSettings: KernelSettings {
        get { kernelTest ?? KernelSettings() }
        set { kernelTest = newValue == KernelSettings() ? nil : newValue }
    }
    var offlineExperiment: OfflineExperiment {
        get { experiment ?? OfflineExperiment() }
        set { experiment = newValue == OfflineExperiment() ? nil : newValue }
    }
    var autoLanguage: Bool?
    var autoTimezone: Bool?
    var showCoordinates: Bool?
    // 与管理器中的显示选项独立。只持久化是否启用，不在资料库保存本次启动的坐标。
    var useExitLocation: Bool?
    var exitArea: ExitArea?
    var needsCoordinates:Bool { showCoordinates == true || exitArea != nil || useExitLocation == true }
    var needsRegion: Bool { autoLanguage == true || autoTimezone == true || showCoordinates == true || useExitLocation == true || exitArea != nil }
    static let sizes = ["1280x800", "1366x768", "1440x900", "1536x960", "1600x900", "1920x1080"]
    static let languages = ["zh-CN","zh-TW","en-US","en-GB","ja-JP","ko-KR","de-DE","fr-FR","es-ES","pt-BR","it-IT","ru-RU"]
    func validate() throws {
        let labels = tags ?? []
        guard labels.count <= 12, labels.allSatisfy({ (1...24).contains($0.trimmed.count) && $0.rangeOfCharacter(from:.controlCharacters) == nil }),
              (note?.count ?? 0) <= 500 else { throw Problem("最多 12 个标签，每个不超过 24 字。备注最多 500 字。") }
        if let kernelPin {
            guard KernelFeed.browsers.contains(browser),
                  kernelPin == "bundled" || kernelPin.range(of:#"\A[a-f0-9]{64}\z"#,options:.regularExpression) != nil
            else { throw Problem("请重新选择该浏览器的内核版本。") }
        }
        try fingerprint.validate()
        try validateBrowsingDevice()
        try experiment?.validate()
        _ = try kernelTest?.normalized.validatedMiB()
        guard !name.trimmed.isEmpty, name.count <= 60, group.count <= 40 else {
            throw Problem("请填写环境名称（最多 60 字），分组最多 40 字。")
        }
        if useExitLocation == true {
            guard KernelFeed.browsers.contains(browser), !rejectLocationRequests else {
                throw Problem("出口定位需要自编译内核，且不能同时禁止网页定位。")
            }
        }
        guard exitArea?.valid != false else { throw Problem("代理出口范围无效，请重新设置。") }
        guard !needsRegion || proxy != nil else { throw Problem("自动匹配地区需要绑定代理，请先选择节点或关闭自动匹配。") }
        guard (language.isEmpty || Self.languages.contains(language) || ProxyRegion.isSupportedLanguage(language)),
              (timezone.isEmpty || TimeZone(identifier: timezone) != nil),
              (size.isEmpty || Self.sizes.contains(size)) else { throw Problem("语言、时区或窗口尺寸无效。") }
        // 首页永远是一个完整的 URL 参数，防止把输入当作 --开关 或本地文件执行。
        if !homepage.isEmpty {
            guard let u = URLComponents(string: homepage), ["http","https"].contains(u.scheme?.lowercased()),
                  u.host?.isEmpty == false, u.user == nil, u.password == nil else {
                throw Problem("首页请填不含账号密码的 http:// 或 https:// 地址，或留空。")
            }
        }
    }
}

struct Candidate: Identifiable {
    let id = UUID()
    let name, kind, server: String
    let port: Int
    let raw: Data
    let insecure: Bool
    init(_ node: [String: Any]) throws {
        guard let name = node["name"] as? String, let kind = node["type"] as? String,
              let server = node["server"] as? String, let port = node["port"] as? Int else {
            throw Problem("节点数据不完整。")
        }
        self.name = name; self.kind = kind; self.server = server; self.port = port
        insecure = (node["skip-cert-verify"] as? Bool == true) ||
            ((node["plugin-opts"] as? [String:Any])?["skip-cert-verify"] as? Bool == true)
        raw = try JSONSerialization.data(withJSONObject: node, options: .sortedKeys)
    }
}

struct Preview {
    let nodes: [Candidate]
    let issues: [String]
    init(_ data: Data) throws {
        (nodes, issues) = try IsletCore.parseClash(data)
    }
}

struct SavedNode: Identifiable, Codable {
    let id: UUID
    let name, kind, server: String
    let port: Int
    let encrypted: Data
    let insecure: Bool
    init(_ n: Candidate, key: SymmetricKey) throws {
        id = n.id; name = n.name; kind = n.kind; server = n.server; port = n.port; insecure = n.insecure
        // 节点 UUID 也是认证数据；即使有人调换数据库中的密文，也无法让 A 环境使用 B 的凭据。
        guard let sealed = try AES.GCM.seal(n.raw, using: key, authenticating: Data(id.uuidString.utf8)).combined
        else { throw Problem("无法加密节点。") }
        encrypted = sealed
    }
    func plaintext(_ key: SymmetricKey) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: encrypted), using: key,
                         authenticating: Data(id.uuidString.utf8))
    }
}

enum Vault {
    static func key(create: Bool) throws -> SymmetricKey {
        // 只保存一把本机密钥。预览、取消和启动不带代理的浏览器都不会写入钥匙串。
        let query: [String:Any] = [
            kSecClass as String:kSecClassGenericPassword,
            kSecAttrAccount as String:"node-key-v1",
            kSecAttrService as String:"local.islet.browser"
        ]
        var read = query
        read[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(read as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, data.count == 32 {
            return SymmetricKey(data:data)
        }
        // 若已有密文却找不到钥匙，绝不新建并覆盖原数据。
        guard status == errSecItemNotFound, create else {
            throw Problem("无法读取 Islet 钥匙串密钥，请检查授权或恢复原密钥。")
        }
        let key = SymmetricKey(size:.bits256)
        var item = query
        item[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
            throw Problem("无法写入钥匙串，未保存任何代理。")
        }
        return key
    }
}

struct Library: Codable {
    var profiles = [Profile(name:"本地工作区", group:"默认分组")]
    var nodes: [SavedNode] = []
    var recycled: [RecycledProfile]?
    var linksForNew:Bool?
    var defaultLinks:[DefaultLink]?
    var proxyGroups:[ProxyGroup]?
    var proxyTools: ProxyToolsConfig?
    var addonTools: AddonToolsConfig?
    // 扩展收藏仅含名称、商店标识和引擎类型。可选字段兼容旧资料库，
    // 浏览器本身仍负责安装授权和更新，不把扩展代码存进用户索引。
    var addonBookmarks: [AddonBookmark]?
    var templates:[EnvironmentTemplate]?
    var packages:[LocalPackage]?
    var deployments:[AddonDeployment]?
    var engines:[String:KernelTrack]?
    var localFeed:String?
    var remoteFeed:String?
    func node(_ id: UUID?) -> SavedNode? { nodes.first { $0.id == id } }

    // 仅去掉完全相同的节点；同名但密码或协议改变时新增一条，不悄悄更换环境的出口。
    mutating func add(_ items: [Candidate], key: SymmetricKey) throws -> Int {
        var seen = try Set(nodes.map { try $0.plaintext(key) })
        let fresh = try items.compactMap { item in
            try seen.insert(item.raw).inserted ? SavedNode(item, key:key) : nil
        }
        guard nodes.count + fresh.count <= 5000 else { throw Problem("代理池最多 5000 个节点。") }
        nodes.append(contentsOf:fresh)
        return fresh.count
    }
    mutating func removeNode(_ id: UUID) throws {
        guard recycled?.contains(where:{ $0.profile.proxy == id }) != true else {
            throw Problem("回收站内还有环境使用此节点，请先恢复环境并改绑，或清除该回收项。")
        }
        guard !profiles.contains(where: { $0.proxy == id }) else {
            throw Problem("此节点仍绑定了环境，请先在环境中解除绑定。")
        }
        guard !groups.contains(where:{ $0.members.contains(id) }) else { throw Problem("代理组仍在使用该节点，请先修改组成员。") }
        nodes.removeAll { $0.id == id }
        proxyTools?.prune(nodes)
    }
}

struct Storage {
    let root: URL
    static var standard: Storage {
        let dir = FileManager.default.urls(for:.applicationSupportDirectory, in:.userDomainMask)[0]
        return Storage(root:dir.appendingPathComponent("Islet",isDirectory:true))
    }
    var index: URL { root.appendingPathComponent("library.json") }
    func browserData(_ id: UUID) -> URL { root.appendingPathComponent("Profiles/\(id.uuidString)",isDirectory:true) }
    func prepare(_ url: URL) throws {
        try FileManager.default.createDirectory(at:url,withIntermediateDirectories:true,
                                                attributes:[.posixPermissions:0o700])
    }
    func load() throws -> Library {
        guard FileManager.default.fileExists(atPath:index.path) else { return Library() }
        let data = try Data(contentsOf:index)
        let library = try JSONDecoder().decode(Library.self,from:data)
        let allIDs = library.profiles.map(\.id) + (library.recycled ?? []).map(\.id)
        guard Set(allIDs).count == allIDs.count,
              Set(library.nodes.map(\.id)).count == library.nodes.count else {
            throw Problem("资料库含重复标识，请恢复备份。")
        }
        guard Set(library.groups.map(\.id)).count == library.groups.count else { throw Problem("代理组标识重复。") }
        for group in library.groups { try group.validate(in:library) }
        // 在任何 SwiftUI 列表或按 ID 建字典之前检查新工具的索引。不展开扩展，
        // 也不要求旧资料库存在这些可选字段，因此升级时无需重写用户目录。
        _ = try DefaultLink.checked(library.defaultLinks ?? [])
        try library.validateLocalPackages()
        return library
    }
    func save(_ library: Library) throws {
        // 目录是 0700，索引原子替换。写失败时调用方不交换内存快照，避免界面和磁盘分叉。
        try prepare(root)
        let data = try JSONEncoder().encode(library)
        try data.write(to:index,options:.atomic)
    }
}
