import Foundation

// 只有 libyaml 负责读语法，节点的类型转换、字段校验和运行配置都在 Swift 中完成。
// 不反序列化 YAML 自定义对象，也不让上游订阅指定本地控制接口或文件路径。
private typealias Mapping = [String: Any]

private struct YAMLReader {
    let document: UnsafeMutablePointer<yaml_document_t>
    var remaining = 384
    var bytes = 256 * 1024

    func node(_ index: Int32) throws -> yaml_node_t {
        guard let p = yaml_document_get_node(document, index) else { throw Problem("无效的 YAML 引用") }
        return p.pointee
    }

    // 在展开别名时就限制总字节数，避免短小的输入在内存中重复展开成巨大对象。
    mutating func scalar(_ node: yaml_node_t) throws -> String {
        guard node.type == YAML_SCALAR_NODE else { throw Problem("需要文本字段") }
        let s = node.data.scalar
        guard s.length <= 65536, s.length <= bytes else { throw Problem("字段或节点过大") }
        bytes -= s.length
        let text = String(decoding: UnsafeBufferPointer(start:s.value, count:s.length), as:UTF8.self)
        guard text.rangeOfCharacter(from:.controlCharacters) == nil else { throw Problem("字段中含有控制字符") }
        return text
    }

    private static let integers: Set<String> = [
        "port","alterId","max-early-data","heartbeat-interval","idle-session-check-interval",
        "idle-session-timeout","min-idle-session","port-hopping-interval"
    ]
    private static let flags: Set<String> = [
        "udp","tls","skip-cert-verify","tfo","mptcp","xudp","packet-addr","udp-over-tcp",
        "http-upgrade","http-upgrade-fast-open","authenticated-length","global-padding",
        "reduce-rtt","fast-open","disable-sni","support-x25519mlkem768"
    ]

    mutating func value(_ current: yaml_node_t, key: String = "", depth: Int = 0,
                        inHeaders: Bool = false) throws -> Any {
        remaining -= 1
        guard depth <= 8, remaining >= 0 else { throw Problem("节点过大或存在循环引用") }
        switch current.type {
        case YAML_MAPPING_NODE:
            let pairs = current.data.mapping.pairs
            var explicit = Mapping(), defaults = Mapping()
            var hasMerge = false
            for pair in UnsafeBufferPointer(start:pairs.start, count:pairs.top - pairs.start) {
                let field = try scalar(node(pair.key))
                guard explicit[field] == nil else { throw Problem("节点含重复键") }
                let child = try value(node(pair.value), key:field, depth:depth+1,
                                      inHeaders:inHeaders || field == "headers")
                // 常见的共享模板通过 << 引入。显式字段总是优先，合并后仍逐项检查白名单。
                if field == "<<" {
                    guard !hasMerge, let base = child as? Mapping else { throw Problem("只支持单个映射合并键") }
                    hasMerge = true
                    defaults = base
                } else { explicit[field] = child }
            }
            return defaults.merging(explicit) { _, local in local }
        case YAML_SEQUENCE_NODE:
            let items = current.data.sequence.items
            var array = [Any]()
            for id in UnsafeBufferPointer(start:items.start, count:items.top - items.start) {
                array.append(try value(node(id), depth:depth+1, inHeaders:inHeaders))
            }
            return array
        default:
            let text = try scalar(current)
            // 数字密码、UUID、短 ID 及 HTTP 标头均保留原文，避免前导零或真假字符串丢失。
            if inHeaders { return text }
            if Self.integers.contains(key) {
                guard text.utf8.count <= 9, text.utf8.allSatisfy({ (48...57).contains($0) }),
                      let number = Int(text) else { throw Problem("数字字段格式不正确") }
                return number
            }
            if Self.flags.contains(key) {
                switch text.lowercased() {
                case "true","yes","1": return true
                case "false","no","0": return false
                default: throw Problem("布尔字段应为 true 或 false")
                }
            }
            return text
        }
    }

