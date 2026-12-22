import AppKit
import SwiftUI
import CryptoKit

// 仅渲染测试数据，不截取用户桌面或已有浏览器窗口。可用于本机目视检查排版。
@main
struct Render {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        // 在临时库中加入演示节点，不初始化真实钥匙串。渲染不启动浏览器或内核。
        let storage = Storage(root:dir)
        let sample = try Preview(Data("""
        proxies:
          - {name: 东京 · 01, type: socks5, server: tokyo.example, port: 1080}
          - {name: 新加坡 · 02, type: http, server: sg.example, port: 8080}
          - {name: 巴黎 · 03, type: socks5, server: paris.example, port: 1080}
          - {name: 纽约 · 04, type: http, server: ny.example, port: 8080}
        """.utf8))
        var library = Library()
        _ = try library.add(sample.nodes,key:SymmetricKey(size:.bits256))
        // 固定演示标识使重复生成的截图有相同的岛屿配色。节点地址均为保留域名。
        library.profiles = [
            Profile(name:"东京工作室",group:"设计项目",browser:.isletGecko,proxy:sample.nodes[0].id,language:"ja-JP",timezone:"Asia/Tokyo"),
            Profile(name:"独立站 · 法语",group:"本地化测试",browser:.chrome,proxy:sample.nodes[2].id,language:"fr-FR",timezone:"Europe/Paris"),
            Profile(name:"素材收集",group:"设计项目",browser:.firefox,language:"zh-CN"),
            Profile(name:"北美商店",group:"电商运营",browser:.isletChromium,proxy:sample.nodes[3].id,language:"en-US"),
            Profile(name:"独立站 · 英语",group:"本地化测试",browser:.chrome,proxy:sample.nodes[1].id,language:"en-SG"),
            Profile(name:"品牌官网",group:"设计项目",browser:.isletGecko,language:"zh-CN"),
            Profile(name:"日本商店",group:"电商运营",browser:.edge,proxy:sample.nodes[0].id,language:"ja-JP")
        ]
        for (i,key) in [105,47,168,98,177,30,242].enumerated() {
            library.profiles[i].id = UUID(uuidString:String(format:"%02X",key)+"000000-0000-4000-8000-000000000000")!
        }
        // 仅使用保留域名与合成统计。组、书签、健康记录和 ZIP 共享同一组环境 UUID，
        // 以便从工作区切换到维护面板时仍能辨认同一个对象。
        let pool = ProxyGroup(name:"亚太工作组",members:[sample.nodes[0].id,sample.nodes[1].id],policy:.sticky,live:true,last:sample.nodes[0].id)
        library.proxyGroups = [pool]
        library.profiles[4].proxy = pool.id
        library.profiles[1].tags = ["法语"]
        library.profiles[1].openLinks = true
        library.profiles[6].browser = .isletChromium
        library.profiles[6].openLinks = true
        library.defaultLinks = [
            DefaultLink(title:"设计规范",url:"https://design.example/guide"),
            DefaultLink(title:"项目日历",url:"https://team.example/calendar"),
            DefaultLink(title:"发布清单",url:"https://docs.example/releases")
        ]
        library.linksForNew = true
        library.proxyTools = ProxyToolsConfig(history:Dictionary(uniqueKeysWithValues:sample.nodes.enumerated().map { i,node in
            (node.id,[ProxySample(date:Date(timeIntervalSince1970:1797907200),milliseconds:[45,64,192,128][i])])
        }))
        let archive = AddonArchive(id:UUID(),name:"页面标注",snapshot:AddonSnapshot(version:"2.1",permissions:["必需 · storage","脚本站点 · https://docs.example/*"]),digest:String(repeating:"e3f129a2",count:8),date:Date(),selected:true)
        library.addonTools = AddonToolsConfig(archives:[archive])
        library.packages = [LocalPackage(owner:library.profiles[6].id,archive:archive.id,group:archive.group,enabled:false)]
        library.templates = [try EnvironmentTemplate("设计工作区",source:library.profiles[0]),
                             try EnvironmentTemplate("本地化测试",source:library.profiles[1])]
        library.addonBookmarks = [AddonBookmark(label:"测试扩展",code:String(repeating:"a",count:32),gecko:false)]
        // 演示资料有两个版本，便于在预览中核对版本不足与已达标的状态。
        let example = library.addonBookmarks![0]
        let demoProfiles = [library.profiles[1].id,library.profiles[4].id]
        library.deployments = [AddonDeployment(id:example.id,targets:Set(demoProfiles),minimum:"1.10",
                                               identifier:example.code,pending:[],previousMinimums:["1.9"])]
        let samples = [demoProfiles[0]:[LocalAddon(name:example.label,version:"1.9",state:"本地文件",identifier:example.code)],
                       demoProfiles[1]:[LocalAddon(name:example.label,version:"1.12",state:"本地文件",identifier:example.code)],
                       library.profiles[6].id:[]]
        try storage.save(library)
        let store = try Store(storage:storage,binary:URL(fileURLWithPath:".build/deps/mihomo"))
        store.previewRunning([library.profiles[0].id,library.profiles[3].id])
        app.appearance = NSAppearance(named:.aqua)
        let win = NSWindow(contentRect:.zero,styleMask:.borderless,backing:.buffered,defer:false)
        func record<V: View>(_ root: V, _ size: NSSize, _ path: String) throws {
            let host = NSHostingView(rootView:root)
            host.sizingOptions = []
            win.setContentSize(size)
            win.contentView = host
            host.frame = NSRect(origin:.zero,size:size)
            RunLoop.main.run(until:Date().addingTimeInterval(0.25))
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            let image = host.bitmapImageRepForCachingDisplay(in:host.bounds)!
            host.cacheDisplay(in:host.bounds,to:image)
            try image.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:path))
        }
        for (mode,suffix) in [(NSAppearance.Name.darkAqua,"-dark"),(.aqua,"")] {
            app.appearance = NSAppearance(named:mode)
            let size = NSSize(width:1120,height:710)
            for b in KernelFeed.browsers {
                let view = KernelOriginSummary(browser:b,binary:store.binaryFor(b)).background(Color.surface)
                let naturalSize = NSHostingView(rootView:view).fittingSize
                try record(view,naturalSize,".build/source-\(b.rawValue)\(suffix).png")
            }
            try record(RootView(store:store),size,".build/home\(suffix).png")
            try record(RootView(store:store,page:.data),size,".build/data\(suffix).png")
            let selection = Set([library.profiles[1].id,library.profiles[5].id])
            for (tool,w,h) in [(WorkspacePanel.backup,700,530),(.cookies,720,530),(.links,730,520),(.groups,760,560),(.packages,740,580)] {
                let result = tool.panel(store,selection:selection).background(Color.surface)
                try record(result,NSSize(width:w,height:h),".build/tool-\(tool.rawValue)\(suffix).png")
            }
            // 与工作区使用同一批合成环境，分别覆盖重名、固定版本与清单中的扩展提示。
            var examples = [1, 4, 5, 6].map { library.profiles[$0] }
            examples[3].kernelPin = String(repeating:"a",count:64)
            let review = RestorePreview(items: RestorePreview.plan(examples, alongside: [examples[0].name]),
                nodes: 4, groups: 1, packages: 1, bytes: 845_000_000, available: 86_000_000_000, recordID: Data())
            try record(EnvironmentBackupPanel(store:store,sample:review).background(Color.surface),
                       NSSize(width:700,height:530),".build/restore-review\(suffix).png")
            try record(RootView(store:store,page:.templates),size,".build/templates\(suffix).png")
            try record(RootView(store:store,page:.engines),size,".build/engines\(suffix).png")
            try record(DeploymentForm(store:store,rows:samples).frame(maxHeight:.infinity).background(Color.surface),NSSize(width:590,height:510),".build/deployment\(suffix).png")
            try record(RootView(store:store,page:.proxies),size,".build/proxies\(suffix).png")
            try record(EditProfile(store:store,profile:library.profiles[1]),
                       NSSize(width:610,height:630),".build/editor\(suffix).png")
            try record(BatchEditor(store:store).background(Color.surface),
                       NSSize(width:610,height:620),".build/batch\(suffix).png")
            try record(EditProfile(store:store,profile:library.profiles[1],section:3),
                       NSSize(width:610,height:630),".build/network\(suffix).png")
            try record(RootView(store:store),NSSize(width:1000,height:620),".build/compact\(suffix).png")
        }
        store.maintenance.insert(library.profiles[5].id)
        try record(RootView(store:store),NSSize(width:1000,height:620),".build/busy.png")
        store.maintenance.removeAll()
        // 给预览单独的偏好域，保证网站截图不会读取或更新使用者保存的主题。
        let suite = "Islet.Render." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        for theme in WorkspaceTheme.allCases where theme != .system {
            defaults.set(theme.rawValue,forKey:"workspaceTheme")
            // 预设相反外观，确保色板确实能驱动整个窗口，而非仅测试静态背景。
            app.appearance = NSAppearance(named:theme == .graphite ? .aqua : .darkAqua)
            let name = theme == .white ? "home" : theme == .graphite ? "home-dark" : "home-" + theme.rawValue
            try record(RootView(store:store).defaultAppStorage(defaults),
                       NSSize(width:1120,height:710),".build/\(name).png")
            precondition(app.appearance?.name == (theme == .graphite ? .darkAqua : .aqua))
        }
        app.appearance = NSAppearance(named:.aqua)
        try record(RootView(store:store,page:.about).defaultAppStorage(defaults),
                   NSSize(width:1000,height:620),".build/theme-settings.png")
        try record(RootView(store:store,page:.addons),NSSize(width:1120,height:710),".build/addons.png")
        try record(RootView(store:store,page:.windows),NSSize(width:1120,height:710),".build/windows.png")
        // 验收新增工具均使用同一个临时资料库，不读取或清理实际用户数据。
        for item in [WorkspacePanel.sheets,.disk,.service,.recycle,.addons,.windows,.proxies,.vault] {
            try record(item.panel(store).background(Color.surface),NSSize(width:940,height:670),".build/tool-\(item.rawValue).png")
        }
        var sampleProfile = library.profiles[1]
        sampleProfile.fingerprint = Fingerprint(scale:"1.5",theme:.light,blocked:Protection.basic)
        for (index,file) in ["basic","parameters","protection"].enumerated() {
            try record(EditProfile(store:store,profile:sampleProfile,section:index),
                       NSSize(width:610,height:630),".build/\(file).png")
        }
        sampleProfile.browser = .isletChromium
        try record(EditProfile(store:store,profile:sampleProfile,section:2), NSSize(width:610,height:630),".build/blink.png")
        sampleProfile.browsingDevice = KernelSettings(memory:"8")
        sampleProfile.fingerprint.blockDeviceMemory = true
        try record(EditProfile(store:store,profile:sampleProfile,section:1),NSSize(width:610,height:630),".build/incompatible.png")
        sampleProfile.fingerprint.blockDeviceMemory = false
        sampleProfile.browser = .isletGecko
        sampleProfile.browsingDevice = KernelSettings(gpu:"NVIDIA GeForce RTX 4090",memory:"12.5",noise:.low)
        try record(EditProfile(store:store,profile:sampleProfile,section:1),
                   NSSize(width:610,height:630),".build/device.png")
        sampleProfile.browsingDevice = KernelSettings()
        sampleProfile.kernelSettings = KernelSettings(gpu:"Apple M2 Pro",memory:"16",noise:.medium)
        try record(EditProfile(store:store,profile:sampleProfile,section:5),
                   NSSize(width:610,height:630),".build/kernel.png")
        sampleProfile.offlineExperiment = OfflineExperiment(gpu:"Apple M2 Pro",memory:"16",noise:.medium)
        try record(EditProfile(store:store,profile:sampleProfile,section:4),
                   NSSize(width:610,height:630),".build/experiment.png")
        sampleProfile.firefoxPrivacy = .strict
        sampleProfile.autoLanguage = true
        sampleProfile.autoTimezone = true
        for (index,name) in [(2,"firefox"),(3,"region")] {
            try record(EditProfile(store:store,profile:sampleProfile,section:index),
                       NSSize(width:610,height:630),".build/\(name).png")
        }
        try record(ImportView(store:store),NSSize(width:630,height:506),".build/import.png")
    }
}
