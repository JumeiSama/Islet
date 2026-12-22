import Foundation
import Darwin
import CryptoKit
import CommonCrypto
import Security

// 历史记录的文件名只含时间、用途和随机编号。环境名称、网址等均放在密文内。
// 恢复入口用编号重新查找记录，不接受调用者拼接的相对路径。
struct VaultSnapshot: Identifiable {
    enum Kind: String {
        case manual = "manual", automatic = "auto", safety = "before"
        var title: String {
            switch self {
            case .manual: return "手动快照"
            case .automatic: return "自动快照"
            case .safety: return "恢复前快照"
            }
        }
    }
    let id: UUID
    let date: Date
    let kind: Kind
    let bytes: Int64
    fileprivate let file: String
}

enum VaultCache: String, CaseIterable, Identifiable {
    case web = "网页缓存", code = "代码缓存", graphics = "图形缓存", startup = "启动缓存"
    var id: Self { self }
    // 刻意不涉及 Service Worker、CacheStorage、站点存储或扩展目录。
    // 这里的路径均由程序固定，不能通过备份内容或用户输入扩充。
    func paths(_ gecko: Bool) -> [String] {
        switch self {
        case .web: return gecko ? ["cache2"] : ["Default/Cache"]
        case .code: return gecko ? [] : ["Default/Code Cache"]
        case .graphics: return gecko ? ["shader-cache"] :
            ["Default/GPUCache","ShaderCache","GrShaderCache","GraphiteDawnCache","Default/DawnGraphiteCache","Default/DawnWebGPUCache"]
        case .startup: return gecko ? ["startupCache"] : []
        }
    }
}

struct VaultCacheStats {
    var bytes: Int64 = 0
    var count = 0
}

// 使用系统的 O_NOFOLLOW_ANY 检查每一级父目录，包括资料库根和用户选中的导出目录。
// macOS 的 /var 和 /tmp 是系统别名，显式展开这两个固定前缀，不解析任意用户链接。
enum VaultIO {
    static let limit = 8 * 1024 * 1024
    static var unsafe: Problem { Problem("路径含链接、文件类型异常或无法访问。请检查本机资料目录。") }
    static func path(_ url: URL) throws -> String {
        guard url.isFileURL, (url.host ?? "").isEmpty || url.host == "localhost",
              url.path.hasPrefix("/"), !url.path.utf8.contains(0),
              !url.pathComponents.contains(".."), !url.pathComponents.contains(".") else { throw unsafe }
        let p = url.path
        return ["/var","/tmp"].contains(where:{ p == $0 || p.hasPrefix($0 + "/") }) ? "/private" + p : p
    }

