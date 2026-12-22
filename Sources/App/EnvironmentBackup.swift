import CommonCrypto
import CryptoKit
import Darwin
import Foundation

/// 环境包独立于同机设置快照。只收录所选环境使用的节点，订阅 URL、钥匙串密钥、
/// 更新源以及管理器令牌均不进入档案。节点明文只存在于已认证的加密记录内。
private struct EnvironmentManifest: Codable {
    var profiles: [Profile]
    var nodes: [UUID: Data]
    var groups: [ProxyGroup]
    var rules: [AddonDeployment]
    var addons: [AddonBookmark]
    var defaults: [DefaultLink]?
    var packages: [LocalPackage]?
    var archives: [AddonArchive]?
}

/// 清单预览只保留核对所需的名称、浏览器和汇总数字。不能把包含节点明文的
/// EnvironmentManifest 放入 SwiftUI 的 @State，更不能为预览提前解出浏览目录。
struct RestorePreview {
    struct Item: Identifiable, Equatable {
        let id: UUID
        let original: String
        let destination: String
        let browser: String
        let pinned: Bool
    }
    let items: [Item]
    let nodes: Int
    let groups: Int
    let packages: Int
    let bytes: Int64
    let available: Int64?
    // 只在内存比较首条记录的认证标记，不显示或保存。重新加密的同一份清单
    // 也有不同标记，因而用户确认后即便路径不变也不能换成另一份有效环境包。
    let recordID: Data

    var capacityWarning: Bool { available.map { $0 < bytes } ?? false }

    /// 预览和提交共用命名规则。为每个冲突前缀记录下次起点，避免同名环境
    /// 较多时从 1 反复尝试。新名称也及时登记，避免包内两项互相覆盖。
    static func plan(_ profiles: [Profile], alongside existing: [String]) -> [Item] {
        var names = Set(existing.map { $0.trimmed.lowercased() })
        var suffixes = [String: Int]()
        return profiles.map { p in
            var name = p.name
            let stem = String(name.prefix(44))
            let key = stem.trimmed.lowercased()
            while !names.insert(name.trimmed.lowercased()).inserted {
                let index = suffixes[key, default: 1]
                name = stem + " · 恢复 \(index)"
                suffixes[key] = index + 1
            }
            return Item(id: p.id, original: p.name, destination: name, browser: p.browser.rawValue,
                        pinned: p.kernelPin != nil && p.kernelPin != "bundled")
        }
    }
}

struct BackupResult {
    var files = 0
    var bytes: Int64 = 0
    var names: [String] = []
    var pausedPackages = 0
    var summary: String {
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        let note = pausedPackages == 0 ? "" : " · \(pausedPackages) 项本地扩展待确认"
        return "\(names.count) 个环境，\(files) 个文件，\(size)" + note
    }
}

/// 一次仅处理一块，浏览器缓存再大也不需要等量内存或明文中间压缩包。
/// 每条记录通过 CryptoKit 独立认证，序号作为 AAD 防止块错序、重复或剪接。
/// 必须收到认证过的结束记录且紧接 EOF 才能把恢复目录转为正式环境。
private final class ArchiveStream {
    static let magic = Data("IsletEnvironment/1\n".utf8)
    static let block = 1024 * 1024
    static let maximum = 16 * block
    static var corrupt: Problem { Problem("密码不匹配，或环境包不完整、已更改或版本不支持。") }
    let file: FileHandle
    private let key: SymmetricKey
    private var index: UInt64 = 0
    private(set) var manifestID = Data()
    private func nextHeader() -> Data {
        defer { index += 1 }
        return Self.magic + withUnsafeBytes(of: index.bigEndian) { Data($0) }
    }

