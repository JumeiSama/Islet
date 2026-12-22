import Foundation
import CryptoKit

// 不调用真实订阅、不读取系统钥匙串。测试密钥仅在当前进程存活。
func check(_ condition: Bool, _ message: String) throws {
    if !condition { throw Problem(message) }
}
func rejects(_ label: String, _ body: () throws -> Void) throws {
    do { try body() } catch { return }
    throw Problem("本应拒绝：\(label)")
}

func sample(_ port: Int, _ name: String = "DIRECT") -> String {
    """
    mixed-port: 9999
    allow-lan: true
    external-controller: 0.0.0.0:9090
    tun: {enable: true}
    proxies:
      - {name: "\(name)", type: http, server: 127.0.0.1, port: '\(port)'}
    proxy-providers: {untrusted: {type: file, path: other.yaml}}
    rules: [MATCH,DIRECT]
    """
}

@main
struct Tests {
    @MainActor static func main() async {
        setbuf(stdout,nil)
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Islet 测试 \(UUID().uuidString)")
            let storage = Storage(root:dir)
            try storage.prepare(dir)
            defer { try? FileManager.default.removeItem(at:dir) }
            if CommandLine.arguments.contains("--portable") {
                try await integration(storage,portableOnly:true)
                return
            }
            try await shutdownTests(Storage(root:dir.appendingPathComponent("shutdown")))
            if CommandLine.arguments.contains("--shutdown") { return }
            try await packageTests(Storage(root:dir.appendingPathComponent("packages")))
            try await siteDataTests(dir.appendingPathComponent("siteData"))
            if CommandLine.arguments.contains("--data-tools") { return }
            try await profileOpsTests(Storage(root:dir.appendingPathComponent("profileOps")))
            try await proxyToolsTests(Storage(root:dir.appendingPathComponent("proxyTools")))
            try await vaultTests(Storage(root:dir.appendingPathComponent("vault")))
            try await windowToolsTests(Storage(root:dir.appendingPathComponent("windowTools")))
            try await sheetsTests(Storage(root:dir.appendingPathComponent("sheets")))
            try await addonToolsTests(Storage(root:dir.appendingPathComponent("addonTools")))
            try await workspaceTests(Storage(root:dir.appendingPathComponent("Workspace")))
            try managementTests(Storage(root:dir.appendingPathComponent("Management")))
            try regionTests()
            try parsing(storage)
            print("PASS: 格式、输入限制、密钥、持久化、配置边界")
            try await kernelIntegration(storage)
            try await fingerprints(storage)
            try await integration(storage)
            print("PASS: 独立监听、双路 Chrome、浏览器与内核回收")
        } catch {
            FileHandle.standardError.write(Data("FAIL: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    static func parsing(_ store: Storage) throws {
        let yaml = sample(9091, "节点 A,DIRECT")
        for input in [Data(yaml.utf8), Data(yaml.utf8).base64EncodedData()] {
            let result = try Preview(input)
            try check(result.nodes.count == 1 && result.issues.count == 1, "provider 提示错误")
            let config = try IsletCore.configuration(for:result.nodes[0].raw,port:45678)
            let map = try JSONSerialization.jsonObject(with:config) as! [String:Any]
            try check(map["mixed-port"] as? Int == 45678 && map["allow-lan"] as? Bool == false &&
                      map["external-controller"] == nil && map["proxy-providers"] == nil &&
                      map["rules"] as? [String] == ["MATCH,islet-out"], "不应复用不受信任的整份配置")
        }
        let ss = """
        proxies:
          - {name: '甲', type: ss, server: demo.invalid, port: 8388, cipher: aes-128-gcm, password: 001234, udp: true, plugin: obfs, plugin-opts: {mode: tls, host: demo.invalid}}
          - {name: B, type: direct, server: demo.invalid, port: 123}
          - {name: C, type: http, server: demo.invalid, port: 123, dialer-proxy: DIRECT}
          - {name: D, type: http, server: demo.invalid, port: -1}
          - {name: E, type: http, server: demo.invalid, port: 42, port: 43}
          - {name: F, type: http, server: demo.invalid, port: 80, private-key: /bad}
        """
        let parsed = try Preview(Data(ss.utf8))
        try check(parsed.nodes.count == 1 && parsed.issues.count == 5, "非法节点没有逐行提示")
        let n = parsed.nodes[0]
        let node = try JSONSerialization.jsonObject(with:n.raw) as! [String:Any]
        try check(node["password"] as? String == "001234" && node["plugin"] as? String == "obfs", "丢失前导零或插件")
        // 模板中继承的字段仍需校验，显式端口要能覆盖默认值，递归别名只影响当行。
        let templates = """
        common: &shared {type: http, server: 127.0.0.1, port: 8080, skip-cert-verify: true}
        proxies:
          - {<<: *shared, name: A, port: 18080}
          - {<<: *shared, name: B, dialer-proxy: DIRECT}
          - &loop {<<: *loop, name: C}
          - {name: D, type: http, server: demo.invalid, port: 5555, password: "x/y"}
        """
        let merged = try Preview(Data(templates.utf8))
        try check(merged.nodes.count == 2 && merged.issues.count == 2, "共享模板和循环引用")
        try check(merged.nodes[0].port == 18080 && merged.nodes[0].insecure, "合并字段优先级或证书提示")
        let slash = try IsletCore.configuration(for:merged.nodes[1].raw,port:54321)
        try check(String(decoding:slash,as:UTF8.self).contains("x/y"),"Mihomo 不接受带反斜杠的路径转义")
        let cred = "aes-128-gcm:a@b:c"
        let link = "ss://\(Data(cred.utf8).base64EncodedString())@127.0.0.1:8080/?plugin=obfs-local%3Bobfs%3Dtls#hello"
        let legacy = "ss://" + Data("\(cred)@127.0.0.1:443".utf8).base64EncodedString()
        let list = Data("\(link)\n\(legacy)\nss://a@bad\ntrojan://invalid".utf8)
        for input in [list,list.base64EncodedData()] {
            let preview = try Preview(input)
            try check(preview.nodes.count == 2 && preview.issues.count == 2, "SS 链接列表解析错误")
        }
        for malformed in ["ss://%GG@127.0.0.1:80", "ss://user:pass@127.0.0.1:80?%GG", "ss://user:pass@127.0.0.1:80?plugin=obfs"] {
            let result = try Preview(Data(malformed.utf8))
            try check(result.nodes.isEmpty && result.issues.count == 1, "SS 参数不应降级")
        }
        for bad in ["", "garbage", "proxy-providers: {}", "proxies: [", "proxies: []\n---\nproxies: []",
                    "proxies: []\nproxies: []", "proxies: {}"] {
            try rejects("无效 YAML") { _ = try Preview(Data(bad.utf8)) }
        }
        try rejects("大小上限") { _ = try Preview(Data(count:Subscription.limit + 1)) }
        try rejects("不安全订阅") { _ = try Subscription.validate("http://example.invalid") }
        try rejects("本地文件订阅") { _ = try Subscription.validate("file:///test") }
        try check(try Subscription.validate("https://example.invalid/path?token=mock").host == "example.invalid","HTTPS")
        let key = SymmetricKey(size:.bits256)
        var lib = Library()
        try check(try lib.add([n,n],key:key) == 1, "去重")
        lib.profiles[0].proxy = n.id
        try rejects("绑定节点删除") { try lib.removeNode(n.id) }
        try store.save(lib)
        let saved = try store.load()
        let data = try Data(contentsOf:store.index)
        try check(!String(decoding:data,as:UTF8.self).contains("001234"), "密钥不应以明文保存")
        try check(try saved.nodes[0].plaintext(key) == n.raw,"节点加解密")
        try rejects("错误的密钥") { _ = try saved.nodes[0].plaintext(SymmetricKey(size:.bits256)) }
        try rejects("绑定丢失不允许直连") {
            _ = try LaunchPlan(profile:lib.profiles[0],directory:store.root,landing:store.root,localPort:nil)
        }
        var bad = Profile(name:"X")
        bad.homepage = "--no-sandbox"
        try rejects("参数注入") { try bad.validate() }
    }

    @MainActor static func integration(_ storage: Storage,portableOnly:Bool = false) async throws {
        let root = URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
        let exe = root.appendingPathComponent(".build/deps/mihomo")
        let fixture = try Subscription.file(root.appendingPathComponent("Tests/protocols.yaml"))
        let configs = try Preview(fixture)
        try check(configs.nodes.count == 10 && configs.issues.isEmpty,"协议样本导入失败")
        for node in configs.nodes {
            let config = try IsletCore.configuration(for:node.raw,port:18989)
            let checkProcess = Process(), input = Pipe()
            checkProcess.executableURL = exe
            checkProcess.arguments = ["-t","-d",storage.root.path,"-f","/dev/stdin"]
            checkProcess.standardInput = input
            checkProcess.standardOutput = FileHandle.nullDevice
            try checkProcess.run()
            try input.fileHandleForWriting.write(contentsOf:config)
            try input.fileHandleForWriting.close()
            checkProcess.waitUntilExit()
            try check(checkProcess.terminationStatus == 0,"Mihomo 拒绝了 \(node.kind) 样本")
        }
        print("PASS: 10 类代理的导入与 Mihomo -t 配置校验（非握手测试）")
        // 两个测试服务器只监听回环，不向公网转发。浏览器请求 .invalid 域名仍收到标记才算通过。
        let server = Process(), output = Pipe()
        server.executableURL = URL(fileURLWithPath:"/usr/bin/python3")
        let report = storage.root.appendingPathComponent("firefox.result")
        server.arguments = [root.appendingPathComponent("Tests/fixtures.py").path, report.path]
        server.standardOutput = output
        try server.run()
        defer { if server.isRunning { server.terminate() } }
        let ports = String(decoding:output.fileHandleForReading.availableData,as:UTF8.self).trimmed
            .split(separator:" ").compactMap { Int($0) }
        try check(ports.count == 2,"模拟服务未就绪")
        let nodes = try ports.map { try Preview(Data(sample($0).utf8)).nodes[0] }
        // 走一遍与 GUI 相同的 Store，将内核故障反馈到状态机，而不是仅检查独立进程。
        let managed = Storage(root:storage.root.appendingPathComponent("managed"))
        let manager = try Store(storage:managed,binary:exe,landing:root.appendingPathComponent("Resources/inspect.html"))
        manager.useTestKey(SymmetricKey(size:.bits256))
        try manager.add(nodes)
        try await portableBrowserTests(storage:storage,node:nodes[0],binary:exe,report:report)
        if portableOnly { return }
        try await groupTests(manager,nodes,report:report)
        do { try await browserPrivacy(manager,nodes:nodes,report:report) }
        catch { await manager.shutdown(); throw error }
        await manager.checkProxy(nodes[0].id)
        try check(manager.latency[nodes[0].id] != nil && manager.checking == nil, manager.error ?? "代理连接检测未返回")
        let runtime = managed.root.appendingPathComponent("Runtime")
        try check(try FileManager.default.contentsOfDirectory(atPath:runtime.path).isEmpty, "代理检测残留目录")
        print("PASS: 本机 HTTP 204 代理检测与临时进程清理")
        // 在进程已开始监听时主动取消调用方，覆盖取消路径。只验证本次创建的进程与目录。
        let transient = try await CoreProcess.start(binary:exe,root:managed,node:nodes[0].raw)
        await Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            await transient.stop()
        }.value
        try check(!transient.process.isRunning && !FileManager.default.fileExists(atPath:transient.directory.path),
                  "取消任务后临时 Mihomo 进程或目录未回收")
        print("PASS: 调用任务取消后等待临时代理退出并清理目录")
        let profile = Profile(name:"managed",proxy:nodes[0].id,homepage:"http://islet.invalid/check",disableWebGL:true)
        try manager.save(profile)
        await manager.start(profile)
        do {
            try check(manager.states[profile.id] == "运行中",manager.error ?? "管理器未启动")
            let assigned = manager.port(profile.id)
            await manager.start(profile)
            try check(manager.port(profile.id) == assigned,"重复启动")
            try rejects("运行期间批量修改") { try manager.editProfiles([profile.id],fields:BatchFields(group:"值")) }
            try rejects("运行期间编辑") { try manager.save(profile) }
            try await Task.sleep(nanoseconds:800_000_000)
            manager.simulateCoreExit(profile.id)
            for _ in 0..<160 {
                if manager.states.isEmpty { break }
                try await Task.sleep(nanoseconds:50_000_000)
            }
            try check(manager.states.isEmpty && manager.error?.contains("代理内核意外退出") == true, "未随内核停止浏览器")
            manager.error = nil
            await manager.start(profile)
            try check(manager.states[profile.id] == "运行中","恢复环境失败")
            await manager.shutdown()
            try check(manager.states.isEmpty,"退出后还残留环境")
            print("PASS: Store 启停、重复启动保护、内核故障联动、管理器退出")
        } catch {
            await manager.shutdown()
            throw error
        }
        let a = try await CoreProcess.start(binary:exe,root:storage,node:nodes[0].raw)
        var b: CoreProcess?
        do {
            let second = try await CoreProcess.start(binary:exe,root:storage,node:nodes[1].raw)
            b = second
            try check(a.port != second.port && a.active && second.active, "内核端口不独立")
            try check(!ISOwnsListener(second.process.processIdentifier,a.port),"端口归属错误")
            let first = Profile(name:"A",proxy:nodes[0].id,homepage:"http://islet.invalid/check",language:"fr-FR",timezone:"Europe/London",disableWebGL:true)
            let next = Profile(name:"B",proxy:nodes[1].id,homepage:"http://islet.invalid/check",language:"ja-JP",timezone:"Asia/Tokyo")
            try check(storage.browserData(first.id) != storage.browserData(next.id),"目录应独立")
            async let one = chrome(first,port:a.port,storage:storage)
            async let two = chrome(next,port:second.port,storage:storage)
            let (x,y) = try await (one,two)
            try check(x.contains("islet-A|fr-FR|Europe/London") && y.contains("islet-B|ja-JP|Asia/Tokyo"),
                      "Chrome 没有使用指定的代理、语言或时区：\(x.prefix(200)) / \(y.prefix(200))")
            print("  Chrome A → 127.0.0.1:\(a.port) → A · fr-FR · Europe/London")
            print("  Chrome B → 127.0.0.1:\(second.port) → B · ja-JP · Asia/Tokyo")
            // 同源页面把路由标记保存在各自目录，重开后仍须读到各自的旧值。
            let againA = try await chrome(first,port:a.port,storage:storage)
            let againB = try await chrome(next,port:second.port,storage:storage)
            try check(x.contains("|empty|") && y.contains("|empty|") &&
                      againA.contains("|stored-A|webgl-off") && againB.contains("|stored-B|"), "独立存储或 WebGL 设置错误")
            print("PASS: 同源 localStorage 独立持久化及 WebGL 禁用")
            await a.stop()
            try check(!a.active && second.active,"停止 A 不应影响 B")
            let failed = try await chrome(first,port:a.port,storage:storage)
            try check(failed.contains("ERR_PROXY_CONNECTION_FAILED"), "代理离线后没有出现预期错误")
            print("  关闭 A 后：ERR_PROXY_CONNECTION_FAILED；B 保持监听")
            await second.stop()
            try check(!second.active && !FileManager.default.fileExists(atPath:a.directory.path),"运行目录未清理")
        } catch {
            await a.stop(); await b?.stop()
            throw error
        }
    }

    static func chrome(_ profile: Profile, port: Int32, storage: Storage, incorrectTheme:Bool = false) async throws -> String {
        let dir = storage.browserData(profile.id)
        try storage.prepare(dir)
        let file = URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/inspect.html")
        let plan = try LaunchPlan(profile:profile,directory:dir,landing:file,localPort:port)
        let p = Process()
        guard let binary = profile.browser.binary else { throw Problem("测试需要 Google Chrome。") }
        p.executableURL = binary
        // 通过改动期望值构造反例，浏览器的实际颜色偏好保持不变。
        var args = plan.arguments
        if incorrectTheme {
            let page = args.removeLast()
            args.append(page.replacingOccurrences(of:"theme=dark",with:"theme=light"))
        }
        // 让检测页完成异步 OfflineAudioContext 渲染再导出 DOM。
        let waitForAudio = profile.experiment == nil && profile.activeDevice.noise == .off ? [] : ["--virtual-time-budget=5000"]
        // 临时资料不用日常钥匙串，避免新签名内核的系统提示影响无头测试。
        p.arguments = ["--headless","--dump-dom","--disable-component-update","--use-mock-keychain"] + waitForAudio + args
        p.environment = plan.environment
        // Chrome 的辅助进程可能继承 stdout。使用临时文件，避免主进程退出后管道迟迟没有 EOF。
        let result = dir.appendingPathComponent("test-output.html")
        try Data().write(to:result)
        let handle = try FileHandle(forWritingTo:result)
        defer { try? handle.close(); try? FileManager.default.removeItem(at:result) }
        p.standardOutput = handle
        let log = dir.appendingPathComponent("test.log")
        try Data().write(to:log)
        let logFile = try FileHandle(forWritingTo:log)
        defer { try? logFile.close() }
        p.standardError = logFile
        try p.run()
        // DOM 在关闭前已可读取，不能以有输出代替成功退出。按实际内核检查，
        // 并把外部 Chrome 的对照状态单独报告，防止误算为 IsletChromium 的修复结果。
        let isIslet = profile.browser == .isletChromium
        let limit = ContinuousClock.now + .seconds(isIslet ? 45 : 20)
        while p.isRunning && ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(40))
        }
        let timedOut = p.isRunning
        if timedOut {
            // 只清理本次新建的临时测试进程。超时后即使收到 0，也算此次验收失败。
            p.terminate()
            let deadline = ContinuousClock.now + .seconds(12)
            while p.isRunning && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            if p.isRunning {
                kill(p.processIdentifier, SIGKILL)
                let cleanup = ContinuousClock.now + .seconds(3)
                while p.isRunning && ContinuousClock.now < cleanup {
                    try await Task.sleep(for: .milliseconds(40))
                }
            }
        }
        // isRunning 已确认 Foundation 收到了结束事件。挂起恢复后可能换了
        // 协作线程，此时再次 waitUntilExit 会进入已错过通知的 RunLoop。
        try check(!p.isRunning, "临时浏览器仍未退出")
        let normal = !timedOut && p.terminationReason == .exit && p.terminationStatus == 0
        if isIslet {
            try check(normal, "IsletChromium 导出 DOM 后未正常退出，状态 \(p.terminationStatus)，超时 \(timedOut)")
        } else if !normal {
            print("WARN: 外部 \(profile.browser.rawValue) 仅验证 DOM，退出状态 \(p.terminationStatus)，超时 \(timedOut)")
        }
        let bytes = try Data(contentsOf:result)
        if bytes.isEmpty { return try String(contentsOf:log,encoding:.utf8) }
        return String(decoding:bytes,as:UTF8.self)
    }
}
