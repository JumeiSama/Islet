import AppKit
import SwiftUI
import UniformTypeIdentifiers

// 维护页只保留一个入口列表。点击后仍使用与环境行、工具菜单相同的面板，
// 使权限检查、空状态、错误提示以及上次选择在各处保持一致。
struct DataCenter: View {
    @ObservedObject var store: Store
    let open: (WorkspacePanel) -> Void
    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                row(.backup, "lock.doc", "环境备份与恢复", "将所选环境加密保存，恢复时保留现有数据。")
                row(.cookies, "globe", "Cookie 管理", "按站点查看数量和保护标记，精确清除指定域。")
                row(.links, "bookmark", "默认书签", "编辑共享书签页，选择启动时打开它的环境。", count: store.library.defaultLinks?.count ?? 0)
                row(.vault, "clock.arrow.circlepath", "设置快照", "恢复原环境的部分设置，或管理每日快照。")
                row(.sheets, "tablecells", "表格导入与导出", "用 CSV 或 Excel 迁移环境配置。")
                row(.disk, "internaldrive", "空间与缓存", "统计占用，按类别清理可重新生成的缓存。")
                row(.recycle, "trash", "回收站", "恢复移除的环境，或将资料目录移到废纸篓。", count: store.library.recycled?.count ?? 0, last: true)
            }.board()
        }
        Text("备份和清理前请先停止相关环境。正在运行的其他环境可以继续使用。")
            .font(.callout).foregroundStyle(Color.secondaryInk)
    }
    @ViewBuilder private func row(
        _ item: WorkspacePanel, _ symbol: String, _ label: String, _ text: String, count: Int? = nil, last: Bool = false
    ) -> some View {
        Button {
            open(item)
        } label: {
            HStack(spacing: 16) {
                Image(systemName: symbol).frame(width: 24).font(.title3).foregroundStyle(Color.sea)
                VStack(alignment: .leading, spacing: 4) {
                    Text(label).font(.headline)
                    Text(text).foregroundStyle(Color.secondaryInk)
                }
                Spacer()
                if let count { Text(String(count)).foregroundStyle(Color.secondaryInk).monospacedDigit() }
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.secondaryInk)
            }.padding(.horizontal, 20).frame(height: 70).contentShape(Rectangle())
        }.buttonStyle(.plain)
        if !last { Divider().padding(.leading, 60) }
    }
}

struct OperationNotice: View {
    var text: String
    var failed = false
    var body: some View {
        if !text.isEmpty {
            Label(text, systemImage: failed ? "exclamationmark.triangle" : "checkmark.circle")
                .foregroundStyle(failed ? Color.danger : Color.sea)
                .font(.callout).lineLimit(3).help(text).textSelection(.enabled)
        }
    }
}