    static func directory(_ url: URL, create: Bool = false) throws -> Int32? {
        let name = try path(url)
        if create {
            // 只在已经安全打开的父目录下创建一层。不能用递归建目录穿过链接。
            guard let parent = try directory(url.deletingLastPathComponent()) else { throw unsafe }
            defer { close(parent) }
            guard mkdirat(parent,url.lastPathComponent,0o700) == 0 || errno == EEXIST else { throw unsafe }
        }
        let fd = Darwin.open(name,O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        if fd < 0 && errno == ENOENT && !create { return nil }
        guard fd >= 0 else { throw unsafe }
        return fd
    }

    static func info(_ fd: Int32, _ name: String) throws -> stat? {
        var s = stat()
        if fstatat(fd,name,&s,AT_SYMLINK_NOFOLLOW) == 0 { return s }
        guard errno == ENOENT else { throw unsafe }
        return nil
    }

    static func regular(_ s: stat) throws {
        guard (s.st_mode & S_IFMT) == S_IFREG, s.st_nlink == 1 else { throw unsafe }
    }

    static func read(_ url: URL) throws -> Data? {
        guard let dir = try directory(url.deletingLastPathComponent()) else { return nil }
        defer { close(dir) }
        guard let entry = try info(dir,url.lastPathComponent) else { return nil }
        try regular(entry)
        let fd = openat(dir,url.lastPathComponent,O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw unsafe }
        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer { try? handle.close() }
        var s = stat()
        guard fstat(fd,&s) == 0, s.st_ino == entry.st_ino, s.st_dev == entry.st_dev else { throw unsafe }
        try regular(s)
        guard s.st_size <= limit else { throw Problem("文件超过 8 MiB，已取消操作。") }
        let data = try handle.read(upToCount:limit + 1) ?? Data()
        guard data.count == s.st_size else { throw Problem("文件读取不完整或正在变化。") }
        return data
    }

    // 先写完权限为 0600 的同目录临时文件，再原子发布。导出和新快照拒绝覆盖；
    // 仅在更新书签时允许替换，且必须与刚才读到的版本吻合。
    static func write(_ data: Data, to url: URL, replacing old: Data? = nil) throws {
        guard data.count <= limit else { throw Problem("文件超过 8 MiB，无法安全保存。") }
        guard let dir = try directory(url.deletingLastPathComponent()) else { throw unsafe }
        defer { close(dir) }
        let tmp = ".islet-" + UUID().uuidString
        let fd = openat(dir,tmp,O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW,0o600)
        guard fd >= 0 else { throw unsafe }
        defer { close(fd); unlinkat(dir,tmp,0) }
        try FileHandle(fileDescriptor:fd,closeOnDealloc:false).write(contentsOf:data)
        guard fsync(fd) == 0 else { throw Problem("写入失败，请检查剩余空间。") }
        if let old {
            guard try read(url) == old, renameat(dir,tmp,dir,url.lastPathComponent) == 0 else {
                throw Problem("书签正在变化，已停止写入。")
            }
        } else {
            guard renameatx_np(dir,tmp,dir,url.lastPathComponent,UInt32(RENAME_EXCL)) == 0 else {
                throw Problem("无法新建文件，请选择尚不存在的文件名。")
            }
        }
    }

    static func remove(_ url: URL) throws {
        guard let dir = try directory(url.deletingLastPathComponent()) else { throw unsafe }
        defer { close(dir) }
        guard let s = try info(dir,url.lastPathComponent) else { return }
        try regular(s)
        guard unlinkat(dir,url.lastPathComponent,0) == 0 else { throw unsafe }
    }

    // 目录内的遍历与删除始终相对于已打开的描述符，拒绝链接、硬链接、跨卷挂载及特殊文件。
    // 先收集本层名称，再删除，避免一边 readdir 一边修改目录导致漏项。
    static func names(_ fd: Int32) throws -> [String] {
        let copy = dup(fd)
        guard copy >= 0 else { throw unsafe }
        guard let stream = fdopendir(copy) else { close(copy); throw unsafe }
        defer { closedir(stream) }
        var result = [String]()
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw unsafe }
                return result
            }
            let name = withUnsafeBytes(of:&entry.pointee.d_name) {
                String(validatingUTF8:$0.baseAddress!.assumingMemoryBound(to:CChar.self))
            }
            guard let name, !name.contains("/") else { throw unsafe }
            if name != "." && name != ".." { result.append(name) }
            guard result.count <= 200_000 else { throw Problem("目录项目过多，请分批处理。") }
        }
    }

    static func walk(_ fd: Int32, device: dev_t, deleting: Bool, depth: Int = 0,
                     stats: inout VaultCacheStats) throws {
        var current = stat()
        guard depth < 40, fstat(fd,&current) == 0, current.st_dev == device else { throw unsafe }
        for name in try names(fd) {
            guard let s = try info(fd,name), s.st_dev == device else { throw unsafe }
            let folder = (s.st_mode & S_IFMT) == S_IFDIR
            if folder {
                let child = openat(fd,name,O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC)
                guard child >= 0 else { throw unsafe }
                defer { close(child) }
                try walk(child,device:device,deleting:deleting,depth:depth + 1,stats:&stats)
            } else {
                try regular(s)
                guard s.st_size >= 0, stats.bytes <= Int64.max - s.st_size else { throw unsafe }
                stats.bytes += s.st_size
                stats.count += 1
            }
            if deleting {
                guard let now = try info(fd,name), now.st_ino == s.st_ino, now.st_dev == device,
                      unlinkat(fd,name,folder ? AT_REMOVEDIR : 0) == 0 else { throw unsafe }
            }
        }
    }

    static func caches(_ base: URL, gecko: Bool, types: Set<VaultCache>, deleting: Bool) throws -> [VaultCache:VaultCacheStats] {
        var result = [VaultCache:VaultCacheStats]()
        guard let root = try directory(base) else { return result }
        defer { close(root) }
        var s = stat()
        guard fstat(root,&s) == 0 else { throw unsafe }
        for type in types {
            var stats = VaultCacheStats()
            for component in type.paths(gecko) {
                guard let dir = try directory(base.appendingPathComponent(component)) else { continue }
                defer { close(dir) }
                try walk(dir,device:s.st_dev,deleting:deleting,stats:&stats)
            }
            result[type] = stats
        }
        return result
    }
}

