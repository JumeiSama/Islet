import Foundation

#if ISLET_TESTS
extension Tests {
    // 同步 rejects 无法等待后台任务。断言放在 catch 之外，避免把测试自身抛出的失败当成预期拒绝。
    @MainActor private static func vaultRejects(_ label: String, _ body: () async throws -> Void) async throws {
        do { try await body() } catch { return }
        throw Problem("本应拒绝：\(label)")
    }

    @MainActor static func vaultTests(_ storage: Storage) async throws {
        // Tests.main 提供临时目录。库、对照库和导出文件互为兄弟，确保导出也留在测试沙盒内。
        // ISLET_TESTS 使用进程随机密钥，不读取钥匙串，不启动浏览器，不接触任何实际浏览资料。
        let fm = FileManager.default
        let root = storage.root.appendingPathComponent(UUID().uuidString)
        try storage.prepare(root)
        defer { try? fm.removeItem(at:root) }
        let local = Storage(root:root.appendingPathComponent("模拟库"))
        let store = try Store(storage:local,landing:root)
        var original = Profile(name:"模拟甲",group:"测试分组",homepage:"https://home.invalid/demo",
                               language:"ja-JP",timezone:"Asia/Tokyo",size:"1440x900")
        original.fingerprint = Fingerprint(theme:.dark,userAgent:"Demo/1",blocked:[.webgl,.fonts])
        try store.save(original)
        let id = original.id
        let other = Profile(name:"模拟乙")
        try store.save(other)
        let dir = local.browserData(id)
        let bookmarks = dir.appendingPathComponent("Default/Bookmarks")
        try local.prepare(bookmarks.deletingLastPathComponent())
        let link = "https://example.invalid/public"
        let currentLink = "https://example.invalid/current"
        func writeLinks(_ links: [String]) throws {
            let nodes = links.enumerated().map { i,url in
                ["id":String(i+4),"type":"url","name":"模拟标题","url":url]
            }
            let bar: [String:Any] = ["type":"folder","id":"1","children":nodes]
            try JSONSerialization.data(withJSONObject:["roots":["bookmark_bar":bar]]).write(to:bookmarks)
        }
        // 仅生成公开示例网址。重复项、查询串、片段、本地协议均不能成为新增书签。
        try writeLinks([link,link,"https://example.invalid/?page=2","https://example.invalid/#top","file:///demo"])
        try await store.vaultSnapshot(id)
        let rows = try store.vaultHistory(id)
        guard rows.count == 1, let manual = rows.first, manual.kind == .manual else { throw Problem("手动快照缺失") }
        let history = local.root.appendingPathComponent("Snapshots/\(id.uuidString)")
        guard let file = try fm.contentsOfDirectory(at:history,includingPropertiesForKeys:nil)
            .first(where:{ $0.pathExtension == "isnap" }) else { throw Problem("找不到快照文件") }
        let sealed = try Data(contentsOf:file)
        try check(sealed.starts(with:Data("ISV1".utf8)) && sealed.count == manual.bytes &&
                  sealed.range(of:Data(original.group.utf8)) == nil && sealed.range(of:Data("example.invalid".utf8)) == nil,
                  "快照格式、大小或明文隔离异常")

        var changed = Profile(id:id,name:"改名后",group:"新分组",language:"en-US",note:"保留新备注")
        changed.fingerprint = Fingerprint(userAgent:"Demo/2")
        try store.save(changed)
        try writeLinks([currentLink])
        let before = try Data(contentsOf:bookmarks)
        // 只改动临时密文。认证失败必须早于安全快照、书签合并和资料库提交。
        var damaged = sealed
        damaged[damaged.count-1] ^= 1
        try damaged.write(to:file)
        try await vaultRejects("损坏快照") { try await store.restoreVault(id,from:.snapshot(manual.id)) }
        try sealed.write(to:file)
        try await vaultRejects("另一环境的快照编号") { try await store.restoreVault(other.id,from:.snapshot(manual.id)) }
        try check(try store.vaultHistory(id).count == 1 && Data(contentsOf:bookmarks) == before &&
                  local.load().profiles.contains(changed) && store.maintenance.isEmpty,"失败后修改了资料或遗留维护锁")

        try await store.restoreVault(id,from:.snapshot(manual.id))
        var expected = original
        expected.name = changed.name
        expected.note = changed.note
        expected.fingerprint.userAgent = changed.fingerprint.userAgent
        try check(try local.load().profiles.contains(expected) && store.library.profiles.contains(expected),"设置白名单恢复或持久化失败")
        let document = try JSONSerialization.jsonObject(with:Data(contentsOf:bookmarks)) as? [String:Any]
        let roots = document?["roots"] as? [String:[String:Any]]
        let children = roots?["bookmark_bar"]?["children"] as? [[String:Any]]
        try check(children?.compactMap { $0["url"] as? String } == [currentLink,link] &&
                  children?.first?["name"] as? String == "模拟标题" && children?.last?["name"] as? String == "example.invalid",
                  "现有书签被覆盖，或新增网址未筛选、去重")
        guard let safety = try store.vaultHistory(id).first(where:{ $0.kind == .safety }) else { throw Problem("缺少恢复前快照") }
        let merged = try Data(contentsOf:bookmarks)
        try await store.restoreVault(id,from:.snapshot(safety.id))
        try check(try local.load().profiles.contains(changed) && Data(contentsOf:bookmarks) == merged,"安全快照未还原设置或重复写入书签")

        // 使用一次性随机测试口令。对照库刻意保留同一 UUID，以单独检验本机资料库隔离。
        let password = UUID().uuidString
        let exported = root.appendingPathComponent("模拟.isletbackup")
        try await vaultRejects("库内导出") {
            try await store.exportVault(id,to:local.root.appendingPathComponent("bad.isletbackup"),password:password)
        }
        try await vaultRejects("过短口令") { try await store.exportVault(id,to:exported,password:"短") }
        try await store.exportVault(id,to:exported,password:password)
        let backup = try Data(contentsOf:exported)
        try check(backup.starts(with:Data("ISV1".utf8)) && backup.range(of:Data("example.invalid".utf8)) == nil,"导出文件含明文")
        try await vaultRejects("覆盖已有备份") { try await store.exportVault(id,to:exported,password:password) }
        try await vaultRejects("错误口令") { try await store.restoreVault(id,from:.file(exported,UUID().uuidString)) }
        try await vaultRejects("跨环境恢复") { try await store.restoreVault(other.id,from:.file(exported,password)) }
        let peer = try Store(storage:Storage(root:root.appendingPathComponent("对照库")),landing:root)
        try peer.save(original)
        try await vaultRejects("跨库恢复") { try await peer.restoreVault(id,from:.file(exported,password)) }
        try check(try Data(contentsOf:exported) == backup && peer.vaultHistory(id).isEmpty &&
                  store.vaultHistory(other.id).isEmpty && store.library.profiles.contains(other),"拒绝恢复时写入了对照环境或覆盖了备份")
        var protected = expected
        protected.homepage = "https://example.invalid/?page=3"
        protected.group = "项目/子组"
        try store.save(protected)
        try await store.restoreVault(id,from:.file(exported,password))
        changed.homepage = protected.homepage
        changed.group = protected.group
        try check(try local.load().profiles.contains(changed),"文件恢复失败或覆盖了安全快照无法保留的字段")

        try Data("{}".utf8).write(to:bookmarks)
        try await vaultRejects("无效书签结构") { try await store.vaultSnapshot(id) }
        try writeLinks(Array(repeating:link,count:10_001))
        try await vaultRejects("最后一条书签超限") { try await store.vaultSnapshot(id) }
        try merged.write(to:bookmarks)
        try await vaultCacheTests(store,id,other.id)
        try check(try Data(contentsOf:bookmarks) == merged,"缓存清理改动了书签")
        try await vaultScheduleTests(store,id)
        try store.deleteVaultSnapshot(id,snapshot:manual.id)
        try rejects("已删除快照") { try store.deleteVaultSnapshot(id,snapshot:manual.id) }
        try store.recycle([id])
        try rejects("回收站历史") { _ = try store.vaultHistory(id) }
        try await vaultRejects("回收站恢复快照") { try await store.restoreVault(id,from:.snapshot(safety.id)) }
        try check(store.maintenance.isEmpty,"快照测试结束后仍有维护锁")
        print("PASS: 本机加密快照、恢复前保护、备份隔离、书签筛选、缓存清理及自动轮换")
    }