struct TargetList: View {
    @ObservedObject var store: Store
    @Binding var chosen: Set<UUID>
    var stoppedOnly = true
    var chromiumOnly = false
    var package: AddonArchive?
    @State private var filter = ""
    private var eligible: [Profile] {
        store.library.profiles.filter { !chromiumOnly || $0.browser == .isletChromium }
    }
    var body: some View {
        let filtered = eligible.filter { p in
            filter.isEmpty
                || [p.name, p.group, p.browser.rawValue].contains { $0.localizedCaseInsensitiveContains(filter) }
        }
        let available = Set(eligible.filter { !stoppedOnly || store.idle($0.id) }.map(\.id))
        let visible = available.intersection(filtered.map(\.id))
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("搜索环境、分组或浏览器", text: $filter).textFieldStyle(.roundedBorder).frame(maxWidth: 250)
                Spacer()
                let active = chosen.intersection(available)
                let hidden = active.subtracting(visible).count
                Text("已选 \(active.count)" + (hidden > 0 ? " · 其中 \(hidden) 项隐藏" : ""))
                    .monospacedDigit().foregroundStyle(Color.secondaryInk)
                Button("选择可用项") { chosen.formUnion(visible) }.disabled(visible.isEmpty)
                Button("清空") { chosen.removeAll() }.disabled(chosen.isEmpty)
            }
            List(filtered) { p in
                let usable = available.contains(p.id)
                Toggle(
                    isOn: Binding(
                        get: { usable && chosen.contains(p.id) },
                        set: { on in
                            if on { chosen.insert(p.id) } else { chosen.remove(p.id) }
                        })
                ) {
                    HStack(spacing: 10) {
                        ProfileBadge(id: p.id, motif: .sea)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name).fontWeight(.medium)
                            Text((p.group.isEmpty ? "未分组" : p.group) + " · " + p.browser.rawValue)
                                .font(.callout).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        if let package { Text(assignment(p, package)).font(.callout) }
                        Text(store.workspaceStatus(p.id)).foregroundStyle(.secondary)
                    }.contentShape(Rectangle()).lineLimit(1).padding(.vertical, 3)
                }.toggleStyle(.checkbox).disabled(!usable).help(p.name + " · " + p.id.uuidString)
            }.listStyle(.inset).overlay {
                if filtered.isEmpty {
                    ContentUnavailableView(
                        chromiumOnly && eligible.isEmpty ? "请先创建 IsletChromium 环境" : "没有匹配的环境",
                        systemImage: "rectangle.stack")
                }
            }
        }.onChange(of: available, initial: true) { _, ids in chosen.formIntersection(ids) }
    }

    private func assignment(_ p: Profile, _ item: AddonArchive) -> String {
        guard let rule = store.library.packages?.first(where: { $0.owner == p.id && $0.group == item.group }) else {
            return "未分配"
        }
        let version = store.addonConfig.archives.first(where: { $0.id == rule.archive })?.snapshot.version ?? "归档缺失"
        return (rule.enabled ? "已启用 " : "已停用 ") + version
    }
}

struct EnvironmentBackupPanel: View {
    @ObservedObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: Set<UUID>
    @State private var restore = false
    @State private var password = ""
    @State private var repeated = ""
    @State private var file: URL?
    @State private var job: Task<Void, Never>?
    @State private var operation = UUID()
    @State private var progress = ""
    @State private var cancelling = false
    @State private var failed = false
    @State private var status = ""
    @State private var trusted = false
    @State private var review: RestorePreview?

