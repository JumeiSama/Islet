import Foundation

// 保存的是配置快照。模板不持有源环境标识、运行记录、实验值或浏览数据。
// 代理的引用也不随模板传播，避免多个新环境不知情地复用网络凭据。
struct EnvironmentTemplate:Identifiable,Codable {
    var id = UUID()
    var name:String
    var settings:Profile

    init(_ title:String,source:Profile) throws {
        let name = title.trimmed
        guard (1...60).contains(name.count), name.rangeOfCharacter(from:.controlCharacters) == nil else {
            throw Problem("模板名称需要 1 到 60 个字符。")
        }
        self.name = name
        var value = source
        value.id = UUID()
        value.name = name
        value.updated = nil
        value.launchCount = nil
        value.note = nil
        value.tags = nil
        value.kernelPin = nil
        value.kernelTest = nil
        value.experiment = nil
        value.openLinks = nil
        value.proxy = nil
        value.autoTimezone = nil
        value.autoLanguage = nil
        value.showCoordinates = nil
        value.useExitLocation = nil
        value.exitArea = nil
        try value.validate()
        settings = value
    }
    func instantiate(_ title:String) -> Profile {
        var value = settings
        value.name = title.trimmed
        value.id = UUID()
        return value
    }
}

extension Store {
    func saveTemplate(name:String,source:Profile,replacing:UUID? = nil) throws {
        var item = try EnvironmentTemplate(name,source:source)
        try update { lib in
            var items = lib.templates ?? []
            guard !items.contains(where:{ $0.id != replacing && $0.name.caseInsensitiveCompare(item.name) == .orderedSame }) else {
                throw Problem("已有同名模板。")
            }
            if let replacing {
                guard let index = items.firstIndex(where:{ $0.id == replacing }) else { throw Problem("模板已移除。") }
                item.id = replacing
                items[index] = item
            } else { items.append(item) }
            lib.templates = items
        }
    }
    func applyTemplate(_ item:EnvironmentTemplate, to existing:Profile) throws {
        guard library.templates?.contains(where:{ $0.id == item.id && $0.settings == item.settings }) == true,
              let current = library.profiles.first(where:{ $0.id == existing.id }), current == existing,
              current.browser == item.settings.browser, testing != current.id else { throw Problem("请选择同一个浏览器的已停止环境。") }
        var value = item.settings
        // 只替换偏好。目标的身份、节点、地区开关和本地测试输入保持原状。
        value.id = current.id; value.name = current.name; value.updated = current.updated
        value.tags = current.tags; value.note = current.note
        value.launchCount = current.launchCount; value.kernelPin = current.kernelPin
        value.openLinks = current.openLinks
        value.proxy = current.proxy; value.autoTimezone = current.autoTimezone
        value.autoLanguage = current.autoLanguage; value.showCoordinates = current.showCoordinates
        value.exitArea = current.exitArea
        value.useExitLocation = current.useExitLocation
        value.experiment = current.experiment; value.kernelTest = current.kernelTest
        try save(value)
    }
    func deploy(_ bookmark:AddonBookmark, targets:Set<UUID>, minimum:String, identifier:String) throws {
        guard library.addonBookmarks?.contains(where:{ $0.id == bookmark.id && $0.code == bookmark.code && $0.gecko == bookmark.gecko }) == true else {
            throw Problem("扩展已从收藏移除。")
        }
        _ = try AddonPage.listing(bookmark.code).destination(bookmark.gecko ? .firefox : .chromium)
        let key = bookmark.gecko ? identifier.trimmed : bookmark.code
        guard targets.isEmpty || (!key.isEmpty && key.count <= 255 && key.rangeOfCharacter(from:.whitespacesAndNewlines.union(.controlCharacters)) == nil && (minimum.isEmpty || ReleaseNumber(minimum) != nil)) else {
            throw Problem("需要有效的扩展 ID，最低版本请使用数字和句点。")
        }
        let previous = library.deployments?.first { $0.id == bookmark.id }
        guard targets.isEmpty || library.deployments?.contains(where:{ $0.id != bookmark.id && $0.identifier == key && !$0.targets.isDisjoint(with:targets) }) != true else {
            throw Problem("同一环境已为此扩展 ID 设置了另一条规则。")
        }
        for id in targets.union(previous?.targets ?? []) {
            guard let p = library.profiles.first(where:{ $0.id == id }), p.browser.isGecko == bookmark.gecko,
                  states[id] == nil, testing != id, !maintenance.contains(id) else { throw Problem("请先停止涉及的环境，确认浏览器类型一致。") }
        }
        try update { lib in
            var rules = lib.deployments ?? []
            rules.removeAll { $0.id == bookmark.id }
            if !targets.isEmpty {
                let history = previous?.history(changingTo:minimum) ?? []
                rules.append(AddonDeployment(id:bookmark.id,targets:targets,minimum:minimum,identifier:key,
                                             pending:bookmark.gecko ? targets : [],previousMinimums:history))
            }
            lib.deployments = rules
        }
    }

