import Darwin
import Foundation

/// 一份分配对应一个环境中某个扩展的一个确定版本。导入同名新版不会自动授予权限。
/// 目录只取随机 UUID，升级沿用原路径，避免没有公钥的本地扩展每次重启都变成新 ID。
struct LocalPackage: Codable, Equatable, Identifiable {
    var id = UUID()
    var owner: UUID
    var archive: UUID
    var group: String
    var enabled: Bool
}

extension Store {
    func assignPackage(_ item: AddonArchive, targets: Set<UUID>, enabled: Bool, remove: Bool = false) async throws {
        // 归档的“选用”标记随版本选择变化，不属于安装包身份；回退时核对 ID 和摘要。
        guard !closing, !targets.isEmpty,
            addonConfig.archives.contains(where: { $0.id == item.id && $0.digest == item.digest && $0.group == item.group })
        else { throw Problem("请重新选择归档版本和目标。") }
        let profiles = library.profiles.filter { targets.contains($0.id) }
        guard profiles.count == targets.count, profiles.allSatisfy({ $0.browser == .isletChromium }) else {
            throw Problem("本地 ZIP 部署仅适用于 IsletChromium，其他浏览器请使用商店分配。")
        }
        for p in profiles { try verifyIdle(p) }
        maintenance.formUnion(targets)
        defer { maintenance.subtract(targets) }
        if !remove && enabled {
            let root = storage
            try await Task.detached { try item.checkForDeployment(root) }.value
        }
        guard !closing,
            addonConfig.archives.contains(where: { $0.id == item.id && $0.digest == item.digest && $0.group == item.group })
        else { throw Problem("扩展已变化，请重试。") }
        let removed = (library.packages ?? []).filter { targets.contains($0.owner) && $0.group == item.group }
        try update { lib in
            var list = lib.packages ?? []
            for p in profiles {
                if let i = list.firstIndex(where: { $0.owner == p.id && $0.group == item.group }) {
                    if remove {
                        list.remove(at: i)
                    } else {
                        if enabled { list[i].archive = item.id }
                        list[i].enabled = enabled
                    }
                } else if enabled && !remove {
                    list.append(LocalPackage(owner: p.id, archive: item.id, group: item.group, enabled: true))
                }
            }
            guard Dictionary(grouping: list.filter(\.enabled), by: \.owner).values.allSatisfy({ $0.count <= 32 }) else {
                throw Problem("每个环境最多启用 32 个本地扩展，请先停用其他扩展。")
            }
            lib.packages = list
        }
        if remove || !enabled { discardInstalledCopies(removed) }
    }

    // 已停用、撤销或从回收站移除时，只清除管理器自己的展开副本。
    // 永久保留已核验的 ZIP，以便用户重新授权或回退。不能因临时目录清理失败而恢复加载。
    func discardInstalledCopies(_ rules: [LocalPackage]) {
        guard !rules.isEmpty else { return }
        let root = storage.root.appendingPathComponent("ManagedAddons")
        guard let fd = try? VaultIO.directory(root) else { return }
        defer { close(fd) }
        for rule in rules {
            let name = rule.id.uuidString
            guard let entry = try? VaultIO.info(fd, name), entry.st_mode & S_IFMT == S_IFDIR else { continue }
            try? FileManager.default.removeItem(at: root.appendingPathComponent(name))
        }
    }

    func managedPackagePaths(_ p: Profile) async throws -> [String] {
        let selected = (library.packages ?? []).filter { $0.owner == p.id && $0.enabled }
        guard !selected.isEmpty else { return [] }
        guard p.browser == .isletChromium, selected.count <= 32 else {
            throw Problem("请选择 IsletChromium，每个环境最多启用 32 个本地扩展。")
        }
        let root = storage
        let archives = addonConfig.archives
        return try await Task.detached {
            try selected.map { rule in
                guard let item = archives.first(where: { $0.id == rule.archive && $0.group == rule.group }) else {
                    throw Problem("已启用的本地扩展缺少归档，请先停用或重新分配。")
                }
                return try item.install(root, slot: rule.id)
            }
        }.value
    }
}

extension Library {
    /// 表格、编辑器和保存逻辑共用同一份所有者集合。未初始化的目录也要保护，
    /// 因为本地扩展与商店分配都只对特定浏览器有效。
    var assignedBrowsers: Set<UUID> {
        Set((deployments ?? []).flatMap(\.targets)).union((packages ?? []).map(\.owner))
    }

    // 加载时校验归档 ID、目标和分配槽的一致性。两个规则若复用同一随机目录，
    // 停用其中一个可能误删另一个的副本，必须在展开扩展之前拒绝这类损坏的索引。
    func validateLocalPackages() throws {
        let items = addonTools?.archives ?? []
        let rules = packages ?? []
        let invalid = Problem("本地扩展索引不一致，请检查归档与环境备份。")
        guard Set(items.map(\.id)).count == items.count, Set(items.map(\.digest)).count == items.count,
            Set(rules.map(\.id)).count == rules.count
        else { throw invalid }
        let archives = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.group) })
        let environments = profiles + (recycled ?? []).map(\.profile)
        let allowed = Set(environments.filter { $0.browser == .isletChromium }.map(\.id))
        var assigned = [UUID: Set<String>]()
        var enabled = [UUID: Int]()
        for item in rules {
            guard archives[item.archive] == item.group, allowed.contains(item.owner),
                assigned[item.owner, default: []].insert(item.group).inserted
            else { throw invalid }
            if item.enabled {
                enabled[item.owner, default: 0] += 1
                guard enabled[item.owner, default: 0] <= 32 else { throw invalid }
            }
        }
    }
}
