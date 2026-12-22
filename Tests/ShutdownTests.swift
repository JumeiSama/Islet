import CryptoKit
import Foundation

extension Tests {
    @MainActor static func shutdownTests(_ storage: Storage) async throws {
        try storage.prepare(storage.root)
        // 可控子进程足以覆盖低概率的时间边界。不要真的让浏览器挂死或强杀网络服务。
        func helper(_ handler: String) throws -> Process {
            let p = Process(), ready = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            p.arguments = ["-c", """
                import signal, sys, time
                def close(*_):
                    \(handler)
                signal.signal(signal.SIGINT, close)
                print("ready", flush=True)
                signal.pause()
                """]
            p.standardOutput = ready
            try p.run()
            try check(!ready.fileHandleForReading.availableData.isEmpty, "测试进程未就绪")
            return p
        }
        let slow = try helper("time.sleep(4.25); sys.exit(0)")
        let started = ContinuousClock.now
        let cancelled = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return await stopOwned(slow, policy: .chromium)
        }
        try check(await cancelled.value == .clean && ContinuousClock.now - started >= .seconds(4),
                  "调用方取消或旧版四秒截止时间打断了正常写回")
        let error = try helper("sys.exit(2)")
        try check(await stopOwned(error, policy: .chromium) == .abnormal(2), "非零退出被误判为成功")
        let waiting = try helper("time.sleep(20)")
        defer { if waiting.isRunning { waiting.terminate() } }
        let brief = StopPolicy(signal: SIGINT, grace: .milliseconds(120), mayForce: false)
        try check(await stopOwned(waiting, policy: brief) == .pending && waiting.isRunning, "等待时强杀了浏览器")
        await stopOwned(waiting)
        try check(!waiting.isRunning, "测试辅助进程未回收")
        print("PASS: 取消后仍等待超过四秒的写回、非零退出拒绝、等待确认不强杀")

