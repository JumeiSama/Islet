import Foundation
import Darwin

// 日常浏览和独立 QA 复用格式及输入校验。两份数据在 Profile 中分别保存，
// 旧环境不自动启用，避免把测试用的字符串意外发送到普通页面。
struct KernelSettings: Codable, Equatable {
    var gpu = ""
    var memory = ""
    var noise = OfflineExperiment.Noise.off

    var normalized: Self { Self(gpu:gpu.trimmed, memory:memory.trimmed, noise:noise) }

    func validatedMiB() throws -> Int {
        guard gpu.utf8.count <= 240, gpu.rangeOfCharacter(from:.controlCharacters) == nil,
              gpu.rangeOfCharacter(from:.newlines) == nil else {
            throw Problem("GPU 型号最多 240 个 UTF-8 字节，不能包含换行或控制字符。")
        }
        if memory.isEmpty { return 0 }
        // 内核以整数 MiB 接收容量。精确到 1/1024 GiB，不能悄悄舍入用户输入。
        guard memory.range(of:#"^[0-9]{1,4}(\.[0-9]{1,10})?$"#,options:.regularExpression) != nil,
              let gib = Double(memory), (0.25...1024).contains(gib),
              let mib = Int(exactly:gib * 1024) else {
            throw Problem("内存请填 0.25 至 1024 GiB，须能换算为整数 MiB，例如 12.5。")
        }
        return mib
    }
}

struct KernelReadings: Decodable, Equatable {
    let renderers: [String]
    let memory: Double?
    let silent: [Double?]
    let signal: [Double?]

    func matches(_ settings:KernelSettings) throws -> Bool {
        let mib = try settings.validatedMiB()
        let expected = settings.gpu.isEmpty ? "default" : "Islet QA / " + settings.gpu
        guard renderers == [expected,expected], memory == (mib == 0 ? nil : Double(mib)/1024),
              silent.count == 2, signal.count == 2 else { return false }
        return (silent + signal).allSatisfy { level in
            if settings.noise == .off { return level == nil }
            guard let level else { return false }
            return abs(level - Double(settings.noise.rawValue)) <= 0.25
        }
    }
    var gpuText: String { renderers.first == "default" ? "默认" : (renderers.first ?? "未验证") }
    var memoryText: String {
        memory.map { "\($0.formatted(.number.precision(.fractionLength(0...10)))) GiB" } ?? "未提供"
    }
    var noiseText: String {
        guard silent.count == 2, let left = silent[0], let right = silent[1] else { return "关闭" }
        return String(format:"%.2f / %.2f dBFS",left,right)
    }
}

@MainActor
enum KernelQA {
    // 只接受随包约定位置，不允许从环境配置、代理或订阅指定可执行文件及测试脚本。
    #if ISLET_TESTS || ISLET_RENDER
    static let root = URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("dist")
    static let fixture = root.deletingLastPathComponent().appendingPathComponent("Kernel/QA/IsletDeviceTest.html")
    #else
    static let root = Bundle.main.bundleURL.deletingLastPathComponent()
    static let fixture = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/IsletDeviceTest.html")
    #endif
    // 两个 Gecko 的可执行文件同名。内置版给独立 QA 应用单独的包路径，
    // 不改变其内部文件或签名，常规环境也不会把它识别成日常浏览器。
    static let binary = Browser.embeddedHelpers?.appendingPathComponent("IsletGeckoQA.app/Contents/MacOS/firefox")
        ?? root.appendingPathComponent("Gecko-QA/IsletGecko.app/Contents/MacOS/firefox")
    static var available: Bool {
        FileManager.default.isExecutableFile(atPath:binary.path) &&
        FileManager.default.isReadableFile(atPath:fixture.path)
    }
    private struct Receipt: Decodable {
        let frame: Bool
        let values: KernelReadings
    }