    // 只有已分配的 Chromium 环境才写入其独立数据目录。由浏览器从官方商店
    // 下载签名包、提示权限并检查更新。撤销时只清理自己创建且内容未被改动的文件。
    func reconcileExtensions(_ profile:Profile) throws -> Bool {
        guard !profile.browser.isGecko else { return false }
        let fm = FileManager.default
        let root = storage.browserData(profile.id)
        let folder = root.appendingPathComponent("External Extensions")
        let rules = (library.deployments ?? []).filter { $0.targets.contains(profile.id) }
        if rules.isEmpty && !fm.fileExists(atPath:folder.path) { return false }
        for path in [root.deletingLastPathComponent(),root,folder] {
            if (try? fm.destinationOfSymbolicLink(atPath:path.path)) != nil { throw Problem("扩展目录不能是链接。") }
            try storage.prepare(path)
        }
        let owner = "Islet-" + profile.id.uuidString
        let contents = try JSONSerialization.data(withJSONObject:[
            "external_update_url":"https://clients2.google.com/service/update2/crx","islet_owner":owner
        ],options:[.sortedKeys,.withoutEscapingSlashes])
        let wanted = try Set(rules.map { rule -> String in
            guard let entry = library.addonBookmarks?.first(where:{ $0.id == rule.id }), !entry.gecko, entry.code == rule.identifier else {
                throw Problem("扩展配置不匹配，请重新分配。")
            }
            _ = try AddonPage.listing(entry.code).destination(profile.browser)
            return entry.code + ".json"
        })
        var owned = Set<String>()
        for file in try fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil) {
            let name = file.lastPathComponent
            guard name.range(of:#"\A[a-p]{32}\.json\z"#,options:.regularExpression) != nil else { continue }
            let attr = try fm.attributesOfItem(atPath:file.path)
            if attr[.type] as? FileAttributeType == .typeRegular, attr[.size] as? Int == contents.count,
               try Data(contentsOf:file) == contents { owned.insert(name) }
            else if wanted.contains(name) { throw Problem("此扩展已有其他来源的配置，未覆盖。") }
        }
        for name in wanted.subtracting(owned) { try contents.write(to:folder.appendingPathComponent(name),options:.withoutOverwriting) }
        for name in owned.subtracting(wanted) { try fm.removeItem(at:folder.appendingPathComponent(name)) }
        return !wanted.isEmpty
    }

    func pendingReviews(_ p:Profile) throws -> [(UUID,String)] {
        guard p.browser.isGecko else { return [] }
        let pending = (library.deployments ?? []).filter { $0.targets.contains(p.id) && $0.pending.contains(p.id) }
        guard !pending.isEmpty else { return [] }
        let inventory = try LocalAddon.inventory(profile:p,storage:storage)
        return try pending.compactMap { rule in
            guard let entry = library.addonBookmarks?.first(where:{ $0.id == rule.id && $0.gecko }) else { return nil }
            guard rule.assess(inventory).needsReview else { return nil }
            return (rule.id,try AddonPage.listing(entry.code).destination(p.browser))
        }
    }
}

// 仅在用户点击查询时，以商店短名读取 Mozilla 官方元数据。版本和 ID
// 只是表单建议，不下载扩展，不将本地环境名称、清单或登录信息发给商店。
struct MozillaListing: Decodable {
    struct Version: Decodable { let version: String }
    let slug, guid, type: String
    let current_version: Version
    static func decode(_ data:Data, slug:String) throws -> Self {
        guard let info = try? JSONDecoder().decode(Self.self, from:data), info.slug == slug,
              info.type == "extension", (1...255).contains(info.guid.count),
              info.guid.rangeOfCharacter(from:.controlCharacters.union(.whitespacesAndNewlines)) == nil,
              (1...100).contains(info.current_version.version.count),
              info.current_version.version.rangeOfCharacter(from:.controlCharacters) == nil
        else { throw Problem("商店没有返回匹配的扩展，请手动核对。") }
        return info
    }

    static func lookup(_ slug:String) async throws -> Self {
        _ = try AddonPage.listing(slug).destination(.firefox)
        let url = URL(string:"https://addons.mozilla.org/api/v5/addons/addon/\(slug)/")!
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 18
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        let session = URLSession(configuration:config)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(from:url)
        let limit = 2 * 1024 * 1024
        guard let result = response as? HTTPURLResponse, result.statusCode == 200,
              result.url == url, result.expectedContentLength <= limit else {
            throw Problem("无法查询商店。可在 about:support 核对扩展 ID 后手动填写。")
        }
        var data = Data()
        for try await byte in stream {
            guard data.count < limit else { throw Problem("商店响应过大。") }
            data.append(byte)
        }
        return try decode(data,slug:slug)
    }
}