    @MainActor private static func vaultCacheTests(_ store: Store, _ id: UUID, _ other: UUID) async throws {
        let fm = FileManager.default
        let storage = store.storage
        let base = storage.browserData(id)
        // 路径独立写出，避免与实现共用白名单，导致删错目录时测试仍然通过。
        func seed(_ profile: UUID, _ path: String) throws -> URL {
            let url = storage.browserData(profile).appendingPathComponent(path)
            try storage.prepare(url.deletingLastPathComponent())
            try Data([1,2,3]).write(to:url)
            return url
        }
        let web = try seed(id,"Default/Cache/sub/item")
        let code = try seed(id,"Default/Code Cache/item")
        let offline = try seed(id,"Default/Service Worker/CacheStorage/item")
        let sibling = try seed(other,"Default/Cache/item")
        let stats = try await store.vaultCaches(id)
        try check(stats[.web]?.bytes == 3 && stats[.code]?.count == 1 && fm.fileExists(atPath:web.path),"只读统计有误")
        let lock = try seed(id,"SingletonLock")
        try await vaultRejects("目录占用时清理") { _ = try await store.vaultCaches(id,clearing:[.web]) }
        try await vaultRejects("目录占用时快照") { try await store.vaultSnapshot(id) }
        try fm.removeItem(at:lock)

        // 异常放在另一分类中，确保清理前预检全部选项。链接目标也只指向本测试的模拟文件。
        let alias = base.appendingPathComponent("Default/Code Cache/alias")
        try fm.createSymbolicLink(at:alias,withDestinationURL:sibling.deletingLastPathComponent())
        try await vaultRejects("缓存含目录链接") { _ = try await store.vaultCaches(id,clearing:[.web,.code]) }
        try fm.removeItem(at:alias)
        try fm.linkItem(at:sibling,to:alias)
        try await vaultRejects("缓存含硬链接") { _ = try await store.vaultCaches(id,clearing:[.web,.code]) }
        try fm.removeItem(at:alias)
        try check(try Data(contentsOf:web) == Data([1,2,3]) && !store.maintenance.contains(id),"预检失败已部分清理或未释放维护锁")
        let cleared = try await store.vaultCaches(id,clearing:[.web])
        try check(cleared[.web]?.count == 1 && cleared[.web]?.bytes == 3 && !fm.fileExists(atPath:web.path),"未按选择清理网页缓存")
        for preserved in [code,offline,sibling] {
            try check(try Data(contentsOf:preserved) == Data([1,2,3]),"误删未选分类、离线数据或其他环境缓存")
        }

        var gecko = Profile(name:"模拟 Gecko",browser:.firefox,gecko:.strict)
        try store.save(gecko)
        let startup = try seed(gecko.id,"startupCache/item")
        let geckoWeb = try seed(gecko.id,"cache2/entries/item")
        let ignored = try seed(gecko.id,"Default/Bookmarks")
        try await store.vaultSnapshot(gecko.id)
        guard let snapshot = try store.vaultHistory(gecko.id).first else { throw Problem("Gecko 快照缺失") }
        gecko.gecko = nil
        try store.save(gecko)
        try await store.restoreVault(gecko.id,from:.snapshot(snapshot.id))
        try check(store.library.profiles.first(where:{ $0.id == gecko.id })?.gecko == .strict,"Gecko 隐私设置未恢复")
        let removed = try await store.vaultCaches(gecko.id,clearing:[.startup])
        try check(removed[.startup]?.bytes == 3 && !fm.fileExists(atPath:startup.path) &&
                  fm.fileExists(atPath:geckoWeb.path) && fm.fileExists(atPath:ignored.path),"Gecko 缓存清理越界")
    }

