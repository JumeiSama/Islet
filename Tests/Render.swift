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
            try record(RootView(store:store),size,".build/home\(suffix).png")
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
