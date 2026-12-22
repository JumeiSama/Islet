import Foundation
import CryptoKit

// 旧资料库没有 proxyTools，首次操作才创建。元数据始终按本机 UUID 索引，
// 即使供应商改名、调整节点顺序，同名的不同线路也不会串用本地备注。
struct ProxySample: Codable {
    var date = Date()
    let milliseconds:Int?
}

struct ProxyToolsConfig: Codable {
    // 老资料库无需迁移。每个节点保留最近 12 次用户发起的检查。
    var history: [UUID:[ProxySample]]?
    var sources: [ProxySource] = []
    var notes: [UUID:ProxyNote] = [:]

    // 主代理池也能删除节点。每次写工具配置时一起清理孤立引用，不需要接管主界面删除流程。
    mutating func prune(_ nodes:[SavedNode]) {
        let live = Set(nodes.map(\.id))
        history = history?.filter { live.contains($0.key) }
        notes = notes.filter { live.contains($0.key) }
        for i in sources.indices {
            sources[i].members.formIntersection(live)
            sources[i].missing.formIntersection(sources[i].members)
        }
    }
}

struct ProxyNote: Codable, Equatable {
    var group = ""
    var tags: [String] = []
    var memo = ""
    var expiry: Date?

    func normalized() throws -> Self {
        var value = self
        value.group = group.trimmed
        value.memo = memo.trimmed
        var seen = Set<String>()
        value.tags = tags.map(\.trimmed).filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        guard value.group.count <= 40, value.memo.count <= 500, value.tags.count <= 16,
              value.tags.allSatisfy({ $0.count <= 24 }) else {
            throw Problem("分组最多 40 字，备注最多 500 字，可添加 16 个标签，每个最多 24 字。")
        }
        return value
    }

    // 按本地日历比较，避免夏令时导致“明天”按 23 小时被算作今天。到期当天仍单独提示。
    func reminder(on date:Date = Date(), calendar:Calendar = .current) -> String? {
        guard let expiry, let days = calendar.dateComponents([.day], from:calendar.startOfDay(for:date),
                                                             to:calendar.startOfDay(for:expiry)).day,
              days <= 7 else { return nil }
        if days < 0 { return "已到期" }
        return days == 0 ? "今天到期" : "\(days) 天后到期"
    }
}

struct ProxySource: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var sealedAddress: Data
    var hours: Int
    var members = Set<UUID>()
    var missing = Set<UUID>()
    var checked: Date?
    var failure: String?
    var pending = 0
    var warnings = 0

    static let intervals = [0, 1, 6, 12, 24, 72, 168]
    func due(_ now:Date) -> Bool {
        guard hours > 0, Self.intervals.contains(hours) else { return false }
        return checked.map { now.timeIntervalSince($0) >= Double(hours) * 3600 } ?? true
    }

    // URL 的路径也可能含令牌，整条地址用带独立用途前缀的认证数据加密。
    // 即使索引中两条密文被对调，或被换成节点密文，也无法解密后发起请求。
    private static func aad(_ id:UUID) -> Data { Data("islet.subscription.v1/\(id.uuidString)".utf8) }

    static func seal(_ text:String, for id:UUID, key:SymmetricKey) throws -> Data {
        guard text.utf8.count <= 8192, text.trimmed.rangeOfCharacter(from:.whitespacesAndNewlines) == nil,
              try Subscription.validate(text).fragment == nil else {
            throw Problem("请填写不含空格或片段的最终 HTTPS 地址，最多 8192 字节。")
        }
        guard let encrypted = try AES.GCM.seal(Data(text.trimmed.utf8),using:key,authenticating:aad(id)).combined
        else { throw Problem("无法保存加密订阅地址。") }
        return encrypted
    }

    func address(_ key:SymmetricKey) throws -> String {
        let bytes = try AES.GCM.open(AES.GCM.SealedBox(combined:sealedAddress),using:key,
                                     authenticating:Self.aad(id))
        let text = String(decoding:bytes,as:UTF8.self)
        _ = try Subscription.validate(text)
        return text
    }
}