// 密钥独立于节点钥匙串。目录标识随资料库变化，复制文件到其他库或同名新环境无法解密。
// 测试版仅使用进程内部随机密钥，整个测试不查询或更改真实钥匙串。
private enum VaultCipher {
    #if ISLET_TESTS || ISLET_RENDER
    static let testing = SymmetricKey(size:.bits256)
    #endif
    static func local(_ root: URL, create: Bool) throws -> SymmetricKey {
        guard let fd = try VaultIO.directory(root) else { throw VaultIO.unsafe }
        defer { close(fd) }
        var s = stat()
        guard fstat(fd,&s) == 0 else { throw VaultIO.unsafe }
        let scope = Data("islet-history-v1|\(try VaultIO.path(root))|\(s.st_ino)".utf8)
        let digest = Data(SHA256.hash(data:scope))
        #if ISLET_TESTS || ISLET_RENDER
        return HKDF<SHA256>.deriveKey(inputKeyMaterial:testing,info:digest,outputByteCount:32)
        #else
        let query: [String:Any] = [
            kSecClass as String:kSecClassGenericPassword,
            kSecAttrService as String:"local.islet.browser.history",
            kSecAttrAccount as String:digest.base64EncodedString(),
            kSecAttrSynchronizable as String:false
        ]
        var read = query
        read[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(read as CFDictionary,&result)
        if status == errSecSuccess, let data = result as? Data, data.count == 32 { return SymmetricKey(data:data) }
        guard status == errSecItemNotFound, create else { throw Problem("无法读取本机快照密钥，请检查钥匙串授权。") }
        let fresh = SymmetricKey(size:.bits256)
        var item = query
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecValueData as String] = fresh.withUnsafeBytes { Data($0) }
        let added = SecItemAdd(item as CFDictionary,nil)
        if added == errSecDuplicateItem { return try local(root,create:false) }
        guard added == errSecSuccess else { throw Problem("无法保存本机快照密钥。") }
        return fresh
        #endif
    }

