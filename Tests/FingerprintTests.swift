import Foundation

extension Tests {
    static func browsingDevices(_ page: URL, _ storage: Storage) throws {
        let input = KernelSettings(gpu:"测试 A / 123",memory:"12.5",noise:.medium)
        var p = Profile(name:"内核",browser:.isletGecko,homepage:"https://example.invalid/a")
        p.kernelSettings = input
        try check(p.activeDevice == KernelSettings(),"历史 QA 设置影响了日常浏览")
        p.browsingDevice = input
        try p.validate()
        try check(try JSONDecoder().decode(Profile.self,from:JSONEncoder().encode(p)) == p,"日常设备未保存")
        let prefs = p.firefoxPrivacy.preferences(profile:p,port:nil)
        try check(prefs["webgl.islet.virtualModel"] as? String == input.gpu &&
                  prefs["dom.islet.memoryMiB"] as? Int == 12800 &&
                  prefs["dom.islet.noiseDBFS"] as? Int == -54,"Gecko 参数丢失")
        try rejects("误用旧内核") { try p.checkDeviceSupport(page) }
        // r2 可以沿用内存、音频与定位。只有自定义型号需要新增的能力标记。
        let contents = storage.root.appendingPathComponent("TestEngine.app/Contents")
        let resources = contents.appendingPathComponent("Resources")
        let executable = contents.appendingPathComponent("MacOS/TestEngine")
        try storage.prepare(resources)
        try Data("1".utf8).write(to:resources.appendingPathComponent("IsletVirtualDevice"))
        try rejects("r2 不能承诺 WebGPU 型号联动") { try p.checkDeviceSupport(executable) }
        var legacy = p
        legacy.browsingDevice.gpu = ""
        try legacy.checkDeviceSupport(executable)
        try Data("1".utf8).write(to:resources.appendingPathComponent("IsletGPUModel"))
        try rejects("r3 未提供设备 ID") { try p.checkDeviceSupport(executable) }
        var glOnly = p
        glOnly.firefoxPrivacy.blockGPU = true
        try glOnly.checkDeviceSupport(executable)
        try Data("1".utf8).write(to:resources.appendingPathComponent("IsletGPUIdentity"))
        try p.checkDeviceSupport(executable)
        let mobile = GPUIdentity("nViDia GeForce RTX-3060 Laptop GPU")
        let desktop = GPUIdentity("RTX 3060")
        try check(mobile.vendor == "nvidia" && mobile.architecture == "ampere" &&
                  mobile.device == "0x2520" && desktop.device == "0x2503" &&
                  desktop.representative && mobile.representative,"未区分桌面和便携版参考 ID")
        let apple = GPUIdentity("Apple M2 Pro")
        try check(apple.vendor == "apple" && apple.architecture == "metal-3" && apple.device.isEmpty,
                  "Apple 型号不应编造 PCI ID")
        for invalid in ["AMD RTX 4090","RTX 4090 other","RX 7900 XTX Pro","绘图 A",""] {
            let unknown = GPUIdentity(invalid)
            try check(unknown.vendor.isEmpty && unknown.architecture.isEmpty && unknown.device.isEmpty,
                      "不明确的型号不应推断设备")
        }
        print("PASS: WebGPU 型号目录、参考 ID、冲突回退、Apple 设备及 r3 兼容")
        for engine in KernelFeed.browsers {
            var example = p
            example.browser = engine
            example.browsingDevice.gpu = "AMD Radeon RX 7900 XTX"
            let metadata = try example.inspectionURL(page).fragment ?? ""
            try check(metadata.contains("gpuVendor=amd") && metadata.contains("gpuArchitecture=rdna-3") &&
                      metadata.contains("gpuDevice=0x744c"),"WebGPU 设备对照缺失")
            example.browsingDevice.gpu = "A + B & 30%"
            let query = try example.inspectionURL(page).fragment ?? ""
            try check(query.contains("renderer=A%20%2B%20B%20%26%2030%25") &&
                      query.contains("gpuModel=A%20%2B%20B%20%26%2030%25"),"图形接口型号编码不一致")
            example.fingerprint.blockWebGPU = true
            example.firefoxPrivacy.blockGPU = true
            try example.validate()
            let blocked = try example.inspectionURL(page).fragment ?? ""
            try check(!blocked.contains("gpuModel=") && !blocked.contains("gpuDevice=") && blocked.contains("renderer="),
                      "禁用 WebGPU 后仍检查型号或使 WebGL 设置失效")
        }
        print("PASS: 双内核 GPU 型号编码、WebGPU 禁用优先及 r2 兼容")
        p.firefoxPrivacy.blockAudio = true
        try rejects("同时关闭音频并设置噪声") { try p.validate() }
        p.firefoxPrivacy.blockAudio = false
        p.browser = .isletChromium
        let plan = try LaunchPlan(profile:p,directory:storage.root,landing:page,localPort:nil)
        try check(plan.arguments.contains("--islet-virtual-gpu=" + input.gpu) &&
                  plan.arguments.contains("--islet-virtual-memory-mib=12800") &&
                  plan.arguments.contains("--islet-offline-noise-dbfs=-54") &&
                  plan.arguments.last == p.homepage,"普通首页启动参数错误")
        p.fingerprint.blockDeviceMemory = true
        try rejects("同时关闭和自定义内存") { try p.validate() }
        p.fingerprint.blockDeviceMemory = false
        p.fingerprint.blocked.insert(.webgl)
        try rejects("同时关闭和自定义 WebGL") { try p.validate() }
        p.browser = .chrome
        let standard = try LaunchPlan(profile:p,directory:storage.root,landing:page,localPort:nil)
        try check(!standard.arguments.contains(where:{$0.hasPrefix("--islet-")}),"第三方浏览器收到专用参数")
        p.browser = .isletGecko
        p.browsingDevice = KernelSettings()
        let reset = p.firefoxPrivacy.preferences(profile:p,port:nil)
        try check(reset["webgl.islet.virtualModel"] as? String == "" &&
                  reset["dom.islet.memoryEnabled"] as? Bool == false &&
                  reset["dom.islet.noiseDBFS"] as? Int == 0 && p.kernelSettings == input,"重置不完整")
        print("PASS: 双内核日常浏览参数、持久化、禁用冲突、QA 隔离及恢复")
    }

