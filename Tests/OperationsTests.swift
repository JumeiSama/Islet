import CryptoKit
import Foundation

extension Tests {
    @MainActor static func groupTests(_ store: Store, _ nodes: [Candidate], report: URL) async throws {
        let a = nodes[0].id
        let b = nodes[1].id
        var group = ProxyGroup(name: "备用出口", members: [a, b], policy: .rotation, live: true)
        group.last = a
        try check(group.ordered == [b, a], "启动轮换顺序错误")
        group.policy = .sticky
        try check(group.ordered == [a, b], "保持策略失效")
        group.policy = .ordered
        try store.editGroup(group)
        try rejects("仍在组内的节点") { try store.removeNode(b) }
        let p = Profile(name: "切换样例", proxy: group.id)
        try store.save(p)
        try rejects("已绑定的组") { try store.editGroup(group, remove: true) }
        let loaded = try store.storage.load()
        try check(loaded.group(p.proxy)?.members == [a, b], "未持久化组")
        let rows = try EnvironmentSheets.decode(EnvironmentSheets.export(loaded, format: .csv), format: .csv)
        try check(rows.contains { $0.cells.contains("代理组 · 备用出口") }, "表格丢失组名")
        let marker = report.appendingPathExtension("offline")
        let (core, first, _) = try await store.connectGroup(group, pinned: false) { false }
        do {
            try check(first == a, "优先级未生效")
            // 同一端口在第一次请求后断开首线路。备用节点的成功标记由本机替身写入，
            // 因而不能把重试原节点或改走系统网络误判为成功。
            _ = try await ProxyCheck.request(port: core.port)
            try Data("A".utf8).write(to: marker)
            var recovered = false
            for _ in 0..<15 {
                try await Task.sleep(nanoseconds: 600_000_000)
                if (try? await ProxyCheck.request(port: core.port)) != nil {
                    recovered = true
                    break
                }
            }
            try check(recovered, "Mihomo 未在原端口切换到可用线路")
            await core.stop()
            let (pinned, chosen, _) = try await store.connectGroup(group, pinned: true) { false }
            await pinned.stop()
            try check(chosen == b, "启动前未自动跳过故障节点")
            try Data("AB".utf8).write(to: marker)
            await store.start(p, reportError: false)
            try check(store.states[p.id] == nil && store.port(p.id) == nil, "组全坏时不应启动")
            try FileManager.default.removeItem(at: marker)
        } catch {
            await core.stop()
            try? FileManager.default.removeItem(at: marker)
            throw error
        }
        var matching = p
        matching.autoTimezone = true
        var reverse = group
        reverse.members = [b, a]
        let (fixed, locationID, location) = try await store.connectGroup(reverse, pinned: true, matching: matching) {
            false
        }
        await fixed.stop()
        try check(locationID == a && location?.country == "JP", "首选节点可达但地区失败后没有继续校验同组成员")
        try check(store.library.bindingCounts[a] == 1 && store.library.bindingCounts[b] == 1, "组成员绑定数量错误")
        try store.recycle([p.id])
        try rejects("回收站保留的组") { try store.editGroup(group, remove: true) }
        try store.restoreProfiles([p.id])
        try store.editProfiles([p.id], fields: BatchFields(changeProxy: true))
        try store.editGroup(group, remove: true)
        print("PASS: 代理组轮换、绑定保护、实测启动与运行期故障切换、全失败阻断")
    }
}

