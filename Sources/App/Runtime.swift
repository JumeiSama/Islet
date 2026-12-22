import AppKit
import CryptoKit

struct LaunchPlan {
    let arguments: [String]
    let environment: [String:String]

    // 首页和共享书签是独立的启动目标。保留首个 URL 并使用 Gecko 的原生新标签参数。
    static func appendLinks(_ url:URL, to args:inout [String], gecko:Bool) {
        if gecko { args.append("-new-tab") }
        args.append(url.absoluteString)
    }

    // 使用由管理器一同签名的固定资源。片段仅用于本机这次导航，不启动临时 HTTP 服务，
    // 不在浏览器目录中额外保存可能含查询参数的首页文件。百分号本身也要编码，
    // 以便已经编码过的查询参数、中文和锚点在网页端只还原一次。
    static func preparedHomepage(_ address: String) throws -> String {
        #if ISLET_TESTS
        let page: URL? = URL(fileURLWithPath: "Resources/extension-start.html")
        #else
        let page = Bundle.main.url(forResource: "extension-start", withExtension: "html")
        #endif
        guard let page, FileManager.default.isReadableFile(atPath: page.path),
              FileManager.default.isReadableFile(atPath: page.deletingPathExtension().appendingPathExtension("js").path),
              let encoded = address.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics)
        else { throw Problem("找不到扩展启动页，请检查应用包。") }
        return page.absoluteString + "#" + encoded
    }

    init(profile: Profile, directory: URL, landing: URL, localPort: Int32?, inspect: Bool = false, addon:AddonPage? = nil, exitLocation:ExitArea? = nil) throws {
        try profile.validate()
        // 缺少映射时不能回落到系统网络，也不能把另一个环境的端口传给本环境。
        guard (profile.proxy == nil) == (localPort == nil) else { throw Problem("缺少所绑定的代理。") }
        guard !profile.needsRegion else { throw Problem("自动匹配尚未完成，已取消启动。") }
        if let port = localPort, !(1...65535).contains(port) { throw Problem("无效的代理端口。") }
        var env = ProcessInfo.processInfo.environment
        // 不继承外部进程残留的坐标。仅向已成功匹配且正在使用代理的本次
        // 浏览器子进程传入城市网格中心，避免持久写入 Gecko user.js 或启动 URL。
        env.removeValue(forKey:"ISLET_COARSE_LOCATION")
        if let point = exitLocation {
            guard localPort != nil, point.valid, KernelFeed.browsers.contains(profile.browser),
                  !profile.rejectLocationRequests else { throw Problem("无法使用当前出口的估算坐标。") }
            env["ISLET_COARSE_LOCATION"] = "\(point.lat10),\(point.lon10)"
        }
        if !profile.timezone.isEmpty { env["TZ"] = profile.timezone }
        var args: [String]
        if profile.browser.isGecko {
            // 只在通过校验且即将启动时写入独立 Firefox 配置，不复用日常浏览器的资料。
            args = ["-no-remote","-profile",directory.path]
            if !profile.size.isEmpty {
                let dimensions = profile.size.components(separatedBy:"x")
                args += ["-width",dimensions[0],"-height",dimensions[1]]
            }
        } else {
            args = ["--user-data-dir=\(directory.path)", "--no-first-run",
                    "--no-default-browser-check", "--disable-background-networking",
                    "--disable-sync", "--disable-default-apps"]
            if !profile.language.isEmpty {
                let base = profile.language.split(separator:"-").first!
                args += ["--lang=\(profile.language)", "--accept-lang=\(profile.language),\(base)"]
            }
            args += profile.fingerprint.arguments(proxied:localPort != nil,custom:profile.browser == .isletChromium)
            // 每个环境由独立进程托管。只使用固定名称的参数，型号作为同一个
            // argv 元素传入，没有 shell 展开，也不传给其他浏览器或网页地址。
            if profile.browser == .isletChromium {
                let device = profile.activeDevice
                let mib = try device.validatedMiB()
                if !device.gpu.isEmpty { args.append("--islet-virtual-gpu=\(device.gpu)") }
                if mib > 0 { args.append("--islet-virtual-memory-mib=\(mib)") }
                if device.noise != .off { args.append("--islet-offline-noise-dbfs=\(device.noise.rawValue)") }
            }
            if !profile.size.isEmpty { args.append("--window-size=" + profile.size.replacingOccurrences(of:"x",with:",")) }
            if let port = localPort {
                args += ["--proxy-server=http://127.0.0.1:\(port)", "--disable-quic"]
            }
        }
        // 单次检测不修改已保存的首页。自定义网站永远收不到检测页参数。
        if let addon {
            args.append(try addon.destination(profile.browser))
        } else if inspect || profile.homepage.isEmpty {
            args.append(try profile.inspectionURL(landing).absoluteString)
        } else {
            args.append(profile.homepage)
        }
        arguments = args
        environment = env
    }
}