    static func fingerprints(_ storage:Storage) async throws {
        // 直接加载 0.2 的 JSON 形状，避免用新版编码器生成一个同名但已包含新字段的样本。
        let old = """
        {"id":"12345678-1234-1234-1234-123456789012","name":"旧版","group":"","browser":"Google Chrome",
         "homepage":"","language":"","timezone":"","size":"","disableWebGL":true}
        """
        var sample = try JSONDecoder().decode(Profile.self,from:Data(old.utf8))
        try check(sample.experiment == nil,"旧环境不应自动启用离线实验")
        try check(sample.fingerprint.blocked == [.webgl], "未沿用旧版 WebGL 设置")
        sample.fingerprint.blocked.remove(.webgl)
        try check(sample.disableWebGL == false && sample.fingerprint.blocked.isEmpty, "无法关闭旧开关")

        let page = URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/inspect.html")
        // 两种内核共用定位开关的界面，但必须各自记住选择。Chromium 只拒绝新弹窗，
        // 其检测片段不能让用户误以为网页定位或 WebRTC 入口已经消失。
        sample.rejectLocationRequests = true
        let policy = try sample.inspectionURL(page).fragment
        try check(policy == "promptPolicy=deny" && sample.fingerprint.arguments(proxied:false).contains("--deny-permission-prompts"),
                  "拒绝权限弹窗未生效或被误报为关闭定位接口")
        sample.browser = .firefox
        try check(!sample.rejectLocationRequests,"Chromium 弹窗策略串入 Gecko")
        sample.rejectLocationRequests = true
        sample.browser = .chrome
        try check(sample.rejectLocationRequests,"切换内核丢失弹窗策略")
        sample.rejectLocationRequests = false
        try check(try sample.inspectionURL(page).fragment == nil && sample.firefoxPrivacy.blockLocation == true,
                  "关闭 Chromium 弹窗策略影响了 Gecko 定位设置")

        // 严格模式会一次关闭全部入口，无法发现两个开关绑定反了。单独核对每个开关，
        // 尤其是投屏必须同时覆盖演示和远程播放，两者在检测页合计为一项。
        let switches: [(Protection,String)] = [(.casting,"Presentation,RemotePlayback"),
            (.audioOutput,"AudioOutputDevices"),(.eyeDropper,"EyeDropperAPI"),(.sharing,"WebShare")]
        for (option, features) in switches {
            var single = Profile(browser:.chrome)
            single.fingerprint = Fingerprint(blocked:[option])
            try check(try single.inspectionURL(page).fragment == "\(option.rawValue)=off" &&
                      single.fingerprint.arguments(proxied:false) == ["--disable-blink-features=\(features)"],
                      "单项开关与检测目标不匹配：\(option.rawValue)")
        }
        try browsingDevices(page, storage)
        if let binary = Browser.isletChromium.binary, Profile.supportsGPUIdentity(binary) {
            var web = Profile(name:"日常浏览读数",browser:.isletChromium,proxy:UUID())
            web.browsingDevice = KernelSettings(gpu:"NVIDIA GeForce RTX 4090",memory:"12.5",noise:.medium)
            let result = try await chrome(web,port:1,storage:storage)
            try check(result.contains("id=\"checkedCount\">7</b>") &&
                      result.range(of:#"id="diffCount"[^>]*>0</b>"#,options:.regularExpression) != nil &&
                      result.contains(#"id="renderer">NVIDIA GeForce RTX 4090</dd>"#) &&
                      result.contains(#"id="gpuVendor">nvidia</dd>"#) &&
                      result.contains(#"id="gpuArchitecture">lovelace</dd>"#) &&
                      result.contains(#"id="gpuDevice">0x2684</dd>"#) &&
                      result.contains(#"id="gpuModel">NVIDIA GeForce RTX 4090</dd>"#) && result.contains("12.5 GiB"),
                      "管理器启动后 WebGL、WebGPU、内存或离线音频检测未通过")
            print("PASS: Chromium 管理器启动后 GPU 型号在 WebGL 与 WebGPU 一致，内存和离线音频符合配置")
        }
        try await offlineExperiment(page, storage)
        var profile = Profile(name:"测试",homepage:"https://example.invalid/#keep",language:"fr-FR",timezone:"Europe/Paris")
        let ua = "Islet QA/0.3 +test & #local% /?="
        profile.fingerprint = Fingerprint(scale:"1.5",theme:.light,userAgent:ua,blocked:Protection.strict)
        let roundTrip = try JSONDecoder().decode(Profile.self,from:JSONEncoder().encode(profile))
        try check(profile == roundTrip && roundTrip.fingerprint.blocked == Protection.strict,"无法保存指纹参数")
        let plan = try LaunchPlan(profile:profile,directory:storage.root,landing:page,localPort:nil)
        try check(plan.arguments.last == profile.homepage,"外部首页收到本地对照参数")
        try check(plan.arguments.filter { $0.hasPrefix("--disable-blink-features=") }.count == 1, "Blink 参数重复")
        let once = try LaunchPlan(profile:profile,directory:storage.root,landing:page,localPort:nil,inspect:true)
        try check(once.arguments.last?.hasPrefix("file:") == true && once.arguments.last?.contains("%2Btest%20%26%20%23") == true,
                  "本地检测地址编码错误")
        try rejects("把预期值发送到远程地址") {
            _ = try profile.inspectionURL(URL(string:"https://example.invalid/")!)
        }
        for invalid in ["A\nX-Test: 1","A\0B","中文",String(repeating:"x",count:513)] {
            var bad = profile
            bad.fingerprint.userAgent = invalid
            try rejects("非法 UA") { try bad.validate() }
        }
        var bad = profile
        bad.fingerprint.scale = "-1"
        try rejects("非法缩放值") { try bad.validate() }
        for choice in [Protection.basic, Protection.strict, []] {
            let args = Fingerprint(blocked:choice).arguments(proxied:true)
            try check(args.filter { $0.contains("webrtc-ip-handling-policy") }.count == 1, "代理 WebRTC 保护缺失或重复")
        }
        print("PASS: 旧环境兼容、参数持久化、User-Agent 和首页边界")

        // 用真实内核加载随包页面，检验网页可观察值。沿用同一数据目录再次启动，
        // 验证旧开关不会残留。临时代理指向本机关闭端口，检测页不依赖外网。
        profile.homepage = ""
        profile.proxy = UUID()
        for engine in [Browser.chrome,.isletChromium] where engine == .chrome || engine.binary != nil {
            var test = profile
            test.browser = engine
            if engine != .chrome { test.id = UUID() }
            let strict = try await chrome(test,port:1,storage:storage)
            try check(strict.contains("id=\"checkedCount\">17</b>") && strict.contains("id=\"diffCount\">0</b>") &&
                      strict.contains(">读取被阻止</dd>") && strict.contains("id=\"summaryNote\">全部一致"),
                      "\(engine.rawValue) 检测页未正确验证 17 项\(summary(strict))")
            try checkDeviceRows(strict,blocked:true,browser:engine)
            test.fingerprint = Fingerprint(theme:.dark)
            let normal = try await chrome(test,port:1,storage:storage)
            try check(normal.contains("id=\"checkedCount\">3</b>") && normal.contains("id=\"diffCount\">0</b>") &&
                      normal.contains(">可读取</dd>") && !normal.contains("Islet QA"), "恢复浏览器默认值失败\(summary(normal))")
            try checkDeviceRows(normal,blocked:false,browser:engine)
            print("PASS: \(engine.rawValue) 离线检测 17 项一致、权限策略提示、重开恢复设备入口")
        }
        profile.fingerprint = Fingerprint(theme:.dark)
        let mismatch = try await chrome(profile,port:1,storage:storage,incorrectTheme:true)
        try check(mismatch.contains("请查看标注项") && mismatch.contains("差异 · 期望 light"),
                  "设置与实测不符时未提示\(summary(mismatch))")
        profile.fingerprint.disableWebGL2 = true
        let limited = try await chrome(profile,port:1,storage:storage)
        try check(limited.contains("id=\"checkedCount\">4</b>") &&
                  limited.contains("id=\"diffCount\">0</b>"),"单独禁用 WebGL 2 失败\(summary(limited))")
        print("PASS: Chrome 反例差异提示及 WebGL 2 开关")
    }

    private static func checkDeviceRows(_ html:String, blocked:Bool, browser:Browser) throws {
        // 关闭开关后 URL 不再带设备期望值，差异数为零也可能是旧限制残留。
        // 逐行核对真实 DOM，拒绝将“无法确认”或脚本源码里出现的提示文字当作成功。
        for id in ["casting","audioOutput","eyeDropper","sharing","geo","enumeration","secure"] {
            let off = blocked && !["geo","enumeration","secure"].contains(id)
            let state = off ? "unavailable" : "available"
            try check(html.contains("id=\"\(id)\" class=\"\(state)\""),
                      "\(browser.rawValue) \(id) 应为 \(state)\(summary(html))")
        }
        guard let start = html.range(of:"id=\"policyNote\">"),
              let end = html.range(of:"</p>",range:start.upperBound..<html.endIndex) else {
            throw Problem("缺少权限与网络策略说明")
        }
        let note = html[start.upperBound..<end.lowerBound]
        try check(note.contains("已配置拒绝新权限弹窗") == blocked && note.contains("本页未验证网络流量") &&
                  html.contains("id=\"languageCheck\" data-state=\"same\">一致"),
                  "\(browser.rawValue) 权限、代理策略或首选语言诊断不正确")
    }

    private static func offlineExperiment(_ page:URL, _ storage:Storage) async throws {
        var p = Profile(name:"离线实验",homepage:"https://example.invalid/#keep")
        let original = p
        let label = "样例 <GPU> + & #1"
        p.offlineExperiment = OfflineExperiment(gpu:label,memory:"16.5",noise:.medium)
        let encoded = try JSONEncoder().encode(p)
        try check(try JSONDecoder().decode(Profile.self,from:encoded) == p,"离线设置保存失败")
        let fragment = try p.inspectionURL(page).fragment ?? ""
        try check(fragment.contains("labGPU=") && fragment.contains("%26") && fragment.contains("labGiB=16.5") &&
                  fragment.contains("labNoise=-54"),"实验参数转义失败")
        // 外部首页的参数、环境变量及 Gecko 偏好与不启用实验时保持完全相同。
        for engine in [Browser.chrome,.isletGecko] {
            var plain = original
            plain.browser = engine
            p.browser = engine
            let a = try LaunchPlan(profile:plain,directory:storage.root,landing:page,localPort:nil)
            let b = try LaunchPlan(profile:p,directory:storage.root,landing:page,localPort:nil)
            try check(a.arguments == b.arguments && a.environment == b.environment,"外部启动收到实验参数")
            let base = plain.firefoxPrivacy.preferences(profile:plain,port:nil)
            let current = p.firefoxPrivacy.preferences(profile:p,port:nil)
            try check(NSDictionary(dictionary:base).isEqual(to:current),"模拟值不应写入 Gecko 偏好")
        }
        for input in ["0","0.24","1024.1","NaN","1e2","16&cpu=2","0.251"] {
            try rejects("非法容量") { try OfflineExperiment(memory:input).validate() }
        }
        try rejects("非法型号") { try OfflineExperiment(gpu:"GPU\nA").validate() }
        try OfflineExperiment(memory:"0.25").validate()
        try OfflineExperiment(memory:"1024").validate()

        p.browser = .chrome
        p.homepage = ""
        p.proxy = UUID()
        // 三档独立做数值断言。48000 个均匀随机样本的 RMS 存在抽样波动，
        // 允许 0.3 dB 的测量偏差，同时核对来自两条声道的信噪比。
        for level in OfflineExperiment.Noise.allCases where level != .off {
            p.offlineExperiment.noise = level
            let html = try await chrome(p,port:1,storage:storage)
            func measured(_ id:String) -> Double {
                let marker = "id=\"\(id)\">"
                guard let range = html.range(of:marker) else { return .nan }
                return Double(html[range.upperBound...].prefix(while:{ $0 != " " })) ?? .nan
            }
            let target = Double(level.rawValue)
            try check(html.contains("样例 &lt;GPU&gt; + &amp; #1") && html.contains("16.5 GiB</dd>") &&
                      html.contains("id=\"checkedCount\">0</b>"),"模拟输入污染了实测值或未正确转义")
            try check(abs(measured("labLevel") - target) < 0.3 &&
                      abs(measured("labSNR") - (-15.05 - target)) < 0.3,
                      "离线音频实测超出容差，目标 \(level.rawValue) dBFS")
        }
        p.offlineExperiment = OfflineExperiment()
        // 重置只移除实验字段，代理绑定仍需在检测页保留 UDP 策略提示。解绑后才无任何参数。
        try check(p.experiment == nil && (try p.inspectionURL(page)).fragment == "udpPolicy=restricted","重置后实验参数残留或代理提示丢失")
        p.proxy = nil
        try check(try p.inspectionURL(page).fragment == nil,"解绑后检测参数残留")
        print("PASS: 离线模拟输入、参数隔离、三档白噪声 RMS 与信噪比、重置")
    }

    private static func summary(_ html:String) -> String {
        // 失败只摘取测试页面的对照提示，避免在日志中输出完整网页内容。
        html.split(separator:"\n").filter { $0.contains("diffCount") || $0.contains("差异 ·") }
            .map { String($0.prefix(360)) }.joined(separator:"\n")
    }
}