    // 导出使用独立密码和每份随机盐。轮数固定在版本协议中，外部文件无法控制计算量。
    // 再与本机密钥结合，密码本身不能把资料转移到另一台设备或另一个资料库。
    static func key(_ local: SymmetricKey, password: String?, salt: Data) throws -> SymmetricKey {
        guard let password else { return local }
        guard password.trimmed.count >= 12, password.utf8.count <= 1024 else {
            throw Problem("备份密码至少 12 个字符，最多 1024 字节。")
        }
        var bytes = [UInt8](repeating:0,count:32)
        defer { _ = bytes.withUnsafeMutableBytes { $0.initializeMemory(as:UInt8.self,repeating:0) } }
        let status = password.withCString { text in
            salt.withUnsafeBytes { buffer in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),text,password.utf8.count,
                    buffer.bindMemory(to:UInt8.self).baseAddress,salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),600_000,&bytes,32)
            }
        }
        guard status == kCCSuccess else { throw Problem("无法生成备份密钥。") }
        return HKDF<SHA256>.deriveKey(inputKeyMaterial:local,salt:Data(bytes),
                                      info:Data("Islet export v1".utf8),outputByteCount:32)
    }

    static func header(_ profile: Profile, _ name: String) -> Data {
        Data("Islet v1|\(profile.id.uuidString)|\(profile.browser.rawValue)|\(name)".utf8)
    }

    static func seal(_ value: VaultPayload, root: URL, profile: Profile, name: String, password: String?) throws -> Data {
        let salt = SymmetricKey(size:.bits128).withUnsafeBytes { Data($0) }
        let prefix = Data("ISV1".utf8) + salt
        let secret = try key(local(root,create:true),password:password,salt:salt)
        let plain = try JSONEncoder().encode(value)
        guard let box = try AES.GCM.seal(plain,using:secret,authenticating:prefix + header(profile,name)).combined
        else { throw Problem("备份加密失败。") }
        return prefix + box
    }

    static func open(_ data: Data, root: URL, profile: Profile, name: String, password: String?) throws -> VaultPayload {
        let invalid = Problem("密码不正确、备份已损坏或不属于本机当前资料库的原环境。")
        guard data.count >= 48, data.prefix(4) == Data("ISV1".utf8) else { throw invalid }
        let secret = try key(local(root,create:false),password:password,salt:data.subdata(in:4..<20))
        guard let box = try? AES.GCM.SealedBox(combined:data.dropFirst(20)),
              let plain = try? AES.GCM.open(box,using:secret,authenticating:data.prefix(20) + header(profile,name)),
              let value = try? JSONDecoder().decode(VaultPayload.self,from:plain),
              value.id == profile.id, value.browser == profile.browser else { throw invalid }
        return value
    }
}

// 只编码明确允许的设置。禁止序列化整个 Library、Profile、Preferences 或 user.js，
// 因为它们可能包含节点、启动参数、备注、浏览器账户或将来加入的私密字段。
// 使用现有模型的隐私选项，恢复后由原启动流程生成浏览器偏好，不直接拼写浏览器脚本。
private struct VaultPayload: Codable {
    let id: UUID
    let browser: Browser
    let language, timezone, size: String
    let homepage: String?
    let group: String?
    let privacy: Fingerprint
    let firefox: FirefoxPrivacy?
    let bookmarks: [String]

    init(_ p: Profile, bookmarks: [String]) {
        id = p.id
        browser = p.browser
        language = p.language
        timezone = p.timezone
        size = p.size
        homepage = p.homepage.isEmpty || Self.safeURL(p.homepage) ? p.homepage : nil
        group = Self.safeGroup(p.group) ? p.group : nil
        var fp = p.fingerprint
        fp.userAgent = ""
        privacy = fp
        firefox = p.gecko
        self.bookmarks = bookmarks
    }

    private static func sensitive(_ value: String) -> Bool {
        value.range(of:#"(?i)token|secret|session|cookie|password|private.?key|auth|login|reset|verify|invite|[a-z0-9_-]{20,}"#,
                    options:.regularExpression) != nil
    }

