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
        // 临时目录保存着内核运行时文件。即使调用方已取消，也必须等到它不再使用目录。
        await stopOwned(process)
        if !process.isRunning { try? FileManager.default.removeItem(at:directory) }
    }
}

// Chromium 在 macOS 上把 SIGINT 交给 AttemptExit，把 SIGTERM 当作会话结束。
// 仅给已确认包含调度修复的内核使用常规退出，旧版的会话结束路径仍可快速落盘。
// 不对 Gecko、Mihomo 或外部浏览器假定 IsletChromium 的版本及信号语义。
struct StopPolicy {
    let signal: Int32
    let grace: Duration
    let mayForce: Bool

    static let auxiliary = StopPolicy(signal: SIGTERM, grace: .seconds(4), mayForce: true)
    static let legacyChromium = StopPolicy(signal: SIGTERM, grace: .seconds(16), mayForce: false)
    static let chromium = StopPolicy(signal: SIGINT, grace: .seconds(32), mayForce: false)
}

enum StopResult: Equatable {
    case clean, abnormal(Int32), forced, pending
}

@MainActor
@discardableResult
func stopOwned(_ process: Process, policy: StopPolicy = .auxiliary) async -> StopResult {
    // 取消中的 Task.sleep 会立刻抛错。清理独立运行，避免批量停止被取消时把
    // 数秒写回窗口压成一次空循环。使用单调时钟，系统校时不应缩短关闭预算。
    await Task { @MainActor in
        func wait(_ duration: Duration) async {
            let deadline = ContinuousClock.now + duration
            while process.isRunning && ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
        guard process.isRunning else {
            // 未成功 run 的辅助进程不能查询 terminationStatus。已启动进程可能正好
            // 在切换 Task 时退出，仍须验证最终状态，不能把这段竞态当作正常结束。
            guard process.processIdentifier > 0 else { return .clean }
            return process.terminationReason == .exit && process.terminationStatus == 0
                ? .clean : .abnormal(process.terminationStatus)
        }
        let pid = process.processIdentifier
        guard pid > 0 else { return .pending }
        // 只向持有的主进程发信号。进程组广播会抢先结束网络服务，破坏 Cookie 写回。
        guard kill(pid, policy.signal) == 0 || errno == ESRCH else { return .pending }
        await wait(policy.grace)
        if process.isRunning {
            // Chromium 自己有退出看门狗，且用户可能正在处理网页的离开确认。
            // 不在 4 秒时抢先杀掉主进程。保留会话，允许完成确认或稍后再试。
            guard policy.mayForce, process.processIdentifier == pid else { return .pending }
            let forced = kill(pid, SIGKILL) == 0
            await wait(.seconds(1))
            if process.isRunning { return .pending }
            if forced { return .forced }
        }
        // Gecko 在收到本次请求的 SIGTERM 时通常由该信号结束。Chromium 必须
        // 主动返回 0，不能把看门狗重新触发的信号或错误码算成写回成功。
        if policy.mayForce && process.terminationReason == .uncaughtSignal &&
            process.terminationStatus == policy.signal { return .clean }
        return process.terminationReason == .exit && process.terminationStatus == 0
            ? .clean : .abnormal(process.terminationStatus)
    }.value
}

@MainActor
final class Session {
    let browser = Process()
    var core: CoreProcess?
    var stopping = false
    var launching = true
    var launched = false
    var isletChromium = false
    var browserGroup: Int32 = 0
    var awaitingHelpers = false
    var helpersRunning: Bool {
        helpers.contains(where: ISChromiumChildRunning) || ISChromiumGroupBusy(browserGroup)
    }
    var helpers = [ISBrowserChild]()
    var policy = StopPolicy.auxiliary
    var stopTask: Task<Bool, Never>?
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
    func testBrowser(_ id: UUID) -> Process? { sessions[id]?.browser }
    func testCoreActive(_ id: UUID) -> Bool { sessions[id]?.core?.active == true }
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
            s.isletChromium = profile.browser == .isletChromium
            let orderly = s.isletChromium && Profile.supportsShutdownQoS(chrome)
            if s.isletChromium && !orderly {
                // 保持旧版及固定版本可用。只在系统背景队列实测迟滞时，防止
                // 后台页面收不到关闭通知。探针不能让主线程等待，也不改变系统浏览器。
                let stalled = await Task.detached { ISChromiumBackgroundStalled() }.value
                if stalled { arguments.insert("--disable-renderer-backgrounding", at: arguments.count - 1) }
            }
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
            // 在启动时按环境实际解析的程序冻结策略。运行中切换全局版本或锁定
            // 历史版本时，关闭旧会话不能误用新内核的处理方式。
            if !profile.browser.isGecko {
                s.policy = orderly ? .chromium : .legacyChromium
            }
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
            s.launched = true
            if s.isletChromium, getpgid(s.browser.processIdentifier) == s.browser.processIdentifier {
                s.browserGroup = s.browser.processIdentifier
            }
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
    private func prepareChromiumStop(_ s: Session) async -> Bool {
        guard s.isletChromium, s.browser.isRunning else { return true }
        let pid = s.browser.processIdentifier
        // Chromium 尚未接管信号时按默认动作直接终止，会绕过正常的资料写回。
        // 即使长时间未就绪，也只能报告等待，不能在截止时向未就绪的进程发信号。
        let deadline = ContinuousClock.now + .seconds(10)
        while s.browser.isRunning && !ISChromiumHandlesStop(pid, s.policy.signal) {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(25))
        }
        guard s.browser.isRunning else { return true }
        var children = [ISBrowserChild](repeating: ISBrowserChild(), count: 512)
        let count = ISChromiumChildren(pid, &children, Int32(children.count))
        s.helpers = Array(children.prefix(Int(count)))
        return true
    }

    @discardableResult
    func stop(_ id: UUID) async -> Bool {
        guard let s = sessions[id] else { return true }
        // 单个停止、批量停止、进程回调和退出管理器可以重叠。共用同一项任务，
        // 确保只发一次信号，所有调用方都能等到浏览器和代理完成清理。
        if let existing = s.stopTask { return await existing.value }
        if s.awaitingHelpers && s.helpersRunning { return false }
        s.stopping = true
        states[id] = "停止中"
        let job = Task { @MainActor [self, s] in
            defer { s.stopTask = nil }
            // 启动过程中的网络检查可能还持有即将交给会话的代理。start 会在
            // 每个挂起点后检查 stopping，并在进入失败清理前把 launching 清零。
            while s.launching { try? await Task.sleep(for: .milliseconds(25)) }
            let name = library.profiles.first(where: { $0.id == id })?.name ?? "浏览器"
            let canStop = await prepareChromiumStop(s)
            let result: StopResult
            if !s.launched {
                result = .clean
            } else if !canStop && s.browser.isRunning {
                result = .pending
            } else if s.browser.isRunning {
                result = await stopOwned(s.browser, policy: s.policy)
            } else {
                result = s.browser.terminationReason == .exit && s.browser.terminationStatus == 0
                    ? .clean : .abnormal(s.browser.terminationStatus)
            }
            if s.browser.isRunning {
                // 停止失败时仍有浏览器在用资料目录和端口。不能提前解绑代理、
                // 允许备份或释放环境锁。恢复回调，让之后的窗口退出仍能被回收。
                s.stopping = false
                states[id] = "运行中"
                error = canStop ? "「\(name)」仍在运行，请检查浏览器中的离开确认或保存提示后重试。"
                                : "「\(name)」尚未准备好接收退出请求，已保留环境，请稍后重试。"
                return false
            }
            // 正常退出后还有极短的进程回收窗口。Helper 仍存活时不允许立即重启、
            // 维护或备份。若等待较长，保留锁并在最后一个 Helper 退出后自动完成。
            let deadline = ContinuousClock.now + .seconds(4)
            while s.helpersRunning && ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
            if s.helpersRunning {
                states[id] = "等待回收"
                error = "「\(name)」的辅助进程尚未退出，已保留环境锁和代理。"
                guard !s.awaitingHelpers else { return false }
                s.awaitingHelpers = true
                Task { @MainActor [weak self, weak s] in
                    while let s, self?.sessions[id] === s {
                        if !s.helpersRunning {
                            s.awaitingHelpers = false
                            await self?.stop(id)
                            return
                        }
                        try? await Task.sleep(for: .milliseconds(500))
                    }
                }
                return false
            }
            await s.core?.stop()
            if s.core?.process.isRunning == true {
                s.stopping = false
                states[id] = "等待回收"
                error = "「\(name)」的代理仍在退出，已保留环境锁。"
                return false
            }
            initialNodes[id] = nil
            regions.removeValue(forKey:id)
            sessions.removeValue(forKey:id)
            states.removeValue(forKey:id)
            if result != .clean {
                error = "「\(name)」未正常退出，最近的 Cookie 或网站数据可能未保存。请重开环境核对。"
                return false
            }
            return true
        }
        s.stopTask = job
        return await job.value
    }

    @discardableResult
    func shutdown() async -> Bool {
        closing = true
        batch?.cancelled = true
        cancelKernelTest()
        // 各环境独立、并行等待。若网页尚未允许退出，取消本次管理器退出，
        // 继续保护该会话。此时不能在 sessions 非空时无限循环或谎报清理完成。
        let stops = sessions.keys.map { id in Task { await self.stop(id) } }
        var success = true
        for job in stops where !(await job.value) { success = false }
        guard success, sessions.isEmpty else { closing = false; return false }
        localService.stop()
        await Task { @MainActor in
            while importingArchive || pendingRegionPreviews > 0 || !maintenance.isEmpty || checking != nil || testing != nil {
                try? await Task.sleep(for: .milliseconds(50))
            }
        }.value
        return true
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