    static func measure(_ input:KernelSettings) async throws -> KernelReadings {
        let settings = input.normalized
        let mib = try settings.validatedMiB()
        guard available else { throw Problem("未找到 QA 内核，请重新安装双内核版。使用 ZIP 时需保留同级的 Gecko-QA 文件夹。") }
        try Task.checkCancellation()
        let files = FileManager.default
        let dir = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("IsletQA-\(UUID())")
        try files.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? files.removeItem(at:dir) }
        let profile = dir.appendingPathComponent("profile")
        try files.createDirectory(at:profile,withIntermediateDirectories:false)
        let page = dir.appendingPathComponent("IsletDeviceTest.html")
        try files.copyItem(at:fixture,to:page)
        // 仅开一个不监听的本机端口，避免借用用户配置的代理或回退到直连。
        let fd = socket(AF_INET,SOCK_STREAM,0)
        guard fd >= 0 else { throw Problem("无法创建本机测试端口。") }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        var size = socklen_t(addr.sin_len)
        let reserved = withUnsafeMutablePointer(to:&addr) { pointer in
            pointer.withMemoryRebound(to:sockaddr.self,capacity:1) {
                Darwin.bind(fd,$0,size) == 0 && getsockname(fd,$0,&size) == 0
            }
        }
        guard reserved else { throw Problem("本机测试端口分配失败。") }
        let port = Int(UInt16(bigEndian:addr.sin_port))
        var prefs: [String:Any] = [
            "islet.qa.fixture":page.absoluteString, "islet.qa.gpu":settings.gpu,
            "islet.qa.memory_mib":mib, "islet.qa.noise_dbfs":settings.noise.rawValue,
            "browser.dom.window.dump.enabled":true, "browser.aboutwelcome.enabled":false,
            "browser.shell.checkDefaultBrowser":false, "browser.startup.homepage_override.mstone":"ignore",
            "datareporting.policy.dataSubmissionEnabled":false, "network.proxy.type":1,
            "network.proxy.no_proxies_on":"", "network.proxy.failover_direct":false,
            "network.http.http3.enable":false, "network.captive-portal-service.enabled":false,
            "network.connectivity-service.enabled":false, "network.proxy.socks_remote_dns":true,
            "network.dns.disablePrefetch":true, "network.prefetch-next":false, "network.trr.mode":5
        ]
        for kind in ["http","ssl","socks"] {
            prefs["network.proxy."+kind] = "127.0.0.1"
            prefs["network.proxy."+kind+"_port"] = port
        }
        try FirefoxPrivacy.prepare(profile,values:prefs)
        let token = "#islet-\(UUID())"
        let process = Process()
        process.executableURL = binary
        process.arguments = ["-headless","-no-remote","-profile",profile.path,page.absoluteString+token]
        process.currentDirectoryURL = dir
        process.environment = ["HOME":dir.path,"TMPDIR":dir.path,"PATH":"/usr/bin:/bin"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        // 回执从当前子进程的管道读取。不绑定 HTTP 监听，不把 GPU 名称写进命令行。
        let pipe = Pipe()
        let reader = pipe.fileHandleForReading
        let fdOut = reader.fileDescriptor
        guard fcntl(fdOut,F_SETFL,O_NONBLOCK) != -1 else { throw Problem("无法初始化内核回执。") }
        process.standardOutput = pipe
        try process.run()
        let result: Result<KernelReadings, Error>
        do {
            result = .success(try await receive(process,fd:fdOut,token:token,settings:settings))
        } catch { result = .failure(error) }
        // 取消任务后也需要先等待 QA 子进程退出，避免遗留进程或在读写期间删除目录。
        await stopOwned(process)
        return try result.get()
    }

    private static func receive(_ process:Process,fd:Int32,token:String,settings:KernelSettings) async throws -> KernelReadings {
        var bytes = [UInt8](repeating:0,count:8192)
        var pending = Data()
        var top: KernelReadings?
        let deadline = ContinuousClock.now + .seconds(60)
        let prefix = token + " "
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            let count = read(fd,&bytes,bytes.count)
            if count > 0 {
                pending.append(contentsOf:bytes.prefix(count))
                guard pending.count <= 65536 else { throw Problem("内核回执超出限制。") }
                while let newline = pending.firstIndex(of:10) {
                    let line = String(decoding:pending[..<newline],as:UTF8.self)
                    pending.removeSubrange(...newline)
                    guard line.hasPrefix(prefix) else { continue }
                    guard let json = line.dropFirst(prefix.count).removingPercentEncoding,
                          let item = try? JSONDecoder().decode(Receipt.self,from:Data(json.utf8)) else {
                        throw Problem("内核未返回完整的图形与音频数据。")
                    }
                    if item.frame {
                        guard let top, try item.values.matches(KernelSettings()) else {
                            throw Problem("子框架隔离检查未通过。")
                        }
                        return top
                    }
                    guard top == nil, try item.values.matches(settings) else {
                        throw Problem("实测结果与指定的 GPU、内存或音频参数不一致。")
                    }
                    top = item.values
                }
            } else {
                let code = errno
                guard process.isRunning, count < 0, code == EAGAIN || code == EINTR else {
                    throw Problem("QA 内核已退出，未收到完整结果。")
                }
                try await Task.sleep(for:.milliseconds(80))
            }
        }
        throw Problem("内核测试超过 60 秒，已停止。")
    }
}
