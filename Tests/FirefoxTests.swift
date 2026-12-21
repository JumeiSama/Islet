import Foundation

extension Tests {
    @MainActor static func browserPrivacy(_ manager: Store, nodes:[Candidate], report:URL) async throws {
        // 使用现有的回环地区夹具，确认预览既不创建浏览器会话，也不污染持久化设置。
        let before = manager.library.profiles
        let preview = try await manager.previewExitRegion(nodes[0].id)
        try check(preview.coordinates == "35.68°, 139.77°" && manager.pendingRegionPreviews == 0 &&
                  manager.states.isEmpty && manager.regions.isEmpty && before == manager.library.profiles,
                  "出口预览未正确清理临时状态")
        print("PASS: 出口地区单次预览、临时监听回收、持久化隔离")
        var region = Profile(name:"区域",proxy:nodes[0].id,language:"fr-FR",timezone:"Europe/Paris")
        region.autoLanguage = true
        region.autoTimezone = true
        var missing = region
        missing.proxy = nil
        try rejects("无代理匹配地区") { try missing.validate() }
        try rejects("未解析地区时启动") {
            _ = try LaunchPlan(profile:region,directory:manager.storage.root,landing:manager.landing,localPort:1)
        }
        let sample = try ProxyRegion.parse(Data(#"{"success":true,"country_code":"JP","timezone":{"id":"Asia/Tokyo"}}200"#.utf8))
        var single = region
        single.autoLanguage = false
        try check(single.resolved(using:sample).language == "fr-FR" &&
                  single.resolved(using:sample).timezone == "Asia/Tokyo","只匹配时区时不应影响语言")
        single.autoLanguage = true
        single.autoTimezone = false
        try check(single.resolved(using:sample).timezone == "Europe/Paris" &&
                  single.resolved(using:sample).language == "ja-JP","只匹配语言时不应影响时区")
        // B 拒绝查询。启动应取消并回收已分配的内核，不得改走系统网络或沿用旧结果。
        var failed = region
        failed.proxy = nodes[1].id
        try manager.save(failed)
        await manager.start(failed)
        try check(manager.error != nil && manager.states.isEmpty && manager.regions.isEmpty, "地区失败仍启动了浏览器")
        manager.error = nil
        // 真实启动路径下用 Tokyo 夹具做正反例。范围失败时没有浏览器、会话或代理残留。
        region.exitArea = ExitArea(lat10:0,lon10:0)
        try manager.save(region)
        await manager.start(region)
        try check(manager.states.isEmpty && manager.regions.isEmpty && manager.error?.contains("范围不符") == true,
                  "范围不符仍允许启动")
        manager.error = nil
        region.exitArea = preview.area
        let template = try EnvironmentTemplate("无位置模板",source:region)
        try check(template.settings.exitArea == nil, "模板带入了出口中心")
        try check(ExitArea(lat10:0,lon10:1799).contains(ExitArea(lat10:0,lon10:-1799)) &&
                  !ExitArea(lat10:0,lon10:0).contains(nil) &&
                  !ExitArea(lat10:Int.max,lon10:1).contains(preview.area),"出口范围坐标边界错误")
        region.showCoordinates = true
        try manager.save(region)
        await manager.start(region)
        try check(manager.states[region.id] == "运行中" && manager.regions[region.id]?.country == "JP",
                  manager.error ?? "地区请求未经过节点 A")
        try check(manager.regions[region.id]?.coordinates == "35.68°, 139.77°","未自动获取出口坐标")
        let saved = try manager.storage.load().profiles.first { $0.id == region.id }
        try check(saved?.language == "fr-FR" && saved?.timezone == "Europe/Paris","匹配结果不应覆盖手动偏好")
        await manager.stop(region.id)
        try check(manager.regions.isEmpty,"停止后未清理地区")
        try check(saved?.exitArea == preview.area, "启动未正确保留允许范围")
        print("PASS: 出口范围匹配启动、超限拒绝、模板隔离和日期变更线")
        print("PASS: Mihomo 地区匹配、失败关闭、保留手动偏好")

        // 已打包的定制内核和系统版用不同临时目录独立验收，避免只验证了系统版。
        let media = FirefoxPrivacy(blockMedia:true)
        let prefs = media.preferences(profile:Profile(browser:.isletGecko),port:nil)
        try check(prefs["media.peerconnection.enabled"] as? Bool == false &&
                  prefs["media.navigator.enabled"] as? Bool == false,"无代理时媒体设备限制未联动")
        // 旧资料库没有这两个可选字段。逐一切换时，另一个入口仍须显式写回开启，
        // 否则 prefs.js 中上次运行的 false 会让重开后的检测结果失真。
        for (gamepads, output) in [(true,false),(false,true),(false,false)] {
            var p = Profile(browser:.firefox)
            if gamepads { p.firefoxPrivacy.blockGamepads = true }
            if output { p.firefoxPrivacy.blockAudioOutput = true }
            let values = p.firefoxPrivacy.preferences(profile:p,port:nil)
            let parts = try p.inspectionURL(manager.landing).fragment?.split(separator:"&") ?? []
            try check(values["dom.gamepad.enabled"] as? Bool == !gamepads &&
                      values["media.setsinkid.enabled"] as? Bool == !output &&
                      parts.contains("gamepads=off") == gamepads && parts.contains("audioOutput=off") == output,
                      "Gecko 手柄与音频输出开关未独立生效")
        }
        let engines = [Browser.isletGecko, [Browser.firefoxDev,.firefox].first { $0.binary != nil }]
        for case let browser? in engines where browser.binary != nil {
            if FileManager.default.fileExists(atPath:report.path) { try FileManager.default.removeItem(at:report) }
            try await verifyGecko(browser,manager,nodes,report)
            try await verifyGeckoDevices(browser,manager,nodes[0],report)
        }
    }

    @MainActor private static func verifyGeckoDevices(_ browser:Browser, _ parent:Store,
                                                       _ node:Candidate, _ report:URL) async throws {
        // 原有 /privacy 是普通 HTTP 页面，安全上下文限定的接口即使没有禁用也可能缺失。
        // 使用实际检测页的临时副本，保留原 CSP 和 file: 上下文。仅在测试副本末尾追加
        // 回执，借用本机代理替身已有的 /result，不改随包页面、不申请权限或枚举设备。
        let storage = Storage(root:parent.storage.root.appendingPathComponent(UUID().uuidString))
        try storage.prepare(storage.root)
        let file = storage.root.appendingPathComponent("inspect.html")
        let html = try String(contentsOf:parent.landing,encoding:.utf8)
        let receipt = """
        <script>
        // 直接读取原生入口，与检测页每一行交叉核对。只回传固定字段的状态，
        // 不传浏览器标识、设备名称、地址片段、权限内容或其他环境值。
        const devices = {
          geo: 'geolocation' in navigator,
          gamepads: 'getGamepads' in navigator,
          audioOutput: 'setSinkId' in HTMLMediaElement.prototype,
          media: 'getUserMedia' in (navigator.mediaDevices ?? {}),
          enumeration: 'enumerateDevices' in (navigator.mediaDevices ?? {}),
          capture: 'getDisplayMedia' in (navigator.mediaDevices ?? {})
        };
        function reportDevices() {
          const row = id => document.getElementById(id);
          const checks = ['languageCheck','workerLanguage','workerZone','workerUA'].map(row);
          if (checks.some(item => item.textContent === '验证中…')) return setTimeout(reportDevices, 25);
          const result = [isSecureContext && row('secure').textContent === '是',
                          checks.every(item => item.dataset.state === 'same')];
          for (const [id, exposed] of Object.entries(devices)) {
            const item = row(id);
            const match = item.parentElement.querySelector('.comparison');
            const correct = item.textContent === (exposed ? '可用' : '不可用') &&
                            (exposed ? !match : match?.textContent === '一致 · 期望 不可用（off）');
            result.push(id + '=' + (correct ? Number(exposed) : 'error'));
          }
          location.replace('http://islet.invalid/result?' + encodeURIComponent(result.join('|')));
        }
        reportDevices();
        </script>
        """
        try html.replacingOccurrences(of:"</body>",with:receipt + "</body>").write(to:file,atomically:true,encoding:.utf8)
        let store = try Store(storage:storage,binary:parent.binary,landing:file)
        store.useTestKey(try parent.key())
        try store.add([node])
        var p = Profile(name:"设备入口",browser:browser,proxy:node.id,language:"ja-JP",timezone:"Asia/Tokyo")
        for blocked in [true,false] {
            // 同一个 UUID 对应同一目录。恢复时既要看到真实入口，也要确认已清除旧的对照项。
            p.firefoxPrivacy = blocked ? .strict : FirefoxPrivacy()
            try store.save(p)
            if FileManager.default.fileExists(atPath:report.path) { try FileManager.default.removeItem(at:report) }
            await store.start(p,inspect:true)
            for _ in 0..<750 {
                if FileManager.default.fileExists(atPath:report.path) || store.states.isEmpty || Task.isCancelled { break }
                try? await Task.sleep(nanoseconds:60_000_000)
            }
            await store.stop(p.id)
            try Task.checkCancellation()
            let response = (try? String(contentsOf:report,encoding:.utf8)) ?? store.error ?? "未收到设备检测回执"
            let fields = ["geo","gamepads","audioOutput","media","enumeration","capture"]
            let expected = fields.map { $0 + (blocked ? "=0" : "=1") }.joined(separator:"|")
            try check(response == "true|true|" + expected,"\(browser.rawValue) 设备检测期望 \(expected)，收到 \(response)")
        }
        print("PASS: \(browser.rawValue) 定位、手柄、音频输出、媒体入口及重开恢复、Worker 一致性")
    }

    @MainActor static func verifyGecko(_ browser:Browser,_ manager:Store,_ nodes:[Candidate],_ report:URL) async throws {
        var firefox = Profile(name:"Firefox",browser:browser,proxy:nodes[0].id,homepage:"http://islet.invalid/privacy")
        firefox.autoLanguage = true
        firefox.autoTimezone = true
        firefox.firefoxPrivacy = .strict
        try check(try JSONDecoder().decode(Profile.self,from:JSONEncoder().encode(firefox)) == firefox, "Firefox 配置保存失败")
        let dir = manager.storage.browserData(firefox.id)
        try manager.storage.prepare(dir)
        let unmanaged = dir.appendingPathComponent("user.js")
        try Data("// own".utf8).write(to:unmanaged)
        try rejects("覆盖外部 user.js") { try FirefoxPrivacy.prepare(dir,values:[:]) }
        try FileManager.default.removeItem(at:unmanaged)
        for index in 0...2 {
            if index > 0 {
                // 使用同一目录重开，确保旧端口、已禁用的音频和 CPU 限制不会残留。
                firefox.firefoxPrivacy = FirefoxPrivacy(sampleRate:index == 1 ? .video : nil,cpu:.four)
                firefox.firefoxPrivacy.blockOffline = index == 1
                try FileManager.default.removeItem(at:report)
            }
            let url = try firefox.inspectionURL(manager.landing)
            let expected = ["audio=off","audioRate=48000","audioRate=44100"][index]
            try check(url.fragment?.contains(expected) == true,"本地音频检测条件不正确")
            try manager.save(firefox)
            await manager.start(firefox)
            try check(manager.states[firefox.id] == "运行中",manager.error ?? "Firefox 启动失败")
            for _ in 0..<750 {
                if FileManager.default.fileExists(atPath:report.path) || manager.states.isEmpty { break }
                try await Task.sleep(nanoseconds:60_000_000)
            }
            let response = (try? String(contentsOf:report,encoding:.utf8)) ?? "未收到 Firefox 响应"
            try check(response.contains("ja-JP|Asia/Tokyo|none|false"),"地区、内存或 WebRTC 检查失败：\(response)")
            if index == 0 {
                try check(response.hasSuffix("|2|false|false|false|false|true|0"),"严格模式未生效：\(response)")
            } else {
                let offline = browser == .isletGecko && index == 1 ? "false" : "true"
                try check(response.contains("|4|true|\(offline)|true|false|true|") && response.hasSuffix(index == 1 ? "|48000" : "|44100"),"基础模式未恢复：\(response)")
            }
            print("  \(browser.rawValue) \(index) → \(response)")
            try rejects("正在使用的 Firefox 目录") { try FirefoxPrivacy.ensureUnlocked(dir) }
            await manager.stop(firefox.id)
        }
        print("PASS: \(browser.rawValue) 独立代理、设置切换、Web Audio、WebGL、Canvas、CPU 与内存")
    }
}

extension Tests {
    @MainActor static func kernelIntegration(_ storage:Storage) async throws {
        let dir = Storage(root:storage.root.appendingPathComponent("kernel-test"))
        let store = try Store(storage:dir)
        var first = Profile(name:"QA A",browser:.isletGecko,homepage:"https://example.invalid/")
        let plain = first
        first.kernelSettings = KernelSettings(gpu:"测试显卡 A",memory:"12.5",noise:.medium)
        var second = first
        second.id = UUID()
        second.name = "QA B"
        second.kernelSettings = KernelSettings(gpu:"Test GPU B",memory:"32",noise:.high)
        try store.save(first)
        try store.save(second)
        let saved = try dir.load().profiles
        try check(saved.first { $0.id == first.id }?.kernelSettings == first.kernelSettings &&
                  saved.first { $0.id == second.id }?.kernelSettings == second.kernelSettings,
                  "环境间内核测试配置串用")
        for invalid in ["0","2.31","-1","1e2","2048"] {
            try rejects("无效内存") { _ = try KernelSettings(memory:invalid).validatedMiB() }
        }
        try rejects("GPU 换行") { _ = try KernelSettings(gpu:"a\nb").validatedMiB() }
        let before = try LaunchPlan(profile:plain,directory:dir.root,landing:store.landing,localPort:nil)
        let after = try LaunchPlan(profile:first,directory:dir.root,landing:store.landing,localPort:nil)
        try check(before.arguments == after.arguments && before.environment == after.environment &&
                  NSDictionary(dictionary:plain.firefoxPrivacy.preferences(profile:plain,port:nil))
                  .isEqual(to:first.firefoxPrivacy.preferences(profile:first,port:nil)),"内核验收设置泄漏至常规会话")
        guard KernelQA.available else { print("SKIP: 未打包 Gecko-QA"); return }
        for sample in [first,second] {
            let result = try await store.runKernelTest(sample)
            try check(try result.matches(sample.kernelSettings),"内核实测不一致")
            print("QA \(sample.name) \(result.gpuText) \(result.memoryText) \(result.noiseText)")
        }
        first.kernelSettings = KernelSettings()
        try store.save(first)
        let reset = try dir.load().profiles
        try check(reset.first { $0.id == first.id }?.kernelTest == nil &&
                  reset.first { $0.id == second.id }?.kernelSettings == second.kernelSettings,
                  "清空 A 影响 B")
        let clean = try await store.runKernelTest(first)
        try check(clean.memory == nil && clean.gpuText == "默认" && clean.noiseText == "关闭","重置残留")
        let job = Task { try await store.runKernelTest(second) }
        try await Task.sleep(for:.milliseconds(350))
        await store.shutdown()
        do { _ = try await job.value; throw Problem("内核测试取消失败") } catch is CancellationError {}
        try check(store.testing == nil && store.states.isEmpty,"内核验收残留")
        print("PASS: 独立保存、Gecko QA 原生回执、子框架隔离、恢复与退出")
    }
}