    init(store: Store, selection: Set<UUID>) {
        self.store = store
        _chosen = State(initialValue: selection)
    }
    #if ISLET_RENDER
    // 离屏渲染只用合成条目。不给截图代码提供真实环境包、密码或节点数据。
    init(store: Store, sample: RestorePreview) {
        self.store = store
        _chosen = State(initialValue: [])
        _restore = State(initialValue: true)
        _review = State(initialValue: sample)
        _file = State(initialValue: URL(fileURLWithPath: "/示例工作区.isletenv"))
        _trusted = State(initialValue: true)
    }
    #endif
    private var valid: Bool {
        if restore && review != nil { return file != nil && trusted }
        guard password.trimmed.count >= 12 && password.utf8.count <= 1024 else { return false }
        return restore ? file != nil && trusted : (!chosen.isEmpty && password.utf8.elementsEqual(repeated.utf8))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("环境备份与恢复", systemImage: "lock.doc").font(.title2.bold())
                Spacer()
                Picker("操作", selection: $restore) {
                    Text("创建备份").tag(false)
                    Text("恢复副本").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 200).disabled(job != nil)
            }
            Group {
                if let review, restore {
                    restoreDetails(review)
                } else if restore {
                    Text("每次恢复都创建独立副本。同名环境自动改名，本机已有的默认书签保持不变。")
                        .foregroundStyle(Color.secondaryInk)
                    HStack {
                        Button("选择环境包…") { selectFile() }
                        Text(file?.lastPathComponent ?? "未选择 .isletenv 文件").lineLimit(1).truncationMode(.middle).help(
                            file?.path ?? "")
                    }
                    Divider()
                    Text("恢复前请确认来源").font(.headline)
                    Text("环境包可能包含登录会话、浏览器设置、扩展和代理凭据。其他 Mac 可能需要重新登录或补装锁定的内核版本。恢复的本地 ZIP 扩展默认停用。")
                        .fixedSize(horizontal: false, vertical: true).foregroundStyle(Color.secondaryInk)
                    Toggle("我信任这个环境包的来源", isOn: $trusted).disabled(file == nil)
                    Spacer()
                } else {
                    Text("包含已停止环境的浏览器目录、配置、关联出口和扩展。请妥善保管密码和备份，丢失密码将无法恢复。")
                        .fixedSize(horizontal: false, vertical: true).foregroundStyle(Color.secondaryInk)
                    TargetList(store: store, chosen: $chosen, stoppedOnly: job == nil)
                }
                if review == nil {
                    HStack {
                        SecureField("备份密码，至少 12 个字符", text: $password)
                        if !restore { SecureField("再次输入密码", text: $repeated) }
                    }
                    if !password.isEmpty && password.trimmed.count < 12 {
                        Text("密码至少 12 个字符。").font(.callout).foregroundStyle(Color.danger)
                    } else if password.utf8.count > 1024 {
                        Text("密码最多 1024 个 UTF-8 字节。").font(.callout).foregroundStyle(Color.danger)
                    } else if !restore && !repeated.isEmpty && !password.utf8.elementsEqual(repeated.utf8) {
                        Text("两次输入的密码不一致。").font(.callout).foregroundStyle(Color.danger)
                    }
                }
            }.disabled(job != nil)
            HStack {
                if let job {
                    ProgressView().controlSize(.small)
                    Text(cancelling ? "正在取消并清理临时文件…" : !restore ? "正在加密写入…" :
                         review == nil ? "正在读取清单…" : "正在验证并恢复…")
                    if !cancelling { Text(progress).foregroundStyle(Color.secondaryInk).monospacedDigit() }
                    Spacer()
                    Button("取消操作") {
                        cancelling = true
                        job.cancel()
                    }.disabled(cancelling)
                } else {
                    OperationNotice(text: status, failed: failed)
                    Spacer(minLength: 12)
                    if review != nil {
                        Button("返回") { resetReview() }.keyboardShortcut(.cancelAction)
                    } else {
                        Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
                    }
                    Button(!restore ? "加密备份…" : review == nil ? "预览清单" : "恢复为新环境") { perform() }
                        .buttonStyle(.borderedProminent).disabled(!valid)
                }
            }
        }.padding(24).frame(width: 700, height: 530, alignment: .topLeading)
            .interactiveDismissDisabled(job != nil)
            .onChange(of: restore) { _, _ in
                resetReview()
                file = nil
            }
    }

    @ViewBuilder private func restoreDetails(_ review: RestorePreview) -> some View {
        let renamed = review.items.filter { $0.original != $0.destination }.count
        let size = ByteCountFormatter.string(fromByteCount: review.bytes, countStyle: .file)
        let room = review.available.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "未知"
        HStack {
            Text(file?.lastPathComponent ?? "环境包").fontWeight(.medium).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text("环境包 \(size) · 目标磁盘可用 \(room)").monospacedDigit().foregroundStyle(Color.secondaryInk)
        }
        if review.capacityWarning {
            Label("可用空间小于环境包，建议先释放空间再恢复。", systemImage: "exclamationmark.triangle")
                .foregroundStyle(Color.danger).font(.callout)
        }
        HStack {
            Text("将创建 \(review.items.count) 个环境").font(.headline)
            if renamed > 0 { Text("其中 \(renamed) 个同名，已自动改名").foregroundStyle(Color.sea) }
            Spacer()
            Text("\(review.nodes) 个节点 · \(review.groups) 个代理组").foregroundStyle(Color.secondaryInk)
        }
        List(review.items) { item in
            HStack(spacing: 10) {
                ProfileBadge(id: item.id, motif: .sea)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.destination).fontWeight(.medium).lineLimit(1).truncationMode(.middle).help(item.destination)
                    if item.original != item.destination {
                        Text("原名 \(item.original)").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                if item.pinned {
                    Label("已锁定版本", systemImage: "pin").font(.callout).foregroundStyle(Color.secondaryInk)
                }
                Text(item.browser).foregroundStyle(Color.secondaryInk)
            }.padding(.vertical, 4)
        }.listStyle(.inset)
        if review.packages > 0 {
            Label("\(review.packages) 项本地扩展将停用，恢复后可在扩展中心重新授权。", systemImage: "puzzlepiece.extension")
                .font(.callout)
        }
        Text("已验证清单，尚未写入。恢复时将逐个核验文件，实际占用可能与包大小不同。原环境会保留。")
            .font(.callout).foregroundStyle(Color.secondaryInk).fixedSize(horizontal: false, vertical: true)
    }
    private func resetReview() {
        review = nil
        password = ""
        repeated = ""
        trusted = false
        status = ""
    }
    private func selectFile() {
        let open = NSOpenPanel()
        open.allowedContentTypes = [UTType(filenameExtension: "isletenv") ?? .data]
        guard open.runModal() == .OK else { return }
        resetReview()
        file = open.url
    }
    private func perform() {
        guard valid && job == nil else { return }
        let url: URL
        if restore {
            guard let file else { return }
            url = file
        } else {
            let save = NSSavePanel()
            save.nameFieldStringValue = "Islet-\(Int(Date().timeIntervalSince1970)).isletenv"
            save.allowedContentTypes = [UTType(filenameExtension: "isletenv") ?? .data]
            save.message = "选择资料库以外的新文件名，已有文件不会被覆盖。"
            guard save.runModal() == .OK, let destination = save.url else { return }
            url = destination
        }
        let secret = password
        let ids = chosen
        let token = UUID()
        let confirmed = review
        let previewOnly = restore && confirmed == nil
        // 预览通过后仅在本面板保留用户已键入的密码，避免再次输入。返回、切换、
        // 取消或第二次确认时清空。任务本地副本在操作完成后随任务释放。
        if !previewOnly { password = ""; repeated = ""; trusted = false }
        status = ""
        operation = token
        progress = ""
        cancelling = false
        // 旧任务的延迟回调不得更新下一个任务。进度只显示文件数和总量，避免泄露具体路径。
        let report: BackupProgress = { count, bytes in
            Task { @MainActor in
                guard operation == token, job != nil else { return }
                progress = "\(count) 个文件 · " + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            }
        }
        job = Task { @MainActor in
            defer {
                job = nil
                progress = ""
                cancelling = false
            }
            do {
                if previewOnly {
                    review = try await store.previewEnvironments(from: url, password: secret)
                    return
                }
                let result: BackupResult
                if let confirmed {
                    result = try await store.importEnvironments(from: url, password: secret, review: confirmed, progress: report)
                    resetReview()
                    file = nil
                } else {
                    result = try await store.backupEnvironments(ids, to: url, password: secret, progress: report)
                }
                failed = false
                status = (restore ? "已恢复 " : "已备份 ") + result.summary
            } catch is CancellationError {
                if restore { resetReview() }
                status = "操作已取消"
                failed = false
            } catch {
                if restore { resetReview() }
                failed = true
                status = error.localizedDescription
            }
        }
    }
}