@MainActor
final class CoreProcess {
    let process: Process
    let port: Int32
    let directory: URL
    var active: Bool { process.isRunning && ISOwnsListener(process.processIdentifier,port) }

    private init(_ process: Process, port: Int32, directory: URL) {
        self.process = process; self.port = port; self.directory = directory
    }

    static func start(binary: URL, root: Storage, node: Data, alternatives:[Data] = []) async throws -> CoreProcess {
        let port = ISFreePort()
        guard port > 0 else { throw Problem("未找到空闲端口。") }
        let config = try IsletCore.configuration(for:node,port:port,alternatives:alternatives)
        let dir = root.root.appendingPathComponent("Runtime/\(UUID().uuidString)",isDirectory:true)
        try root.prepare(dir)
        let p = Process()
        let core = CoreProcess(p,port:port,directory:dir)
        do {
            p.executableURL = binary
            // Mihomo 只通过一次性标准输入取得配置，密码不出现在 ps、磁盘配置和日志中。
            // 运行目录在受限根目录下，每个实例独享 cache.db，退出后清理。
            let pipe = Pipe()
            p.arguments = ["-d",dir.path,"-f","/dev/stdin"]
            p.environment = ["HOME":dir.path, "PATH":"/usr/bin:/bin"]
            p.currentDirectoryURL = dir
            p.standardInput = pipe
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            let writer = pipe.fileHandleForWriting
            try await Task.detached {
                defer { try? writer.close() }
                try writer.write(contentsOf:config)
            }.value
            // Process.run() 成功不表示已经监听，不能在此之前启动浏览器。
            for _ in 0..<120 {
                try Task.checkCancellation()
                if core.active { return core }
                if !p.isRunning { break }
                try await Task.sleep(nanoseconds:25_000_000)
            }
            throw Problem("Mihomo 未成功监听，请检查节点参数或重新启动。未切换到直连。")
        } catch {
            await core.stop()
            throw error
        }
    }

    func stop() async {
        // 取消测速或关闭预览不能缩短清理等待时间。取消中的 Task.sleep 会立刻抛错，
        // 因此统一在独立任务中等待子进程确实退出，之后才移除它占用的临时目录。
        await Task { await stopOwned(process) }.value
        if !process.isRunning { try? FileManager.default.removeItem(at:directory) }
    }
}

@MainActor
func stopOwned(_ process: Process) async {
    guard process.isRunning else { return }
    // macOS 上 Process.terminate() 可能给整个进程组发 SIGTERM。若网络服务
    // 与浏览器主进程一起退出，Cookie 等待写数据可能来不及落盘。这里只通知
    // 当前会话持有的主进程，让它按浏览器自己的顺序协调各子进程完成写回。
    let pid = process.processIdentifier
    guard pid > 0 else { return }
    _ = kill(pid,SIGTERM)
    // 跟踪 Process 而不是按名称 killall，避免伤及用户的正常 Chrome、Clash Verge。
    // 先给 Chrome 留出写回数据的时间，仅超时才终止本应用持有的子进程。
    for _ in 0..<100 {
        if !process.isRunning { return }
        try? await Task.sleep(nanoseconds:40_000_000)
    }
    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    for _ in 0..<40 {
        if !process.isRunning { return }
        try? await Task.sleep(nanoseconds:25_000_000)
    }
}

@MainActor
final class Session {
    let browser = Process()
    var core: CoreProcess?
    var stopping = false
    var launching = true
}

@MainActor
final class Store: ObservableObject {
    @Published private(set) var library: Library
    @Published private(set) var states: [UUID:String] = [:]
    @Published var error: String?
    @Published var notice: String?
    // 地区预览也会启动临时代理，关闭编辑器后仍可能处于异步退出阶段。
    // 使用计数而非布尔标记，让重开编辑器或退出应用时能等待所有临时进程退出。
    var pendingRegionPreviews = 0
    @Published private(set) var checking: UUID?
    @Published private(set) var initialNodes: [UUID:UUID] = [:]
    @Published private(set) var latency: [UUID:Int] = [:]
    @Published private(set) var regions: [UUID:ProxyRegion] = [:]
    // 管理器退出时必须等内核验收清理自己的临时目录。测试不占用常规环境会话。
    @Published private(set) var testing: UUID?
    private var testJob: Task<KernelReadings,Error>?