private extension SavedNode {
    // SavedNode 的常规构造器使用 Candidate 的随机 UUID，只适合新增。
    // 已确认的一对一更新必须用旧 UUID 重新封装，否则运行时用旧 UUID 验证密文会失败。
    init(replacing old:SavedNode, with item:Candidate, key:SymmetricKey) throws {
        id = old.id
        name = item.name
        kind = item.kind
        server = item.server
        port = item.port
        insecure = item.insecure
        guard let sealed = try AES.GCM.seal(item.raw,using:key,authenticating:Data(old.id.uuidString.utf8)).combined
        else { throw Problem("无法加密更新后的节点。") }
        encrypted = sealed
    }
}

struct ProxyChange: Identifiable {
    enum Action: String {
        case add = "新增", link = "关联已有", replace = "更新", unchanged = "相同"
        case missing = "源中缺失", foreign = "其他源已有"
    }
    let action: Action
    let old: SavedNode?
    let item: Candidate?
    let profiles: [String]
    var id: UUID { item?.id ?? old!.id }
    var editable: Bool { action == .add || action == .link || action == .replace }
    var safeDefault: Bool { editable && item?.insecure == false && action != .replace }
}

// 预览仅在内存存活。只落盘计数、失效标记和检查时间，绝不缓存候选明文或网络错误对象。
struct ProxyUpdate {
    fileprivate(set) var source: ProxySource
    let changes: [ProxyChange]
    let issues: [String]
    fileprivate let snapshot: Snapshot

    struct BindingInfo: Equatable {
        let profile: UUID
        let name: String
        let recycled: Bool
    }
    struct Snapshot: Equatable {
        let nodes: [UUID:Data]
        let owners: [UUID:Set<UUID>]
        var bindings: [UUID:[BindingInfo]] = [:]

        init(_ library:Library) {
            nodes = Dictionary(uniqueKeysWithValues:library.nodes.map { ($0.id,$0.encrypted) })
            owners = Dictionary(grouping:(library.proxyTools?.sources ?? []).flatMap { src in
                src.members.map { ($0,src.id) }
            },by:{ $0.0 }).mapValues { Set($0.map { $0.1 }) }
            func include(_ profile:Profile, recycled:Bool) {
                if let id = profile.proxy {
                    for member in library.group(id)?.members ?? [id] {
                        bindings[member,default:[]].append(BindingInfo(profile:profile.id,name:profile.name,recycled:recycled))
                    }
                }
            }
            for p in library.profiles { include(p,recycled:false) }
            for p in library.recycled ?? [] { include(p.profile,recycled:true) }
        }
    }

    // 先消去全量配置完全相同的记录，然后依次匹配同名同端点、仅名称改变、唯一同名同协议。
    // 每一轮两端都必须唯一；同名冲突、协议变更和跨源节点不能仅按列表位置覆盖。
    private struct Identity: Hashable {
        let kind, name: String
        let host: String
        let port: Int
    }