    init(_ file: FileHandle, password: String, writing: Bool) throws {
        self.file = file
        guard password.trimmed.count >= 12, password.utf8.count <= 1024 else {
            throw Problem("密码至少 12 个字符，最多 1024 字节。")
        }
        let salt: Data
        if writing {
            salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
            try file.write(contentsOf: Self.magic + salt)
        } else {
            guard try file.read(upToCount: Self.magic.count) == Self.magic,
                let data = try file.read(upToCount: 16), data.count == 16
            else { throw Self.corrupt }
            salt = data
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        defer { _ = bytes.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) } }
        let status = password.withCString { text in
            salt.withUnsafeBytes { buffer in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2), text, password.utf8.count,
                    buffer.bindMemory(to: UInt8.self).baseAddress, salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &bytes, 32)
            }
        }
        guard status == kCCSuccess else { throw Problem("不能创建环境包密钥。") }
        key = SymmetricKey(data: bytes)
    }
    func write(_ data: Data) throws {
        try Task.checkCancellation()
        guard data.count <= Self.maximum,
            let sealed = try AES.GCM.seal(data, using: key, authenticating: nextHeader()).combined
        else { throw Problem("环境清单过大，请减少所选环境数量。") }
        try file.write(contentsOf: withUnsafeBytes(of: UInt32(sealed.count).bigEndian) { Data($0) })
        try file.write(contentsOf: sealed)
    }
    func read(limit: Int = block) throws -> Data {
        try Task.checkCancellation()
        guard let prefix = try file.read(upToCount: 4), prefix.count == 4 else { throw Self.corrupt }
        let length = prefix.reduce(0) { $0 * 256 + Int($1) }
        guard (28...limit + 28).contains(length), let data = try file.read(upToCount: length), data.count == length,
            let box = try? AES.GCM.SealedBox(combined: data),
            let open = try? AES.GCM.open(box, using: key, authenticating: nextHeader())
        else { throw Self.corrupt }
        if index == 1 { manifestID = box.tag }
        return open
    }
}

typealias BackupProgress = @Sendable (_ files: Int, _ bytes: Int64) -> Void

private enum EnvironmentArchive {
    // 每次任务只在自己的后台线程上更新计数。大文件也按块报告进度，界面最多
    // 每 160 毫秒更新一次，避免遍历数十万小文件时把主线程的事件队列塞满。
    private struct Meter {
        let callback: BackupProgress?
        var last: UInt64 = 0
        mutating func send(_ stats: BackupResult, force: Bool = false) {
            guard let callback else { return }
            let now = DispatchTime.now().uptimeNanoseconds
            guard force || now - last >= 160_000_000 else { return }
            last = now
            callback(stats.files, stats.bytes)
        }
    }