    func runKernelTest(_ profile:Profile) async throws -> KernelReadings {
        guard testing == nil, !maintenance.contains(profile.id), !closing else { throw Problem("请等待当前内核测试结束。") }
        testing = profile.id
        let input = profile.kernelSettings
        let job = Task { try await KernelQA.measure(input) }
        testJob = job
        defer { testing = nil; testJob = nil }
        return try await withTaskCancellationHandler(operation:{ try await job.value },
                                                     onCancel:{ job.cancel() })
    }
    func cancelKernelTest() { testJob?.cancel() }

    private var sessions: [UUID:Session] = [:]
    private var keyCache: SymmetricKey?
    let storage: Storage
    let binary: URL
    let landing: URL
    var ready: Bool { FileManager.default.isExecutableFile(atPath:binary.path) }
    @Published var updating:Browser?
    @Published var importingArchive = false
    @Published var maintenance = Set<UUID>()
    @Published var batch: RunBatch?
    let localService = LocalService()
    var closing = false

    init(storage: Storage = .standard, binary: URL? = nil, landing: URL? = nil) throws {
        self.storage = storage
        self.binary = binary ?? Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/mihomo")
        self.landing = landing ?? Bundle.main.resourceURL!.appendingPathComponent("inspect.html")
        library = try storage.load()
    }
    #if ISLET_RENDER
    // 截图时只提供演示状态。发布版和运行时测试不编译这个方法。
    func previewRunning(_ ids:[UUID]) {
        states = Dictionary(uniqueKeysWithValues:ids.map { ($0,"运行中") })
    }
    #endif
    #if ISLET_TESTS
    // 编译发布版时不会包含此入口。集成测试无需操作用户的真实钥匙串。
    func useTestKey(_ key: SymmetricKey) { keyCache = key }
    func testBrowserArguments(_ id: UUID) -> [String] { sessions[id]?.browser.arguments ?? [] }
    func simulateCoreExit(_ id: UUID) { sessions[id]?.core?.process.terminate() }
    #endif
    func key() throws -> SymmetricKey {
        if let keyCache { return keyCache }
        let value = try Vault.key(create:library.nodes.isEmpty && proxyConfig.sources.isEmpty)
        keyCache = value
        return value
    }
    func update(_ edit: (inout Library) throws -> Void) throws {
        var copy = library
        try edit(&copy)
        if copy.linksForNew == true {
            let known = Set(library.profiles.map(\.id) + (library.recycled ?? []).map(\.id))
            for i in copy.profiles.indices where copy.profiles[i].openLinks == nil && !known.contains(copy.profiles[i].id) {
                copy.profiles[i].openLinks = true
            }
        }
        try storage.save(copy)
        library = copy
    }
    func save(_ profile: Profile) throws {
        guard states[profile.id] == nil, testing != profile.id, !maintenance.contains(profile.id),
              library.recycled?.contains(where:{ $0.id == profile.id }) != true else { throw Problem("请先停止环境。") }
        try profile.validate()
        if profile.kernelPin != nil { _ = try resolveBrowser(profile) }
        if profile.proxy != nil && !library.hasExit(profile.proxy) { throw Problem("节点已不存在，请重新选择。") }
        try update { lib in
            if let i = lib.profiles.firstIndex(where: { $0.id == profile.id }) {
                // 在模型层也拒绝把 Chromium 和 Gecko 写入同一用户目录。
                guard lib.profiles[i].browser == profile.browser ||
                        !FileManager.default.fileExists(atPath:storage.browserData(profile.id).path) else {
                    throw Problem("此目录已初始化，请复制环境配置后再更换浏览器。")
                }
                if lib.profiles[i].browser != profile.browser && lib.assignedBrowsers.contains(profile.id) {
                    throw Problem("切换浏览器前，请先撤销扩展分配。")
                }
                lib.profiles[i] = profile
            } else { lib.profiles.insert(profile,at:0) }
        }
    }
    func forgetLatency(_ id:UUID) { latency[id] = nil }
    func removeNode(_ id: UUID) throws {
        guard checking != id else { throw Problem("请等待节点检测结束。") }
        try update { try $0.removeNode(id) }
        latency[id] = nil
    }

