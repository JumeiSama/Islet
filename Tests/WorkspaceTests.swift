import Foundation

extension Tests {
    @MainActor static func workspaceTests(_ storage:Storage) async throws {
        try storage.prepare(storage.root)
        // 0.7 索引中没有模板、分配或更新字段。读取旧资料不能主动启动更新。
        try storage.save(Library())
        let store = try Store(storage:storage)
        try check(store.library.templates == nil && store.library.deployments == nil &&
                  !store.track(.isletGecko).automatic && !store.track(.isletChromium).automatic,"旧版默认值变化")
        var source = Profile(name:"参考",group:"素材",browser:.isletGecko,proxy:UUID(),homepage:"https://example.org/",
                             language:"ja-JP",timezone:"Asia/Tokyo",size:"1280x800")
        source.updated = Date()
        source.autoTimezone = true
        source.firefoxPrivacy = .strict
        source.kernelSettings = KernelSettings(gpu:"QA",memory:"16",noise:.medium)
        try store.saveTemplate(name:" 设计 ",source:source)
        try rejects("重名模板") { try store.saveTemplate(name:"设计",source:source) }
        let item = try storage.load().templates![0]
        try check(item.settings.id != source.id && item.settings.kernelTest == nil && item.settings.proxy == nil &&
                  !item.settings.needsRegion && item.settings.updated == nil && item.settings.firefoxPrivacy == .strict,"模板未隔离运行数据")
        try store.createProfiles(["甲","乙"],browser:.isletGecko,fields:BatchFields(group:"批量"),template:item)
        let a = store.library.profiles[0], b = store.library.profiles[1]
        try check(a.id != b.id && a.browser == .isletGecko && b.group == "批量" && a.homepage == source.homepage,"模板批量复用失败")
        try store.applyTemplate(item,to:a)
        try check(store.library.profiles[0].id == a.id && store.library.profiles[0].group == "素材" &&
                  store.library.profiles[1] == b,"应用模板跨环境写入")
        let chrome = store.library.profiles.last!
        try rejects("跨内核套用") { try store.applyTemplate(item,to:chrome) }
        try store.saveTemplate(name:"替换",source:b,replacing:item.id)
        try rejects("失效模板") { try store.applyTemplate(item,to:b) }
        try check(try storage.load().templates?.first?.id == item.id,"模板更新未保持标识")
        print("PASS: 模板保存、批量复用、更新、身份和代理隔离、跨内核拦截")

        let id = String(repeating:"b",count:32)
        try store.bookmarkAddon("示例",code:id,browser:.chrome)
        try store.bookmarkAddon("示例二",code:"example-addon",browser:.firefox)
        let bookmark = store.library.addonBookmarks![0], gecko = store.library.addonBookmarks![1]
        try rejects("跨内核部署") { try store.deploy(bookmark,targets:[a.id],minimum:"1",identifier:id) }
        try rejects("版本格式") { try store.deploy(bookmark,targets:[chrome.id],minimum:"1.x",identifier:id) }
        try store.deploy(bookmark,targets:[chrome.id],minimum:"1.10",identifier:id)
        try rejects("仍在部署的扩展") { try store.forgetAddon(bookmark.id) }
        let rule = try storage.load().deployments![0]
        let row = LocalAddon(name:"不可依赖名称",version:"1.9",state:"本地文件",identifier:id)
        try check(rule.status([row]).contains("需升级") && rule.status([]) == "未检测到","最低版本比较失败")
        try check(try store.reconcileExtensions(chrome),"未准备更新文件")
        let file = storage.browserData(chrome.id).appendingPathComponent("External Extensions/\(id).json")
        try check(try String(contentsOf:file,encoding:.utf8).contains("https://clients2.google.com/service/update2/crx"),"非官方地址")
        try store.deploy(bookmark,targets:[],minimum:"",identifier:"")
        _ = try store.reconcileExtensions(chrome)
        try check(!FileManager.default.fileExists(atPath:file.path),"撤销后配置残留")
        try Data("external".utf8).write(to:file)
        try store.deploy(bookmark,targets:[chrome.id],minimum:"2",identifier:id)
        try rejects("覆盖第三方文件") { _ = try store.reconcileExtensions(chrome) }
        try check(try Data(contentsOf:file) == Data("external".utf8),"覆盖了其他来源的配置")
        try store.deploy(gecko,targets:[a.id,b.id],minimum:"2",identifier:"test@example.org")
        try check(try store.pendingReviews(a).first?.1 == "https://addons.mozilla.org/firefox/addon/example-addon/","Gecko 商店队列错误")
        try storage.prepare(storage.browserData(b.id))
        try Data(#"{"addons":[{"id":"test@example.org","type":"extension","location":"app-profile","version":"2.1","active":true}]}"#.utf8)
            .write(to:storage.browserData(b.id).appendingPathComponent("extensions.json"))
        try check(try store.pendingReviews(b).isEmpty,"已达标仍重复打开商店")
        try store.deploy(gecko,targets:[a.id,b.id],minimum:"3",identifier:"test@example.org")
        try check(try store.pendingReviews(b).count == 1 && store.library.deployments?.last?.previousMinimums == ["2"],"最低版本升级后未重新排队")
        let example = Data(#"{"type":"extension","guid":"id@example.org","slug":"sample","current_version":{"version":"1.10"}}"#.utf8)
        try check(try MozillaListing.decode(example,slug:"sample").guid == "id@example.org","商店元数据解析错误")
        try rejects("商店返回了其他扩展") { _ = try MozillaListing.decode(example,slug:"other") }
        if ProcessInfo.processInfo.environment["ISLET_VERIFY_AMO"] == "1" {
            let listing = try await MozillaListing.lookup("darkreader")
            try check(listing.guid == "addon@darkreader.org","Firefox 商店真实 ID 不符")
            print("PASS: Mozilla 商店仅查询元数据 · \(listing.slug) · \(listing.current_version.version)")
        }
        print("PASS: 扩展分配、官方更新配置、版本比较、撤销和外部文件保护、Gecko 商店队列")

        // 从源码单独运行时没有发布者的签名包。发行验收显式要求真实包，不生成假内核。
        let feed = URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("dist/KernelChannel")
        if !FileManager.default.fileExists(atPath:feed.appendingPathComponent("catalog.json").path) {
            if ProcessInfo.processInfo.environment["ISLET_VERIFY_FEED"] == "1" { throw Problem("缺少发行清单") }
            print("SKIP: 没有本地签名更新包")
            return
        }
        let raw = try Data(contentsOf:feed.appendingPathComponent("catalog.json"))
        var corrupt = try JSONDecoder().decode([String:String].self,from:raw)
        corrupt["payload"] = Data("[]".utf8).base64EncodedString()
        try rejects("篡改清单") { _ = try KernelFeed.parse(JSONEncoder().encode(corrupt)) }
        let catalog = try KernelFeed.parse(raw)
        try check(catalog.count == 2,"缺少自编译内核")
        let bad = storage.root.appendingPathComponent("bad")
        try storage.prepare(bad)
        try raw.write(to:bad.appendingPathComponent("catalog.json"))
        let first = catalog[0]
        let badZip = bad.appendingPathComponent(first.filename)
        try FileManager.default.copyItem(at:feed.appendingPathComponent(first.filename),to:badZip)
        let writer = try FileHandle(forWritingTo:badZip)
        try writer.write(contentsOf:Data([0])); try writer.close()
        await store.checkEngine(first.browser,base:bad)
        try check(store.track(first.browser).active == nil && store.track(first.browser).message?.contains("摘要") == true,"摘要校验失败")
        for invalid in ["file:///tmp","http://example.org/","https://user@example.org/","https://example.org/?token=x"] {
            try rejects("无效更新地址") { _ = try KernelFeed.remote(invalid) }
        }
        try check(try KernelFeed.remote("https://example.org/feed").host == "example.org","HTTPS 目录校验异常")
        try await store.changeSource(feed)
        try JSONEncoder().encode(corrupt).write(to:bad.appendingPathComponent("catalog.json"))
        var rejected = false
        do { try await store.changeSource(bad) } catch { rejected = true }
        try check(rejected && store.library.localFeed == feed.path,"无效来源替换了已验证配置")
        try rejects("更新系统浏览器") { try store.setAutomatic(.chrome,true) }
        print("PASS: 更新来源校验、无效来源不替换、排除系统浏览器")
        for engine in KernelFeed.browsers { try store.setAutomatic(engine,true) }
        await store.scheduledChecks()
        for engine in KernelFeed.browsers {
            if engine == .isletChromium, let item = catalog.first(where: { $0.browser == engine }),
               (Fingerprint.hasPrivacyRevision2(engine.binary) && item.revision == 1) ||
               (Profile.supportsShutdownQoS(engine.binary) && item.revision < 5 && item.version == KernelFeed.version(binary:engine.binary)) {
                try check(store.track(engine).active == nil && store.track(engine).message?.contains("已跳过") == true,
                          "自动更新覆盖了更高修订号的随包内核")
                // 自动更新跳过缺少当前能力的旧修订。显式选择旧版本仍要完成安装、验证与回退的全流程。
                await store.checkEngine(engine)
                print("PASS: Chromium 同版本旧修订自动跳过，允许显式切换")
            }
            let state = store.track(engine)
            guard let release = state.active else { throw Problem(state.message ?? "没有安装") }
            try check(store.binaryFor(engine) == release.executable(storage),"版本未切换")
            let process = Process(), pipe = Pipe()
            process.executableURL = store.binaryFor(engine)
            process.arguments = ["--version"]
            process.standardOutput = pipe
            try process.run(); process.waitUntilExit()
            let text = String(decoding:pipe.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self)
            try check(process.terminationStatus == 0 && text.contains(release.version),"安装后版本错误 \(text)")
            await store.checkEngine(engine,base:bad,automatic:true)
            try check(store.track(engine).checked == state.checked,"短时间内重复检查")
            // 真正从已下载的路径启动空白临时环境，在使用中拒绝切换。
            let probe = Profile(name:"更新验证",browser:engine,homepage:"http://127.0.0.1:1/")
            try store.save(probe)
            await store.start(probe)
            try await Task.sleep(nanoseconds:750_000_000)
            try check(store.states[probe.id] == "运行中","更新后无法启动独立环境")
            if engine == .isletChromium {
                let plan = try LaunchPlan(profile:probe,directory:storage.root,landing:feed,localPort:nil)
                try check(store.testBrowserArguments(probe.id).contains("--use-mock-keychain") &&
                          !plan.arguments.contains("--use-mock-keychain"),"测试和日常启动的钥匙串未隔离")
                print("PASS: Chromium 临时启动与日常钥匙串隔离")
            }
            var denied = false
            do { try await store.activate(engine,nil) } catch { denied = true }
            try check(denied && store.track(engine).active == release,"运行中发生切换")
            try check(await store.stop(probe.id), store.error ?? "切换前关闭失败")
            try await store.activate(engine,nil)
            try check(store.binaryFor(engine) == engine.binary && !store.track(engine).automatic,"无法回到随包版本")
            // 全局回退后固定版本的环境继续使用已安装内核。缺失或伪造的标识必须失败。
            var pinned = probe
            pinned.kernelPin = release.sha256
            try store.save(pinned)
            let persisted = try Store(storage:storage)
            try check(try persisted.resolveBrowser(pinned) == release.executable(storage),"没有使用环境锁定版本")
            await persisted.start(pinned)
            try check(persisted.states[pinned.id] == "运行中","锁定版本无法启动")
            try check(await persisted.stop(pinned.id), persisted.error ?? "旧版快速关闭失败")
            pinned.kernelPin = String(repeating:"0",count:64)
            try rejects("锁定版本缺失时回落") { _ = try persisted.resolveBrowser(pinned) }
            print("PASS: \(engine.rawValue) 环境版本锁定、全局回退后独立启动、缺失拒绝")
            await store.scheduledChecks()
            try check(store.track(engine).active == nil,"回退后自动更新未暂停")
            try await store.activate(engine,release)
            let reopened = try Store(storage:storage)
            try check(reopened.binaryFor(engine) == release.executable(storage),"重开后选择丢失")
            print("PASS: \(engine.rawValue) 签名安装、运行版本 \(release.version)、限频、回退随包内核、再激活与重开")
        }
        print("PASS: 拦截篡改清单及等长损坏包")
    }
}
