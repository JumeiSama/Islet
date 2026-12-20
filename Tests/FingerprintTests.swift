import Foundation

extension Tests {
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
        let strict = try await chrome(profile,port:1,storage:storage)
        try check(strict.contains("id=\"checkedCount\">13</b>") && strict.contains("id=\"diffCount\">0</b>") &&
                  strict.contains(">读取被阻止</dd>") && strict.contains("全部一致"), "检测页未正确验证 13 项\(summary(strict))")
        profile.fingerprint = Fingerprint(theme:.dark)
        let normal = try await chrome(profile,port:1,storage:storage)
        try check(normal.contains("id=\"checkedCount\">3</b>") && normal.contains("id=\"diffCount\">0</b>") &&
                  normal.contains(">可读取</dd>") && !normal.contains("Islet QA"), "恢复浏览器默认值失败\(summary(normal))")
        let mismatch = try await chrome(profile,port:1,storage:storage,incorrectTheme:true)
        try check(mismatch.contains("请查看标注项") && mismatch.contains("差异 · 期望 light"),
                  "设置与实测不符时未提示\(summary(mismatch))")
        profile.fingerprint.disableWebGL2 = true
        let limited = try await chrome(profile,port:1,storage:storage)
        try check(limited.contains("id=\"checkedCount\">4</b>") &&
                  limited.contains("id=\"diffCount\">0</b>"),"单独禁用 WebGL 2 失败\(summary(limited))")
        print("PASS: Chrome 离线检测 13 项一致、重开恢复设置、反例差异提示及 WebGL 2 开关")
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
        try check(p.experiment == nil && (try p.inspectionURL(page)).fragment == nil,"实验字段清理失败")
        print("PASS: 离线模拟输入、参数隔离、三档白噪声 RMS 与信噪比、重置")
    }

    private static func summary(_ html:String) -> String {
        // 失败只摘取测试页面的对照提示，避免在日志中输出完整网页内容。
        html.split(separator:"\n").filter { $0.contains("diffCount") || $0.contains("差异 ·") }
            .map { String($0.prefix(360)) }.joined(separator:"\n")
    }
}