    func checkProxy(_ id:UUID, batchMode:Bool = false) async {
        guard !closing, checking == nil, let node = library.node(id) else { return }
        checking = id
        latency[id] = nil
        notice = nil
        defer {
            checking = nil
            // 失败只留空耗时，不保存代理地址、错误正文或令牌。批量测试结束统一写入，
            // 避免数千个节点每测一次都重写整个索引。
            if !batchMode && !closing && !Task.isCancelled {
                recordHealth([id:ProxySample(milliseconds:latency[id])])
            }
        }
        do {
            guard ready else { throw Problem("找不到内置 Mihomo。") }
            let core = try await CoreProcess.start(binary:binary,root:storage,node:node.plaintext(key()))
            // 将清理置于异步调用之后的两条路径上，确保失败和退出都能回收监听端口。
            do {
                try Task.checkCancellation()
                guard !closing, core.active else { throw Problem("代理检测已停止。") }
                let time = try await ProxyCheck.request(port:core.port)
                try Task.checkCancellation()
                guard core.active else { throw Problem("检测时内核意外退出。") }
                latency[id] = time
                notice = "「\(node.name)」连接成功，HTTP 204 请求耗时 \(time) ms。"
                await core.stop()
            } catch {
                await core.stop()
                throw error
            }
        } catch { if !closing && !batchMode && !Task.isCancelled { self.error = error.localizedDescription } }
    }
    func add(_ nodes: [Candidate]) throws {
        let secret = try key()
        var count = 0
        try update { count = try $0.add(nodes,key:secret) }
        notice = "已添加 \(count) 个节点，跳过 \(nodes.count-count) 个重复项。"
    }
    func ensureUnused(_ dir: URL) throws {
        let lock = dir.appendingPathComponent("SingletonLock")
        // 管理器意外退出后，Chrome 可能仍运行。不要把新的 URL 发送给旧进程或删除其目录。
        if let target = try? FileManager.default.destinationOfSymbolicLink(atPath:lock.path),
           let last = target.split(separator:"-").last, let pid = Int32(last), pid > 0,
           kill(pid,0) == 0 || errno == EPERM {
            throw Problem("数据目录已被占用，请先关闭上次启动的浏览器。")
        }
    }
    func windowPID(_ id:UUID) throws -> pid_t {
        guard states[id] == "运行中", let process = sessions[id]?.browser, process.isRunning else {
            throw Problem("窗口已关闭，请重新选择。")
        }
        return process.processIdentifier
    }
    func synchronizeSize(_ source:UUID, to targets:Set<UUID>) throws -> Int {
        guard !targets.isEmpty, !targets.contains(source) else { throw Problem("请选择不同的源窗口与目标窗口。") }
        return try WindowSizing.copy(source:windowPID(source),targets:targets.map(windowPID))
    }
    func start(_ selection: Profile, inspect: Bool = false, addon:AddonPage? = nil, reportError:Bool = true) async {
        let id = selection.id
        // 任务创建与执行之间数据可能刚更新过；始终以库中最新的绑定启动，不复用旧快照。
        guard !closing, sessions[id] == nil, !maintenance.contains(id), testing != id, let profile = library.profiles.first(where:{ $0.id == id }) else { return }
        let s = Session()
        sessions[id] = s
        states[id] = "启动中"
        do {
            try profile.validate()
            guard let chrome = try resolveBrowser(profile) else { throw Problem("未找到 \(profile.browser.rawValue)，请先安装或更换浏览器。") }
            try profile.checkDeviceSupport(chrome)
            if profile.browser == .isletChromium { try profile.fingerprint.checkCapabilities(of:chrome) }
            let dir = storage.browserData(id)
            try storage.prepare(dir)
            try ensureUnused(dir)
            var matchedRegion:ProxyRegion?
            if let group = library.group(profile.proxy) {
                states[id] = "检测出口"
                let (core,chosen,region) = try await connectGroup(group,pinned:profile.needsRegion,matching:profile) { s.stopping }
                matchedRegion = region
                s.core = core
                initialNodes[id] = chosen
            } else if let bound = profile.proxy {
                guard let node = library.node(bound), ready else { throw Problem("代理或内核缺失，已取消启动。") }
                let raw = try node.plaintext(key())
                s.core = try await CoreProcess.start(binary:binary,root:storage,node:raw)
            }
            guard !closing, !s.stopping, s.core?.active != false else { throw Problem("启动已取消。") }
            var effective = profile
            var exitLocation: ExitArea?
            if profile.needsRegion {
                guard let core = s.core, core.active else { throw Problem("无法通过所选代理匹配地区。") }
                states[id] = "匹配地区"
                var region:ProxyRegion
                if let matchedRegion { region = matchedRegion }
                else { region = try await ProxyRegion.fetch(port:core.port,coordinates:profile.needsCoordinates) }
                guard !closing, !s.stopping, core.active else { throw Problem("地区匹配中断，已取消启动。") }
                // 核验必须发生在打开网页、写入浏览器偏好以及分配扩展之前。
                // 坐标缺失或超出用户选定范围时由启动失败路径回收本次代理进程。
                if let area = profile.exitArea, !area.contains(region.area) {
                    throw Problem("出口位置与设定范围不符，已停止启动。请在代理地区重新核对节点和范围。")
                }
                if profile.useExitLocation == true {
                    guard let area = region.area, area.valid else { throw Problem("出口未返回有效坐标，已取消启动。") }
                    exitLocation = area
                }
                if profile.showCoordinates != true { region.coordinates = nil }
                region.area = nil
                effective = profile.resolved(using:region)
                regions[id] = region
                states[id] = "启动中"
                // 等待服务响应期间外部程序可能已占用目录，再次检查。
                try ensureUnused(dir)
            }
            try ensureUnused(dir)
            let plan = try LaunchPlan(profile:effective,directory:dir,landing:landing,localPort:s.core?.port,inspect:inspect,addon:addon,exitLocation:exitLocation)
            if profile.browser.isGecko {
                let prefs = effective.firefoxPrivacy.preferences(profile:effective,port:s.core?.port)
                try FirefoxPrivacy.prepare(dir,values:prefs)
            }
            // 仅在常规启动时排入商店确认页，检测页或单独管理扩展不会消耗任务。
            let reviews = !inspect && addon == nil ? try pendingReviews(profile) : []
            var arguments = plan.arguments
            let packages = try await managedPackagePaths(profile)
            guard !s.stopping, !closing, s.core?.active != false else { throw Problem("启动已取消。") }
            try ensureUnused(dir)
            if !packages.isEmpty {
                // 让所有开关都在网页地址之前，维持 LaunchPlan 最后一项为首个 URL 的约定。
                // Chrome 以逗号分隔目录，路径在解包时已排除这个分隔符。
                arguments.insert("--load-extension=" + packages.joined(separator:","),at:arguments.count-1)
                if !inspect && addon == nil && !profile.homepage.isEmpty {
                    arguments[arguments.count - 1] = try LaunchPlan.preparedHomepage(profile.homepage)
                }
            }
            if try reconcileExtensions(profile) {
                // Chromium 的后台网络总开关会阻止官方扩展更新。仅已分配的环境恢复此能力。
                arguments.removeAll { $0 == "--disable-background-networking" }
            }
            if !inspect, addon == nil, let links = try startupLinks(profile) {
                LaunchPlan.appendLinks(links,to:&arguments,gecko:profile.browser.isGecko)
            }
            for (_,link) in reviews { arguments += ["-new-tab",link] }
            s.browser.executableURL = chrome
            #if ISLET_TESTS
            // 测试套件反复启动不同签名的临时浏览器，不应向登录钥匙串请求日常使用的密钥。
            // 此参数必须仅在测试编译条件内添加，发布版保留系统加密和授权。
            let testOptions = profile.browser.isGecko ? ["-headless"] :
                ["--headless", "--disable-component-update", "--use-mock-keychain"]
            s.browser.arguments = testOptions + arguments
            #else
            s.browser.arguments = arguments
            #endif
            s.browser.environment = plan.environment
            s.browser.standardOutput = FileHandle.nullDevice
            s.browser.standardError = FileHandle.nullDevice
            s.browser.standardInput = FileHandle.nullDevice
            // 所有状态只由主 actor 修改。回调要核对对象身份，防止旧回调关掉同一 UUID 的新会话。
            s.browser.terminationHandler = { [weak self, weak s] _ in
                Task { @MainActor in
                    guard let self, let s, self.sessions[id] === s, !s.stopping else { return }
                    if s.browser.terminationStatus != 0 { self.error = "浏览器异常退出，请检查环境设置。" }
                    await self.stop(id)
                }
            }
            s.core?.process.terminationHandler = { [weak self, weak s] _ in
                Task { @MainActor in
                    guard let self, let s, self.sessions[id] === s, !s.stopping else { return }
                    self.error = "代理内核意外退出，正在停止对应环境。"
                    await self.stop(id)
                }
            }
            guard s.core?.active != false else { throw Problem("代理在启动前退出，已取消。") }
            try s.browser.run()
            s.launching = false
            states[id] = "运行中"
            if let region = regions[id] {
                // 只显示本次应用的字段，单独开启时区时不把推断的语言说成已生效。
                var matches = [region.country]
                if exitLocation != nil { matches.append("已启用出口定位") }
                if profile.exitArea != nil { matches.append("出口在允许范围内") }
                if profile.autoTimezone == true { matches.append(effective.timezone) }
                if profile.autoLanguage == true { matches.append(effective.language) }
                notice = "「\(profile.name)」已按代理地区启动 · " + matches.joined(separator:" · ")
            }
            try update { lib in
                if let chosen = initialNodes[id], let g = lib.groups.firstIndex(where: { $0.id == profile.proxy }) {
                    lib.proxyGroups?[g].last = chosen
                }
                if let i = lib.profiles.firstIndex(where: { $0.id == id }) { lib.profiles[i].updated = Date()
                    let count = lib.profiles[i].launchCount ?? 0
                    lib.profiles[i].launchCount = count < Int.max ? count + 1 : count
                }
                if !inspect && addon == nil && profile.browser.isGecko, var rules = lib.deployments {
                    for index in rules.indices { rules[index].pending.remove(id) }
                    lib.deployments = rules
                }
            }
        } catch {
            if reportError && !s.stopping && !closing { self.error = error.localizedDescription }
            s.launching = false
            await stop(id)
        }
    }
    func stop(_ id: UUID) async {
        guard let s = sessions[id] else { return }
        if s.launching { s.stopping = true; return }
        if states[id] == "停止中" { return }
        states[id] = "停止中"
        s.stopping = true
        await stopOwned(s.browser)
        await s.core?.stop()
        initialNodes[id] = nil
        regions.removeValue(forKey:id)
        sessions.removeValue(forKey:id)
        states.removeValue(forKey:id)
    }
    func shutdown() async {
        closing = true
        localService.stop()
        batch?.cancelled = true
        cancelKernelTest()
        for id in Array(sessions.keys) { Task { await self.stop(id) } }
        while importingArchive || !sessions.isEmpty || pendingRegionPreviews > 0 || !maintenance.isEmpty || checking != nil || testing != nil { try? await Task.sleep(nanoseconds:50_000_000) }
    }
    func focus(_ id: UUID) {
        guard let session = sessions[id], session.browser.isRunning else { return }
        NSRunningApplication(processIdentifier:session.browser.processIdentifier)?.activate()
    }
    func port(_ id: UUID) -> Int32? { sessions[id]?.core?.port }
}

