import Foundation

// 共享层只接触配置快照。所有动作均在副本上完成，C# 仅在 ok 为真时
// 接受结果，负责检查运行状态、代理是否存在以及保存配置和管理数据目录。
public enum WorkspacePolicy {
    public static func respond(to input: Data) -> Data {
        let reply: Reply
        do {
            let request = try JSONDecoder().decode(Request.self, from: input)
            reply = try request.execute()
        } catch let problem as Problem {
            reply = Reply(ok: false, error: problem.message)
        } catch {
            // 解码错误可能含有用户输入，避免在错误文本里回显配置。
            reply = Reply(ok: false, error: "请求 JSON 无效，请检查 action 和字段类型。")
        }
        // 即使序列化失败也维持相同的协议，调用方不会误用部分结果。
        return (try? JSONEncoder().encode(reply))
            ?? Data(#"{"ok":false,"error":"响应编码失败。","profiles":[],"status":""}"#.utf8)
    }
}

private struct Problem: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

private struct Reply: Encodable {
    var ok = true
    var error = ""
    var profiles: [WorkspaceProfile] = []
    var status = ""
}

private struct AddonRow: Decodable {
    let name, version, state, identifier: String
}

private struct Request: Decodable {
    let action: String
    let profiles: [WorkspaceProfile]?
    let profile: WorkspaceProfile?
    let ids, fields: [String]?
    let count, first: Int?
    let minimum, identifier: String?
    let rows: [AddonRow]?

    private func requiredProfile() throws -> WorkspaceProfile {
        guard let profile else { throw Problem("请提供环境配置。") }
        return profile
    }

    private func selection(in available: Set<String>) throws -> Set<String> {
        let selected = Set(ids ?? [])
        guard !selected.isEmpty, selected.isSubset(of: available) else {
            throw Problem("请选择有效的环境，列表变化后请重新选择。")
        }
        return selected
    }

