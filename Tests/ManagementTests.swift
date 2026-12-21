import Foundation

extension Tests {
    @MainActor static func managementTests(_ storage:Storage) throws {
        // 临时子库不复用其他集成测试的节点和浏览器锁。故意在末尾触发错误，
        // 验证已处理的前几条记录没有泄漏到内存或磁盘。
        let store = try Store(storage:storage)
        try store.createProfiles(["A","B","C"],browser:.isletGecko,
                                 fields:BatchFields(group:"甲",homepage:"https://example.org",size:"1280x800"))
        let original = store.library.profiles
        try check(original.count == 4 && Set(original.map(\.id)).count == 4,"新环境标识重复")
        let a = original[0], b = original[1]
        let ids:Set<UUID> = [a.id,b.id]
        try rejects("重名部分创建") { try store.createProfiles(["D","a"],browser:.chrome,fields:BatchFields()) }
        try rejects("没有选中修改字段") { try store.editProfiles(ids,fields:BatchFields()) }
        try rejects("失效选择") { try store.editProfiles(ids.union([UUID()]),fields:BatchFields(group:"乙")) }
        try rejects("非法首页") { try store.editProfiles(ids,fields:BatchFields(group:"乙",homepage:"--unsafe")) }
        try check(try storage.load().profiles == original && store.library.profiles == original,"批量更新写入了部分结果")
        try store.editProfiles(ids,fields:BatchFields(group:"乙",homepage:""))
        let saved = try storage.load().profiles
        try check(saved.prefix(2).allSatisfy { $0.group == "乙" && $0.homepage.isEmpty && $0.size == "1280x800" }
                  && saved[2] == original[2],"未选字段或环境发生变化")
        try rejects("停用环境同步") { _ = try store.synchronizeSize(a.id,to:[b.id]) }
        try rejects("同步到自己") { _ = try store.synchronizeSize(a.id,to:[a.id]) }
        print("PASS: 批量新建、批改、清空、重名与原子回滚，窗口状态校验")

        // 同一份配置切换到普通 Chrome 时，不得发送自编译内核私有的开关。
        var blink = Profile(name:"IsletChromium",browser:.isletChromium)
        blink.fingerprint = Fingerprint(blocked:[.fonts],blockDebugRenderer:true,blockDeviceMemory:true,blockOfflineAudio:true)
        let flags = try LaunchPlan(profile:blink,directory:storage.root,landing:store.landing,localPort:nil).arguments
        try check(flags.filter { $0.hasPrefix("--disable-blink-features=") } ==
                  ["--disable-blink-features=FontAccess,IsletRendererInfo,IsletDeviceMemory,IsletOfflineAudio"],"Blink 开关未合并")
        blink.rejectLocationRequests = true
        blink.fingerprint.blockWebGPU = true
        blink.fingerprint.theme = .light
        let protected = try LaunchPlan(profile:blink,directory:storage.root,landing:store.landing,localPort:nil).arguments
        try check(protected.contains("--islet-block-geolocation") && protected.contains("--islet-block-memory-hints") &&
                  !protected.contains("--deny-permission-prompts") &&
                  protected.contains("--blink-settings=preferredColorScheme=1,webGPUEnabled=false"),
                  "定位、内存或图形保护未正确传给浏览器")
        try rejects("旧内核不得静默忽略定位保护") { try blink.fingerprint.checkCapabilities(of:storage.root) }
        if let binary = Browser.isletChromium.binary { try blink.fingerprint.checkCapabilities(of:binary) }
        print("PASS: 新版 Chromium 定位、请求头和 WebGPU 参数与旧版能力校验")
        blink.browser = .chrome
        let normal = try LaunchPlan(profile:blink,directory:storage.root,landing:store.landing,localPort:nil).arguments
        try check(normal.contains("--disable-blink-features=FontAccess") && !normal.contains { $0.contains("IsletDeviceMemory") || $0.hasPrefix("--islet-") || $0.contains("webGPUEnabled") },"普通浏览器收到专有开关")
        print("PASS: 自编译 Chromium 启动参数合并与普通浏览器隔离（未启动内核）")
        let ext = String(repeating:"a",count:32)
        try store.bookmarkAddon("示例",code:ext,browser:.chrome)
        try rejects("重复收藏") { try store.bookmarkAddon("重复",code:ext,browser:.brave) }
        let bookmark = try storage.load().addonBookmarks?.first
        try check(bookmark?.code == ext && bookmark?.gecko == false,"收藏未保存")
        if let bookmark { try store.forgetAddon(bookmark.id) }
        try check(try storage.load().addonBookmarks?.isEmpty == true,"收藏未移除")
        try check(try AddonPage.listing(ext).destination(.chrome).hasSuffix("/"+ext),"Chrome 官方扩展路径异常")
        try check(try AddonPage.listing("test-item").destination(.firefox).hasSuffix("/test-item/"),"Firefox 官方扩展路径异常")
        for bad in ["","../foo","http://invalid.example","abc?x=1","foo\nbar"] {
            try rejects("异常扩展网址") { _ = try AddonPage.listing(bad).destination(.firefox) }
            try rejects("异常扩展 ID") { _ = try AddonPage.listing(bad).destination(.chrome) }
        }
        let plan = try LaunchPlan(profile:a,directory:storage.browserData(a.id),landing:store.landing,localPort:nil,addon:.manage)
        try check(plan.arguments.last == "about:addons" && !plan.arguments.contains(a.homepage),"扩展管理页与首页冲突")
        let dir = storage.browserData(a.id)
        try storage.prepare(dir)
        let marker = dir.appendingPathComponent("extensions.json")
        try Data(#"{"addons":[{"type":"extension","location":"app-profile","active":true,"version":"1","defaultLocale":{"name":"示范"}},{"type":"theme","location":"app-profile"}]}"#.utf8).write(to:marker)
        try check(try LocalAddon.inventory(profile:a,storage:storage) == [LocalAddon(name:"示范",version:"1",state:"启用")],"Gecko 清单解析异常")
        try check(try LocalAddon.inventory(profile:b,storage:storage).isEmpty,"跨环境读取了扩展")
        let c = original.last!
        let folder = storage.browserData(c.id).appendingPathComponent("Default/Extensions/\(ext)/1.0_0")
        try storage.prepare(folder)
        let path = folder.appendingPathComponent("manifest.json")
        try Data(#"{"name":"本地扩展","version":"1.0"}"#.utf8).write(to:path)
        try check(try LocalAddon.inventory(profile:c,storage:storage).first?.name == "本地扩展","Chromium 清单解析异常")
        try FileManager.default.removeItem(at:path)
        try FileManager.default.createSymbolicLink(at:path,withDestinationURL:marker)
        try rejects("链接跳转") { _ = try LocalAddon.inventory(profile:c,storage:storage) }
        print("PASS: 两类扩展清单、路径限制、环境隔离、商店输入和启动参数")
        func region(_ lat:Int,_ lon:Int) throws -> ProxyRegion {
            let body = """
            {"success":true,"country_code":"GB","timezone":{"id":"Europe/London"},"latitude":\(lat),"longitude":\(lon)}200
            """
            return try ProxyRegion.parse(Data(body.utf8),coordinates:true)
        }
        try rejects("纬度越界") { _ = try region(-91,0) }
        try rejects("经度越界") { _ = try region(0,181) }
        try check(try region(0,-180).coordinates == "0.00°, -180.00°","合法坐标解析错误")
        print("PASS: 估算坐标边界与格式")
    }
}