extension Tests {
    /// 对两个引擎创建真实、全新的临时浏览器目录，设置合成站点数据，退出后一起迁移。
    /// 只接收网页回传的“是否已有标记”，不让测试工具解析任何 Cookie 值。
    @MainActor static func portableBrowserTests(storage: Storage, node: Candidate, binary: URL, report: URL) async throws {
        let engines = [Browser.isletGecko, .isletChromium].filter { $0.binary != nil }
        guard !engines.isEmpty else {
            print("SKIP: 未安装自编译内核，跳过跨库复开")
            return
        }
        func makeStore(_ name: String) throws -> Store {
            let target = try Store(storage: Storage(root: storage.root.appendingPathComponent(name)), binary: binary)
            target.useTestKey(SymmetricKey(size: .bits256))
            return target
        }
        let source = try makeStore("portable-source")
        let target = try makeStore("portable-import")
        try source.add([node])
        var selected = Set<UUID>()
        for browser in engines {
            let kind = browser.isGecko ? "Gecko" : "Chromium"
            let p = Profile(name: kind, browser: browser, proxy: node.id, homepage: "http://islet.invalid/portable/" + kind)
            try source.save(p)
            selected.insert(p.id)
        }
        let links = [DefaultLink(title: "本机测试", url: "http://islet.invalid/check")]
        // Chromium 原生无头模式在存在多个启动网址时以状态 13 退出。
        // 对该内核单独断言桌面双页启动计划，实际无头回归只启动测试网站。
        let geckoTargets = Set(source.library.profiles.filter { $0.browser.isGecko }.map(\.id))
        try source.saveLinks(links, targets: geckoTargets, newProfiles: false)
        for var profile in source.library.profiles where selected.contains(profile.id) {
            profile.openLinks = true
            try source.storage.prepare(source.storage.browserData(profile.id))
            guard let file = try source.startupLinks(profile) else { throw Problem("共享书签页未生成") }
            var args = try LaunchPlan(
                profile: profile, directory: source.storage.browserData(profile.id), landing: source.landing,
                localPort: 1080
            ).arguments
            LaunchPlan.appendLinks(file, to: &args, gecko: profile.browser.isGecko)
            try check(args.contains(profile.homepage) && args.last == file.absoluteString, "共享书签覆盖了原首页")
        }
        print("PASS: 桌面双内核首页、额外书签页和 Gecko 新标签参数")
        let secret = "本地隔离测试-2026-只供回归"
        let archive = storage.root.appendingPathComponent("portable.isletenv")
        do {
            for (manager, mode) in [(source, "fresh"), (target, "restored")] {
                if mode == "restored" {
                    _ = try await source.backupEnvironments(selected, to: archive, password: secret)
                    _ = try await target.importEnvironments(from: archive, password: secret)
                    if !geckoTargets.isEmpty { try check(target.library.defaultLinks == links, "恢复的默认书签丢失") }
                }
                let profiles = manager.library.profiles.filter { engines.contains($0.browser) }
                try check(profiles.count == engines.count, "恢复后双内核环境数量不对")
                for p in profiles {
                    if mode == "restored" {
                        let rows = try await manager.siteRecords(p.id)
                        guard let row = rows.first(where: { $0.host == "islet.invalid" }) else {
                            throw Problem("\(p.name) 恢复后缺少合成站点")
                        }
                        try check(row.total == 1 && row.httpOnly == 1, "实际浏览器的站点统计错误")
                        let after = try await manager.siteRecords(p.id, clearing: [row])
                        try check(!after.contains(where: { $0.host == row.host }), "真实环境清除后仍存在 Cookie 记录")
                    }
                    let marker = URL(fileURLWithPath: report.path + "." + p.name + "." + mode)
                    let fresh = URL(fileURLWithPath: report.path + "." + p.name + ".fresh")
                    if mode == "restored" { try? FileManager.default.removeItem(at: fresh) }
                    await manager.start(p)
                    try check(manager.states[p.id] == "运行中", manager.error ?? "\(p.name) 未启动")
                    try check(
                        manager.testBrowserArguments(p.id).contains(where: { $0.hasSuffix("Islet-Bookmarks.html") })
                            == p.browser.isGecko,
                        "默认书签没有与原首页同时加入启动参数")
                    try rejects("运行中环境未被锁定") { try manager.verifyIdle(p) }
                    for _ in 0..<160 {
                        if FileManager.default.fileExists(atPath: marker.path) { break }
                        try await Task.sleep(nanoseconds: 100_000_000)
                    }
                    guard FileManager.default.fileExists(atPath: marker.path) else {
                        let blank = FileManager.default.fileExists(atPath: fresh.path)
                        throw Problem("\(p.name) 未返回预期网页存储回执 \(mode)，收到空站点 \(blank)，\(manager.workspaceStatus(p.id))")
                    }
                    try await Task.sleep(nanoseconds: p.browser.isGecko ? 6_000_000_000 : 900_000_000)
                    try check(await manager.stop(p.id), manager.error ?? "迁移测试未正常关闭")
                    if p.browser.isGecko {
                        let file = manager.storage.browserData(p.id).appendingPathComponent(
                            "storage/default/http+++islet.invalid/ls/data.sqlite")
                        print("Gecko 临时站点存储已生成 \(FileManager.default.fileExists(atPath:file.path))")
                    }
                    let records = try await manager.siteRecords(p.id)
                    if !records.contains(where: { $0.host == "islet.invalid" }) {
                        let dir = manager.storage.browserData(p.id)
                        let files = ["Default/Network/Cookies", "Default/Cookies", "cookies.sqlite"].filter {
                            FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path)
                        }
                        throw Problem("\(p.name) Cookie 未落盘，\(files)，站点数 \(records.count)")
                    }
                    print("PASS: \(p.name) \(mode) 实际运行、启动目标、合成站点统计、网页存储回执")
                }
            }
            print("PASS: 双内核临时目录一起加密导出，跨库恢复后精确清理并重新打开验证 localStorage")
        } catch {
            await source.shutdown()
            await target.shutdown()
            throw error
        }
    }
}