    func execute() throws -> Reply {
        var items = profiles ?? []
        var available = Set<String>()
        // ID 会进入 Windows 路径。只允许规范的小写 UUID，并排除同一目录
        // 被多行引用的情况，避免一次编辑或删除意外影响多个环境。
        for item in items {
            guard item.hasCanonicalID, available.insert(item.id).inserted else {
                throw Problem("环境 ID 无效或重复。")
            }
        }

        switch action {
        case "ping":
            return Reply(profiles: items, status: "pong")
        case "status":
            let key = (identifier ?? "").trimmed
            guard (1...255).contains(key.count),
                  key.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil
            else { throw Problem("请提供有效的扩展 ID。") }
            let rule = AddonDeployment(id: UUID(), targets: [], minimum: (minimum ?? "").trimmed,
                                       identifier: key, pending: [])
            let inventory = (rows ?? []).map {
                LocalAddon(name: $0.name, version: $0.version, state: $0.state, identifier: $0.identifier)
            }
            return Reply(profiles: items, status: rule.status(inventory))

        case "save":
            var value = try requiredProfile()
            value.trimInput()
            if value.id.isEmpty { value.id = UUID().uuidString.lowercased() }
            guard value.hasCanonicalID else { throw Problem("环境 ID 必须是小写且带横杠的 UUID。") }
            try value.validate()
            guard !items.contains(where: { $0.id != value.id && $0.nameKey == value.nameKey })
            else { throw Problem("已有同名环境。") }
            if let index = items.firstIndex(where: { $0.id == value.id }) {
                // 共享层无法判断目录是否已初始化，固定已有 ID 对应的浏览器。
                guard items[index].browser == value.browser else {
                    throw Problem("更换浏览器请新建环境。")
                }
                items[index] = value
            } else {
                items.insert(value, at: 0)
            }

        case "batch":
            var base = try requiredProfile()
            base.trimInput()
            let start = first ?? 1
            let amount = count ?? 1
            // 先限制范围再计算编号，避免异常整数导致加法溢出或过量分配。
            guard !base.name.isEmpty, (1...9999).contains(start), (1...100).contains(amount)
            else { throw Problem("请填写前缀，起始编号为 1 到 9999，数量为 1 到 100。") }
            var used = Set(items.map(\.nameKey))
            let additions = try (start..<(start + amount)).map { number -> WorkspaceProfile in
                var value = base
                value.id = UUID().uuidString.lowercased()
                value.name = base.name + String(format: " %03d", Int32(number))
                try value.validate()
                guard used.insert(value.nameKey).inserted else { throw Problem("批量创建的名称重复。") }
                return value
            }
            items.insert(contentsOf: additions, at: 0)

        case "edit":
            let selected = try selection(in: available)
            let changes = try requiredProfile()
            // 白名单映射只开放允许批改的字符串。明确勾选且传入空值可清空，
            // 未勾选的字段连首尾空格也不改变。
            let allowed: [String: WritableKeyPath<WorkspaceProfile, String>] = [
                "group": \.group, "homepage": \.homepage, "size": \.size, "proxyId": \.proxyId
            ]
            guard let fields, !fields.isEmpty else { throw Problem("请选择要修改的字段。") }
            let paths = try fields.map { field in
                guard let path = allowed[field] else { throw Problem("包含不允许批量修改的字段。") }
                return path
            }
            for i in items.indices where selected.contains(items[i].id) {
                for path in paths { items[i][keyPath: path] = changes[keyPath: path].trimmed }
                try items[i].validate()
            }

        case "template":
            var value = try requiredProfile()
            value.trimInput()
            value.id = ""
            value.proxyId = ""
            try value.validate()
            // 模板单独返回给模板库，不能把它当作新的环境列表写回。
            return Reply(profiles: [value])

        case "apply":
            let selected = try selection(in: available)
            var template = try requiredProfile()
            template.trimInput()
            for i in items.indices where selected.contains(items[i].id) {
                let current = items[i]
                guard current.browser == template.browser else { throw Problem("模板与目标浏览器必须相同。") }
                var value = template
                value.id = current.id
                value.name = current.name
                value.proxyId = current.proxyId
                try value.validate()
                items[i] = value
            }

        case "delete":
            let selected = try selection(in: available)
            items.removeAll { selected.contains($0.id) }
        default:
            throw Problem("不支持的操作。")
        }
        return Reply(profiles: items)
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

private struct WorkspaceProfile: Codable {
    var id, name, group, browser, homepage, language, timezone, size, proxyId, theme: String
    var blockWebGL, blockRTC, blockAudio, blockLocation, blockNotifications, blockOfflineAudio: Bool
    var blockCanvas, blockWebGL2, blockWebGPU, blockMedia, blockPrompts, blockRendererInfo, blockDeviceMemory: Bool
    var cpu: Int

    // Swift 自动生成的 CodingKeys 保留 .NET 的缩写大小写（如 blockWebGL）。
    // 编辑表单允许只传所选项；响应始终编码完整属性，避免可选值变成 null。
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func string(_ key: CodingKeys, _ fallback: String = "") throws -> String {
            try values.decodeIfPresent(String.self, forKey: key) ?? fallback
        }
        func flag(_ key: CodingKeys) throws -> Bool {
            try values.decodeIfPresent(Bool.self, forKey: key) ?? false
        }
        id = try string(.id)
        name = try string(.name)
        group = try string(.group)
        // 缺省浏览器与 Windows 的 Profile 初值一致，避免精简请求改变浏览器。
        browser = try string(.browser, "Edge")
        homepage = try string(.homepage)
        language = try string(.language)
        timezone = try string(.timezone)
        size = try string(.size)
        proxyId = try string(.proxyId)
        theme = try string(.theme, "system")
        blockWebGL = try flag(.blockWebGL)
        blockRTC = try flag(.blockRTC)
        blockAudio = try flag(.blockAudio)
        blockLocation = try flag(.blockLocation)
        blockNotifications = try flag(.blockNotifications)
        blockOfflineAudio = try flag(.blockOfflineAudio)
        // 老环境缺少的字段沿用关闭状态。模板与批量创建走同一套 Codable，避免漏项。
        blockCanvas = try flag(.blockCanvas)
        blockWebGL2 = try flag(.blockWebGL2)
        blockWebGPU = try flag(.blockWebGPU)
        blockMedia = try flag(.blockMedia)
        blockPrompts = try flag(.blockPrompts)
        blockRendererInfo = try flag(.blockRendererInfo)
        blockDeviceMemory = try flag(.blockDeviceMemory)
        cpu = try values.decodeIfPresent(Int.self, forKey: .cpu) ?? 0
    }

    var hasCanonicalID: Bool {
        id.utf8.count == 36 && UUID(uuidString: id)?.uuidString.lowercased() == id
    }

    var nameKey: String { name.trimmed.lowercased() }

    mutating func trimInput() {
        name = name.trimmed
        group = group.trimmed
        homepage = homepage.trimmed
        language = language.trimmed
        timezone = timezone.trimmed
        size = size.trimmed
        proxyId = proxyId.trimmed
    }

    func validate() throws {
        guard (1...60).contains(name.trimmed.count), group.count <= 40,
              name.rangeOfCharacter(from: .controlCharacters) == nil,
              group.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw Problem("环境名称需要 1 到 60 字，分组最多 40 字，不能包含控制字符。")
        }
        guard ["IsletGecko", "IsletChromium", "Chrome", "Edge", "Firefox", "Brave"].contains(browser),
              ["system", "light", "dark"].contains(theme), [0, 2, 4, 8].contains(cpu)
        else { throw Problem("浏览器、主题或 CPU 设置无效。") }
        // 与桌面端的语言标签和窗口预设保持一致。语言和时区均可留空跟随系统。
        let sizes = ["1280x800", "1366x768", "1440x900", "1536x960", "1600x900", "1920x1080"]
        guard language.isEmpty || language.range(of: #"\A[a-z]{2,3}-[A-Z]{2}\z"#, options: .regularExpression) != nil,
              timezone.isEmpty || TimeZone(identifier: timezone) != nil,
              size.isEmpty || sizes.contains(size)
        else { throw Problem("语言、时区或窗口尺寸无效。") }
        guard proxyId.rangeOfCharacter(from: .controlCharacters.union(.whitespacesAndNewlines)) == nil
        else { throw Problem("代理 ID 无效。") }
        // 首页将作为浏览器启动参数传递，只允许带主机的 HTTP(S) 地址，
        // 禁止本地路径、命令行开关、内嵌凭据和控制字符。
        if !homepage.isEmpty {
            guard homepage.rangeOfCharacter(from: .controlCharacters.union(.whitespacesAndNewlines)) == nil,
                  let url = URLComponents(string: homepage), let scheme = url.scheme?.lowercased(),
                  ["http", "https"].contains(scheme), url.host?.isEmpty == false,
                  url.user == nil, url.password == nil,
                  url.port.map({ (1...65535).contains($0) }) ?? true
            else { throw Problem("首页请填写不含账号密码的 HTTP 或 HTTPS 地址，或留空。") }
        }
    }
}
