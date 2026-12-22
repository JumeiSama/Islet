import CryptoKit
import Foundation
import SQLite3

extension Tests {
    @MainActor static func siteDataTests(_ root: URL) async throws {
        // 来源以所选应用为准，不能仅靠产品名和上游版本推断。合成包覆盖缺失、
        // 同名错误包、截短提交和版本不匹配，实际内核再与构建脚本的约束交叉检查。
        let contents = root.appendingPathComponent("Origin.app/Contents")
        let synthetic = contents.appendingPathComponent("MacOS/firefox")
        try FileManager.default.createDirectory(
            at: contents.appendingPathComponent("Resources"), withIntermediateDirectories: true)
        try check(KernelOrigin.read(.isletGecko, binary: nil) == nil, "缺失内核不应回退到随包来源")
        let info = ["CFBundleIdentifier": "org.mozilla.isletgecko", "CFBundleShortVersionString": "10.2"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        try check(KernelOrigin.read(.isletChromium, binary: synthetic) == nil, "同名包标识错误")
        let ini = contents.appendingPathComponent("Resources/application.ini")
        let commit = String(repeating: "a", count: 40)
        for (version, revision) in [("10.2", "abcd"), ("10.1", commit), ("10.2", commit)] {
            try Data(
                "[App]\nVersion=\(version)\nBuildID=20261219010101\nSourceStamp=\(revision)\n[Gecko]\nSourceStamp=invalid"
                    .utf8
            )
            .write(to: ini)
            let sample = KernelOrigin.read(.isletGecko, binary: synthetic)
            try check(
                sample?.version == "10.2" && sample?.features.isEmpty == true
                    && sample?.commit == (version == "10.2" && revision == commit ? commit : nil),
                "来源缺失或不匹配时应保留版本，忽略无效提交")
        }
        let pins =
            try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: "Kernel/upstream.json")))
            as? [String: [String: Any]]
        for browser in KernelFeed.browsers where browser.binary != nil {
            let sample = KernelOrigin.read(browser, binary: browser.binary)
            let pin = pins?[browser.rawValue]
            try check(
                sample?.commit != nil && sample?.commit == pin?["sourceStamp"] as? String
                    && sample?.version == pin?["version"] as? String && sample?.features.contains("WebGPU 型号") == true,
                "实际内核与来源清单不一致")
        }
        print("PASS: 内核来源、能力标记、标识和提交不匹配、缺失版本")
        var p = Profile(name: "兼容性样例", browser: .isletChromium)
        try check(Compatibility.inspect(p, binary: nil).level == .missing, "未安装状态不正确")
        p.browsingDevice = KernelSettings(memory: "8")
        p.fingerprint.blockDeviceMemory = true
        try check(Compatibility.inspect(p, binary: nil).level == .incompatible, "内存互斥未提示")
        p.fingerprint.blockDeviceMemory = false
        try check(Compatibility.inspect(p, binary: root).level == .incompatible, "旧内核应提示设备参数不可用")
        if let binary = Browser.isletChromium.binary {
            try check(Compatibility.inspect(p, binary: binary).level == .ready, "新内核不应被误判")
        }
        p.browser = .chrome
        try check(Compatibility.inspect(p, binary: root).level == .review, "外部浏览器应提示忽略专用参数")
        print("PASS: 缺少内核、设置冲突、固定旧内核、外部浏览器和已安装内核兼容性报告")
        let storage = Storage(root: root.appendingPathComponent("资料库"))
        let manager = try Store(storage: storage)
        manager.useTestKey(SymmetricKey(size: .bits256))
        let candidates = try [3128, 3129].map { try Preview(Data(sample($0, "节点-\($0)").utf8)).nodes[0] }
        try manager.add(candidates)
        let group = ProxyGroup(name: "办公组", members: candidates.map(\.id))
        try manager.editGroup(group)
        let first = Profile(name: "主环境", browser: .isletChromium, proxy: group.id)
        let second = Profile(name: "副环境", browser: .isletGecko)
        let ids: Set<UUID> = [first.id, second.id]
        for item in [first, second] {
            try manager.save(item)
            let dir = storage.browserData(item.id)
            let database = dir.appendingPathComponent(item.browser.isGecko ? "cookies.sqlite" : "Default/Cookies")
            try storage.prepare(database.deletingLastPathComponent())
            // 假数据只含统计所需列。若维护代码改为查询值，测试会直接失败。
            let table = item.browser.isGecko ? "moz_cookies" : "cookies"
            let fields = item.browser.isGecko ? "host,isSecure,isHttpOnly" : "host_key,is_secure,is_httponly"
            var db: OpaquePointer?
            try check(sqlite3_open(database.path, &db) == SQLITE_OK, "无法创建测试数据库")
            let sql =
                "CREATE TABLE \(table)(\(fields)); INSERT INTO \(table) VALUES('.a.test',1,1),('.a.test',1,0),('a.test',0,0);"
            try check(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK, "无法写入测试数据库")
            sqlite3_close(db)
            let rows = try await manager.siteRecords(item.id)
            try check(rows.count == 2 && rows[0].total == 2 && rows[0].secure == 2 && rows[0].httpOnly == 1, "站点分组错误")
            var stale = rows[0]
            stale = SiteRecord(host: stale.host, total: 3, secure: 2, httpOnly: 1)
            do {
                _ = try await manager.siteRecords(item.id, clearing: [stale])
                throw Failure()
            } catch is Failure { throw Problem("未阻止过期清理") } catch {}
            // 第二个域数量相同但 Secure 数改变，也必须把已经清除的第一个域完整回滚。
            let flags = SiteRecord(host: rows[1].host, total: 1, secure: 1, httpOnly: 0)
            do {
                _ = try await manager.siteRecords(item.id, clearing: [rows[0], flags])
                throw Failure()
            } catch is Failure { throw Problem("批量删除没有校验标记变化") } catch {}
            try check(try await manager.siteRecords(item.id) == rows, "批量失败后出现部分删除")
            do {
                _ = try await manager.siteRecords(item.id, clearing: [rows[0], rows[0]])
                throw Failure()
            } catch is Failure { throw Problem("允许同一批重复域") } catch {}
            let left = try await manager.siteRecords(item.id, clearing: [rows[0]])
            try check(left.count == 1 && left[0].host == "a.test", "清除误伤同名域")
            try check(sqlite3_open(database.path, &db) == SQLITE_OK, "重新打开测试数据库失败")
            try check(
                sqlite3_exec(db, "INSERT INTO \(table) VALUES('b.test',1,0),('sub.a.test',1,1);", nil, nil, nil)
                    == SQLITE_OK, "补充测试数据失败")
            sqlite3_close(db)
            let again = try await manager.siteRecords(item.id)
            let untouched = try await manager.siteRecords(item.id, clearing: Array(again.prefix(2)))
            try check(untouched.count == 1 && untouched.first?.host == "sub.a.test", "两域批量删除误删子域")
            try FileManager.default.createSymbolicLink(atPath: database.path + "-wal", withDestinationPath: "/dev/null")
            do {
                _ = try await manager.siteRecords(item.id)
                throw Failure()
            } catch is Failure { throw Problem("未拒绝 WAL 链接") } catch {}
            try FileManager.default.removeItem(atPath: database.path + "-wal")
        }
        print("PASS: C++17 双引擎 Cookie 元数据、单域及多域清理、数量或标记变化整批回滚及 WAL 链接拒绝")
        let links = [DefaultLink(title: "测试 <资料>", url: "https://islet.example/test?lang=zh")]
        try manager.saveLinks(links, targets: ids, newProfiles: true)
        try rejects("脚本书签") { _ = try DefaultLink.checked([DefaultLink(title: "X", url: "javascript:void(0)")]) }
        let page = try manager.startupLinks(manager.library.profiles.first(where: { $0.id == second.id })!)!
        try check(try String(contentsOf: page).contains("&lt;资料&gt;"), "书签页 HTML 未转义")
        try check(try await manager.mergeLinks(first.id) == 1, "未加入默认书签")
        try check(try await manager.mergeLinks(first.id) == 0, "书签重复")
        try manager.save(Profile(name: "以后创建"))
        try check(manager.library.profiles.first?.openLinks == true, "新环境未继承默认书签开关")
        print("PASS: 默认书签继承、转义、非法地址拒绝及重复合并")
        let code = String(repeating: "a", count: 32)
        try manager.bookmarkAddon("商店示例", code: code, browser: .isletChromium)
        try manager.deploy(manager.library.addonBookmarks![0], targets: [first.id], minimum: "2", identifier: code)
        _ = try manager.reconcileExtensions(first)
        let file = storage.browserData(first.id).appendingPathComponent("大的文件")
        let expected = Data(repeating: 0x67, count: 2 * 1024 * 1024 + 1)
        try expected.write(to: file)
        let target = root.appendingPathComponent("archive.isletenv")
        let secret = "示例密码-仅测试-123456789"
        let inLibrary = storage.browserData(first.id).appendingPathComponent("recursive.isletenv")
        let alias = URL(fileURLWithPath: inLibrary.path.replacingOccurrences(of: "/Profiles/", with: "/PROFILES/"))
        for dest in [inLibrary, alias] {
            do {
                _ = try await manager.backupEnvironments(ids, to: dest, password: secret)
                throw Failure()
            } catch is Failure { throw Problem("允许把备份写入资料库内部") } catch {}
        }
        // 在密码派生前取消，迁移不得留下目标文件、恢复目录或维护锁。
        let cancelled = Task { @MainActor in try await manager.backupEnvironments(ids, to: target, password: secret) }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            throw Failure()
        } catch is CancellationError {}
        try check(!FileManager.default.fileExists(atPath: target.path) && manager.maintenance.isEmpty, "取消备份残留文件或锁")
        let outputProgress = TestProgress()
        let result = try await manager.backupEnvironments(ids, to: target, password: secret) {
            outputProgress.update($0, $1)
        }
        try check(outputProgress.matches(result), "导出文件数量或字节数进度不符")
        let bytes = try Data(contentsOf: target)
        try check(
            result.names.count == 2 && result.bytes > Int64(expected.count) && bytes.range(of: Data("主环境".utf8)) == nil,
            "备份内容不符合预期")
        let other = Storage(root: root.appendingPathComponent("另一资料库"))
        let restored = try Store(storage: other)
        restored.useTestKey(SymmetricKey(size: .bits256))
        try restored.save(Profile(name: first.name))
        let originalIndex = try Data(contentsOf: other.index)
        let originalFiles = try FileManager.default.contentsOfDirectory(atPath: other.root.path).sorted()
        let review = try await restored.previewEnvironments(from: target, password: secret)
        try check(review.items.count == 2 && review.nodes == 2 && review.groups == 1 && review.packages == 0
                  && review.bytes == Int64(bytes.count) && review.recordID.count == 16, "预览的数量或文件大小与原包不符")
        try check(review.items.first(where: { $0.id == first.id })?.destination == "主环境 · 恢复 1"
                  && review.items.first(where: { $0.id == second.id })?.destination == second.name,
                  "预览同名时应仅修改冲突项")
        let many = RestorePreview.plan(Array(repeating: first, count: 5000), alongside: [first.name])
        try check(many.last?.destination == "主环境 · 恢复 5000", "大量同名环境的编号错误")
        for available: Int64? in [nil, review.bytes - 1, review.bytes, review.bytes + 1] {
            let simulated = RestorePreview(items: [], nodes: 0, groups: 0, packages: 0, bytes: review.bytes,
                                           available: available, recordID: Data())
            try check(simulated.capacityWarning == (available == review.bytes - 1), "空间未知或边界时提示不正确")
        }
        do {
            _ = try await restored.previewEnvironments(from: target, password: secret + "1")
            throw Failure()
        } catch is Failure { throw Problem("密码不符仍能预览") } catch {}
        let filesAfterPreview = try FileManager.default.contentsOfDirectory(atPath: other.root.path).sorted()
        try check(try Data(contentsOf: other.index) == originalIndex && filesAfterPreview == originalFiles
                  && !restored.importingArchive, "仅预览不应写索引、创建目录或占用维护锁")
        // 相同密码、相同来源、相同大小的另一个有效包，不能沿用此前的确认。
        let replacement = root.appendingPathComponent("other.isletenv")
        _ = try await manager.backupEnvironments(ids, to: replacement, password: secret)
        do {
            _ = try await restored.importEnvironments(from: replacement, password: secret, review: review)
            throw Failure()
        } catch is Failure { throw Problem("预览后替换了文件仍然恢复成功") } catch {
            try check(error.localizedDescription.contains("重新预览"), "未报告文件被替换")
        }
        let conflict = Profile(name: "主环境 · 恢复 1")
        try restored.save(conflict)
        // 新资料库自带默认工作区，直接比较已有 ID 和索引，比硬编码数量更可靠。
        let priorIDs = restored.library.profiles.map(\.id)
        let priorIndex = try Data(contentsOf: other.index)
        do {
            _ = try await restored.importEnvironments(from: target, password: secret, review: review)
            throw Failure()
        } catch is Failure { throw Problem("预览后名称冲突仍然写入") } catch {
            try check(error.localizedDescription.contains("同名环境"), "未报告目标资料库的冲突")
        }
        try check(try Data(contentsOf: other.index) == priorIndex && restored.library.profiles.map(\.id) == priorIDs
                  && restored.library.nodes.isEmpty, "失效的确认改变了资料库")
        try restored.recycle([conflict.id])
        print("PASS: 恢复前只读清单预览、空间提示、5000 项同名编号、换包和并发改名拦截")
        let abort = Task { @MainActor in try await restored.importEnvironments(from: target, password: secret) }
        abort.cancel()
        do {
            _ = try await abort.value
            throw Failure()
        } catch is CancellationError {}
        let files = try FileManager.default.contentsOfDirectory(atPath: other.root.path)
        try check(!files.contains(where: { $0.hasPrefix(".restore-") }) && !restored.importingArchive, "取消恢复残留临时目录")
        let inputProgress = TestProgress()
        let stats = try await restored.importEnvironments(from: target, password: secret, review: review) { inputProgress.update($0, $1) }
        try check(stats.names == review.items.map(\.destination), "预览名称与实际落盘名称不同")
        try check(inputProgress.matches(stats), "恢复文件数量或字节数进度不符")
        print("PASS: 资料库内路径及大小写别名拒绝、备份和恢复取消清理、双向进度计数")
        let saved = try other.load()
        guard let p = saved.profiles.first(where: { $0.name.hasPrefix("主环境 · 恢复") }) else { throw Problem("重名恢复失败") }
        let returned = try Data(contentsOf: other.browserData(p.id).appendingPathComponent(file.lastPathComponent))
        try check(stats.bytes == result.bytes && p.id != first.id && returned == expected, "跨库大文件恢复不完整")
        try check(saved.group(p.proxy)?.members.count == 2 && saved.deployments?.first?.targets == [p.id], "迁移关系丢失")
        try check(try restored.reconcileExtensions(p), "扩展所有权未正确重建")
        let secret2 = try restored.key()
        try check(try saved.nodes.map { try $0.plaintext(secret2) }.count == 2, "新钥匙串无法读取")
        for (data, password) in [(bytes, secret + "1"), (Data(bytes.dropLast()), secret), (bytes + Data([0]), secret)] {
            let broken = root.appendingPathComponent("bad")
            try data.write(to: broken)
            do {
                _ = try await restored.importEnvironments(from: broken, password: password)
                throw Failure()
            } catch is Failure { throw Problem("无效包被接受") } catch {}
            try check(restored.library.profiles.count == saved.profiles.count && !restored.importingArchive, "失败未清理")
        }
        let bad = storage.browserData(first.id).appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(at: bad, withDestinationURL: target)
        let output = root.appendingPathComponent("unsafe")
        do {
            _ = try await manager.backupEnvironments(ids, to: output, password: secret)
            throw Failure()
        } catch is Failure { throw Problem("打包了符号链接") } catch {}
        try check(!FileManager.default.fileExists(atPath: output.path) && manager.maintenance.isEmpty, "异常后残留文件或维护锁")
        print("PASS: 多环境加密备份、跨库恢复、代理组及扩展重绑、同名保留、错密/截断/尾随/链接拒绝")
    }
    private struct Failure: Error {}
}

// 后台进度回调与主线程断言共享计数，所有读写都持锁。测试同时核对计数不会倒退。
private final class TestProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var last: (Int, Int64) = (-1, -1)
    private var valid = true
    func update(_ count: Int, _ bytes: Int64) {
        lock.lock()
        defer { lock.unlock() }
        valid = valid && count >= last.0 && bytes >= last.1
        last = (count, bytes)
    }
    func matches(_ result: BackupResult) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return valid && last == (result.files, result.bytes)
    }
}