    static func read(_ data: Data, into result: inout ImportResult) throws {
        // libyaml 借用输入缓冲区直到最后一个文档加载完成。所有 C 指针均在闭包内使用，
        // 所有返回给界面的字符串均已复制，即使中途抛错也按逆序释放解析器和文档。
        try data.withUnsafeBytes { raw in
            var parser = yaml_parser_t()
            guard yaml_parser_initialize(&parser) != 0 else { throw Problem("无法初始化 YAML 解析器") }
            defer { yaml_parser_delete(&parser) }
            yaml_parser_set_input_string(&parser, raw.bindMemory(to:UInt8.self).baseAddress, raw.count)
            var doc = yaml_document_t()
            guard yaml_parser_load(&parser,&doc) != 0 else {
                throw Problem("YAML 第 \(parser.problem_mark.line+1) 行格式不正确")
            }
            defer { yaml_document_delete(&doc) }
            guard let root = yaml_document_get_root_node(&doc), root.pointee.type == YAML_MAPPING_NODE else {
                throw Problem("需要含 proxies 的 Clash YAML 或 SS 链接")
            }
            var extra = yaml_document_t()
            guard yaml_parser_load(&parser,&extra) != 0 else { throw Problem("YAML 尾部格式错误") }
            defer { yaml_document_delete(&extra) }
            guard yaml_document_get_root_node(&extra) == nil else { throw Problem("只支持单个 YAML 文档") }
            try withUnsafeMutablePointer(to:&doc) { pointer in
                var reader = YAMLReader(document:pointer)
                var proxies: yaml_node_t?
                let pairs = root.pointee.data.mapping.pairs
                for pair in UnsafeBufferPointer(start:pairs.start,count:pairs.top - pairs.start) {
                    switch try reader.scalar(reader.node(pair.key)) {
                    case "proxies":
                        guard proxies == nil else { throw Problem("proxies 键不能重复") }
                        proxies = try reader.node(pair.value)
                    case "proxy-providers": result.issues.append("未读取 proxy-providers 中的远程或本地文件。")
                    default: continue
                    }
                }
                guard let proxies, proxies.type == YAML_SEQUENCE_NODE else {
                    throw Problem("请使用含 proxies 内联节点列表的 Clash 配置，仅有 proxy-providers 无法导入。")
                }
                let items = proxies.data.sequence.items
                guard items.top - items.start <= 2000 else { throw Problem("节点数超过 2000") }
                for id in UnsafeBufferPointer(start:items.start,count:items.top - items.start) {
                    let entry = try reader.node(id)
                    try result.record(line:entry.start_mark.line + 1) {
                        var parser = YAMLReader(document:pointer)
                        return try parser.value(entry)
                    }
                }
            }
        }
    }
}

private struct ImportResult {
    var nodes = [Candidate]()
    var issues = [String]()
    private var expanded = 0

    // 一个错误不能阻塞其余节点。只返回有行号的固定提示，不回显密码、链接或整行配置。
    mutating func record(line:Int, _ parse:() throws -> Any) throws {
        do {
            let candidate = try Candidate(IsletCore.validate(parse()))
            guard candidate.raw.count <= 256 * 1024 else { throw Problem("单个节点展开后过大") }
            expanded += candidate.raw.count
            nodes.append(candidate)
        } catch {
            let reason = (error as? Problem)?.errorDescription ?? "节点格式错误"
            issues.append("第 \(line) 行：\(reason)")
        }
        guard expanded <= 8 * Subscription.limit else { throw Problem("展开后的配置过大") }
    }
}

enum IsletCore {
    private static let protocols: Set<String> = [
        "ss","ssr","socks5","http","trojan","vmess","vless","hysteria2","anytls","tuic"
    ]
    private static let fields: Set<String> = [
        "name","type","server","port","username","password","cipher","uuid","alterId",
        "udp","tls","skip-cert-verify","tfo","mptcp","network","sni","servername",
        "client-fingerprint","fingerprint","flow","alpn","xudp","packet-addr","packet-encoding",
        "udp-over-tcp","ip-version","plugin","obfs","obfs-param","obfs-password","protocol",
        "protocol-param","up","down","ports","hop-interval","authenticated-length","global-padding",
        "idle-session-check-interval","idle-session-timeout","min-idle-session","token",
        "congestion-controller","udp-relay-mode","heartbeat-interval","reduce-rtt","fast-open","disable-sni"
    ]
    private static let options: [String:Set<String>] = [
        "ws-opts":["path","headers","max-early-data","early-data-header-name","http-upgrade","http-upgrade-fast-open"],
        "grpc-opts":["grpc-service-name","grpc-user-agent"],
        "http-opts":["method","path","headers"],
        "h2-opts":["host","path"],
        "reality-opts":["public-key","short-id","support-x25519mlkem768"],
        "plugin-opts":["mode","host","path","tls","skip-cert-verify","headers"]
    ]