struct CookiePanel: View {
    @ObservedObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var current: UUID?
    @State private var records: [SiteRecord]?
    @State private var filter = ""
    @State private var busy = false
    private struct Removal: Identifiable {
        let id = UUID()
        let owner: UUID
        let name: String
        let rows: [SiteRecord]
        var total: Int64 { rows.reduce(0) { $0 + $1.total } }
    }
    @State private var confirm: Removal?
    @State private var selected = Set<String>()
    @State private var message = ""
    @State private var failed = false

    init(store: Store, selection: Set<UUID>) {
        self.store = store
        let profiles = store.library.profiles
        let target =
            profiles.first(where: { selection.contains($0.id) && store.idle($0.id) }) ?? profiles.first(where: {
                store.idle($0.id)
            }) ?? profiles.first
        _current = State(initialValue: target?.id)
        #if ISLET_RENDER
            // 离屏验收只用保留示例域名。生产版始终等待用户明确点击“读取站点”。
            _records = State(initialValue: [
                SiteRecord(host: ".example.org", total: 6, secure: 6, httpOnly: 2),
                SiteRecord(host: "calendar.example", total: 4, secure: 4, httpOnly: 1),
                SiteRecord(host: "design.example", total: 2, secure: 2, httpOnly: 1),
                SiteRecord(host: "docs.example", total: 5, secure: 5, httpOnly: 2),
                SiteRecord(host: "example.org", total: 1, secure: 1, httpOnly: 0),
            ])
            _selected = State(initialValue: ["calendar.example", "docs.example"])
        #endif
    }
    private var filtered: [SiteRecord] {
        (records ?? []).filter { filter.isEmpty || $0.host.localizedCaseInsensitiveContains(filter) }
    }
    private var available: Bool {
        guard let current else { return false }
        return store.idle(current) && store.library.profiles.contains { $0.id == current }
    }
    var body: some View {
        let rows = filtered
        VStack(alignment: .leading, spacing: 14) {
            Label("Cookie 管理", systemImage: "globe").font(.title2.bold())
            Text("仅读取已停止环境的域名、数量和标记。导出文件含站点名称，请留意分享范围。")
                .foregroundStyle(Color.secondaryInk)
            HStack {
                if let current { ProfileBadge(id: current, motif: .sea) }
                Picker("环境", selection: $current) {
                    if current == nil { Text("请选择环境").tag(nil as UUID?) }
                    ForEach(store.library.profiles) { p in
                        Text("\(p.name) · \(p.browser.rawValue) · \(store.workspaceStatus(p.id))").tag(Optional(p.id))
                    }
                }.labelsHidden().frame(maxWidth: 320).disabled(busy)
                Button(records == nil ? "读取站点" : "刷新") { load() }.disabled(!available || busy)
                Spacer()
                TextField("搜索完整域或关键字", text: $filter).frame(width: 200).disabled(busy || records == nil)
            }
            VStack(spacing: 0) {
                HStack {
                    Image(systemName: "checkmark.square").frame(width: 18).accessibilityHidden(true)
                    Text("站点域名").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Cookie 数").frame(width: 80, alignment: .trailing)
                    Text("Secure").frame(width: 78, alignment: .trailing)
                    Text("HttpOnly").frame(width: 78, alignment: .trailing)
                    Text("操作").frame(width: 70, alignment: .trailing)
                }.font(.callout).foregroundStyle(Color.secondaryInk).padding(.horizontal, 16).frame(height: 36).background(
                    Color.pane)
                Divider()
                if busy {
                    ProgressView("处理中…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if !available || records == nil || rows.isEmpty {
                    ContentUnavailableView(
                        current == nil
                            ? "请先创建环境"
                            : !available
                                ? "请先停止环境并结束维护"
                                : records == nil ? "选择环境后读取站点" : filter.isEmpty ? "暂无 Cookie 记录" : "没有匹配的站点",
                        systemImage: "globe"
                    ).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(rows) { row in
                                HStack {
                                    Toggle(
                                        "选择 \(row.host)",
                                        isOn: Binding(
                                            get: { selected.contains(row.host) },
                                            set: { on in
                                                if on { selected.insert(row.host) } else { selected.remove(row.host) }
                                            })
                                    ).toggleStyle(.checkbox).labelsHidden().frame(width: 18)
                                        .disabled(
                                            !selected.contains(row.host) && selected.count >= SiteInventory.batchLimit)
                                    Text(row.host).lineLimit(1).truncationMode(.middle).frame(
                                        maxWidth: .infinity, alignment: .leading
                                    ).help(row.host).textSelection(.enabled)
                                    Text(String(row.total)).frame(width: 80, alignment: .trailing)
                                    Text(String(row.secure)).frame(width: 78, alignment: .trailing)
                                    Text(String(row.httpOnly)).frame(width: 78, alignment: .trailing)
                                    Button("清除…", role: .destructive) { review([row]) }.buttonStyle(.borderless)
                                        .foregroundStyle(Color.danger).frame(width: 70, alignment: .trailing)
                                        .accessibilityLabel("清除 \(row.host) 的 Cookie")
                                }.monospacedDigit().padding(.horizontal, 16).frame(height: 38)
                                Divider()
                            }
                        }
                    }
                }
            }.frame(maxHeight: .infinity).board()
            if let records, available && !busy {
                HStack {
                    Text("\(rows.count) / \(records.count) 个域 · \(rows.reduce(Int64(0)) { $0 + $1.total }) 条 Cookie")
                        .monospacedDigit().foregroundStyle(Color.secondaryInk)
                    Spacer()
                    if !selected.isEmpty {
                        Button("取消选择") { selected.removeAll() }
                        Button("清除 \(selected.count) 个域…", role: .destructive) {
                            review(rows.filter { selected.contains($0.host) })
                        }.foregroundStyle(Color.danger)
                    } else {
                        Button("选择当前结果") { selected = Set(rows.map(\.host)) }
                            .disabled(rows.isEmpty || rows.count > SiteInventory.batchLimit)
                            .help("每次最多选择 \(SiteInventory.batchLimit) 个域。可先搜索，再选择结果。")
                    }
                    Button("导出当前统计…") { export(rows) }.disabled(rows.isEmpty)
                }
            }
            HStack {
                OperationNotice(text: message, failed: failed)
                Spacer()
                Button("完成") { dismiss() }.disabled(busy).keyboardShortcut(.cancelAction)
            }
        }.padding(24).frame(width: 720, height: 530, alignment: .topLeading)
            .interactiveDismissDisabled(busy)
            .onChange(of: current) { _, _ in reset() }
            .onChange(of: available) { _, ready in if !busy && !ready { reset() } }
            .onChange(of: store.library.profiles.map(\.id)) { _, ids in
                if let current, !ids.contains(current) { self.current = nil }
            }
            // 改动筛选时取消勾选，清除时不会包含列表中看不到的域。
            .onChange(of: filter) { _, _ in selected.removeAll() }
            .sheet(item: $confirm) { request in
                VStack(alignment: .leading, spacing: 14) {
                    Text("清除 \(request.rows.count) 个域的 Cookie？").font(.title2.bold())
                    HStack {
                        ProfileBadge(id: request.owner, motif: .sea)
                        Text(request.name).font(.headline).lineLimit(1).help(request.name)
                    }
                    Text("仅清除下列完整域名在各分区的记录。部分网站会退出登录，此操作无法撤销。")
                        .foregroundStyle(Color.secondaryInk).fixedSize(horizontal: false, vertical: true)
                    List(request.rows) { row in
                        HStack {
                            Text(row.host).textSelection(.enabled)
                            Spacer()
                            Text("\(row.total) 条").monospacedDigit()
                        }.padding(.vertical, 3)
                    }.listStyle(.inset).frame(height: min(180, CGFloat(request.rows.count) * 32 + 24))
                    HStack {
                        Spacer()
                        Button("取消", role: .cancel) { confirm = nil }.keyboardShortcut(.cancelAction)
                        Button("清除 \(request.total) 条", role: .destructive) {
                            confirm = nil
                            guard current == request.owner, available else {
                                reset()
                                return
                            }
                            load(request.rows)
                        }.disabled(current != request.owner || !available)
                    }
                }.padding(22).frame(width: 450)
            }
    }
    private func review(_ rows: [SiteRecord]) {
        guard !busy, available, !rows.isEmpty,
            let p = store.library.profiles.first(where: { $0.id == current })
        else { return }
        confirm = Removal(owner: p.id, name: p.name, rows: rows)
    }
    private func reset() {
        records = nil
        selected.removeAll()
        confirm = nil
        message = ""
        filter = ""
    }
    private func load(_ rows: [SiteRecord] = []) {
        guard let id = current, available && !busy else { return }
        busy = true
        selected.removeAll()
        message = ""
        Task { @MainActor in
            defer { busy = false }
            do {
                let result = try await store.siteRecords(id, clearing: rows)
                // 结果只属于发起读取的 UUID，不能在 API 变更列表后显示到下一个环境。
                guard id == current && available else {
                    reset()
                    return
                }
                failed = false
                records = result
                if !rows.isEmpty { message = "已清除 \(rows.count) 个域的 \(rows.reduce(Int64(0)) { $0 + $1.total }) 条 Cookie。" }
            } catch {
                records = nil
                failed = true
                message = error.localizedDescription
            }
        }
    }
    private func export(_ rows: [SiteRecord]) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Islet-Cookie统计.json"
        guard panel.runModal() == .OK, let dest = panel.url, available else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try VaultIO.write(encoder.encode(rows), to: dest)
            message = "已导出 \(rows.count) 个域的统计，不含 Cookie 值。"
            failed = false
        } catch {
            failed = true
            message = error.localizedDescription
        }
    }
}

