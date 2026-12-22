import Foundation
import CryptoKit
import Darwin
import zlib

// 索引只保存标签、用户已知的权限和归档元数据。原始 ZIP 与浏览器目录分开，
// 不会把代码、来源路径或浏览器设置塞入 library.json。
struct AddonToolsConfig: Codable {
    var tags: [String:[String]] = [:]
    var baselines: [String:AddonSnapshot] = [:]
    var archives: [AddonArchive] = []

    static func labels(_ text:String) throws -> [String] {
        var seen = Set<String>()
        let values = text.components(separatedBy:CharacterSet(charactersIn:",，、"))
            .map { $0.trimmed }.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        guard values.count <= 10, values.allSatisfy({
            $0.count <= 20 && $0.rangeOfCharacter(from:.controlCharacters) == nil
        }) else { throw Problem("最多 10 个标签，每个不超过 20 个字符，不能含控制字符。") }
        return values
    }
}

struct AddonSnapshot: Codable, Equatable {
    let version: String
    let permissions: [String]

    // 保留权限的来源。将可选权限改成必需权限时，即使名字相同也要提醒。
    // 同时记录内容脚本的匹配范围，避免忽略不在 host_permissions 里的站点。
    static func read(_ object:[String:Any], gecko:Bool = false) throws -> Self {
        guard let version = object["version"] as? String, !version.trimmed.isEmpty,
              version.utf8.count <= 100, version.rangeOfCharacter(from:.controlCharacters) == nil
        else { throw Problem("清单缺少有效版本。") }
        var values = Set<String>()
        func collect(_ field:Any?, _ category:String) throws {
            guard let field, !(field is NSNull) else { return }
            guard let list = field as? [String], list.count <= 2048 else { throw Problem("权限字段格式异常。") }
            for value in list {
                guard !value.trimmed.isEmpty, value.utf8.count <= 1024,
                      value.rangeOfCharacter(from:.controlCharacters) == nil, values.count < 2048
                else { throw Problem("权限列表过长或含无效内容。") }
                values.insert(category + " · " + value)
            }
        }
        if gecko {
            // 仅信任 extensions.json 的结构化声明，绝不按其中的 path 打开外部文件。
            guard let required = object["userPermissions"] as? [String:Any],
                  required["permissions"] != nil || required["origins"] != nil
            else { throw Problem("Firefox 未提供权限清单，请在扩展管理页核对。") }
            for (key,prefix) in [("userPermissions","必需"),("optionalPermissions","可选")] {
                guard let field = object[key], !(field is NSNull) else { continue }
                guard let group = field as? [String:Any] else { throw Problem("Firefox 权限数据无效。") }
                try collect(group["permissions"],prefix)
                try collect(group["origins"],prefix + "站点")
                try collect(group["data_collection"],prefix + "数据收集")
            }
        } else {
            try collect(object["permissions"],"必需")
            try collect(object["host_permissions"],"站点")
            try collect(object["optional_permissions"],"可选")
            try collect(object["optional_host_permissions"],"可选站点")
            if let scripts = object["content_scripts"] {
                guard let groups = scripts as? [[String:Any]] else { throw Problem("内容脚本声明无效。") }
                for group in groups {
                    try collect(group["matches"],"脚本站点")
                    try collect(group["exclude_matches"],"脚本排除")
                }
            }
        }
        return Self(version:version,permissions:values.sorted())
    }

    func changes(from previous:Self?) -> [String] {
        guard let previous else { return [] }
        let old = Set(previous.permissions), new = Set(permissions)
        return new.subtracting(old).sorted().map { "新增 · " + $0 }
            + old.subtracting(new).sorted().map { "移除 · " + $0 }
    }
}

// 从已打开的父目录逐级定位，避免先检查路径、随后读取时被符号链接换走。
// 缺失与不可读分开返回，清单损坏、链接和权限错误不能被误判为尚未安装。
private final class AddonDirectory {
    let fd: Int32
    private init(_ fd:Int32) { self.fd = fd }
    deinit { close(fd) }

