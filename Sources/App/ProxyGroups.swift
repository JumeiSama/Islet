import Foundation

/// 组与单节点共用环境中的出口引用。将成员顺序和上次成功的节点分开存储，
/// 这样切换策略、编辑订阅或重启管理器都不会丢失用户定义的优先顺序。
struct ProxyGroup: Identifiable, Codable, Equatable {
    enum Policy: String, Codable, CaseIterable {
        case ordered, sticky, rotation
        var title: String {
            switch self {
            case .ordered: return "按优先级"
            case .sticky: return "保持上次成功"
            case .rotation: return "每次启动轮换"
            }
        }
    }
    var id = UUID()
    var name = ""
    var members: [UUID] = []
    var policy = Policy.ordered
    var live = false
    var last: UUID?

    var ordered: [UUID] {
        guard policy != .ordered, let last, let i = members.firstIndex(of: last) else { return members }
        let start = policy == .rotation ? i + 1 : i
        return Array(members[start...] + members[..<start])
    }

    func validate(in library: Library) throws {
        guard (1...40).contains(name.trimmed.count), name.rangeOfCharacter(from: .controlCharacters) == nil,
            library.node(id) == nil,
            !library.groups.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(name.trimmed) == .orderedSame })
        else { throw Problem("请为代理组填写不重复的名称，最多 40 字。") }
        guard (2...16).contains(members.count), Set(members).count == members.count,
            last.map({ members.contains($0) }) ?? true,
            members.allSatisfy({ library.node($0)?.insecure == false })
        else {
            throw Problem("请选择 2 到 16 个不同的节点。自动切换不能使用跳过证书校验的节点。")
        }
    }
}

extension Library {
    var groups: [ProxyGroup] { proxyGroups ?? [] }
    func group(_ id: UUID?) -> ProxyGroup? { groups.first { $0.id == id } }
    func hasExit(_ id: UUID?) -> Bool { node(id) != nil || group(id) != nil }
    func uses(_ p: Profile, node id: UUID) -> Bool { p.proxy == id || group(p.proxy)?.members.contains(id) == true }
    // 按组展开一次后线性累计绑定数量，避免每绘制一个节点都重新扫描所有环境及代理组。
    var bindingCounts: [UUID: Int] {
        let map = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0.members) })
        var counts = [UUID: Int]()
        for p in profiles {
            guard let id = p.proxy else { continue }
            for member in map[id] ?? [id] { counts[member, default: 0] += 1 }
        }
        return counts
    }
    var exits: [(id: UUID, name: String)] {
        nodes.map { ($0.id, $0.name) } + groups.map { ($0.id, "代理组 · " + $0.name) }
    }
}

extension Store {
    func editGroup(_ input: ProxyGroup, remove: Bool = false) throws {
        var group = input
        group.name = group.name.trimmed
        let bound = library.profiles.filter { $0.proxy == group.id }
        guard !closing, bound.allSatisfy({ states[$0.id] == nil && !maintenance.contains($0.id) && testing != $0.id })
        else { throw Problem("请先停止使用此组的环境并结束维护。") }
        if remove {
            guard bound.isEmpty, library.recycled?.contains(where: { $0.profile.proxy == group.id }) != true else {
                throw Problem("环境或回收站仍引用此组，请先解除绑定。")
            }
        } else {
            group.last = library.group(group.id)?.last.flatMap { group.members.contains($0) ? $0 : nil }
            try group.validate(in: library)
        }
        try update { lib in
            var groups = lib.groups.filter { $0.id != group.id }
            if !remove { groups.append(group) }
            lib.proxyGroups = groups
        }
    }

    /// 先用独立端口实测当前成员，再启动浏览器。真实出口不可用时只尝试同组节点。
    /// 地区校验或定位一旦开启就固定出口，防止运行中换节点后沿用旧的授权位置。
    func connectGroup(
        _ group: ProxyGroup, pinned: Bool, matching profile: Profile? = nil,
        cancelled: () -> Bool
    ) async throws -> (CoreProcess, UUID, ProxyRegion?) {
        try group.validate(in: library)
        guard ready else { throw Problem("内置 Mihomo 不可用，已取消启动。") }
        let secret = try key()
        let ordered = group.ordered
        var samples = [UUID: ProxySample]()
        defer { if !closing { recordHealth(samples) } }
        for id in ordered {
            try Task.checkCancellation()
            guard !cancelled(), !closing, let node = library.node(id) else { throw Problem("代理组检测已中止。") }
            var candidate: CoreProcess?
            do {
                let raw = try node.plaintext(secret)
                let core = try await CoreProcess.start(binary: binary, root: storage, node: raw)
                candidate = core
                let ms = try await ProxyCheck.request(port: core.port)
                guard core.active, !cancelled(), !closing else { throw CancellationError() }
                samples[id] = ProxySample(milliseconds: ms)
                if let profile, profile.needsRegion {
                    // 可达并不表示符合这次启动的地区要求。当前候选地区查询失败或越界，
                    // 关闭本候选并继续同组下一项。健康记录仍如实反映 HTTP 204 的耗时。
                    let region = try await ProxyRegion.fetch(port: core.port, coordinates: profile.needsCoordinates)
                    guard core.active, !cancelled(), !closing else { throw CancellationError() }
                    if let area = profile.exitArea, !area.contains(region.area) {
                        throw Problem("此成员不在指定的出口范围内。")
                    }
                    return (core, id, region)
                }
                if !group.live || pinned { return (core, id, nil) }
                // 运行期由 Mihomo 在同一监听端口内切换，不关闭浏览器，不把流量退回系统网络。
                await core.stop()
                candidate = nil
                guard !cancelled(), !closing else { throw CancellationError() }
                let rest = try ordered.filter { $0 != id }.map { member -> Data in
                    guard let n = library.node(member) else { throw Problem("组成员已变化。") }
                    return try n.plaintext(secret)
                }
                let pool = try await CoreProcess.start(binary: binary, root: storage, node: raw, alternatives: rest)
                return (pool, id, nil)
            } catch {
                await candidate?.stop()
                if error is CancellationError || closing || cancelled() { throw CancellationError() }
                if samples[id] == nil { samples[id] = ProxySample(milliseconds: nil) }
            }
        }
        if samples.values.contains(where: { $0.milliseconds != nil }) {
            throw Problem(profile?.needsRegion == true ? "「\(group.name)」没有可用且符合地区要求的出口，已取消启动。" : "代理组初始化失败，已取消启动。")
        }
        throw Problem("「\(group.name)」所有节点均未通过 HTTP 204 检测，已取消启动。未使用系统网络。")
    }
}