// 检测只在用户主动点击时运行。独立实例无需占用浏览器会话，也不影响已打开的环境。
// 只允许内置固定目标，主机名和路径都不能由订阅指定。测试版只访问回环模拟服务。
enum ProxyCheck {
    #if ISLET_TESTS
    static let target = "http://islet.invalid/generate_204"
    #else
    static let target = "https://www.gstatic.com/generate_204"
    #endif

    static func request(port:Int32) async throws -> Int {
        try await Task.detached {
            let client = Process(), pipe = Pipe()
            client.executableURL = URL(fileURLWithPath:"/usr/bin/curl")
            // 首参数 -q 禁用用户 curlrc，清空环境和绕过列表，避免读入其他代理或认证配置。
            // 不跟随重定向，标准输出仅包含状态码与耗时，不展示服务器响应正文。
            client.environment = [:]
            client.arguments = ["-q","--silent","--max-time","10","--connect-timeout","6",
                                "--noproxy","","--proxy","http://127.0.0.1:\(port)",
                                "--output","/dev/null","--write-out","%{http_code} %{time_total}",target]
            client.standardInput = FileHandle.nullDevice
            client.standardOutput = pipe
            client.standardError = FileHandle.nullDevice
            try client.run()
            client.waitUntilExit()
            let response = pipe.fileHandleForReading.readDataToEndOfFile()
            let parts = String(decoding:response,as:UTF8.self).split(separator:" ")
            guard client.terminationStatus == 0, parts.count == 2, parts[0] == "204",
                  let seconds = Double(parts[1]) else {
                throw Problem("未收到预期的 HTTP 204 响应。请检查节点设置或检测站点的可达性。")
            }
            return Int((seconds * 1000).rounded())
        }.value
    }
}