    // APFS 可能忽略大小写，单靠路径前缀无法识别资料库的其他拼写。
    // 从目标目录向上核对设备和 inode，用描述符确认文件不会写进待归档的资料库。
    private static func checkDestination(_ directory: Int32, storage: Storage) throws {
        guard let root = try VaultIO.directory(storage.root) else { return }
        defer { close(root) }
        var origin = stat()
        guard fstat(root, &origin) == 0 else { throw VaultIO.unsafe }
        var cursor = dup(directory)
        guard cursor >= 0 else { throw VaultIO.unsafe }
        defer { close(cursor) }
        for _ in 0..<256 {
            var here = stat()
            var parent = stat()
            guard fstat(cursor, &here) == 0 else { throw VaultIO.unsafe }
            guard here.st_ino != origin.st_ino || here.st_dev != origin.st_dev else {
                throw Problem("请将环境包保存到资料库以外的位置。")
            }
            let next = openat(cursor, "..", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { throw VaultIO.unsafe }
            close(cursor)
            cursor = next
            guard fstat(next, &parent) == 0 else { throw VaultIO.unsafe }
            if parent.st_ino == here.st_ino && parent.st_dev == here.st_dev { return }
        }
        throw VaultIO.unsafe
    }

    struct Entry: Codable {
        let profile: UUID
        let path: [String]
        let length: Int64?  // nil 代表目录，0 是必须原样保留的空文件。
    }
    // Chromium 在正常退出后也会保留一个指向“版本号:序号”的 RunningChromeVersion
    // 符号链接。它属于进程标记，下一次启动会重建。只按根目录白名单忽略，绝不解析目标。
    static let temporaryNames: Set<String> = [
        "RunningChromeVersion", "SingletonCookie", "SingletonSocket", "SingletonLock", ".parentlock", "parent.lock", "lock",
        "DevToolsActivePort",
    ]
    static func validate(_ path: [String]) throws {
        guard (1...80).contains(path.count),
            path.allSatisfy({
                !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") && !$0.utf8.contains(0) && $0.utf8.count <= 255
            }), !temporaryNames.contains(path[0])
        else { throw VaultIO.unsafe }
    }

    static func write(
        _ manifest: EnvironmentManifest, storage: Storage, destination: URL, password: String, progress: BackupProgress?
    ) throws -> BackupResult {
        var meter = Meter(callback: progress)
        let parent = destination.deletingLastPathComponent()
        guard let fd = try VaultIO.directory(parent) else { throw VaultIO.unsafe }
        defer { close(fd) }
        try checkDestination(fd, storage: storage)
        guard try VaultIO.info(fd, destination.lastPathComponent) == nil
        else { throw Problem("请选择资料库以外的新文件名。") }
        let temporary = ".islet-backup-" + UUID().uuidString
        let out = openat(fd, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard out >= 0 else { throw VaultIO.unsafe }
        defer {
            close(out)
            unlinkat(fd, temporary, 0)
        }
        var outputInfo = stat()
        guard fstat(out, &outputInfo) == 0 else { throw VaultIO.unsafe }
        let stream = try ArchiveStream(
            FileHandle(fileDescriptor: out, closeOnDealloc: false), password: password, writing: true)
        try stream.write(JSONEncoder().encode(manifest))
        var stats = BackupResult(names: manifest.profiles.map(\.name))
        // 归档的二进制内容不塞进 JSON。多个环境使用同一版本时只写一次，
        // 每个扩展最多 32 MiB，拆成和普通文件相同的认证块。
        for item in manifest.archives ?? [] {
            let data = try item.verified(storage)
            try stream.write(withUnsafeBytes(of: UInt64(data.count).bigEndian) { Data($0) })
            for offset in stride(from: 0, to: data.count, by: ArchiveStream.block) {
                try stream.write(data.subdata(in: offset..<min(offset + ArchiveStream.block, data.count)))
            }
            stats.bytes += Int64(data.count)
            stats.files += 1
            meter.send(stats)
        }
        var count = 0

        func walk(_ root: Int32, _ id: UUID, _ path: [String], device: dev_t) throws {
            for name in try VaultIO.names(root) {
                try Task.checkCancellation()
                if path.isEmpty && temporaryNames.contains(name) { continue }
                let next = path + [name]
                try validate(next)
                count += 1
                guard count <= 500_000, let info = try VaultIO.info(root, name), info.st_dev == device,
                    info.st_dev != outputInfo.st_dev || info.st_ino != outputInfo.st_ino
                else { throw VaultIO.unsafe }
                let folder = info.st_mode & S_IFMT == S_IFDIR
                // 不跟随链接、设备或管道，避免打包工作区以外的内容。
                if !folder { try VaultIO.regular(info) }
                let f = openat(root, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK | (folder ? O_DIRECTORY : 0))
                guard f >= 0 else { throw VaultIO.unsafe }
                defer { close(f) }
                var current = stat()
                guard fstat(f, &current) == 0, current.st_ino == info.st_ino, current.st_dev == info.st_dev else {
                    throw VaultIO.unsafe
                }
                try stream.write(JSONEncoder().encode(Entry(profile: id, path: next, length: folder ? nil : info.st_size)))
                if folder {
                    try walk(f, id, next, device: device)
                    continue
                }
                let input = FileHandle(fileDescriptor: f, closeOnDealloc: false)
                var remaining = info.st_size
                while remaining > 0 {
                    let length = Int(min(Int64(ArchiveStream.block), remaining))
                    guard let bytes = try input.read(upToCount: length), bytes.count == length else { throw VaultIO.unsafe }
                    try stream.write(bytes)
                    remaining -= Int64(length)
                    stats.bytes += Int64(length)
                    meter.send(stats)
                }
                guard fstat(f, &current) == 0, current.st_size == info.st_size,
                    current.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec,
                    current.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec
                else { throw Problem("浏览器文件正在变化，请关闭环境后重试。") }
                stats.files += 1
                meter.send(stats)
            }
        }
        for p in manifest.profiles {
            if let dir = try VaultIO.directory(storage.browserData(p.id)) {
                defer { close(dir) }
                var rootInfo = stat()
                guard fstat(dir, &rootInfo) == 0 else { throw VaultIO.unsafe }
                try walk(dir, p.id, [], device: rootInfo.st_dev)
            }
        }
        try stream.write(Data())
        guard fsync(out) == 0 else { throw Problem("无法完成环境包写入，请检查剩余空间。") }
        try Task.checkCancellation()
        guard renameatx_np(fd, temporary, fd, destination.lastPathComponent, UInt32(RENAME_EXCL)) == 0 else {
            throw Problem("环境包未保存。请检查可用空间和文件名。")
        }
        meter.send(stats, force: true)
        return stats
    }

    struct Staged {
        var manifest: EnvironmentManifest
        var ids: [UUID: UUID]
        var stats: BackupResult
        var checkedArchives: [UUID: AddonArchive]
    }
    /// 两阶段共用相同的只读打开、类型限制和首条记录校验。实际恢复继续使用
    /// 当前描述符读取所有数据，避免在核对清单与写入之间再次解析文件路径。
    private static func header(_ url: URL, password: String) throws -> (ArchiveStream, EnvironmentManifest, Int64) {
        try Task.checkCancellation()
        let fd = open(try VaultIO.path(url), O_RDONLY | O_NONBLOCK | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw VaultIO.unsafe }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw VaultIO.unsafe }
        try VaultIO.regular(info)
        let stream = try ArchiveStream(handle, password: password, writing: false)
        let manifest = try JSONDecoder().decode(EnvironmentManifest.self, from: stream.read(limit: ArchiveStream.maximum))
        let identifiers = manifest.profiles.map(\.id)
        guard (1...5000).contains(identifiers.count), Set(identifiers).count == identifiers.count,
            Set(manifest.groups.map(\.id)).count == manifest.groups.count,
            manifest.nodes.count <= 5000, Set(manifest.nodes.keys).isDisjoint(with: manifest.groups.map(\.id))
        else { throw ArchiveStream.corrupt }
        for profile in manifest.profiles {
            try Task.checkCancellation()
            try profile.validate()
        }
        return (stream, manifest, info.st_size)
    }

    static func preview(_ url: URL, password: String, root: URL, existing: [String]) throws -> RestorePreview {
        let (stream, manifest, size) = try header(url, password: password)
        defer { try? stream.file.close() }
        // 环境包不压缩，文件大小可用于作初步判断，但文件系统分配粒度和去重
        // 都会影响实际占用。空间未知时显示未知，不把估算值当作硬性限制。
        let capacity = try? root.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        return RestorePreview(items: RestorePreview.plan(manifest.profiles, alongside: existing),
                              nodes: manifest.nodes.count, groups: manifest.groups.count,
                              packages: manifest.packages?.count ?? 0, bytes: size,
                              available: capacity.map(Int64.init), recordID: stream.manifestID)
    }

    static func read(_ url: URL, password: String, staging: URL, review: RestorePreview?,
                     progress: BackupProgress?) throws -> Staged {
        var meter = Meter(callback: progress)
        let (stream, manifest, size) = try header(url, password: password)
        defer { try? stream.file.close() }
        if let review, review.recordID != stream.manifestID || review.bytes != size {
            throw Problem("环境包已更换或大小发生变化，请重新预览。")
        }
        let ids = Dictionary(uniqueKeysWithValues: manifest.profiles.map { ($0.id, UUID()) })
        for id in ids.values {
            guard mkdir(try VaultIO.path(staging.appendingPathComponent(id.uuidString)), 0o700) == 0 else {
                throw VaultIO.unsafe
            }
        }
        var stats = BackupResult()
        let packages = manifest.packages ?? []
        let archives = manifest.archives ?? []
        // 只在临时隔离目录重建 ZIP 并重新解析清单。索引中的名称、权限及摘要均须匹配。
        let archiveIDs = Set(archives.map(\.id))
        guard archiveIDs.count == archives.count, Set(packages.map(\.archive)) == archiveIDs,
            Set(archives.map(\.digest)).count == archives.count
        else { throw ArchiveStream.corrupt }
        var checkedArchives = [UUID: AddonArchive]()
        for archived in archives {
            let header = try stream.read(limit: 8)
            guard header.count == 8 else { throw ArchiveStream.corrupt }
            let length = header.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            guard length > 0 && length <= AddonZIP.limit else { throw ArchiveStream.corrupt }
            var data = Data()
            while data.count < Int(length) {
                let block = try stream.read()
                guard block.count == min(ArchiveStream.block, Int(length) - data.count) else { throw ArchiveStream.corrupt }
                data.append(block)
            }
            let actual = try AddonArchive.metadata(data)
            guard actual.snapshot == archived.snapshot, actual.digest == archived.digest, actual.name == archived.name,
                try AddonZIP(data: data).manifest()["manifest_version"] as? Int == 3
            else { throw ArchiveStream.corrupt }
            try data.write(to: staging.appendingPathComponent(actual.filename), options: .withoutOverwriting)
            checkedArchives[archived.id] = actual
            stats.files += 1
            stats.bytes += Int64(data.count)
            meter.send(stats)
        }
        var count = 0
        while true {
            let row = try stream.read(limit: 64 * 1024)
            if row.isEmpty { break }
            let entry = try JSONDecoder().decode(Entry.self, from: row)
            try validate(entry.path)
            count += 1
            guard count <= 500_000, let id = ids[entry.profile], let name = entry.path.last else {
                throw ArchiveStream.corrupt
            }
            let root = staging.appendingPathComponent(id.uuidString)
            let parent = entry.path.dropLast().reduce(root) { $0.appendingPathComponent($1) }
            guard let dir = try VaultIO.directory(parent) else { throw VaultIO.unsafe }
            defer { close(dir) }
            guard var remaining = entry.length else {
                guard mkdirat(dir, name, 0o700) == 0 else { throw VaultIO.unsafe }
                continue
            }
            guard remaining >= 0, remaining <= size - stats.bytes else { throw ArchiveStream.corrupt }
            let dest = openat(dir, name, O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY | O_CLOEXEC, 0o600)
            guard dest >= 0 else { throw VaultIO.unsafe }
            defer { close(dest) }
            let output = FileHandle(fileDescriptor: dest, closeOnDealloc: false)
            while remaining > 0 {
                let block = try stream.read()
                guard block.count == min(Int64(ArchiveStream.block), remaining) else { throw ArchiveStream.corrupt }
                try output.write(contentsOf: block)
                remaining -= Int64(block.count)
                stats.bytes += Int64(block.count)
                meter.send(stats)
            }
            stats.files += 1
            meter.send(stats)
        }
        guard (try stream.file.read(upToCount: 1) ?? Data()).isEmpty else { throw ArchiveStream.corrupt }
        meter.send(stats, force: true)
        return Staged(manifest: manifest, ids: ids, stats: stats, checkedArchives: checkedArchives)
    }
}

extension Store {
    func backupEnvironments(_ ids: Set<UUID>, to destination: URL, password: String, progress: BackupProgress? = nil)
        async throws -> BackupResult
    {
        let profiles = library.profiles.filter { ids.contains($0.id) }
        guard !ids.isEmpty, ids.count == profiles.count, ids.count <= 5000, !closing else { throw Problem("请重新选择要备份的环境。") }
        for p in profiles {
            try verifyIdle(p)
            try p.validate()
        }
        maintenance.formUnion(ids)
        defer { maintenance.subtract(ids) }
        let references = Set(profiles.compactMap(\.proxy))
        let groups = library.groups.filter { references.contains($0.id) }
        let members = references.subtracting(groups.map(\.id)).union(groups.flatMap(\.members))
        var raw = [UUID: Data]()
        for id in members {
            guard let n = library.node(id) else { throw Problem("存在失效的网络出口。") }
            raw[id] = try n.plaintext(key())
        }
        var rules = library.deployments ?? []
        for i in rules.indices {
            rules[i].targets.formIntersection(ids)
            rules[i].pending.formIntersection(ids)
        }
        rules.removeAll { $0.targets.isEmpty }
        let addons = (library.addonBookmarks ?? []).filter { item in rules.contains { $0.id == item.id } }
        let packages = (library.packages ?? []).filter { ids.contains($0.owner) }
        let archiveIDs = Set(packages.map(\.archive))
        let archives = addonConfig.archives.filter { archiveIDs.contains($0.id) }
        guard archives.count == archiveIDs.count else { throw Problem("本地扩展缺少归档，请先核对扩展分配。") }
        let manifest = EnvironmentManifest(
            profiles: profiles, nodes: raw, groups: groups, rules: rules, addons: addons,
            defaults: profiles.contains(where: { $0.openLinks == true }) ? library.defaultLinks : nil,
            packages: packages, archives: archives)
        let root = storage
        let job = Task.detached {
            try EnvironmentArchive.write(
                manifest, storage: root, destination: destination, password: password, progress: progress)
        }
        return try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
    }