    init(source:ProxySource, library:Library, preview:Preview, key:SymmetricKey) throws {
        guard !preview.nodes.isEmpty else { throw Problem("订阅没有可用节点，请检查地址、有效期或格式。") }
        self.source = source
        let state = Snapshot(library)
        snapshot = state
        var exact = [Data:SavedNode]()
        var owned = [UUID:SavedNode]()
        var ownedData = [UUID:Data]()
        for node in library.nodes {
            let data = try node.plaintext(key)
            exact[data] = node
            if state.owners[node.id] == [source.id] {
                owned[node.id] = node
                ownedData[node.id] = data
            }
        }
        var unique = Set<Data>()
        let incoming = preview.nodes.filter { unique.insert($0.raw).inserted }
        var warnings = preview.issues
        if incoming.count < preview.nodes.count {
            warnings.append("已合并 \(preview.nodes.count - incoming.count) 条重复配置。")
        }
        issues = warnings
        var rows = [ProxyChange]()
        func record(_ action:ProxyChange.Action, _ old:SavedNode?, _ item:Candidate?) {
            let profiles = old.flatMap { state.bindings[$0.id] } ?? []
            rows.append(ProxyChange(action:action,old:old,item:item,
                                    profiles:profiles.map { ($0.recycled ? "回收站 · " : "") + $0.name }))
        }
        var unmatched = [Candidate]()
        for item in incoming {
            if let old = exact[item.raw] {
                if owned.removeValue(forKey:old.id) != nil { record(.unchanged,old,item) }
                else { record(state.owners[old.id] == nil ? .link : .foreign,old,item) }
            } else { unmatched.append(item) }
        }

        // 使用分桶查找，避免两千条订阅与五千个本地节点逐对比较。
        func pair<K:Hashable>(_ oldKey:(SavedNode) throws -> K, _ newKey:(Candidate) throws -> K) rethrows {
            let local = try Dictionary(grouping:owned.values,by:oldKey)
            let remote = try Dictionary(grouping:unmatched,by:newKey)
            var remaining = [Candidate]()
            for item in unmatched {
                let k = try newKey(item)
                if remote[k]?.count == 1, let options = local[k], options.count == 1 {
                    let old = options[0]
                    record(.replace,old,item)
                    owned.removeValue(forKey:old.id)
                } else { remaining.append(item) }
            }
            unmatched = remaining
        }
        pair({ Identity(kind:$0.kind,name:$0.name,host:$0.server.lowercased(),port:$0.port) },
             { Identity(kind:$0.kind,name:$0.name,host:$0.server.lowercased(),port:$0.port) })
        func withoutName(_ raw:Data) throws -> Data {
            guard var fields = try JSONSerialization.jsonObject(with:raw) as? [String:Any] else {
                throw Problem("节点配置格式不正确。")
            }
            fields.removeValue(forKey:"name")
            return try JSONSerialization.data(withJSONObject:fields,options:.sortedKeys)
        }
        if !owned.isEmpty && !unmatched.isEmpty {
            try pair({ try withoutName(ownedData[$0.id]!) },{ try withoutName($0.raw) })
            pair({ Identity(kind:$0.kind,name:$0.name,host:"",port:0) },
                 { Identity(kind:$0.kind,name:$0.name,host:"",port:0) })
        }
        for item in unmatched { record(.add,nil,item) }
        for old in library.nodes where owned[old.id] != nil { record(.missing,old,nil) }
        changes = rows.filter { $0.action != .unchanged } + rows.filter { $0.action == .unchanged }
    }
}

extension Store {
    var proxyConfig: ProxyToolsConfig { library.proxyTools ?? ProxyToolsConfig() }

    private func editProxyConfig(_ edit:(inout ProxyToolsConfig) throws -> Void) throws {
        try update { lib in
            var config = lib.proxyTools ?? ProxyToolsConfig()
            try edit(&config)
            config.prune(lib.nodes)
            lib.proxyTools = config
        }
    }

    func saveProxyNote(_ note:ProxyNote, for id:UUID) throws {
        guard library.node(id) != nil else { throw Problem("该节点已删除。") }
        let value = try note.normalized()
        try editProxyConfig { $0.notes[id] = value == ProxyNote() ? nil : value }
    }

    @discardableResult
    func saveProxySource(id:UUID? = nil, name:String, address:String, hours:Int) throws -> UUID {
        let title = name.trimmed
        guard !title.isEmpty, title.count <= 40, !title.contains("://"),
              title.rangeOfCharacter(from:.controlCharacters) == nil,
              ProxySource.intervals.contains(hours) else { throw Problem("请填写 1–40 字的订阅别名，勿包含链接。") }
        let previous = proxyConfig.sources.first { $0.id == id }
        guard id == nil || previous != nil else { throw Problem("订阅已移除。") }
        guard !proxyConfig.sources.contains(where:{ $0.id != id && $0.name.caseInsensitiveCompare(title) == .orderedSame })
        else { throw Problem("订阅别名重复。") }
        let target = id ?? UUID()
        var source = previous ?? ProxySource(id:target,name:title,sealedAddress:Data(),hours:hours)
        source.name = title
        source.hours = hours
        if previous == nil || !address.trimmed.isEmpty {
            _ = try Subscription.validate(address)
            let secret = try key()
            for other in proxyConfig.sources where other.id != target {
                // 别的源损坏时仍允许修复当前地址。检查失败的源在面板中单独提示。
                if (try? other.address(secret)) == address.trimmed { throw Problem("这个地址已保存。") }
            }
            source.sealedAddress = try ProxySource.seal(address,for:target,key:secret)
            source.checked = nil
            source.failure = nil
            source.missing = []
            source.pending = 0
            source.warnings = 0
        }
        try editProxyConfig { config in
            if let i = config.sources.firstIndex(where:{ $0.id == target }) { config.sources[i] = source }
            else { config.sources.append(source) }
        }
        return target
    }

