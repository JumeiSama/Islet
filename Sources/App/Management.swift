import AppKit
import ApplicationServices

// nil 表示保留原值，空字符串表示用户明确要求清空。批改只接触勾选的
// 字段，浏览器、节点绑定、已有 Cookie 和其他环境偏好都不随之变化。
struct BatchFields {
    var group: String?
    var homepage: String?
    var size: String?
    var tags: [String]?
    var note: String?
    var prefix: String?
    var first: Int = 1
    var changeProxy = false
    var proxy: UUID?
    var hasEdits: Bool {
        group != nil || homepage != nil || size != nil || tags != nil || note != nil || prefix != nil || changeProxy
    }
    func apply(to profile: inout Profile) throws {
        if let group { profile.group = group.trimmed }
        if let homepage { profile.homepage = homepage.trimmed }
        if let size { profile.size = size }
        if let tags { profile.tags = tags.isEmpty ? nil : tags }
        if let note { profile.note = note.trimmed.isEmpty ? nil : note.trimmed }
        if changeProxy {
            profile.proxy = proxy
            // 显式切换到系统网络后停用依赖代理的地区选项，避免后续启动因缺少节点失败。
            if proxy == nil { profile.autoLanguage = nil; profile.autoTimezone = nil; profile.showCoordinates = nil; profile.useExitLocation = nil; profile.exitArea = nil }
        }
        try profile.validate()
    }
}

extension Store {
    func bookmarkAddon(_ label:String, code:String, browser:Browser) throws {
        // 先校验标识，启动时再检查一次，避免手动编辑索引后绕过商店限制。
        _ = try AddonPage.listing(code.trimmed).destination(browser)
        let name = label.trimmed
        guard (1...60).contains(name.count), name.rangeOfCharacter(from:.controlCharacters) == nil else {
            throw Problem("请填写 1 到 60 字的扩展名称。")
        }
        try update { lib in
            var items = lib.addonBookmarks ?? []
            guard !items.contains(where:{ $0.code == code.trimmed && $0.gecko == browser.isGecko }) else {
                throw Problem("这个商店条目已收藏。")
            }
            items.append(AddonBookmark(label:name,code:code.trimmed,gecko:browser.isGecko))
            lib.addonBookmarks = items
        }
    }
    func forgetAddon(_ id:UUID) throws {
        guard library.deployments?.contains(where:{ $0.id == id }) != true else {
            throw Problem("请先在集中部署中撤销分配。")
        }
        try update { $0.addonBookmarks?.removeAll { $0.id == id } }
    }

    func createProfiles(_ names:[String], browser:Browser, fields:BatchFields, template:EnvironmentTemplate? = nil) throws {
        guard !closing, (1...100).contains(names.count) else { throw Problem("每次可新建 1 到 100 个环境。") }
        if fields.changeProxy && fields.proxy != nil && library.node(fields.proxy) == nil { throw Problem("所选节点不存在。") }
        // 新建环境不继承已有账号或数据目录。先校验整组名称和设置，再统一写盘。
        var used = Set(library.profiles.map { $0.name.trimmed.lowercased() })
        let additions = try names.map { name -> Profile in
            var profile = template?.instantiate(name) ?? Profile(name:name.trimmed,browser:browser)
            guard used.insert(profile.name.lowercased()).inserted else {
                throw Problem("环境名称重复，请检查「\(profile.name.prefix(60))」。")
            }
            try fields.apply(to:&profile)
            return profile
        }
        try update { $0.profiles.insert(contentsOf:additions,at:0) }
        notice = "已新建 \(additions.count) 个独立环境。"
    }

    func editProfiles(_ ids:Set<UUID>, fields:BatchFields) throws {
        guard !closing, !ids.isEmpty, fields.hasEdits
        else { throw Problem("请选择环境和需要修改的字段。") }
        try update { lib in
            let indices = lib.profiles.indices.filter { ids.contains(lib.profiles[$0].id) }
            guard indices.count == ids.count else { throw Problem("环境列表已变化，请重新选择。") }
            if fields.changeProxy && fields.proxy != nil && lib.node(fields.proxy) == nil { throw Problem("所选节点不存在。") }
            var used = Set(lib.profiles.filter { !ids.contains($0.id) }.map { $0.name.trimmed.lowercased() })
            for (offset,i) in indices.enumerated() {
                if let prefix = fields.prefix {
                    guard !prefix.trimmed.isEmpty, (1...9999).contains(fields.first) else { throw Problem("请核对前缀和起始编号。") }
                    let name = prefix.trimmed + String(format:" %03d",fields.first + offset)
                    guard used.insert(name.lowercased()).inserted else { throw Problem("新名称与「\(name)」重复。") }
                    lib.profiles[i].name = name
                }
                let id = lib.profiles[i].id
                guard states[id] == nil && testing != id && !maintenance.contains(id) else { throw Problem("请先停止所选环境和内核测试。") }
                try fields.apply(to:&lib.profiles[i])
            }
        }
        notice = "已修改 \(ids.count) 个环境。"
    }
}