    private static func safeGroup(_ value: String) -> Bool {
        value.range(of:#"\A[\p{L}\p{N} _.-]{0,40}\z"#,options:.regularExpression) != nil && !sensitive(value)
    }

    // 只保留简单的公开 HTTP(S) 地址。整条跳过带参数、片段、用户信息、编码字符、
    // 认证路径和疑似随机串的地址，避免把临时访问链接缩短成含义不同的页面。
    static func safeURL(_ value: String) -> Bool {
        guard value.utf8.count <= 512, !sensitive(value),
              value.range(of:#"\Ahttps?://[A-Za-z0-9.-]+(:[0-9]{1,5})?(/[A-Za-z0-9._/-]*)?\z"#,options:.regularExpression) != nil,
              let url = URLComponents(string:value), url.host?.isEmpty == false,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return false }
        return true
    }

    func applying(to current: Profile) throws -> Profile {
        guard id == current.id, browser == current.browser, privacy.userAgent.isEmpty,
              bookmarks.count <= 10_000, bookmarks.allSatisfy(Self.safeURL),
              !browser.isGecko || bookmarks.isEmpty else { throw Problem("备份与目标环境不匹配。") }
        var p = current
        p.language = language
        p.timezone = timezone
        p.size = size
        // 与首页保持一致。安全快照无法保存的当前分组，恢复后也无法撤销覆盖。
        if let group, Self.safeGroup(group), Self.safeGroup(current.group) { p.group = group }
        if let homepage, homepage.isEmpty || Self.safeURL(homepage) {
            // 带私密参数的现有首页无法纳入安全快照，因而也不允许恢复流程覆盖它。
            if current.homepage.isEmpty || Self.safeURL(current.homepage) { p.homepage = homepage }
        }
        var fp = privacy
        fp.userAgent = current.fingerprint.userAgent
        p.fingerprint = fp
        p.gecko = firefox
        try p.validate()
        return p
    }
}

// Chromium 书签只读取 Default/Bookmarks 内三棵本地树。标题、同步数据、扩展元数据
// 及任意未知字段不会进入备份。Gecko 的 places.sqlite 同时保存历史，不予读取。
struct VaultBookmarks {
    typealias Object = [String:Any]
    let url: URL
    let original: Data?
    var document: Object = [:]
    var roots: [String:Object] = [:]
    var urls = [String]()
    var existingURLs = Set<String>()
    var maxID: Int64 = 3
    var entries = 0

    init(_ storage: Storage, _ p: Profile) throws {
        url = storage.browserData(p.id).appendingPathComponent("Default/Bookmarks")
        original = p.browser.isGecko ? nil : try VaultIO.read(url)
        guard let original else { return }
        guard let object = try JSONSerialization.jsonObject(with:original) as? Object,
              let trees = object["roots"] as? [String:Object], trees["bookmark_bar"] != nil else {
            throw Problem("无法识别 Chromium 书签，已保留原文件。")
        }
        document = object
        roots = trees
        for key in ["bookmark_bar","other","synced"] {
            if let tree = trees[key] { try visit(tree,depth:0) }
        }
    }

    mutating func visit(_ node: Object, depth: Int) throws {
        entries += 1
        guard depth < 48, entries <= 50_000 else { throw Problem("书签数量或层级超过限制。") }
        if let value = node["id"] as? String, let n = Int64(value) { maxID = max(n,maxID) }
        if node["type"] as? String == "url" {
            if let link = node["url"] as? String { existingURLs.insert(link) }
            if let link = node["url"] as? String, VaultPayload.safeURL(link) {
                // 必须在追加前检查。最后一项之后没有下一次递归，超限快照将无法恢复。
                guard urls.count < 10_000 else { throw Problem("可备份的书签超过 10000 条。") }
                urls.append(link)
            }
        } else if let children = node["children"] as? [Object] {
            for child in children { try visit(child,depth:depth+1) }
        } else { throw Problem("书签结构异常，已保留原文件。") }
    }