    func removeProxySource(_ id:UUID) throws {
        // 取消订阅只释放归属，节点与环境仍可以独立使用。
        try editProxyConfig { $0.sources.removeAll { $0.id == id } }
    }

    // 主线程在 await 期间可重入。定时器与手动操作共用同一个门，避免旧结果覆盖新请求。
    private static var fetchingProxySources = Set<UUID>()

    func checkSubscriptionsIfDue() async {
        await checkProxySources(now:Date(),fetch:Subscription.fetch)
    }

    func checkProxySources(now:Date, fetch:(String) async throws -> Data) async {
        for source in proxyConfig.sources {
            guard !closing, !Task.isCancelled else { return }
            guard source.due(now), proxyConfig.sources.contains(source),
                  !Self.fetchingProxySources.contains(source.id) else { continue }
            // 一个源失效不阻止其他源检查。失败也会记录时间，避免在每次调度时重试。
            do { _ = try await previewProxySource(source.id,now:now,fetch:fetch) }
            catch { continue }
        }
    }

    func previewProxySource(_ id:UUID, now:Date = Date(),
                            fetch:(String) async throws -> Data = Subscription.fetch) async throws -> ProxyUpdate {
        guard !closing, let original = proxyConfig.sources.first(where:{ $0.id == id }),
              Self.fetchingProxySources.insert(id).inserted else { throw Problem("订阅不存在或正在检查，请稍后重试。") }
        defer { Self.fetchingProxySources.remove(id) }
        var source = original
        source.checked = now
        var result: ProxyUpdate?
        do {
            let secret = try key()
            let bytes = try await fetch(original.address(secret))
            try Task.checkCancellation()
            // 大型 YAML 的解析、逐条解密和匹配在后台完成，不阻塞界面与环境停止操作。
            let copy = library
            var plan = try await Task.detached {
                try ProxyUpdate(source:original,library:copy,preview:Preview(bytes),key:secret)
            }.value
            source.failure = nil
            source.pending = plan.changes.filter(\.editable).count
            source.warnings = plan.issues.count + plan.changes.filter { $0.action == .foreign }.count
            source.missing = Set(plan.changes.filter { $0.action == .missing }.compactMap { $0.old?.id })
            source.members.formIntersection(copy.nodes.map(\.id))
            plan.source = source
            result = plan
        } catch {
            // 不保存 NSError、响应正文或 URL。保留上次成功检查的缺失集合，网络故障不等于全部下线。
            source.failure = (error as? Problem)?.errorDescription ?? "无法解密或读取订阅，请检查本机密钥及订阅有效期。"
        }
        try Task.checkCancellation()
        guard !closing, let index = proxyConfig.sources.firstIndex(of:original),
              result.map({ $0.snapshot == ProxyUpdate.Snapshot(library) }) ?? true else {
            throw Problem("订阅、节点或绑定已更改，请重新检查。")
        }
        try editProxyConfig { $0.sources[index] = source }
        guard let result else { throw Problem(source.failure ?? "订阅检查失败。") }
        return result
    }