// 内部页和官方商店路径由管理器生成。用户输入只作为标识符校验，
// 不接受任意 URL、浏览器命令行开关、外部脚本或未签名扩展包。
enum AddonPage: Equatable {
    case manage, listing(String)
    func destination(_ browser:Browser) throws -> String {
        switch self {
        case .manage:
            switch browser {
            case .edge: return "edge://extensions/"
            case .brave: return "brave://extensions/"
            default: return browser.isGecko ? "about:addons" : "chrome://extensions/"
            }
        case .listing(let id):
            let pattern = browser.isGecko ? #"\A[a-zA-Z0-9_-]{1,100}\z"# : #"\A[a-p]{32}\z"#
            guard id.range(of:pattern,options:.regularExpression) != nil else {
                throw Problem(browser.isGecko ? "请输入 Firefox 商店扩展短名。" : "请输入 Chrome 商店的 32 位扩展 ID。")
            }
            return browser.isGecko ? "https://addons.mozilla.org/firefox/addon/\(id)/" :
                "https://chromewebstore.google.com/detail/\(id)"
        }
    }
}

extension LocalAddon {
    // 仅从 Islet 自己的目录读取清单。使用上限并拒绝链接，防止误读外部文件。
    // Chromium 的扩展目录可能包含旧版本，不据此推断启用状态。
    static func inventory(profile:Profile,storage:Storage) throws -> [Self] {
        let fm = FileManager.default
        let root = storage.browserData(profile.id)
        func checkPath(_ path:URL,kind:FileAttributeType) throws {
            let attr = try fm.attributesOfItem(atPath:path.path)
            guard attr[.type] as? FileAttributeType == kind,
                  kind != .typeRegular || (attr[.size] as? Int ?? Int.max) <= 16*1024*1024
            else { throw Problem("扩展清单路径或大小异常。") }
        }
        func read(_ path:URL) throws -> [String:Any] {
            try checkPath(path,kind:.typeRegular)
            guard let data = try JSONSerialization.jsonObject(with:Data(contentsOf:path)) as? [String:Any]
            else { throw Problem("扩展清单无效。") }
            return data
        }
        guard fm.fileExists(atPath:root.path) else { return [] }
        try checkPath(root.deletingLastPathComponent(),kind:.typeDirectory)
        try checkPath(root,kind:.typeDirectory)
        var rows = Set<Self>()
        if profile.browser.isGecko {
            let path = root.appendingPathComponent("extensions.json")
            guard fm.fileExists(atPath:path.path) else { return [] }
            guard let list = try read(path)["addons"] as? [[String:Any]] else { throw Problem("无法解析 Gecko 扩展清单。") }
            for item in list where item["type"] as? String == "extension" && item["location"] as? String == "app-profile" {
                let name = (item["defaultLocale"] as? [String:Any])?["name"] as? String
                rows.insert(Self(name:name ?? item["id"] as? String ?? "未知扩展",
                                 version:item["version"] as? String ?? "—",
                                 state:(item["active"] as? Bool).map { $0 ? "启用" : "停用" } ?? "未知",identifier:item["id"] as? String ?? ""))
            }
        } else {
            let base = root.appendingPathComponent("Default")
            let folder = base.appendingPathComponent("Extensions")
            guard fm.fileExists(atPath:folder.path) else { return [] }
            try checkPath(base,kind:.typeDirectory)
            func directories(_ parent:URL) throws -> [URL] {
                try checkPath(parent,kind:.typeDirectory)
                return try fm.contentsOfDirectory(at:parent,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)
            }
            for id in try directories(folder) where id.lastPathComponent.range(of:#"\A[a-p]{32}\z"#,options:.regularExpression) != nil {
                for version in try directories(id) where version.lastPathComponent.first?.isNumber == true {
                    try checkPath(version,kind:.typeDirectory)
                    let manifest = try read(version.appendingPathComponent("manifest.json"))
                    let title = manifest["name"] as? String ?? ""
                    rows.insert(Self(name:title.isEmpty || title.hasPrefix("__MSG_") ? id.lastPathComponent : title,
                                     version:manifest["version"] as? String ?? "—",state:"本地文件",identifier:id.lastPathComponent))
                }
            }
        }
        return rows.sorted { ($0.name,$0.version) < ($1.name,$1.version) }
    }
}

// 仅同步主窗口尺寸，不获取网页内容、键盘、鼠标或剪贴板。每轮从 Store
// 重新核对存活的子进程，避免 PID 复用后误调用户自己打开的其他浏览器。
@MainActor
enum WindowSizing {
    static func copy(source:pid_t, targets:[pid_t]) throws -> Int {
        guard AXIsProcessTrusted() else { throw Problem("请在系统设置的「隐私与安全性 → 辅助功能」中允许 Islet 调整窗口。") }
        func window(_ pid:pid_t) throws -> AXUIElement {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app,0.35)
            var item: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app,kAXMainWindowAttribute as CFString,&item) == .success,
                  let item, CFGetTypeID(item) == AXUIElementGetTypeID() else { throw Problem("无法取得主窗口，请确认浏览器已打开窗口。") }
            return item as! AXUIElement
        }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(try window(source),kAXSizeAttribute as CFString,&value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetType(value as! AXValue) == .cgSize
        else { throw Problem("无法读取源窗口大小。") }
        var count = 0
        for pid in targets where pid != source {
            if let target = try? window(pid),
               AXUIElementSetAttributeValue(target,kAXSizeAttribute as CFString,value) == .success { count += 1 }
        }
        return count
    }
}