        guard Profile.supportsShutdownQoS(Browser.isletChromium.binary) else {
            if CommandLine.arguments.contains("--shutdown") { throw Problem("缺少带退出修复的随包内核") }
            print("SKIP: 没有带退出修复的 IsletChromium")
            return
        }
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let report = storage.root.appendingPathComponent("receipt")
        let server = Process(), output = Pipe()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        server.arguments = ["-B", root.appendingPathComponent("Tests/fixtures.py").path, report.path]
        server.standardOutput = output
        try server.run()
        defer { if server.isRunning { server.terminate(); server.waitUntilExit() } }
        let line = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
        guard let port = line.split(separator: " ").first.flatMap({ Int($0) }) else { throw Problem("测试站没有监听") }
        let key = SymmetricKey(size: .bits256)
        func openStore() throws -> Store {
            let store = try Store(storage: storage, binary: root.appendingPathComponent(".build/deps/mihomo"),
                                  landing: root.appendingPathComponent("Resources/inspect.html"))
            store.useTestKey(key)
            return store
        }
        let store = try openStore()
        let node = try Preview(Data(sample(port).utf8)).nodes[0]
        try store.add([node])
        // 同源、同 Cookie 名、不同值。测试站只向管理器交付布尔断言，不暴露内容。
        let tokens = (0..<3).map { _ in UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }
        var profiles = tokens.map { token in
            Profile(name: "关闭验证 " + token.prefix(5), browser: .isletChromium, proxy: node.id,
                    homepage: "http://islet.invalid/shutdown/\(token)/write")
        }
        let ids = Set(profiles.map(\.id))
        func launch(_ manager: Store, _ stage: String) async throws -> [Process] {
            for p in profiles { try manager.save(p) }
            await manager.runBatch(ids, start: true)
            try check(manager.batch?.problems.isEmpty == true, manager.error ?? "批量启动失败")
            let browsers = profiles.compactMap { manager.testBrowser($0.id) }
            let ports = profiles.compactMap { manager.port($0.id) }
            try check(browsers.count == 3 && Set(ports).count == 3, "三个环境未独立启动")
            let deadline = ContinuousClock.now + .seconds(45)
            for token in tokens {
                let path = report.path + "." + token + "." + stage
                while !FileManager.default.fileExists(atPath: path) && ContinuousClock.now < deadline {
                    try? await Task.sleep(for: .milliseconds(20))
                }
                try check((try? String(contentsOfFile: path, encoding: .utf8)) == "ok",
                          "站点未确认 \(stage) 时的 Cookie、会话隔离或 localStorage")
            }
            return browsers
        }
        func verify(_ manager: Store, _ browsers: [Process]) throws {
            try check(manager.states.isEmpty && profiles.allSatisfy { manager.port($0.id) == nil },
                      "已关闭的环境仍占用代理或会话")
            let runtime = storage.root.appendingPathComponent("Runtime")
            try check(try FileManager.default.contentsOfDirectory(atPath: runtime.path).isEmpty, "代理目录残留")
            for (p, browser) in zip(profiles, browsers) {
                try check(!browser.isRunning && browser.terminationReason == .exit && browser.terminationStatus == 0,
                          "浏览器未主动返回 0")
                let base = storage.browserData(p.id)
                let lock = base.appendingPathComponent("SingletonLock")
                try check((try? FileManager.default.destinationOfSymbolicLink(atPath: lock.path)) == nil, "进程锁未释放")
                let data = try Data(contentsOf: base.appendingPathComponent("Default/Preferences"))
                let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                let settings = json?["profile"] as? [String: Any]
                try check(settings?["exit_type"] as? String == "Normal", "未经过 Chromium 常规退出")
            }
        }
        var active = store
        do {
            let writers = try await launch(store, "write")
            let first = profiles[0].id
            var snapshot = [ISBrowserChild](repeating: ISBrowserChild(), count: 128)
            let count = ISChromiumChildren(writers[0].processIdentifier, &snapshot, Int32(snapshot.count))
            try check(count > 0, "未能识别本次 Chromium 辅助进程")
            // 两个同时到来的停止请求必须共享结果，不能绕过清理提前关闭代理。
            let proxy = store.port(first)
            // 只暂停本轮私有、已确认归属的测试主进程，模拟主循环超过旧版四秒
            // 仍无法处理退出。恢复前必须仍持有资料锁和实际监听着的代理。
            let target = writers[0]
            try check(target.isRunning && kill(target.processIdentifier, SIGSTOP) == 0, "无法模拟慢退出")
            defer { if target.isRunning { kill(target.processIdentifier, SIGCONT) } }
            let one = Task { @MainActor in await store.stop(first) }
            let two = Task { @MainActor in await store.stop(first) }
            try? await Task.sleep(for: .milliseconds(4300))
            let held = target.isRunning && store.testCoreActive(first)
            if target.isRunning { kill(target.processIdentifier, SIGCONT) }
            try check(held, "超过四秒时浏览器或代理被提前终止")
            try check(store.states[first] == "停止中" && proxy != nil && store.port(first) == proxy,
                      "尚未退出时已释放代理")
            try rejects("关闭期间编辑环境") { try store.save(profiles[0]) }
            let firstResult = await one.value, secondResult = await two.value
            try check(firstResult && secondResult && store.states[first] == nil && writers[1].isRunning,
                      store.error ?? "重复停止误伤另一个环境")
            try check(!snapshot.prefix(Int(count)).contains(where: ISChromiumChildRunning), "关闭后仍有 Helper")
            await store.runBatch(ids.subtracting([first]), start: false)
            try check(store.batch?.problems.isEmpty == true, store.error ?? "批量停止失败")
            try verify(store, writers)
            for profile in profiles {
                let records = try await store.siteRecords(profile.id)
                try check(records.contains { $0.host == "islet.invalid" && $0.total >= 2 && $0.httpOnly == 1 },
                          "关闭后管理器无法读取实际 Cookie 元数据")
            }
            print("PASS: 真实主进程暂停 4.3 秒后正常退出，写回期间代理持续监听")
            print("PASS: 三环境同源隔离、重复停止、批量停止、Cookie 元数据与代理回收")
            for i in profiles.indices {
                profiles[i].homepage = "http://islet.invalid/shutdown/\(tokens[i])/read"
            }
            active = try openStore()
            let readers = try await launch(active, "read")
            try check(await active.shutdown(), active.error ?? "退出管理器失败")
            try verify(active, readers)
            print("PASS: 管理器重开后 HTTP 实收持久及 HttpOnly Cookie、会话过期、localStorage 和并行关闭")

            active = try openStore()
            let firstProfile = profiles[0]
            await active.start(firstProfile)
            guard let early = active.testBrowser(first) else { throw Problem("快速启停未启动") }
            try check(await active.stop(first) && !early.isRunning && early.terminationStatus == 0,
                      active.error ?? "未就绪时停止失败")
            print("PASS: Chromium 冷启动期间请求停止，有序退出且没有强制终止")

            // 独立向本轮测试主进程请求正常退出，不调用管理器的 stop。覆盖用户
            // 从浏览器侧退出时，进程回调接手环境锁与代理清理的路径。
            let receipt = URL(fileURLWithPath: report.path + "." + tokens[0] + ".read")
            try FileManager.default.removeItem(at: receipt)
            await active.start(firstProfile)
            guard let spontaneous = active.testBrowser(first) else { throw Problem("未能重新打开刚停止的环境") }
            let deadline = ContinuousClock.now + .seconds(40)
            while !FileManager.default.fileExists(atPath: receipt.path) && ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(25))
            }
            try check(try String(contentsOf: receipt, encoding: .utf8) == "ok", "快速启停后资料不可用")
            let pid = spontaneous.processIdentifier
            try check(spontaneous.isRunning && getpgid(pid) == pid && ISChromiumGroupBusy(pid), "无法跟踪浏览器进程组")
            try check(kill(pid, SIGINT) == 0, "无法请求浏览器侧退出")
            let stopped = ContinuousClock.now + .seconds(40)
            while active.states[first] != nil && ContinuousClock.now < stopped {
                try? await Task.sleep(for: .milliseconds(25))
            }
            try check(active.states.isEmpty && active.port(first) == nil && !ISChromiumGroupBusy(pid)
                      && !spontaneous.isRunning && spontaneous.terminationStatus == 0 && active.error == nil,
                      active.error ?? "浏览器自行退出后未完成回收")
            print("PASS: 快速启停后数据可读，浏览器侧退出触发会话、进程组及端口回收")
        } catch {
            await active.shutdown()
            throw error
        }
    }
}