struct DefaultLinksPanel: View {
    @ObservedObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [DefaultLink]
    @State private var chosen: Set<UUID>
    @State private var future: Bool
    @State private var showTargets = false
    @State private var merging = false
    @State private var confirm = false
    @State private var message = ""
    @State private var failed = false
    @State private var known: Set<UUID>
    @State private var discard = false
    init(store: Store) {
        self.store = store
        _entries = State(initialValue: store.library.defaultLinks ?? [])
        _future = State(initialValue: store.library.linksForNew ?? false)
        _chosen = State(initialValue: Set(store.library.profiles.filter { $0.openLinks == true }.map(\.id)))
        _known = State(initialValue: Set(store.library.profiles.map(\.id)))
    }
    private var unsaved: Bool {
        entries != (store.library.defaultLinks ?? []) || future != (store.library.linksForNew ?? false)
            || chosen != Set(store.library.profiles.filter { $0.openLinks == true }.map(\.id))
    }
    private var mergeIDs: [UUID] {
        store.library.profiles.filter { chosen.contains($0.id) && !$0.browser.isGecko && store.idle($0.id) }.map(\.id)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("默认书签", systemImage: "bookmark").font(.title2.bold())
                Spacer()
                Picker("编辑内容", selection: $showTargets) {
                    Text("书签 \(entries.count)").tag(false)
                    Text("适用环境 \(chosen.count)").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 250)
            }
            if showTargets {
                Text("勾选的环境下次启动时会在首页之外打开共享书签页。取消勾选不会删除已有书签。")
                    .foregroundStyle(Color.secondaryInk)
                Toggle("以后新建的环境也打开共享书签页", isOn: $future)
                TargetList(store: store, chosen: $chosen, stoppedOnly: false)
            } else {
                HStack {
                    Text("输入标题和 HTTP 或 HTTPS 地址。更改会同步到所有勾选的环境。").foregroundStyle(Color.secondaryInk)
                    Spacer()
                    Button("添加书签") { entries.append(DefaultLink(title: "", url: "")) }.disabled(entries.count >= 200)
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach($entries) { $item in
                                HStack(spacing: 8) {
                                    TextField("标题", text: $item.title).frame(width: 155)
                                    TextField("https://example.com", text: $item.url)
                                    Button {
                                        move(item.id, -1)
                                    } label: {
                                        Image(systemName: "arrow.up")
                                    }
                                    .disabled(item.id == entries.first?.id).accessibilityLabel("上移书签")
                                    Button {
                                        move(item.id, 1)
                                    } label: {
                                        Image(systemName: "arrow.down")
                                    }
                                    .disabled(item.id == entries.last?.id).accessibilityLabel("下移书签")
                                    Button(role: .destructive) {
                                        entries.removeAll { $0.id == item.id }
                                    } label: {
                                        Image(systemName: "minus.circle")
                                    }
                                    .accessibilityLabel("移除书签")
                                }.id(item.id)
                            }
                        }.padding(12)
                    }.board().overlay {
                        if entries.isEmpty { ContentUnavailableView("添加第一条默认书签", systemImage: "bookmark") }
                    }
                    .onChange(of: entries.count) { old, new in
                        if new > old, let id = entries.last?.id { proxy.scrollTo(id, anchor: .bottom) }
                    }
                }
            }
            Text("可将缺少的网址一次性加入已停止的 Chromium 系浏览器书签栏。Gecko 可通过 HTML 文件导入。")
                .font(.callout).foregroundStyle(Color.secondaryInk).fixedSize(horizontal: false, vertical: true)
            OperationNotice(text: message, failed: failed)
            HStack {
                Button("导出 HTML…") { export() }.disabled(entries.isEmpty)
                Button("保存并合并到 \(mergeIDs.count) 个环境…") { confirm = true }.disabled(entries.isEmpty || mergeIDs.isEmpty)
                Spacer()
                if merging { ProgressView().controlSize(.small) }
                Button("关闭") { if unsaved { discard = true } else { dismiss() } }.keyboardShortcut(.cancelAction)
                Button("保存设置") { save() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 730, height: 520).disabled(merging).interactiveDismissDisabled(merging || unsaved)
            .alert("放弃未保存的书签更改？", isPresented: $discard) {
                Button("继续编辑", role: .cancel) {}
                Button("放弃更改", role: .destructive) { dismiss() }
            }
            .onChange(of: entries) { _, _ in if unsaved { message = "" } }
            .onChange(of: chosen) { _, _ in if unsaved { message = "" } }
            .onChange(of: future) { _, _ in message = "" }
            .onChange(of: Set(store.library.profiles.map(\.id))) { _, ids in
                // 编辑期间允许通过本机接口新建或回收环境。只合入新对象的真实偏好，
                // 仍保留本面板尚未保存的勾选，避免要求用户抄写或放弃刚编辑的书签。
                let added = ids.subtracting(known)
                chosen.formIntersection(ids)
                chosen.formUnion(store.library.profiles.filter { added.contains($0.id) && $0.openLinks == true }.map(\.id))
                known = ids
            }
            .alert("保存设置并补充书签栏？", isPresented: $confirm) {
                Button("取消", role: .cancel) {}
                Button("保存并合并") { save(merge: true) }
            } message: {
                Text("将向 \(mergeIDs.count) 个已勾选且已停止的 Chromium 系环境追加缺少的网址。已有标题和目录保持不变。之后关闭共享页不会撤销合并。")
            }
    }
    private func move(_ id: UUID, _ step: Int) {
        guard let i = entries.firstIndex(where: { $0.id == id }), entries.indices.contains(i + step) else { return }
        entries.swapAt(i, i + step)
    }
    private func save(merge: Bool = false) {
        do {
            // 面板开启期间 API 仍可能创建新环境。避免旧勾选列表强行覆盖新环境的默认值。
            guard known == Set(store.library.profiles.map(\.id)) else { throw Problem("环境列表已变化，请重新打开默认书签。") }
            try store.saveLinks(entries, targets: chosen, newProfiles: future)
            entries = store.library.defaultLinks ?? []
            failed = false
            message = "已保存 \(entries.count) 条书签，适用于 \(chosen.count) 个环境。"
            guard merge else { return }
            let ids = mergeIDs
            merging = true
            Task { @MainActor in
                defer { merging = false }
                var count = 0
                var skipped = [String]()
                for id in ids {
                    do { count += try await store.mergeLinks(id) } catch {
                        skipped.append(store.library.profiles.first(where: { $0.id == id })?.name ?? "已移除环境")
                    }
                }
                failed = !skipped.isEmpty
                message =
                    "已保存，新增 \(count) 条书签。"
                    + (failed ? "未合并 \(skipped.count) 项，\(skipped.prefix(3).joined(separator:"、"))。" : "")
            }
        } catch {
            failed = true
            message = error.localizedDescription
        }
    }
    private func export() {
        do {
            let html = try DefaultLink.page(entries)
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.html]
            panel.nameFieldStringValue = "Islet-书签.html"
            guard panel.runModal() == .OK, let dest = panel.url else { return }
            try VaultIO.write(html, to: dest)
            failed = false
            message = "已导出 \(entries.count) 条书签。"
        } catch {
            failed = true
            message = error.localizedDescription
        }
    }
}