    static func openRoot(_ storage:Storage) throws -> AddonDirectory {
        let fd = Darwin.open(storage.root.path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Problem("无法打开资料库目录，请检查访问权限及链接。") }
        return AddonDirectory(fd)
    }

    func child(_ name:String, create:Bool = false) throws -> AddonDirectory? {
        if create && mkdirat(fd,name,0o700) != 0 && errno != EEXIST { throw Problem("归档目录创建失败。") }
        let next = openat(fd,name,O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if next < 0 && errno == ENOENT && !create { return nil }
        guard next >= 0 else { throw Problem("目录异常或为链接，请检查文件权限。") }
        return AddonDirectory(next)
    }

    func versions() throws -> [String] {
        let copy = dup(fd)
        guard copy >= 0 else { throw Problem("无法读取扩展目录。") }
        guard let dir = fdopendir(copy) else { close(copy); throw Problem("扩展目录不可读。") }
        defer { closedir(dir) }
        var names = [String]()
        while true {
            errno = 0
            guard let entry = readdir(dir) else {
                if errno != 0 { throw Problem("枚举扩展版本失败。") }
                break
            }
            let name = withUnsafeBytes(of:entry.pointee.d_name) { String(decoding:$0.prefix { $0 != 0 },as:UTF8.self) }
            if name.first?.isNumber == true { names.append(name) }
            guard names.count <= 100 else { throw Problem("版本目录过多，请在管理页核对。") }
        }
        return names.sorted()
    }

    static func bytes(_ file:Int32, limit:Int) throws -> Data {
        let handle = FileHandle(fileDescriptor:file,closeOnDealloc:true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(file,&info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_nlink == 1, info.st_size > 0, info.st_size <= limit,
              let data = try handle.read(upToCount:limit + 1), data.count == info.st_size
        else { throw Problem("文件为空、过大、包含链接或正在变化，请检查后重试。") }
        return data
    }

    func read(_ name:String, limit:Int) throws -> Data? {
        let file = openat(fd,name,O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if file < 0 && errno == ENOENT { return nil }
        guard file >= 0 else { throw Problem("文件不可读或为链接。") }
        return try Self.bytes(file,limit:limit)
    }

    func json(_ name:String, limit:Int = 1024*1024) throws -> [String:Any]? {
        guard let data = try read(name,limit:limit) else { return nil }
        guard let object = (try? JSONSerialization.jsonObject(with:data)) as? [String:Any]
        else { throw Problem("\(name) 解析失败，请停止环境后刷新。") }
        return object
    }
}

struct AddonAudit: Identifiable {
    let rule: AddonDeployment
    let profile: Profile
    // Firefox 商店短名不等同于运行时 ID。重新绑定 ID 时必须独立建立基线。
    var id:String { rule.id.uuidString + "/" + profile.id.uuidString + "/" + rule.identifier }
    var versions = [LocalAddon]()
    var snapshot: AddonSnapshot?
    var issues = [String]()
    var status:String { versions.isEmpty && !issues.isEmpty ? "清单未知" : rule.status(versions) }

    static func scan(_ library:Library, storage:Storage) -> [Self] {
        var result = [Self]()
        let rules = library.deployments ?? []
        for profile in library.profiles {
            let assigned = rules.filter { $0.targets.contains(profile.id) }
            guard !assigned.isEmpty else { continue }
            // Gecko 的索引覆盖整个环境，只解码一次。Chromium 只读被分配的 ID。
            var directory: AddonDirectory?
            var gecko = [[String:Any]]()
            var failure: String?
            do {
                directory = try AddonDirectory.openRoot(storage).child("Profiles")?.child(profile.id.uuidString)
                if profile.browser.isGecko, let object = try directory?.json("extensions.json",limit:16*1024*1024) {
                    guard let entries = object["addons"] as? [[String:Any]] else { throw Problem("Firefox 扩展索引不完整。") }
                    gecko = entries.filter { $0["type"] as? String == "extension" && $0["location"] as? String == "app-profile" }
                }
            } catch { failure = error.localizedDescription }
            for rule in assigned {
                var audit = Self(rule:rule,profile:profile)
                do {
                    guard let entry = library.addonBookmarks?.first(where:{ $0.id == rule.id }),
                          entry.gecko == profile.browser.isGecko, !rule.identifier.isEmpty,
                          entry.gecko || entry.code == rule.identifier else { throw Problem("收藏与分配不匹配，请重新分配。") }
                    _ = try AddonPage.listing(entry.code).destination(profile.browser)
                    if let failure { throw Problem(failure) }
                    if entry.gecko {
                        for item in gecko where item["id"] as? String == rule.identifier {
                            let state = (item["active"] as? Bool).map { $0 ? "启用" : "停用" } ?? "状态未知"
                            audit.versions.append(LocalAddon(name:entry.label,version:item["version"] as? String ?? "未知",
                                                            state:state,identifier:rule.identifier))
                            if state != "启用" { audit.issues.append("请在 Firefox 管理页检查启用状态、签名和兼容性。") }
                            guard audit.versions.count == 1 else { throw Problem("存在重复 ID，无法确定权限。") }
                            audit.snapshot = try AddonSnapshot.read(item,gecko:true)
                        }
                    } else if let folder = try directory?.child("Default")?.child("Extensions")?.child(rule.identifier) {
                        var copies = [AddonSnapshot]()
                        for name in try folder.versions() {
                            guard let manifest = try folder.child(name)?.json("manifest.json") else {
                                throw Problem("版本目录缺少 manifest.json，请核对安装是否完整。")
                            }
                            audit.versions.append(LocalAddon(name:entry.label,version:manifest["version"] as? String ?? "未知",
                                                            state:"本地文件",identifier:rule.identifier))
                            copies.append(try AddonSnapshot.read(manifest))
                        }
                        // 保留全部文件版本。多个副本只比较最高数字版，绝不据此推断正在运行的版本。
                        if case .unknown = rule.assess(audit.versions) { throw Problem("版本无法比较，请手动核对。") }
                        let sorted = copies.compactMap { row in ReleaseNumber(row.version).map { ($0,row) } }
                            .sorted { $0.0 > $1.0 }
                        if let best = sorted.first, sorted.contains(where:{ $0.0 == best.0 && $0.1.permissions != best.1.permissions }) {
                            throw Problem("同版本副本的权限不一致，请检查安装目录。")
                        }
                        audit.snapshot = sorted.first?.1 ?? copies.first
                    }
                    if audit.versions.isEmpty {
                        audit.issues.append(try audit.missingReason(directory))
                    } else if case .outdated = rule.assess(audit.versions) {
                        audit.issues.append("低于最低版本，请在官方商店检查更新。")
                    } else if case .unknown = rule.assess(audit.versions) {
                        audit.issues.append("版本无法比较，请手动核对。")
                    }
                } catch {
                    audit.snapshot = nil
                    audit.issues.append(error.localizedDescription)
                }
                result.append(audit)
            }
        }
        return result
    }

    private func missingReason(_ folder:AddonDirectory?) throws -> String {
        if profile.browser.isGecko {
            return rule.pending.contains(profile.id) ? "尚未检测到，等待下次正常启动时查看商店。" : "尚未检测到，请在 Firefox 商店确认安装及授权。"
        }
        guard let file = try folder?.child("External Extensions")?.json(rule.identifier + ".json") else {
            return "尚未检测到商店配置，请正常启动环境后刷新。"
        }
        guard file["islet_owner"] as? String == "Islet-" + profile.id.uuidString,
              file["external_update_url"] as? String == "https://clients2.google.com/service/update2/crx"
        else { return "商店配置与分配不一致，请检查其他来源的配置。" }
        return "已有商店配置，未发现本地文件。请检查商店连接、浏览器策略和授权提示。"
    }
}

// 只接受普通单卷 ZIP。逐项有界解码并验证 CRC，归档时只保留根清单。
// 仅在部署流程中，调用方才会接收解码后的普通文件。中央目录和本地头必须描述同一组连续记录，避免不同
// 解压器看到不同的路径、大小或隐藏条目。拒绝不支持的格式比猜测安全。
struct AddonZIP {
    static let limit = 32 * 1024 * 1024
    let data: Data
    private var invalid:Problem { Problem("ZIP 结构不完整或不受支持，请使用普通未加密的 ZIP。") }

    private func word(_ offset:Int) -> Int {
        Int(data[offset]) | (Int(data[offset+1]) << 8)
    }
    private func long(_ offset:Int) -> Int {
        word(offset) | (word(offset+2) << 16)
    }

    // 允许常用时间戳、UID/GID 等非路径字段，拒绝 ZIP64、别名和链接元数据。
    private func extras(_ start:Int, _ end:Int) throws {
        var cursor = start
        while cursor < end {
            guard cursor + 4 <= end, [0x5455,0x7875,0x5855,0x7855,0x000a].contains(word(cursor)) else { throw invalid }
            cursor += 4 + word(cursor+2)
        }
        guard cursor == end else { throw invalid }
    }

    private func unpack(_ range:Range<Int>, method:Int, size:Int, checksum:Int) throws -> Data {
        let input = data.subdata(in:range)
        let output: Data
        if method == 0 {
            guard size == input.count else { throw invalid }
            output = input
        } else {
            // ZIP 的 DEFLATE 没有 zlib 外壳。多给一个字节检测虚报长度，
            // 并要求压缩流被完整消费，不能用目录中伪造的尺寸截断校验。
            var stream = z_stream()
            guard inflateInit2_(&stream,-MAX_WBITS,ZLIB_VERSION,Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw invalid }
            defer { inflateEnd(&stream) }
            var decoded = Data(count:size + 1)
            let result = input.withUnsafeBytes { (src:UnsafeRawBufferPointer) in
                decoded.withUnsafeMutableBytes { (dst:UnsafeMutableRawBufferPointer) in
                    stream.next_in = UnsafeMutablePointer(mutating:src.bindMemory(to:Bytef.self).baseAddress)
                    stream.avail_in = uInt(src.count)
                    stream.next_out = dst.bindMemory(to:Bytef.self).baseAddress
                    stream.avail_out = uInt(dst.count)
                    return inflate(&stream,Z_FINISH)
                }
            }
            guard result == Z_STREAM_END, stream.total_in == input.count, stream.total_out == size else { throw invalid }
            decoded.removeLast()
            output = decoded
        }
        let crc = output.withUnsafeBytes { crc32(0,$0.bindMemory(to:Bytef.self).baseAddress,uInt($0.count)) }
        guard crc == checksum else { throw Problem("ZIP 文件校验失败，内容可能损坏。") }
        return output
    }

    func manifest(consume:(([String],Data) throws -> Void)? = nil) throws -> [String:Any] {
        let end = data.count - 22
        guard end >= 0, data.count <= Self.limit, long(end) == 0x06054b50,
              long(end+4) == 0, word(end+8) == word(end+10), word(end+20) == 0,
              (1...4096).contains(word(end+10)) else { throw invalid }
        let central = long(end+16)
        guard central + long(end+12) == end else { throw invalid }
        var cursor = central, total = 0
        var entries = Set<String>(), files = Set<String>(), folders = Set<String>()
        var records = [Range<Int>]()
        var root: Data?
        for _ in 0..<word(end+10) {
            guard cursor + 46 <= end, long(cursor) == 0x02014b50 else { throw invalid }
            let flags = word(cursor+8), method = word(cursor+10), checksum = long(cursor+16)
            let packed = long(cursor+20), size = long(cursor+24), nameSize = word(cursor+28)
            let nameStart = cursor + 46, nameEnd = nameStart + nameSize
            let next = nameEnd + word(cursor+30)
            let local = long(cursor+42), mode = word(cursor+40) & 0xf000
            guard next <= end, word(cursor+32) == 0, word(cursor+34) == 0,
                  flags & ~0x080e == 0, method == 0 || method == 8,
                  (1...1024).contains(nameSize), let path = String(data:data[nameStart..<nameEnd],encoding:.utf8)
            else { throw invalid }
            try extras(nameEnd,next)
            let directory = path.hasSuffix("/")
            let parts = (directory ? String(path.dropLast()) : path).components(separatedBy:"/")
            // macOS 默认卷可能忽略大小写或规范化 Unicode。同名、父路径为文件、
            // 反斜线、盘符、绝对路径和链接都在接触文件系统之前拒绝。
            guard mode == 0 || mode == (directory ? 0x4000 : 0x8000),
                  word(cursor+38) & 0x408 == 0, directory || word(cursor+38) & 0x10 == 0,
                  !path.contains("\\"), !path.contains(":"), path.rangeOfCharacter(from:.controlCharacters) == nil,
                  parts.count <= 32, parts.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 255 && !$0.hasSuffix(".") && !$0.hasSuffix(" ") })
            else { throw Problem("ZIP 含不安全路径、特殊文件或链接。") }
            var key = ""
            for (index,part) in parts.enumerated() {
                key += (index == 0 ? "" : "/") + part.lowercased()
                guard !files.contains(key) else { throw Problem("ZIP 文件路径冲突。") }
                if directory || index < parts.count - 1 { folders.insert(key) }
            }
            guard entries.insert(key).inserted, directory || !folders.contains(key) else { throw Problem("ZIP 含重复路径。") }
            if !directory { files.insert(key) }
            total += size
            guard total <= 96*1024*1024, size <= 32*1024*1024,
                  path != "manifest.json" || size <= 1024*1024, !directory || size == 0,
                  size <= max(1024*1024,packed * 200) else { throw Problem("ZIP 展开体积或压缩比超限。") }
            let localName = local + 30, localEnd = localName + nameSize
            guard localEnd <= central, long(local) == 0x04034b50,
                  word(local+6) == flags, word(local+8) == method, word(local+26) == nameSize,
                  data[localName..<localEnd] == data[nameStart..<nameEnd] else { throw invalid }
            let start = localEnd + word(local+28), finish = start + packed
            guard finish <= central else { throw invalid }
            try extras(localEnd,start)
            var recordEnd = finish
            if flags & 8 == 0 {
                guard long(local+14) == checksum, long(local+18) == packed, long(local+22) == size else { throw invalid }
            } else {
                guard finish + 12 <= central else { throw invalid }
                let descriptor = finish + (long(finish) == 0x08074b50 ? 4 : 0)
                recordEnd = descriptor + 12
                guard recordEnd <= central, long(descriptor) == checksum, long(descriptor+4) == packed,
                      long(descriptor+8) == size, [0,checksum].contains(long(local+14)),
                      [0,packed].contains(long(local+18)), [0,size].contains(long(local+22)) else { throw invalid }
            }
            records.append(local..<recordEnd)
            let decoded = try unpack(start..<finish,method:method,size:size,checksum:checksum)
            if !directory { try consume?(parts,decoded) }
            if path == "manifest.json" { root = decoded }
            cursor = next
        }
        var expected = 0
        for record in records.sorted(by:{ $0.lowerBound < $1.lowerBound }) {
            guard record.lowerBound == expected else { throw invalid }
            expected = record.upperBound
        }
        guard expected == central, cursor == end else { throw invalid }
        guard let root, let json = (try? JSONSerialization.jsonObject(with:root)) as? [String:Any],
              let format = json["manifest_version"] as? Int, [2,3].contains(format),
              let name = json["name"] as? String, !name.trimmed.isEmpty, name.utf8.count <= 256,
              name.rangeOfCharacter(from:.controlCharacters) == nil
        else { throw Problem("ZIP 根目录需要有效的扩展 manifest.json（清单版本 2 或 3）。") }
        return json
    }
}

struct AddonArchive: Codable, Identifiable, Equatable {
    let id: UUID
    let name: String
    let snapshot: AddonSnapshot
    let digest: String
    let date: Date
    var selected: Bool
    // 名称只用于本地归类，不证明扩展身份，也不与同名的商店条目自动关联。
    var group:String { "zip/" + name.lowercased() }
    var filename:String { id.uuidString + ".zip" }

    private static func folder(_ storage:Storage, create:Bool = false) throws -> AddonDirectory {
        guard let folder = try AddonDirectory.openRoot(storage).child("AddonArchives",create:create)
        else { throw Problem("归档目录缺失。") }
        return folder
    }

    static func metadata(_ data:Data, id:UUID = UUID()) throws -> Self {
        let json = try AddonZIP(data:data).manifest()
        let snapshot = try AddonSnapshot.read(json)
        guard let name = json["name"] as? String, ReleaseNumber(snapshot.version) != nil else {
            throw Problem("扩展版本必须是数字和句点组成的版本号。")
        }
        let digest = SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
        return Self(id:id,name:name.trimmed,snapshot:snapshot,digest:digest,date:Date(),selected:true)
    }

    // 验证与写入使用同一份字节。独占创建随机文件名，导入失败只回收本次新建的文件。
    static func stage(_ url:URL, storage:Storage) throws -> Self {
        guard url.isFileURL, url.pathExtension.lowercased() == "zip" else { throw Problem("请选择本地 ZIP 文件。") }
        let source = Darwin.open(url.path,O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard source >= 0 else { throw Problem("无法打开 ZIP，请检查权限及符号链接。") }
        let data = try AddonDirectory.bytes(source,limit:AddonZIP.limit)
        let item = try metadata(data)
        let folder = try folder(storage,create:true)
        let file = openat(folder.fd,item.filename,O_CREAT | O_WRONLY | O_EXCL | O_NOFOLLOW | O_CLOEXEC,0o600)
        guard file >= 0 else { throw Problem("无法创建归档文件。") }
        let handle = FileHandle(fileDescriptor:file,closeOnDealloc:true)
        do {
            try handle.write(contentsOf:data)
            try handle.synchronize()
            try handle.close()
            return item
        } catch {
            try? handle.close()
            unlinkat(folder.fd,item.filename,0)
            throw error
        }
    }

    func discard(_ storage:Storage) {
        if let folder = try? Self.folder(storage) { unlinkat(folder.fd,filename,0) }
    }

    // 恢复和导出都重新读盘校验，防止替换、截断或索引与原包错配。
    // 摘要只用于完整性核对，不代表开发者身份、商店签名或安全审查。
    func verified(_ storage:Storage) throws -> Data {
        guard let data = try Self.folder(storage).read(filename,limit:AddonZIP.limit) else { throw Problem("归档文件已丢失。") }
        let actual = try Self.metadata(data,id:id)
        guard actual.digest == digest, actual.snapshot == snapshot, actual.name == name else {
            throw Problem("归档内容与记录不符，已停止操作。")
        }
        return data
    }

    func export(to url:URL, storage:Storage) throws {
        guard url.isFileURL, url.pathExtension.lowercased() == "zip" else { throw Problem("请导出为 ZIP 文件。") }
        let data = try verified(storage)
        // 禁止覆盖已有文件，包括原归档和指向其他位置的链接。
        try data.write(to:url,options:.withoutOverwriting)
    }
}

extension Store {
    var addonConfig:AddonToolsConfig { library.addonTools ?? AddonToolsConfig() }

    private func editAddonTools(_ change:(inout AddonToolsConfig) throws -> Void) throws {
        try update { library in
            var config = library.addonTools ?? AddonToolsConfig()
            try change(&config)
            library.addonTools = config
        }
    }

    func tagAddon(_ key:String, text:String) throws {
        let labels = try AddonToolsConfig.labels(text)
        try editAddonTools { $0.tags[key] = labels.isEmpty ? nil : labels }
    }

    // 首次读取仅记录可确认的权限。后续刷新绝不自动覆盖未确认的差异，
    // 即使扩展版本不变、应用重启、清单暂时丢失也能保留提醒。
    func recordAddonChecks(_ rows:[AddonAudit], acknowledge:Bool = false) throws {
        let current = addonConfig.baselines
        let valid = rows.filter { row in
            row.snapshot != nil && (acknowledge || current[row.id] == nil) &&
            library.deployments?.contains { $0.id == row.rule.id && $0.identifier == row.rule.identifier && $0.targets.contains(row.profile.id) } == true
        }
        guard !valid.isEmpty else { return }
        try editAddonTools { config in
            for row in valid { config.baselines[row.id] = row.snapshot }
        }
    }

    func importAddonZIP(_ url:URL) async throws -> AddonArchive {
        let storage = self.storage
        let item = try await Task.detached(priority:.utility) { try AddonArchive.stage(url,storage:storage) }.value
        do {
            // 等待磁盘期间其他面板也可能修改资料库，提交时使用最新快照。
            try editAddonTools { config in
                guard !config.archives.contains(where:{ $0.digest == item.digest }) else { throw Problem("此 ZIP 已归档。") }
                guard !config.archives.contains(where:{ $0.group == item.group && $0.snapshot.version == item.snapshot.version })
                else { throw Problem("已有同名同版本的不同包，已保留原归档。") }
                for index in config.archives.indices where config.archives[index].group == item.group {
                    config.archives[index].selected = false
                }
                config.archives.insert(item,at:0)
            }
            return item
        } catch {
            item.discard(storage)
            throw error
        }
    }

    func restoreAddonArchive(_ item:AddonArchive) async throws {
        let storage = self.storage
        try await Task.detached(priority:.utility) { _ = try item.verified(storage) }.value
        try editAddonTools { config in
            guard config.archives.contains(item) else { throw Problem("归档记录已变化，请刷新。") }
            for index in config.archives.indices where config.archives[index].group == item.group {
                config.archives[index].selected = config.archives[index].id == item.id
            }
        }
    }
}

extension AddonArchive {
    func checkForDeployment(_ storage:Storage) throws {
        let original = try verified(storage)
        let json = try AddonZIP(data:original).manifest()
        guard json["manifest_version"] as? Int == 3 else { throw Problem("本地部署要求 Manifest V3 扩展。") }
    }

    func install(_ storage:Storage,slot:UUID) throws -> String {
        // 只在确认分配后的启动路径展开已核验的包。使用私有临时目录并原子交换，
        // 避免增量覆盖后留下旧脚本，也不从用户提供的路径或 URL 加载扩展。
        let original = try verified(storage)
        let base = storage.root.appendingPathComponent("ManagedAddons")
        guard let container = try VaultIO.directory(base,create:true) else { throw VaultIO.unsafe }
        defer { close(container) }
        let name = slot.uuidString, temp = ".prepare-" + UUID().uuidString
        let stage = base.appendingPathComponent(temp)
        let path = base.appendingPathComponent(name).path
        guard !path.contains(","), mkdirat(container,temp,0o700) == 0 else { throw VaultIO.unsafe }
        defer { try? FileManager.default.removeItem(at:stage) }
        let json = try AddonZIP(data:original).manifest { parts,bytes in
            var parent = stage
            for part in parts.dropLast() {
                parent.appendPathComponent(part)
                guard let directory = try VaultIO.directory(parent,create:true) else { throw VaultIO.unsafe }
                close(directory)
            }
            guard let filename = parts.last, let folder = try VaultIO.directory(parent) else { throw VaultIO.unsafe }
            defer { close(folder) }
            let file = openat(folder,filename,O_WRONLY | O_NOFOLLOW | O_CLOEXEC | O_CREAT | O_EXCL,0o600)
            guard file >= 0 else { throw VaultIO.unsafe }
            defer { close(file) }
            try FileHandle(fileDescriptor:file,closeOnDealloc:false).write(contentsOf:bytes)
        }
        guard json["manifest_version"] as? Int == 3 else { throw Problem("本地部署要求 Manifest V3 扩展。") }
        let old = try VaultIO.info(container,name)
        guard old == nil || old!.st_mode & S_IFMT == S_IFDIR,
              renameatx_np(container,temp,container,name,UInt32(old == nil ? RENAME_EXCL : RENAME_SWAP)) == 0 else {
            throw Problem("本地扩展无法切换版本，已保留原目录。")
        }
        return path
    }
}