    @MainActor private static func vaultScheduleTests(_ store: Store, _ id: UUID) async throws {
        let fixed = Set(try store.vaultHistory(id).map(\.id))
        try check(try !store.vaultAutomatic(id),"自动快照应默认关闭")
        await store.scheduledVaultSnapshots()
        try check(try Set(store.vaultHistory(id).map(\.id)) == fixed,"未开启就创建了快照")
        try store.setVaultAutomatic(id,enabled:true)
        let reopened = try Store(storage:store.storage,landing:store.landing)
        try check(try reopened.vaultAutomatic(id),"重开后自动快照选项丢失")
        reopened.maintenance.insert(id)
        await reopened.scheduledVaultSnapshots()
        try check(try reopened.vaultHistory(id).count == fixed.count && reopened.maintenance.contains(id),"调度忽略或释放了外部维护锁")
        reopened.maintenance.remove(id)
        await reopened.scheduledVaultSnapshots()
        await reopened.scheduledVaultSnapshots()
        let daily = try reopened.vaultHistory(id).filter { $0.kind == .automatic }
        try check(daily.count == 1,"调度未补做或同日重复创建")
        // 直接调用自动快照的写入路径，避免修改系统时间或伪造参与认证的文件名。
        for _ in 0..<7 { try await reopened.vaultSnapshot(id,automatic:true) }
        let retained = try reopened.vaultHistory(id)
        try check(retained.filter { $0.kind == .automatic }.count == 7 &&
                  Set(retained.filter { $0.kind != .automatic }.map(\.id)) == fixed,"轮换数量错误或误删手动、恢复前快照")
        try reopened.setVaultAutomatic(id,enabled:false)
        try check(try !store.vaultAutomatic(id),"关闭调度未持久化")
    }
}
#endif