    func applyProxyUpdate(_ plan:ProxyUpdate, selected:Set<UUID>, confirmed:Bool,
                          allowInsecure:Bool = false) throws {
        guard confirmed, !selected.isEmpty, !closing else { throw Problem("请勾选并明确确认需要应用的变更。") }
        guard let index = proxyConfig.sources.firstIndex(of:plan.source),
              plan.snapshot == ProxyUpdate.Snapshot(library) else { throw Problem("预览已过期，请重新检查订阅和绑定。") }
        let rows = plan.changes.filter { $0.editable && selected.contains($0.id) }
        guard rows.count == selected.count else { throw Problem("选择包含无效项。") }
        guard allowInsecure || !rows.contains(where:{ $0.item?.insecure == true }) else {
            throw Problem("所选节点会跳过证书校验，请单独确认风险。")
        }
        guard library.nodes.count + rows.filter({ $0.action == .add }).count <= 5000 else {
            throw Problem("代理池最多 5000 个节点。")
        }
        // 同步校验与原子保存之间没有 await，不会让新的启动或维护任务插入。
        // 即使升级时 UUID 不变，也必须保护正在使用旧出口的环境。
        for row in rows where row.action == .replace {
            if let old = row.old, row.item?.insecure == true, library.groups.contains(where:{ $0.members.contains(old.id) }) {
                throw Problem("组成员不可替换为跳过证书校验的节点。")
            }
            guard let id = row.old?.id, checking != id,
                  (plan.snapshot.bindings[id] ?? []).allSatisfy({
                      states[$0.profile] == nil && testing != $0.profile && !maintenance.contains($0.profile)
                  }) else { throw Problem("请先停止相关环境，并等待维护、内核测试和节点测速结束。") }
        }
        let secret = try key()
        try update { lib in
            guard var config = lib.proxyTools else { throw Problem("订阅已不存在。") }
            let positions = Dictionary(uniqueKeysWithValues:lib.nodes.indices.map { (lib.nodes[$0].id,$0) })
            for row in rows {
                guard let item = row.item else { throw Problem("缺少订阅节点。") }
                if let old = row.old, let i = positions[old.id] {
                    if row.action == .replace {
                        lib.nodes[i] = try SavedNode(replacing:old,with:item,key:secret)
                        config.history?[old.id] = nil
                    }
                    config.sources[index].members.insert(old.id)
                } else {
                    lib.nodes.append(try SavedNode(item,key:secret))
                    config.sources[index].members.insert(item.id)
                }
            }
            config.sources[index].pending = plan.source.pending - rows.count
            config.prune(lib.nodes)
            lib.proxyTools = config
        }
        for row in rows where row.action == .replace {
            if let id = row.old?.id { forgetLatency(id) }
        }
    }

    func recordHealth(_ samples:[UUID:ProxySample]) {
        guard !samples.isEmpty else { return }
        do {
            try editProxyConfig { config in
                var history = config.history ?? [:]
                for (id,sample) in samples {
                    history[id] = [sample] + (history[id] ?? []).prefix(11)
                }
                config.history = history
            }
        } catch { self.error = "检测已结束，未能保存测速历史。请检查资料库空间。" }
    }

    // 复用 Runtime 的单节点通道，沿用其固定 HTTP 204 目标、进程回收和退出等待。
    // 串行执行可限制资源占用；取消后不再创建下一台内核，当前检测交给 Runtime 完成清理。
    func measureProxies(_ ids:[UUID], progress:(UUID,Int?) -> Void) async {
        var seen = Set<UUID>()
        var pending = [UUID:ProxySample]()
        // 一个订阅更新可能与下一次检测交错。保存前核对密文，避免把旧线路成绩归到新节点。
        let original = Dictionary(uniqueKeysWithValues: library.nodes.map { ($0.id,$0.encrypted) })
        defer {
            let current = Set(library.nodes.filter { original[$0.id] == $0.encrypted }.map(\.id))
            recordHealth(pending.filter { current.contains($0.key) })
        }
        for id in ids where seen.insert(id).inserted {
            guard !closing, !Task.isCancelled, checking == nil else { return }
            guard library.node(id) != nil else { continue }
            await checkProxy(id,batchMode:true)
            guard !closing, !Task.isCancelled else { return }
            pending[id] = ProxySample(milliseconds:latency[id])
            progress(id,latency[id])
        }
    }
}
