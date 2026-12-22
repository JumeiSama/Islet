import Foundation

// 逻辑删除让回收、恢复只写一次原子索引。浏览器目录仍归原 UUID，避免搬移过程中
// 断电产生无主目录，也不会在恢复时把浏览数据并入同名的其他环境。
struct RecycledProfile: Codable, Identifiable {
    var profile: Profile
    var removed: Date
    var deployments: [AddonDeployment]
    var id: UUID { profile.id }
}

struct RunBatch: Identifiable {
    let id = UUID()
    let start: Bool
    let ids: [UUID]
    var completed = 0
    var cancelled = false
    var problems = [UUID:String]()
    var finished = false
}

extension Store {
    // 固定版本缺失时必须明确报错。自动退到全局内核可能让旧配置目录在用户
    // 不知情时被新内核迁移。只有未设置锁定的环境才跟随全局更新和回退。
    func resolveBrowser(_ profile: Profile) throws -> URL? {
        let b = profile.browser
        guard let pin = profile.kernelPin else { return binaryFor(b) }
        guard KernelFeed.browsers.contains(b) else { throw Problem("该浏览器不支持版本锁定。") }
        if pin == "bundled", let bundled = b.binary { return bundled }
        guard let item = track(b).installed.first(where:{ $0.sha256 == pin && $0.browser == b && $0.valid }),
              FileManager.default.isExecutableFile(atPath:item.executable(storage).path),
              KernelFeed.version(binary:item.executable(storage)) == item.version else {
            throw Problem("锁定内核缺失或版本发生变化，请在基本信息中重新选择。")
        }
        return item.executable(storage)
    }

    func verifyIdle(_ p:Profile) throws {
        guard !closing, states[p.id] == nil, testing != p.id, !maintenance.contains(p.id) else {
            throw Problem("请等待维护结束并停止环境。")
        }
        let dir = storage.browserData(p.id)
        try ensureUnused(dir)
        if let fd = try VaultIO.directory(dir) {
            defer { close(fd) }
            guard try VaultIO.info(fd,"SingletonLock") == nil else { throw Problem("浏览器目录仍有锁，请正常退出浏览器后重试。") }
        }
        if p.browser.isGecko && FileManager.default.fileExists(atPath:dir.path) { try FirefoxPrivacy.ensureUnlocked(dir) }
    }
    func remove(_ p:Profile) throws {
        try recycle([p.id])
    }
    func recycle(_ ids:Set<UUID>) throws {
        let items = library.profiles.filter { ids.contains($0.id) }
        guard !ids.isEmpty, items.count == ids.count else { throw Problem("环境列表已变化。") }
        try items.forEach(verifyIdle)
        try update { lib in
            let rules = lib.deployments ?? []
            // 只记下此环境自己的分配，避免恢复时覆盖其他环境之后调整的版本和状态。
            let records = items.map { item in
                RecycledProfile(profile:item,removed:Date(),deployments:rules.filter { $0.targets.contains(item.id) }.map {
                    var rule = $0
                    rule.targets = [item.id]; rule.pending.formIntersection([item.id])
                    return rule
                })
            }
            lib.recycled = records + (lib.recycled ?? [])
            lib.profiles.removeAll { ids.contains($0.id) }
            lib.deployments = rules.compactMap { old in
                var rule = old
                rule.targets.subtract(ids); rule.pending.subtract(ids)
                return rule.targets.isEmpty ? nil : rule
            }
        }
    }

    func restoreProfiles(_ ids:Set<UUID>) throws {
        let items = (library.recycled ?? []).filter { ids.contains($0.id) }
        guard !ids.isEmpty, items.count == ids.count else { throw Problem("回收站已变化。") }
        try items.forEach { try verifyIdle($0.profile) }
        try update { lib in
            var used = Set(lib.profiles.map { $0.name.trimmed.lowercased() })
            var rules = lib.deployments ?? []
            for item in items {
                var p = item.profile
                guard p.proxy == nil || lib.hasExit(p.proxy) else { throw Problem("原节点已丢失，无法安全恢复。") }
                var suffix = 1
                while !used.insert(p.name.trimmed.lowercased()).inserted {
                    p.name = String(item.profile.name.prefix(40)) + " · 恢复 \(suffix)"
                    suffix += 1
                }
                try p.validate()
                lib.profiles.append(p)
                for rule in item.deployments {
                    guard lib.addonBookmarks?.contains(where:{ $0.id == rule.id && $0.gecko == p.browser.isGecko }) == true else { continue }
                    if let i = rules.firstIndex(where:{ $0.id == rule.id }) {
                        guard rules[i].identifier == rule.identifier else { continue }
                        rules[i].targets.insert(p.id)
                        if rule.pending.contains(p.id) { rules[i].pending.insert(p.id) }
                    } else { rules.append(rule) }
                }
            }
            lib.deployments = rules
            lib.recycled?.removeAll { ids.contains($0.id) }
        }
    }
    func discardRecycled(_ id:UUID) throws {
        guard let item = library.recycled?.first(where:{ $0.id == id }) else { throw Problem("回收项已移除。") }
        try verifyIdle(item.profile)
        let dir = storage.browserData(id)
        let fm = FileManager.default
        let discarded = (library.packages ?? []).filter { $0.owner == id }
        var result:NSURL?
        if fm.fileExists(atPath:dir.path) { try fm.trashItem(at:dir,resultingItemURL:&result) }
        do { try update { lib in lib.recycled?.removeAll { $0.id == id }; lib.packages?.removeAll { $0.owner == id } } }
        catch {
            if let trashed = result { try fm.moveItem(at:trashed as URL,to:dir) }
            throw error
        }
        discardInstalledCopies(discarded)
    }