    func previewEnvironments(from source: URL, password: String) async throws -> RestorePreview {
        guard !closing, !importingArchive else { throw Problem("另一个恢复任务正在进行。") }
        importingArchive = true
        defer { importingArchive = false }
        let root = storage.root
        let existing = library.profiles.map(\.name)
        let job = Task.detached {
            try EnvironmentArchive.preview(source, password: password, root: root, existing: existing)
        }
        let result = try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
        try Task.checkCancellation()
        guard !closing else { throw CancellationError() }
        return result
    }

    func importEnvironments(from source: URL, password: String, review: RestorePreview? = nil, progress: BackupProgress? = nil) async throws
        -> BackupResult
    {
        guard !closing, !importingArchive else { throw Problem("另一个恢复任务正在进行。") }
        importingArchive = true
        defer { importingArchive = false }
        try storage.prepare(storage.root)
        let stage = storage.root.appendingPathComponent(".restore-" + UUID().uuidString)
        guard mkdir(try VaultIO.path(stage), 0o700) == 0 else { throw VaultIO.unsafe }
        defer { try? FileManager.default.removeItem(at: stage) }
        let job = Task.detached {
            try EnvironmentArchive.read(source, password: password, staging: stage, review: review, progress: progress)
        }
        var staged = try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
        try Task.checkCancellation()
        guard !closing else { throw CancellationError() }
        let manifest = staged.manifest
        var lib = library
        // 预览期间本机接口仍能新建或重命名环境。只有实际冲突结果变化才需要
        // 重新确认，避免无关环境的编辑打断恢复，也避免把未确认的名称写入索引。
        let plan = RestorePreview.plan(manifest.profiles, alongside: lib.profiles.map(\.name))
        if let review, review.items != plan {
            throw Problem("目标资料库的同名环境已变化，请重新预览恢复名称。")
        }
        var mapping = [UUID: UUID]()
        if !manifest.nodes.isEmpty {
            let secret = try key()
            var existing = [Data: UUID]()
            for n in lib.nodes { existing[try n.plaintext(secret)] = n.id }
            for (id, raw) in manifest.nodes {
                let node = try IsletCore.validatedCandidate(raw)
                if let known = existing[node.raw] {
                    mapping[id] = known
                    continue
                }
                guard lib.nodes.count < 5000 else { throw Problem("恢复后将超过 5000 个节点。") }
                lib.nodes.append(try SavedNode(node, key: secret))
                mapping[id] = node.id
                existing[node.raw] = node.id
            }
        }
        for original in manifest.groups {
            var copy = original
            copy.id = UUID()
            copy.last = original.last.flatMap { mapping[$0] }
            copy.members = try original.members.map { id in
                guard let member = mapping[id] else { throw ArchiveStream.corrupt }
                return member
            }
            if let match = lib.groups.first(where: {
                $0.name == copy.name && $0.members == copy.members && $0.policy == copy.policy && $0.live == copy.live
            }) {
                mapping[original.id] = match.id
                continue
            }
            var i = 1
            while lib.groups.contains(where: { $0.name.caseInsensitiveCompare(copy.name) == .orderedSame }) {
                copy.name = String(original.name.prefix(28)) + " · 恢复 \(i)"
                i += 1
            }
            try copy.validate(in: lib)
            lib.proxyGroups = lib.groups + [copy]
            mapping[original.id] = copy.id
        }
        for (original, row) in zip(manifest.profiles, plan) {
            var p = original
            guard let id = staged.ids[p.id] else { throw ArchiveStream.corrupt }
            p.id = id
            // 新建环境的书签偏好不应改变旧版本备份中未启用书签的环境。
            p.openLinks = original.openLinks ?? false
            if let network = p.proxy {
                guard let mapped = mapping[network] else { throw ArchiveStream.corrupt }
                p.proxy = mapped
            }
            p.name = row.destination
            try p.validate()
            staged.stats.names.append(p.name)
            lib.profiles.append(p)
        }
        try lib.restoreAddonAssignments(manifest.rules, items: manifest.addons, ids: staged.ids, staging: stage)
        // 保留本机已有的默认书签，恢复包仅在空库补上默认项。已有环境的浏览器书签不会改变。
        if lib.defaultLinks == nil, let links = manifest.defaults { lib.defaultLinks = try DefaultLink.checked(links) }
        var newArchives = [AddonArchive]()
        if let packages = manifest.packages, !packages.isEmpty {
            var config = lib.addonTools ?? AddonToolsConfig()
            var mapped = [UUID: UUID]()
            for (old, var item) in staged.checkedArchives {
                if let known = config.archives.first(where: { $0.digest == item.digest }) {
                    // 目标归档来自本机，不能因为索引摘要相同而略过被替换或缺失的原包。
                    _ = try known.verified(storage)
                    mapped[old] = known.id
                    continue
                }
                guard
                    !config.archives.contains(where: {
                        $0.group == item.group && $0.snapshot.version == item.snapshot.version
                    })
                else { throw Problem("目标资料库已有同名同版本但内容不同的 ZIP，已保留原归档并取消恢复。") }
                item.selected = !config.archives.contains { $0.group == item.group }
                config.archives.append(item)
                newArchives.append(item)
                mapped[old] = item.id
            }
            var rules = lib.packages ?? []
            var seen = [UUID: Set<String>]()
            for old in packages {
                guard let owner = staged.ids[old.owner], let archive = mapped[old.archive],
                    lib.profiles.first(where: { $0.id == owner })?.browser == .isletChromium,
                    staged.checkedArchives[old.archive]?.group == old.group,
                    seen[owner, default: []].insert(old.group).inserted
                else { throw ArchiveStream.corrupt }
                // 即使备份时启用，也禁止恢复后直接执行外来扩展。原包仍可在权限页查看。
                rules.append(LocalPackage(owner: owner, archive: archive, group: old.group, enabled: false))
            }
            staged.stats.pausedPackages = packages.count
            lib.packages = rules
            lib.addonTools = config
        }
        let dir = storage.root.appendingPathComponent("Profiles")
        guard let parent = try VaultIO.directory(dir, create: true) else { throw VaultIO.unsafe }
        defer { close(parent) }
        var moved = [URL]()
        do {
            if !newArchives.isEmpty {
                let path = storage.root.appendingPathComponent("AddonArchives")
                guard let folder = try VaultIO.directory(path, create: true) else { throw VaultIO.unsafe }
                defer { close(folder) }
                for item in newArchives {
                    let from = stage.appendingPathComponent(item.filename)
                    guard chmod(try VaultIO.path(from), 0o600) == 0,
                        renameatx_np(AT_FDCWD, try VaultIO.path(from), folder, item.filename, UInt32(RENAME_EXCL)) == 0
                    else { throw VaultIO.unsafe }
                    moved.append(path.appendingPathComponent(item.filename))
                }
            }
            for id in staged.ids.values {
                let from = stage.appendingPathComponent(id.uuidString)
                guard renameatx_np(AT_FDCWD, try VaultIO.path(from), parent, id.uuidString, UInt32(RENAME_EXCL)) == 0 else {
                    throw VaultIO.unsafe
                }
                moved.append(storage.browserData(id))
            }
            try update { $0 = lib }
        } catch {
            // 索引落盘失败时只清除本事务已创建的 UUID 目录。跳过所有旧环境。
            for path in moved { try? FileManager.default.removeItem(at: path) }
            throw error
        }
        return staged.stats
    }
}

extension Library {
    // 商店 ID 和内核必须同时相同才复用规则。还原时旧的外部部署文件仍记录原
    // 环境 UUID，只移除由旧 Islet 生成且内容完全吻合的文件，下次正常启动再生成。
    fileprivate mutating func restoreAddonAssignments(
        _ rules: [AddonDeployment], items: [AddonBookmark],
        ids: [UUID: UUID], staging: URL
    ) throws {
        var bookmarks = addonBookmarks ?? []
        var deploymentsCopy = deployments ?? []
        for rule in rules {
            guard let entry = items.first(where: { $0.id == rule.id }),
                !rule.identifier.isEmpty, rule.identifier.count <= 255,
                rule.minimum.isEmpty || ReleaseNumber(rule.minimum) != nil,
                entry.gecko || entry.code == rule.identifier
            else { throw ArchiveStream.corrupt }
            _ = try AddonPage.listing(entry.code).destination(entry.gecko ? .firefox : .chromium)
            let existing = bookmarks.first { $0.gecko == entry.gecko && $0.code == entry.code }
            let next = existing ?? AddonBookmark(label: entry.label, code: entry.code, gecko: entry.gecko)
            if existing == nil { bookmarks.append(next) }
            var merged =
                deploymentsCopy.first { $0.id == next.id }
                ?? AddonDeployment(
                    id: next.id, targets: [], minimum: rule.minimum, identifier: rule.identifier, pending: [])
            guard merged.identifier == rule.identifier else { throw Problem("本机扩展标识与备份不一致。") }
            for old in rule.targets {
                guard let id = ids[old], profiles.first(where: { $0.id == id })?.browser.isGecko == entry.gecko else {
                    throw ArchiveStream.corrupt
                }
                merged.targets.insert(id)
                if rule.pending.contains(old) { merged.pending.insert(id) }
                if !entry.gecko {
                    let file = staging.appendingPathComponent("\(id.uuidString)/External Extensions/\(entry.code).json")
                    let expected = try JSONSerialization.data(
                        withJSONObject: [
                            "external_update_url": "https://clients2.google.com/service/update2/crx",
                            "islet_owner": "Islet-" + old.uuidString,
                        ], options: [.sortedKeys, .withoutEscapingSlashes])
                    if try VaultIO.read(file) == expected { try VaultIO.remove(file) }
                }
            }
            deploymentsCopy.removeAll { $0.id == next.id }
            deploymentsCopy.append(merged)
        }
        addonBookmarks = bookmarks
        deployments = deploymentsCopy
    }
}