    // 仅补回缺失的网址。保留已有文件夹、标题、不符合导出条件的书签和其他浏览器字段。
    // 没有书签文件时才建立标准根。浏览器在下次启动时自行重建校验和。
    mutating func merging(_ links: [String],titles:[String:String] = [:]) throws -> Data? {
        var seen = existingURLs
        let additions = links.filter { seen.insert($0).inserted }
        guard !additions.isEmpty else { return nil }
        // seen 只用于去重。原文件中重复网址仍占用条目，合并结果也必须能再次创建快照。
        guard maxID < Int64.max - Int64(additions.count), urls.count + additions.count <= 10_000,
              entries + additions.count <= 50_000 else { throw Problem("无法再添加书签。") }
        if original == nil {
            document["version"] = 1
            for (index,key) in ["bookmark_bar","other","synced"].enumerated() {
                roots[key] = ["id":String(index+1),"name":key,"type":"folder","children":[Object]()]
            }
        }
        guard var bar = roots["bookmark_bar"], var children = bar["children"] as? [Object] else {
            throw Problem("书签栏无效。")
        }
        for link in additions {
            maxID += 1
            children.append(["name":titles[link] ?? URLComponents(string:link)?.host ?? link,"type":"url","url":link,
                             "id":String(maxID),"guid":UUID().uuidString.lowercased(),
                             "date_added":String(Int64((Date().timeIntervalSince1970 + 11644473600) * 1_000_000))])
        }
        bar["children"] = children
        roots["bookmark_bar"] = bar
        document["roots"] = roots
        document.removeValue(forKey:"checksum")
        let data = try JSONSerialization.data(withJSONObject:document,options:.withoutEscapingSlashes)
        guard data.count <= VaultIO.limit else { throw Problem("合并后书签文件过大。") }
        return data
    }
}

private struct VaultFolder {
    let storage: Storage
    let profile: Profile
    var base: URL { storage.root.appendingPathComponent("Snapshots").appendingPathComponent(profile.id.uuidString) }
    var marker: URL { base.appendingPathComponent("daily") }

    func prepare() throws {
        for url in [base.deletingLastPathComponent(),base] {
            guard let fd = try VaultIO.directory(url,create:true) else { throw VaultIO.unsafe }
            close(fd)
        }
    }

    func history() throws -> [VaultSnapshot] {
        guard let dir = try VaultIO.directory(base) else { return [] }
        defer { close(dir) }
        var rows = [VaultSnapshot]()
        for file in try VaultIO.names(dir) where file.hasSuffix(".isnap") {
            let parts = file.split(separator:".")
            guard parts.count == 4, let ms = Int64(parts[0]), ms > 0,
                  let kind = VaultSnapshot.Kind(rawValue:String(parts[1])),
                  let id = UUID(uuidString:String(parts[2])),
                  file == "\(ms).\(kind.rawValue).\(id.uuidString).isnap",
                  let s = try VaultIO.info(dir,file) else { throw Problem("快照目录含未知记录。") }
            try VaultIO.regular(s)
            rows.append(VaultSnapshot(id:id,date:Date(timeIntervalSince1970:Double(ms)/1000),
                                      kind:kind,bytes:s.st_size,file:file))
        }
        return rows.sorted { $0.date > $1.date }
    }

    func record(_ id: UUID) throws -> URL {
        guard let row = try history().first(where:{ $0.id == id }) else { throw Problem("快照已移除，请刷新。") }
        return base.appendingPathComponent(row.file)
    }

    func capture(_ kind: VaultSnapshot.Kind, bookmarks: VaultBookmarks) throws {
        try prepare()
        let name = "\(Int64(Date().timeIntervalSince1970 * 1000)).\(kind.rawValue).\(UUID().uuidString).isnap"
        let payload = VaultPayload(profile,bookmarks:bookmarks.urls)
        let data = try VaultCipher.seal(payload,root:storage.root,profile:profile,name:name,password:nil)
        try VaultIO.write(data,to:base.appendingPathComponent(name))
        if kind == .automatic {
            // 只轮换自动生成的快照；手动快照、恢复前快照均保留至用户主动删除。
            for item in try history().filter({ $0.kind == .automatic }).dropFirst(7) {
                try VaultIO.remove(base.appendingPathComponent(item.file))
            }
        }
    }