    // 使用有序队列，避免一键创建大量进程导致内存峰值。逐项重新读取环境，
    // 前一项失败不阻塞其余任务。取消只作用于尚未启动的任务。
    func runBatch(_ ids:Set<UUID>, start:Bool) async {
        guard !closing, batch?.finished != false, !ids.isEmpty else { return }
        let order = library.profiles.map(\.id).filter { ids.contains($0) }
        guard order.count == ids.count else { error = "列表已变化，请重新选择。"; return }
        batch = RunBatch(start:start,ids:order)
        for id in order {
            if closing || batch?.cancelled != false || Task.isCancelled { break }
            if let p = library.profiles.first(where:{ $0.id == id }), !maintenance.contains(id), testing != id {
                if start {
                    if states[id] == nil { await self.start(p,reportError:false) }
                    if states[id] != "运行中" { batch?.problems[id] = "未能启动，请检查版本、代理及环境目录。" }
                } else {
                    if !(await stop(id)) {
                        batch?.problems[id] = states[id] == nil ? "未正常退出，请核对网站数据。" : "仍在关闭中，请稍后复查。"
                    }
                }
            } else { batch?.problems[id] = "环境已移除或正在维护。" }
            batch?.completed += 1
            await Task.yield()
        }
        batch?.finished = true
    }
}

// 批量清理先按环境统计，再让用户明确选择。统计只读文件元数据，绝不在环境根目录执行删除。
// 真正的删除仅交给 Vault 中受目录白名单、文件类型、进程锁与维护锁保护的缓存清理入口。
struct UsageRow {
    let bytes: Int64
    let categories: [VaultCache:VaultCacheStats]
    func selected(_ types:Set<VaultCache>) -> Int64 {
        categories.reduce(0) { $0 + (types.contains($1.key) ? $1.value.bytes : 0) }
    }

    static func measure(_ url:URL) throws -> Int64 {
        let fm = FileManager.default
        guard fm.fileExists(atPath:url.path) else { return 0 }
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey,.isRegularFileKey,.fileSizeKey,.isDirectoryKey]
        let attrs = try url.resourceValues(forKeys:keys)
        guard attrs.isDirectory == true, attrs.isSymbolicLink != true else { throw Problem("环境目录异常。") }
        var interrupted = false
        guard let files = fm.enumerator(at:url,includingPropertiesForKeys:Array(keys),
            options:[],errorHandler:{ _,_ in interrupted = true; return false }) else { throw Problem("无法读取目录。") }
        var total:Int64 = 0
        for case let item as URL in files {
            try Task.checkCancellation()
            let info = try item.resourceValues(forKeys:keys)
            if info.isSymbolicLink == true { continue }
            if info.isRegularFile == true { total += Int64(info.fileSize ?? 0) }
        }
        guard !interrupted else { throw Problem("部分文件无法读取，请重新统计。") }
        return total
    }
}

extension Store {
    func diskUsage(_ id:UUID) async throws -> UsageRow {
        let categories = try await vaultCaches(id)
        guard !closing, states[id] == nil, testing != id, maintenance.insert(id).inserted else {
            throw Problem("请先停止环境与维护任务。")
        }
        defer { maintenance.remove(id) }
        let url = storage.browserData(id)
        let task = Task.detached(priority:.utility) { try UsageRow.measure(url) }
        let bytes = try await withTaskCancellationHandler(operation:{ try await task.value },onCancel:{ task.cancel() })
        return UsageRow(bytes:bytes,categories:categories)
    }
}

// 环境列表、批量选择与维护面板共用一个状态解释。启动、停止、内核测试和维护
// 都占用资料目录，不能在同一时刻把某一行计为“未启动”又允许清理或编辑。
extension Store {
    func workspaceStatus(_ id:UUID) -> String {
        if maintenance.contains(id) { return "维护中" }
        if testing == id { return "测试中" }
        return states[id] ?? "未启动"
    }
    func idle(_ id:UUID) -> Bool {
        states[id] == nil && !maintenance.contains(id) && testing != id
    }
}
