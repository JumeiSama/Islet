import SwiftUI
import UniformTypeIdentifiers

/// 编辑器中的成员使用明确的顺序。列表筛选只隐藏候选节点，不改变已经选择的优先级，
/// 避免订阅重新排序、搜索或不同语言排序影响实际出口。
struct ProxyGroupPanel: View {
    @ObservedObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var group: ProxyGroup
    @State private var filter = ""
    @State private var message = ""
    @State private var failed = false
    @State private var confirm = false
    @State private var measuring: Task<Void, Never>?
    @State private var completed = 0
    @State private var changed = false
    @State private var discard = false
    @State private var next: ProxyGroup?

    init(store: Store) {
        self.store = store
        _group = State(initialValue: store.library.groups.first ?? ProxyGroup())
    }
    private var known: ProxyGroup? { store.library.group(group.id) }
    private var bound: [Profile] { store.library.profiles.filter { $0.proxy == group.id } }
    private var locked: Bool { bound.contains { !store.idle($0.id) } }
    private var candidates: [SavedNode] {
        let members = Set(group.members)
        return store.library.nodes.filter { node in
            !members.contains(node.id)
                && (filter.isEmpty
                    || [node.name, node.server, node.kind].contains { $0.localizedCaseInsensitiveContains(filter) })
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("代理组", systemImage: "point.3.connected.trianglepath.dotted").font(.title2.bold())
                Spacer()
                Menu(known?.name ?? "未保存的组") {
                    ForEach(store.library.groups) { existing in
                        Button(existing.name) { select(existing) }
                    }
                }.frame(maxWidth: 220).disabled(measuring != nil || store.library.groups.isEmpty)
                Button("新建组") { select(ProxyGroup()) }.disabled(measuring != nil)
            }
            Group {
                HStack(spacing: 14) {
                    TextField("组名，最多 40 字", text: $group.name)
                    Picker("启动顺序", selection: $group.policy) {
                        ForEach(ProxyGroup.Policy.allCases, id: \.self) { policy in Text(policy.title).tag(policy) }
                    }.frame(width: 250)
                }
                Toggle("运行中自动切换故障节点", isOn: $group.live)
                Text("启动前通过组内节点请求 www.gstatic.com。全部失败就取消启动。自动匹配地区或校验出口位置的环境会固定本次出口。")
                    .font(.callout).foregroundStyle(Color.secondaryInk).fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("按节点名、服务器或协议搜索", text: $filter)
                        List(candidates) { node in
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(node.name).lineLimit(1)
                                    Text(node.insecure ? "跳过证书校验，无法加入" : node.kind.uppercased() + " · " + node.server)
                                        .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Button {
                                    group.members.append(node.id)
                                } label: {
                                    Image(systemName: "plus.circle")
                                }
                                .buttonStyle(.borderless).disabled(node.insecure || group.members.count >= 16)
                                .accessibilityLabel("加入 \(node.name)")
                            }.padding(.vertical, 4)
                        }.listStyle(.inset).overlay {
                            if candidates.isEmpty {
                                Text(store.library.nodes.isEmpty ? "请先导入代理节点" : "没有其他匹配的节点").foregroundStyle(.secondary)
                            }
                        }
                    }.frame(width: 280)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("组内节点 \(group.members.count) / 16").font(.headline)
                            Spacer()
                            Text("绑定 \(bound.count) 个环境").foregroundStyle(Color.secondaryInk)
                        }.frame(height: 22)
                        List(Array(group.members.enumerated()), id: \.element) { i, id in
                            member(id, index: i)
                        }.listStyle(.inset).overlay {
                            if group.members.isEmpty { Text("从左侧添加至少两个节点").foregroundStyle(.secondary) }
                        }
                    }
                }
            }.disabled(locked || measuring != nil)
            if locked { Text("请先停止使用此组的环境并结束维护，再编辑成员或策略。").foregroundStyle(Color.secondaryInk) }
            if let last = store.library.node(known?.last) {
                Text("上次启动节点 · \(last.name)").font(.callout).foregroundStyle(Color.secondaryInk)
            }
            OperationNotice(text: message, failed: failed)
            HStack {
                if let measuring {
                    ProgressView(value: Double(completed), total: Double(max(1, group.members.count))).frame(width: 200)
                    Text("\(completed) / \(group.members.count)").monospacedDigit()
                    Button("停止后续检测") { measuring.cancel() }
                } else {
                    Button("检测全部成员") { test() }.disabled(group.members.isEmpty || store.checking != nil)
                    Button("删除组…", role: .destructive) { confirm = true }.disabled(known == nil || locked)
                }
                Spacer()
                Button("关闭") { if changed { discard = true } else { dismiss() } }.keyboardShortcut(.cancelAction).disabled(
                    measuring != nil)
                Button("保存代理组") { save() }.buttonStyle(.borderedProminent)
                    .disabled(measuring != nil || group.name.trimmed.isEmpty || group.members.count < 2 || locked)
            }
        }.padding(24).frame(width: 760, height: 560).interactiveDismissDisabled(measuring != nil || changed)
            .alert("放弃未保存的组设置并关闭？", isPresented: $discard) {
                Button("继续编辑", role: .cancel) {}
                Button("放弃更改", role: .destructive) { dismiss() }
            }
            .onChange(of: group) { _, value in
                changed = value != (store.library.group(value.id) ?? ProxyGroup(id: value.id))
                if changed { message = "" }
            }
            .alert("删除代理组？", isPresented: $confirm) {
                Button("取消", role: .cancel) {}
                Button("删除组", role: .destructive) { save(remove: true) }
            } message: {
                Text("会保留所有原始代理节点。已绑定的代理组需要先解除绑定。")
            }
            .alert(
                "放弃未保存的组设置？", isPresented: Binding(get: { next != nil }, set: { if !$0 { next = nil } }), presenting: next
            ) { item in
                Button("取消", role: .cancel) {}
                Button("放弃更改", role: .destructive) { switchTo(item) }
            }
    }
    @ViewBuilder private func member(_ id: UUID, index: Int) -> some View {
        let last = store.proxyConfig.history?[id]?.first
        let name = store.library.node(id)?.name ?? "节点缺失"
        HStack(spacing: 10) {
            Text(String(index + 1)).foregroundStyle(.secondary).monospacedDigit()
            VStack(alignment: .leading, spacing: 2) {
                Text(name).lineLimit(1)
                if let last {
                    Text(
                        (last.milliseconds.map { "\($0) ms" } ?? "连接失败") + " · "
                            + last.date.formatted(date: .abbreviated, time: .shortened)
                    )
                    .font(.caption).foregroundStyle(last.milliseconds == nil ? Color.danger : Color.secondaryInk).lineLimit(
                        1)
                } else {
                    Text("未检测").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button {
                group.members.swapAt(index, index - 1)
            } label: {
                Image(systemName: "arrow.up")
            }
            .disabled(index == 0).accessibilityLabel("上移 \(name)")
            Button {
                group.members.swapAt(index, index + 1)
            } label: {
                Image(systemName: "arrow.down")
            }
            .disabled(index == group.members.count - 1).accessibilityLabel("下移 \(name)")
            Button {
                group.members.removeAll { $0 == id }
            } label: {
                Image(systemName: "minus.circle")
            }.accessibilityLabel("移出 \(name)")
        }.buttonStyle(.borderless).padding(.vertical, 4)
    }
    private func select(_ value: ProxyGroup) {
        if changed { next = value } else { switchTo(value) }
    }
    private func switchTo(_ value: ProxyGroup) {
        group = value
        filter = ""
        message = ""
        changed = false
    }
    private func save(remove: Bool = false) {
        do {
            try store.editGroup(group, remove: remove)
            switchTo(remove ? (store.library.groups.first ?? ProxyGroup()) : (store.library.group(group.id) ?? group))
            failed = false
            message = remove ? "已删除代理组，原节点已保留。" : "已保存。可以在编辑环境或批量管理中选择此组。"
        } catch {
            failed = true
            message = error.localizedDescription
        }
    }
    private func test() {
        guard measuring == nil else { return }
        completed = 0
        message = ""
        measuring = Task { @MainActor in
            defer { measuring = nil }
            var success = 0
            await store.measureProxies(group.members) { _, ms in
                if ms != nil { success += 1 }
                completed += 1
            }
            failed = completed != group.members.count || success < completed
            message = "已检测 \(completed) 个，\(success) 个通过，\(completed-success) 个失败。" + (Task.isCancelled ? "已取消剩余检测。" : "")
        }
    }
}

/// 显式选版本、目标、确认权限三步缺一不可。使用独立确认而不是导入即部署，
/// 从备份恢复、回退到旧版和同名新包都不能继承之前的确认。
struct LocalPackagePanel: View {
    @ObservedObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var picked: UUID?
    @State private var chosen = Set<UUID>()
    @State private var confirmed = false
    @State private var busy = false
    @State private var message = ""
    @State private var failed = false
    @State private var remove = false

    init(store: Store, item: AddonArchive? = nil) {
        self.store = store
        _picked = State(initialValue: (item ?? store.addonConfig.archives.first(where: \.selected))?.id)
    }
    private var archive: AddonArchive? { store.addonConfig.archives.first { $0.id == picked } }
    private var assigned: Set<UUID> {
        Set((store.library.packages ?? []).filter { $0.group == archive?.group }.map(\.owner)).intersection(chosen)
    }
    private var active: Set<UUID> {
        Set((store.library.packages ?? []).filter { $0.enabled && $0.group == archive?.group }.map(\.owner)).intersection(
            chosen)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("本地扩展分配", systemImage: "puzzlepiece.extension").font(.title2.bold())
                Spacer()
                Button("导入 ZIP…") { choose() }
            }
            Text("仅限已停止的 IsletChromium 环境和 Manifest V3。按清单名称分配，选择同名版本会在下次启动时替换现有版本。")
                .font(.callout).foregroundStyle(Color.secondaryInk).fixedSize(horizontal: false, vertical: true)
            if let archive {
                Picker("扩展与版本", selection: $picked) {
                    ForEach(store.addonConfig.archives) { item in
                        Text(item.name + " · " + item.snapshot.version + " · " + item.digest.prefix(8)).tag(
                            Optional(item.id))
                    }
                }
                HStack {
                    Text("声明权限 \(archive.snapshot.permissions.count) 项").fontWeight(.medium)
                    Spacer()
                    Text("SHA-256 " + archive.digest).font(.system(size: 10, design: .monospaced)).textSelection(.enabled)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        if archive.snapshot.permissions.isEmpty { Text("清单未声明常见权限。请自行核对来源和代码。") }
                        ForEach(archive.snapshot.permissions, id: \.self) { p in Text(p).textSelection(.enabled) }
                    }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 80).board()
                TargetList(store: store, chosen: $chosen, stoppedOnly: !busy, chromiumOnly: true, package: archive)
                Toggle("我信任这个 ZIP 的来源，并已核对版本和权限", isOn: $confirmed)
            } else {
                ContentUnavailableView(
                    "先导入要分配的 ZIP", systemImage: "shippingbox", description: Text("导入只会保存归档。确认来源和权限后才能启用。"))
            }
            OperationNotice(text: message, failed: failed)
            HStack(spacing: 10) {
                if archive != nil {
                    Button("撤销分配…", role: .destructive) { remove = true }.disabled(assigned.isEmpty)
                    Button("停用所选") { apply(false) }.disabled(active.isEmpty)
                }
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
                if archive != nil {
                    Button("启用或更新 \(chosen.count) 项") { apply(true) }
                        .buttonStyle(.borderedProminent).disabled(chosen.isEmpty || !confirmed)
                }
            }
        }.padding(24).frame(width: 740, height: 580).disabled(busy).interactiveDismissDisabled(busy)
            .onChange(of: picked) { _, _ in
                confirmed = false
                message = ""
            }
            .onChange(of: chosen) { _, _ in confirmed = false }
            .alert("撤销所选环境的扩展分配？", isPresented: $remove) {
                Button("取消", role: .cancel) {}
                Button("撤销分配", role: .destructive) { apply(false, remove: true) }
            } message: {
                Text("将从 \(assigned.count) 个环境撤销此名称下的分配，保留 ZIP 原包。再次分配可能获得新的扩展标识。")
            }
    }
    private func choose() {
        let open = NSOpenPanel()
        open.allowedContentTypes = [.zip]
        open.resolvesAliases = false
        guard open.runModal() == .OK, let url = open.url else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let item = try await store.importAddonZIP(url)
                picked = item.id
                confirmed = false
                failed = false
            } catch {
                failed = true
                message = error.localizedDescription
            }
        }
    }
    private func apply(_ enabled: Bool, remove: Bool = false) {
        let ids = enabled ? chosen : remove ? assigned : active
        guard let archive, !ids.isEmpty, !busy, !enabled || confirmed else { return }
        busy = true
        confirmed = false
        Task { @MainActor in
            defer { busy = false }
            do {
                try await store.assignPackage(archive, targets: ids, enabled: enabled, remove: remove)
                failed = false
                message =
                    enabled
                    ? "已分配 \(archive.snapshot.version) 到 \(ids.count) 个环境。下次启动后，若首页未生效请刷新页面。"
                    : "已为 \(ids.count) 个环境" + (remove ? "撤销分配。" : "停用扩展。")
            } catch {
                failed = true
                message = error.localizedDescription
            }
        }
    }
}