    func external(_ url: URL) throws {
        let root = try VaultIO.path(storage.root), file = try VaultIO.path(url)
        guard url.pathExtension.lowercased() == "isletbackup",
              !file.lowercased().hasPrefix(root.lowercased() + "/"),
              let parent = try VaultIO.directory(url.deletingLastPathComponent()) else {
            throw Problem("请选择本机资料库以外的 .isletbackup 文件。")
        }
        defer { close(parent) }
        guard try url.deletingLastPathComponent().resourceValues(forKeys:[.volumeIsLocalKey]).volumeIsLocal == true else {
            throw Problem("请使用本机磁盘。")
        }
    }
}

enum VaultSource {
    case snapshot(UUID)
    case file(URL, String)
}

extension Store {
    private func vaultFolder(_ id: UUID) throws -> VaultFolder {
        guard let p = library.profiles.first(where:{ $0.id == id }),
              library.recycled?.contains(where:{ $0.id == id }) != true else { throw Problem("原环境已移除。") }
        return VaultFolder(storage:storage,profile:p)
    }

    private func vaultCheck(_ folder: VaultFolder) throws {
        let p = folder.profile
        guard !closing, states[p.id] == nil, testing != p.id,
              library.profiles.first(where:{ $0.id == p.id }) == p else { throw Problem("环境已变化或正在使用，请先停止环境和测试。") }
        guard let root = try VaultIO.directory(storage.root) else { throw VaultIO.unsafe }
        defer { close(root) }
        if let s = try VaultIO.info(root,"library.json") { try VaultIO.regular(s) }
        let base = storage.browserData(p.id)
        guard let dir = try VaultIO.directory(base) else { return }
        defer { close(dir) }
        try ensureUnused(base)
        // 浏览器启动时锁可能尚未写完。即使无法解析 PID 也保守拒绝操作。
        guard try VaultIO.info(dir,"SingletonLock") == nil else { throw Problem("浏览器目录仍有占用锁，请先正常退出浏览器。") }
        if p.browser.isGecko {
            if let s = try VaultIO.info(dir,".parentlock") { try VaultIO.regular(s) }
            try FirefoxPrivacy.ensureUnlocked(base)
        }
    }

    // 在主 actor 取得维护权，退出（包括抛错）时释放。慢速派生、加密和目录扫描在后台进行。
    private func withVault<T>(_ id: UUID, _ body: (VaultFolder) async throws -> T) async throws -> T {
        let folder = try vaultFolder(id)
        guard maintenance.insert(id).inserted else { throw Problem("该环境正在维护，请稍后重试。") }
        defer { maintenance.remove(id) }
        try vaultCheck(folder)
        try folder.profile.validate()
        return try await body(folder)
    }

    func vaultHistory(_ id: UUID) throws -> [VaultSnapshot] { try vaultFolder(id).history() }
    func vaultAutomatic(_ id: UUID) throws -> Bool { try VaultIO.read(vaultFolder(id).marker) == Data([1]) }

    func setVaultAutomatic(_ id: UUID, enabled: Bool) throws {
        let folder = try vaultFolder(id)
        guard !maintenance.contains(id) else { throw Problem("该环境正在维护。") }
        if enabled {
            try folder.prepare()
            if try !vaultAutomatic(id) { try VaultIO.write(Data([1]),to:folder.marker) }
        } else if try VaultIO.read(folder.marker) != nil {
            // 从未开启的环境可能连快照目录都没有。重复关闭无需创建目录。
            try VaultIO.remove(folder.marker)
        }
    }

    func deleteVaultSnapshot(_ id: UUID, snapshot: UUID) throws {
        guard !maintenance.contains(id) else { throw Problem("该环境正在维护。") }
        try VaultIO.remove(vaultFolder(id).record(snapshot))
    }

    func vaultSnapshot(_ id: UUID, automatic: Bool = false) async throws {
        try await withVault(id) { folder in
            try await Task.detached(priority:.utility) {
                let current = try VaultBookmarks(folder.storage,folder.profile)
                try folder.capture(automatic ? .automatic : .manual,bookmarks:current)
            }.value
        }
    }