    fileprivate static func validate(_ input:Any) throws -> Mapping {
        guard var n = input as? Mapping else { throw Problem("节点必须是映射") }
        @discardableResult func required(_ key:String) throws -> String {
            guard let text = n[key] as? String, !text.trimmed.isEmpty, text.utf8.count <= 65536,
                  text.rangeOfCharacter(from:.controlCharacters) == nil else { throw Problem("缺少或无效的 \(key)") }
            return text
        }
        guard try required("name").count <= 200 else { throw Problem("节点名称过长") }
        let kind = try required("type").lowercased()
        guard protocols.contains(kind) else { throw Problem("暂不支持这个协议") }
        n["type"] = kind
        let server = try required("server")
        let invalid = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn:"/?#@\\"))
        guard server.count <= 255, server.rangeOfCharacter(from:invalid) == nil else { throw Problem("服务器地址不正确") }
        guard let port = n["port"] as? Int, (1...65535).contains(port) else { throw Problem("端口须在 1–65535 之间") }
        if ["ss","ssr","trojan","anytls","hysteria2"].contains(kind) { try required("password") }
        if ["ss","ssr","vmess"].contains(kind) { try required("cipher") }
        if ["vless","vmess"].contains(kind) { try required("uuid") }
        if kind == "tuic" {
            if n["token"] != nil { try required("token") }
            else { try required("uuid"); try required("password") }
        }
        // 对每一层都限制可用选项。拒绝链式代理、文件证书和外部插件，避免改变预期出口。
        for (key,value) in n {
            if let allowed = options[key] {
                guard let sub = value as? Mapping, allowed.isSuperset(of:sub.keys) else {
                    throw Problem("包含不支持的传输参数")
                }
                for (field, item) in sub {
                    if field == "headers" {
                        guard let headers = item as? Mapping,
                              headers.values.allSatisfy({ $0 is String || $0 is [String] }) else {
                            throw Problem("headers 应为文本或文本列表组成的映射")
                        }
                    } else if !(item is String || item is NSNumber || item is [String]) {
                        throw Problem("传输选项类型错误")
                    }
                }
            } else if !fields.contains(key) {
                throw Problem("含不支持的字段（如外部文件、接口、链式代理或扩展项）")
            } else if !(value is String || value is NSNumber || (key == "alpn" && value is [String])) {
                throw Problem("节点属性类型不正确")
            }
        }
        if n["plugin"] != nil {
            guard kind == "ss", ["obfs","v2ray-plugin"].contains(n["plugin"] as? String ?? "") else {
                throw Problem("不支持的 SS 插件")
            }
        } else if n["plugin-opts"] != nil { throw Problem("插件选项缺少 plugin") }
        return n
    }

    private static func decode64(_ input:String) -> String? {
        var text = input.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")
        let remainder = text.utf8.count % 4
        guard !text.isEmpty, remainder != 1 else { return nil }
        if remainder > 0 { text += String(repeating:"=",count:4-remainder) }
        guard let bytes = Data(base64Encoded:text) else { return nil }
        return String(data:bytes,encoding:.utf8)
    }

    private static func shadowsocks(_ line:String, index:Int) throws -> Mapping {
        guard line.hasPrefix("ss://") else { throw Problem("链接列表暂只支持 ss://") }
        guard line.utf8.count <= 65536 else { throw Problem("SS 链接过长") }
        let parts = line.dropFirst(5).split(separator:"#",maxSplits:1,omittingEmptySubsequences:false)
        let name = parts.count == 2 ? parts[1].removingPercentEncoding ?? "" : ""
        let body = parts[0].split(separator:"?",maxSplits:1,omittingEmptySubsequences:false)
        var raw = String(body[0])
        let legacy = !raw.contains("@")
        if legacy { raw = decode64(raw) ?? "" }
        guard let at = raw.lastIndex(of:"@") else { throw Problem("SS 主机格式错误") }
        // 旧版整个 URI 载荷为 Base64，新版只编码用户信息。密码中的 @、:、% 不能被重复解码。
        var user = String(raw[..<at])
        if !legacy {
            guard let plain = user.removingPercentEncoding else { throw Problem("SS 转义格式错误") }
            user = plain.contains(":") ? plain : decode64(plain) ?? ""
        }
        guard let colon = user.firstIndex(of:":") else { throw Problem("SS 凭据格式错误") }
        let address = String(raw[raw.index(after:at)...])
        guard let endpoint = URLComponents(string:"http://" + address),
              let host = endpoint.host, let port = endpoint.port, endpoint.user == nil,
              endpoint.query == nil, endpoint.fragment == nil, ["","/"].contains(endpoint.path) else {
            throw Problem("SS 端口或地址无效")
        }
        var node: Mapping = [
            "name":name.isEmpty ? "SS \(index)" : name, "type":"ss", "server":host, "port":port,
            "cipher":String(user[..<colon]), "password":String(user[user.index(after:colon)...])
        ]
        if body.count == 2 && !body[1].isEmpty {
            guard let params = body[1].removingPercentEncoding?.components(separatedBy:";"),
                  ["plugin=obfs-local","plugin=simple-obfs","plugin=obfs"].contains(params[0]) else {
                throw Problem("不支持这个 SS 链接参数或插件")
            }
            var opts = [String:String]()
            for pair in params.dropFirst() {
                let p = pair.components(separatedBy:"=")
                guard p.count == 2, ["obfs","obfs-host"].contains(p[0]) else { throw Problem("不支持的 obfs 参数") }
                opts[p[0] == "obfs" ? "mode":"host"] = p[1]
            }
            guard ["tls","http"].contains(opts["mode"] ?? "") else { throw Problem("obfs 模式无效") }
            node["plugin"] = "obfs"
            node["plugin-opts"] = opts
        }
        return node
    }

    static func parseClash(_ data:Data) throws -> (nodes:[Candidate], issues:[String]) {
        guard !data.isEmpty, data.count <= Subscription.limit else { throw Problem("订阅不能为空或超过 4 MiB") }
        guard var text = String(data:data,encoding:.utf8), !text.trimmed.isEmpty else { throw Problem("需要 UTF-8 文本") }
        if !text.contains(":"), let decoded = decode64(text.filter { !$0.isWhitespace }) { text = decoded }
        var result = ImportResult()
        if text.trimmed.range(of:"^[a-zA-Z0-9+.-]{1,31}://",options:.regularExpression) != nil {
            var count = 0
            for (offset, line) in text.split(omittingEmptySubsequences:false,whereSeparator:{ $0.isNewline }).enumerated() {
                let value = String(line).trimmed
                if value.isEmpty { continue }
                count += 1
                guard count <= 2000 else { throw Problem("链接数超过 2000") }
                try result.record(line:offset+1) { try shadowsocks(value,index:count) }
            }
        } else {
            try YAMLReader.read(Data(text.utf8),into:&result)
        }
        guard !result.nodes.isEmpty || !result.issues.isEmpty else { throw Problem("订阅中没有节点") }
        return (result.nodes,result.issues)
    }

    // 恢复包也走与订阅完全相同的字段白名单，不能直接信任解密成功的任意 JSON。
    static func validatedCandidate(_ raw:Data) throws -> Candidate {
        try Candidate(validate(JSONSerialization.jsonObject(with:raw)))
    }

    static func configuration(for node:Data, port:Int32, alternatives:[Data] = []) throws -> Data {
        guard (1...65535).contains(port) else { throw Problem("无效的监听端口") }
        var outbound = try validate(JSONSerialization.jsonObject(with:node))
        // 使用固定名称，避免 DIRECT、逗号等节点名改变规则语义。地址只绑定到回环。
        outbound["name"] = "islet-out"
        var config: Mapping = [
            "mixed-port":Int(port), "bind-address":"127.0.0.1", "allow-lan":false,
            "mode":"rule", "log-level":"silent", "tun":["enable":false], "dns":["enable":false],
            "proxies":[outbound], "rules":["MATCH,islet-out"]
        ]
        if !alternatives.isEmpty {
            // 只接受由管理器选定并重新校验的成员，不继承订阅中的规则、控制接口或直连出口。
            guard alternatives.count <= 15 else { throw Problem("代理组成员过多。") }
            var proxies = [outbound], names = ["islet-out"]
            for (index,data) in alternatives.enumerated() {
                var item = try validate(JSONSerialization.jsonObject(with:data))
                let name = "islet-alt-\(index)"
                item["name"] = name
                names.append(name)
                proxies.append(item)
            }
            #if ISLET_TESTS
            let interval = 2
            #else
            let interval = 120
            #endif
            let group: Mapping = ["name":"islet-group","type":"fallback","proxies":names,
                                  "url":ProxyCheck.target,"interval":interval,"lazy":false,
                                  "timeout":6000,"expected-status":"204"]
            config["proxy-groups"] = [group]
            config["proxies"] = proxies
            config["rules"] = ["MATCH,islet-group"]
        }
        // JSON 是 YAML 的可用子集，但 Mihomo 的解析器不接受 JSON 的斜杠转义。
        // 禁用该转义才能正确处理 WebSocket 路径、Base64 密码以及含 URL 的参数。
        return try JSONSerialization.data(withJSONObject:config,options:[.sortedKeys,.withoutEscapingSlashes])
    }
}
