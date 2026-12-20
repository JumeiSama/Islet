import Foundation

// 这些类型只包含可序列化的元数据。文件位置、商店网络访问、浏览器安装
// 都由平台适配层负责，Windows 版本也可以沿用相同的部署记录和判断逻辑。
public struct AddonBookmark: Identifiable, Codable {
    public var id = UUID()
    public let label, code: String
    public let gecko: Bool
    public init(id:UUID = UUID(), label:String, code:String, gecko:Bool) {
        self.id = id
        self.label = label
        self.code = code
        self.gecko = gecko
    }
}

public struct LocalAddon: Hashable {
    public let name, version, state: String
    public var identifier: String
    public init(name:String, version:String, state:String, identifier:String = "") {
        self.name = name
        self.version = version
        self.state = state
        self.identifier = identifier
    }
}

public struct AddonDeployment: Codable, Identifiable {
    public let id: UUID
    public var targets: Set<UUID>
    public var minimum: String
    public var identifier: String
    public var pending: Set<UUID>
    public var previousMinimums: [String]?
    public init(id:UUID, targets:Set<UUID>, minimum:String, identifier:String, pending:Set<UUID>, previousMinimums:[String]? = nil) {
        self.id = id
        self.targets = targets
        self.minimum = minimum
        self.identifier = identifier
        self.pending = pending
        self.previousMinimums = previousMinimums
    }

    // 将业务判断和显示文字分离，改动 UI 语言不会改变是否打开安装页。
    // Chromium 会保留旧目录。只比较同一 ID 的数字版本，并明确区分文件与启用状态。
    public enum Assessment: Equatable {
        case missing, unknown, installed(LocalAddon), outdated(LocalAddon), meets(LocalAddon)
        public var needsReview: Bool {
            switch self {
            case .missing, .outdated: return true
            default: return false
            }
        }
    }

    public func assess(_ rows: [LocalAddon]) -> Assessment {
        let copies = rows.filter { $0.identifier == identifier }
        guard !copies.isEmpty else { return .missing }
        if minimum.isEmpty, copies.count == 1 { return .installed(copies[0]) }
        let numeric = copies.compactMap { row in ReleaseNumber(row.version).map { ($0, row) } }
        guard numeric.count == copies.count, let (version, row) = numeric.max(by: { $0.0 < $1.0 }) else {
            return .unknown
        }
        guard !minimum.isEmpty else { return .installed(row) }
        guard let target = ReleaseNumber(minimum) else { return .unknown }
        return version < target ? .outdated(row) : .meets(row)
    }

    public func status(_ rows: [LocalAddon]) -> String {
        switch assess(rows) {
        case .missing: return "未检测到"
        case .unknown: return "版本需核对"
        case .installed(let row): return "\(row.version) · \(row.state)"
        case .outdated(let row): return "\(row.version) · 需升级"
        case .meets(let row): return "\(row.version) · 版本达标" + (row.state == "停用" ? " · 停用" : "")
        }
    }

    // 恢复旧的最低版本要求不应降级已安装的扩展，也无需把当前要求留在菜单里。
    public func history(changingTo value: String) -> [String] {
        let candidates = [minimum] + (previousMinimums ?? [])
        var seen = Set([value, ""])
        return Array(candidates.filter { seen.insert($0).inserted }.prefix(10))
    }
}