    // 接入 Main.swift 现有定时检查循环。默认关闭，不创建后台服务；运行中的环境下轮再试。
    func scheduledVaultSnapshots() async {
        for p in library.profiles {
            if closing || Task.isCancelled { return }
            guard states[p.id] == nil, testing != p.id, !maintenance.contains(p.id) else { continue }
            do {
                guard try vaultAutomatic(p.id) else { continue }
                if let last = try vaultHistory(p.id).first(where:{ $0.kind == .automatic }),
                   Date().timeIntervalSince(last.date) < 86400 { continue }
                try await vaultSnapshot(p.id,automatic:true)
            } catch { if !closing { notice = "「\(p.name)」自动快照失败，稍后将重试。\(error.localizedDescription)" } }
        }
    }

    func exportVault(_ id: UUID, to url: URL, password: String) async throws {
        try await withVault(id) { folder in
            try await Task.detached(priority:.userInitiated) {
                try folder.external(url)
                let bookmarks = try VaultBookmarks(folder.storage,folder.profile)
                let data = try VaultCipher.seal(VaultPayload(folder.profile,bookmarks:bookmarks.urls),
                    root:folder.storage.root,profile:folder.profile,name:"export",password:password)
                try VaultIO.write(data,to:url)
            }.value
        }
    }

    func restoreVault(_ id: UUID, from source: VaultSource) async throws {
        try await withVault(id) { folder in
            let p = folder.profile
            let value = try await Task.detached(priority:.userInitiated) {
                let url: URL, password: String?
                switch source {
                case .snapshot(let uuid): url = try folder.record(uuid); password = nil
                case .file(let file,let pass): try folder.external(file); url = file; password = pass
                }
                guard let data = try VaultIO.read(url) else { throw Problem("找不到备份。") }
                return try VaultCipher.open(data,root:folder.storage.root,profile:p,
                                            name:password == nil ? url.lastPathComponent : "export",password:password)
            }.value
            let restored = try value.applying(to:p)
            try vaultCheck(folder)
            let (bookmarks,merged) = try await Task.detached(priority:.userInitiated) {
                var current = try VaultBookmarks(folder.storage,p)
                let merged = try current.merging(value.bookmarks)
                // 认证、模型校验、合并预检均成功后才创建安全快照。任何写入失败都禁止继续。
                try folder.capture(.safety,bookmarks:current)
                return (current,merged)
            }.value
            try vaultCheck(folder)
            // 文件提交和 Store.update 之间不挂起，避免交错编辑。仅在内存保留书签原件，
            // 索引写入失败则回滚，不向快照或临时备份目录复制未筛选的书签。
            if let merged {
                for dir in [storage.root.appendingPathComponent("Profiles"), storage.browserData(id),
                            bookmarks.url.deletingLastPathComponent()] {
                    guard let fd = try VaultIO.directory(dir,create:true) else { throw VaultIO.unsafe }
                    close(fd)
                }
                try VaultIO.write(merged,to:bookmarks.url,replacing:bookmarks.original)
            }
            do {
                try update { lib in
                    guard let index = lib.profiles.firstIndex(of:p) else { throw Problem("原环境已变化。") }
                    lib.profiles[index] = restored
                }
            } catch {
                if let merged {
                    if let old = bookmarks.original { try VaultIO.write(old,to:bookmarks.url,replacing:merged) }
                    else if try VaultIO.read(bookmarks.url) == merged { try VaultIO.remove(bookmarks.url) }
                }
                throw error
            }
        }
    }

    func vaultCaches(_ id: UUID, clearing types: Set<VaultCache> = []) async throws -> [VaultCache:VaultCacheStats] {
        try await withVault(id) { folder in
            let path = storage.browserData(id), gecko = folder.profile.browser.isGecko
            let selection = types.isEmpty ? Set(VaultCache.allCases) : types
            let report = try await Task.detached(priority:.utility) {
                try VaultIO.caches(path,gecko:gecko,types:selection,deleting:false)
            }.value
            guard !types.isEmpty else { return report }
            // 所选目录全部通过预检后再清理，避免某一分类含链接时先删掉其他分类。
            try vaultCheck(folder)
            return try await Task.detached(priority:.utility) {
                try VaultIO.caches(path,gecko:gecko,types:selection,deleting:true)
            }.value
        }
    }
}
