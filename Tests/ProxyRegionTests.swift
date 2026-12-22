import Foundation

extension Tests {
    static func regionTests() throws {
        let point = ExitArea(lat10:355,lon10:-1223)
        let dir = FileManager.default.temporaryDirectory
        for browser in KernelFeed.browsers {
            var p = Profile(name:"地区",browser:browser,proxy:UUID(),homepage:"https://example.invalid/")
            p.useExitLocation = true
            try p.validate()
            let resolved = p.resolved(using:ProxyRegion(country:"US",timezone:"America/Los_Angeles",language:"en-US",area:point))
            let plan = try LaunchPlan(profile:resolved,directory:dir,landing:dir,localPort:9090,exitLocation:point)
            try check(plan.environment["ISLET_COARSE_LOCATION"] == "355,-1223" &&
                      !plan.arguments.joined().contains("355,-1223") && !resolved.needsRegion,"坐标传递或清理异常")
            p.rejectLocationRequests = true
            try rejects("禁止定位时仍设置出口坐标") { try p.validate() }
            p.rejectLocationRequests = false
            p.proxy = nil
            try rejects("没有代理也启用出口定位") { try p.validate() }
        }
        print("PASS: 双内核出口定位的授权冲突、无代理拒绝和环境隔离")
        // 不启动 curl。模拟 --write-out 在正文末尾追加状态码的实际输出，
        // 让离线测试和 fetch 走同一个解析入口。
        func output(_ body: String, _ status: String = "200") -> Data {
            Data((body + status).utf8)
        }
        func body(_ country: String, _ zone: String) -> String {
            """
            {"success":true,"country_code":"\(country)","timezone":{"id":"\(zone)"}}
            """
        }
        // 这里还需检查错误类型与脱敏，避免裸露的解码异常也被当作成功拒绝。
        func fails(_ label: String, _ run: () throws -> Void) throws {
            do {
                try run()
            } catch let error as Problem {
                let message = error.localizedDescription
                try check(!message.isEmpty && !message.contains("private-marker") && !message.contains("192.0.2.1"),
                          "地区查询错误未脱敏或缺少说明")
                return
            }
            throw Problem("地区查询本应拒绝：\(label)")
        }

        // 相同国家可能跨时区，不能根据语言反推时区。也覆盖多段时区、三字母语言及多语言地区。
        for (code, zone, tag) in [
            ("JP", "Asia/Tokyo", "ja-JP"), ("HK", "Asia/Hong_Kong", "zh-HK"),
            ("TW", "Asia/Taipei", "zh-TW"), ("SG", "Asia/Singapore", "en-SG"),
            ("GB", "Europe/London", "en-GB"), ("BR", "America/Sao_Paulo", "pt-BR"),
            ("US", "America/New_York", "en-US"), ("US", "America/Los_Angeles", "en-US"),
            ("AR", "America/Argentina/Buenos_Aires", "es-AR"), ("PH", "Asia/Manila", "fil-PH")
        ] {
            let result = try ProxyRegion.parse(output(body(code, zone) + "\r\n"))
            try check(result.country == code && result.timezone == zone && result.language == tag,
                      "地区解析或语言推断错误：\(code)")
            try check(ProxyRegion.isSupportedLanguage(tag), "自动推断的语言无法通过校验")
        }
        let extra = """
        {"success":true,"country_code":"CN","timezone":{"id":"Asia/Shanghai","offset":0},
         "language":"private-marker","ip":"192.0.2.1"}
        """
        let region = try ProxyRegion.parse(output(extra))
        try check(region.language == "zh-CN" && region.timezone == "Asia/Shanghai", "额外字段干扰地区推断")
        for tag in ["", "en", "en-us", "en_US", "en-ZZ", "ja-US", "zh-HK", "en-US,fr", "ja-JP\n", "--lang=en-US"] {
            try check(!ProxyRegion.isSupportedLanguage(tag), "接受了允许列表之外的语言")
        }

        let valid = body("JP", "Asia/Tokyo")
        for status in ["", "00", "000", "204", "301", "302", "307", "407", "429", "500"] {
            try fails("缺失或非 200 状态码") { _ = try ProxyRegion.parse(output(valid, status)) }
        }
        for invalid in [
            "", "[]", "null", "<html>private-marker</html>", valid + "private-marker",
            #"{"success":false,"country_code":"JP","timezone":{"id":"Asia/Tokyo"},"message":"private-marker 192.0.2.1"}"#,
            #"{"country_code":"JP","timezone":{"id":"Asia/Tokyo"}}"#,
            #"{"success":1,"country_code":"JP","timezone":{"id":"Asia/Tokyo"}}"#,
            #"{"success":true,"country_code":123,"timezone":{"id":"Asia/Tokyo"}}"#,
            #"{"success":true,"country_code":"JP","timezone":"Asia/Tokyo"}"#,
            #"{"success":true,"country_code":"JP","timezone":{"id":null}}"#
        ] {
            try fails("无效正文或业务失败") { _ = try ProxyRegion.parse(output(invalid)) }
        }
        for code in ["", "jp", "JP ", "JPN", "ZZ", "EU", "00", "HK", "private-marker"] {
            try fails("非法国家代码") { _ = try ProxyRegion.parse(output(body(code, "Asia/Tokyo"))) }
        }
        for zone in ["", "JST", "GMT+0900", "Asia/private-marker", "/etc/localtime", "../Asia/Tokyo",
                     #"Asia/Tokyo\n"#, #"Asia/Tokyo\u0000"#] {
            try fails("非法时区") { _ = try ProxyRegion.parse(output(body("JP", zone))) }
        }
        // 用合法 JSON 后的空格精确填满正文上限，保证超出一字节时由长度校验拒绝。
        let full = valid + String(repeating: " ", count: 4096 - valid.utf8.count)
        _ = try ProxyRegion.parse(output(full))
        try fails("超限响应") { _ = try ProxyRegion.parse(output(full + " ")) }

        for port: Int32 in [-1, 0, 65536] {
            try fails("非法端口") { _ = try ProxyRegion.arguments(port: port) }
        }
        #if ISLET_TESTS
        // 检查实际组装的命令，防止测试版意外请求真实服务或绕开指定代理。
        let args = try ProxyRegion.arguments(port: 45678)
        try check(args.first == "-q" && args.last == "http://islet.invalid/region" &&
                  args.contains("--no-location") && args.contains("=http") &&
                  args.contains(["--noproxy", "", "--proxy", "http://127.0.0.1:45678"]),
                  "测试版地区查询未限定本机代理或模拟地址")
        #endif
        print("PASS: 代理地区解析、语言允许列表、请求边界及错误脱敏")
    }
}
