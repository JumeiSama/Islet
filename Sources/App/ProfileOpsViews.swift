import SwiftUI

enum WorkspacePanel: String, Identifiable {
    case sheets, vault, disk, recycle, service, tasks, proxies, windows, addons
    case backup, cookies, links, groups, packages
    var id: String { rawValue }
    @MainActor @ViewBuilder func panel(_ store:Store, selection:Set<UUID> = []) -> some View {
        switch self {
        case .backup: EnvironmentBackupPanel(store:store,selection:selection)
        case .cookies: CookiePanel(store:store,selection:selection)
        case .links: DefaultLinksPanel(store:store)
        case .groups: ProxyGroupPanel(store:store)
        case .packages: LocalPackagePanel(store:store)
        case .sheets: SheetsPanel(store:store)
        case .vault: VaultPanel(store:store)
        case .disk: DiskPanel(store:store)
        case .recycle: RecyclePanel(store:store)
        case .service: LocalServicePanel(store:store,service:store.localService)
        case .tasks: TaskPanel(store:store)
        case .proxies: ProxyToolsPanel(store:store)
        case .windows: WindowToolsPanel(store:store)
        case .addons: AddonToolsPanel(store:store)
        }
    }
}

struct ProfileDetailsFields:View {
    @ObservedObject var store:Store
    @Binding var profile:Profile
    // 保留输入中的尾逗号直到用户完成编辑，避免每次击键都被标准化后吃掉分隔符。
    @State private var draft:String?
    var body:some View {
        TextField("标签",text:Binding(get:{ draft ?? (profile.tags ?? []).joined(separator:"，") },
            set:{ draft = $0; profile.tags = Profile.parseTags($0) }),prompt:Text("用逗号分隔，最多 12 个"))
        TextField("备注",text:Binding(get:{ profile.note ?? "" },set:{ profile.note = $0 }),prompt:Text("最多 500 字，请勿填写密码"),axis:.vertical)
            .lineLimit(1...3)
            .onChange(of:profile.browser) { _,_ in profile.kernelPin = nil }
        if KernelFeed.browsers.contains(profile.browser) {
            let releases = store.track(profile.browser).installed
            Picker("内核版本",selection:$profile.kernelPin) {
                Text("跟随内核管理").tag(nil as String?)
                Text("随包版 · " + (KernelFeed.version(binary:profile.browser.binary) ?? "未安装")).tag(Optional("bundled"))
                ForEach(releases,id:\.sha256) { r in Text("固定 " + r.label).tag(Optional(r.sha256)) }
                if let pin = profile.kernelPin, pin != "bundled", !releases.contains(where:{ $0.sha256 == pin }) {
                    Text("锁定的版本已缺失").tag(Optional(pin))
                }
            }
            if profile.kernelPin != nil {
                Text("固定版本不跟随全局切换。随包版会随安装包更换。切换前请备份环境。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        if let date = profile.updated {
            LabeledContent("最近启动",value:date.formatted() + " · 累计 " + String(profile.launchCount ?? 0) + " 次")
        }
    }
}

private struct RecyclePanel:View {
    @ObservedObject var store:Store
    @Environment(\.dismiss) var dismiss
    @State private var selected = Set<UUID>()
    @State private var purge:RecycledProfile?
    @State private var message = ""
    var body:some View {
        let items = store.library.recycled ?? []
        VStack(alignment:.leading,spacing:14) {
            Label("环境回收站",systemImage:"trash").font(.title2.bold())
            Text("保留原目录及配置，直到手动移出。恢复时保留原标识，同名环境将自动改名。").foregroundStyle(.secondary)
            List(items,selection:$selected) { item in
                HStack {
                    ProfileBadge(id:item.id,motif:.sea)
                    VStack(alignment:.leading) {
                        Text(item.profile.name).fontWeight(.medium)
                        Text(item.profile.browser.rawValue + " · " + item.removed.formatted()).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("移到废纸篓",role:.destructive) { purge = item }.buttonStyle(.borderless)
                }.tag(item.id).padding(.vertical,4)
            }.overlay { if items.isEmpty { ContentUnavailableView("回收站为空",systemImage:"trash") } }
            if !message.isEmpty { Text(message).foregroundStyle(.red) }
            HStack {
                Button("全选") { selected = Set(items.map(\.id)) }.disabled(items.isEmpty)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("恢复所选（\(selected.count)）") {
                    do { try store.restoreProfiles(selected); selected.removeAll(); message = "" }
                    catch { message = error.localizedDescription }
                }.disabled(selected.isEmpty).buttonStyle(.borderedProminent)
            }
        }.padding(22).frame(width:610,height:450)
        .alert("从 Islet 移除回收项？",isPresented:Binding(get:{ purge != nil },set:{ if !$0 { purge = nil } }),presenting:purge) { item in
            Button("取消",role:.cancel) {}
            Button("移除",role:.destructive) {
                do { try store.discardRecycled(item.id); selected.remove(item.id); message = "" }
                catch { message = error.localizedDescription }
            }
        } message: { item in Text("「\(item.profile.name)」的目录将移到系统废纸篓，环境配置无法再从此处恢复。") }
    }
}

private struct TaskPanel:View {
    @ObservedObject var store:Store
    @Environment(\.dismiss) var dismiss
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            Text("最近一次批量任务").font(.title2.bold())
            if let task = store.batch {
                HStack {
                    Text(task.start ? "启动环境" : "停止环境")
                    Spacer()
                    Text("\(task.completed) / \(task.ids.count) · 失败 \(task.problems.count)").monospacedDigit()
                }
                ProgressView(value:Double(task.completed),total:Double(max(1,task.ids.count)))
                List(Array(task.ids.enumerated()),id:\.element) { index,id in
                    HStack {
                        Text(store.library.profiles.first { $0.id == id }?.name ?? "已移除").lineLimit(1)
                        Spacer()
                        Text(task.problems[id] ?? (index < task.completed ? "完成" : task.cancelled ? "已取消" : index == task.completed ? "处理中" : "等待中"))
                            .foregroundStyle(task.problems[id] == nil ? Color.secondary : .orange)
                    }
                }
                HStack {
                    if task.finished && !task.problems.isEmpty {
                        Button("重试失败项") { Task { await store.runBatch(Set(task.problems.keys),start:task.start) } }
                    } else if !task.finished { Button("取消后续任务") { store.batch?.cancelled = true } }
                    Spacer()
                    Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            } else { Button("关闭") { dismiss() } }
        }.padding(24).frame(width:570,height:420)
    }
}

private struct LocalServicePanel:View {
    @ObservedObject var store: Store
    @ObservedObject var service: LocalService
    @Environment(\.dismiss) private var dismiss
    @State private var control = false
    @State private var edits = false
    @State private var reveal = false
    @State private var error = ""
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Label("本机 API",systemImage:"network").font(.title2.bold())
                Spacer()
                Text(service.message).foregroundStyle(.secondary)
            }
            Text("仅允许本机访问。每次开启后生成临时令牌，关闭服务或退出 Islet 后失效。仅向信任的本机工具提供令牌。")
            Toggle("允许启动和停止环境",isOn:$control).disabled(service.active)
            Toggle("允许查看出口名称、新建、编辑和回收环境",isOn:$edits).disabled(service.active)
            Text(service.active ? "如需更改权限，请先停止服务。重新开启后令牌会更新。" : "默认只读。接口不会返回 Cookie、代理凭据、首页或备注。")
                .font(.callout).foregroundStyle(.secondary)
            if let port = service.port {
                Text("http://127.0.0.1:" + String(port)).monospaced().textSelection(.enabled)
                DisclosureGroup("显示临时令牌",isExpanded:$reveal) {
                    Text(service.token).font(.system(.body,design:.monospaced)).textSelection(.enabled)
                }
            }
            GroupBox("HTTP/1.1 · Authorization: Bearer <令牌>") {
                VStack(alignment:.leading,spacing:6) {
                    Text("GET   /v1/status")
                    Text("GET   /v1/profiles\nGET   /v1/profiles/{id}")
                    if edits {
                        Text("GET   /v1/exits\nPOST  /v1/profiles\nPUT / PATCH / DELETE  /v1/profiles/{id}")
                    }
                    if control { Text("POST  /v1/profiles/{id}/start\nPOST  /v1/profiles/{id}/stop") }
                }.monospaced().frame(maxWidth:.infinity,alignment:.leading).padding(8)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            HStack {
                Button(service.active ? "停止服务" : "开启服务") {
                    do {
                        error = ""; reveal = false
                        if service.active { service.stop() } else { try service.start(store,allowControl:control,allowEdits:edits) }
                    } catch { self.error = error.localizedDescription }
                }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(24).frame(width:540).onAppear { control = service.control; edits = service.writeProfiles }
    }
}

// 只保留每行的计数和总量，不显示浏览文件名。每轮按顺序处理，单项失败仍保留其他结果。
private struct DiskPanel:View {
    @ObservedObject var store:Store
    @Environment(\.dismiss) private var dismiss
    @State private var rows = [UUID:UsageRow]()
    @State private var failures = [UUID:String]()
    @State private var chosen = Set<UUID>()
    @State private var types = Set(VaultCache.allCases)
    @State private var job:Task<Void,Never>?
    @State private var status = ""
    @State private var confirm = false
    private func size(_ count:Int64) -> String {
        // 系统格式化器在某些地区会把零写成英文单词。固定零值，方便逐行核对清理结果。
        count == 0 ? "0 B" : ByteCountFormatter.string(fromByteCount:count,countStyle:.file)
    }
    private var eligible:Set<UUID> {
        Set(store.library.profiles.compactMap { p in
            (rows[p.id]?.selected(types) ?? 0) > 0 && store.states[p.id] == nil && !store.maintenance.contains(p.id) && store.testing != p.id ? p.id : nil
        })
    }
    private var targets:Set<UUID> { chosen.intersection(eligible) }
    private var selectedSize:Int64 { targets.reduce(0) { $0 + (rows[$1]?.selected(types) ?? 0) } }
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Label("环境空间与批量缓存清理",systemImage:"internaldrive").font(.title2.bold())
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction).disabled(job != nil)
            }
            Text("按文件大小统计已停止的环境目录。仅清理可重新生成的缓存，保留书签、登录数据、历史和网站存储。")
                .foregroundStyle(.secondary)
            HStack {
                ForEach(VaultCache.allCases) { type in
                    Toggle(type.rawValue,isOn:Binding(get:{ types.contains(type) },set:{ on in
                        if on { types.insert(type) } else { types.remove(type) }
                    }))
                }
                Spacer()
                Button("全选可清理项") { chosen = eligible }.disabled(eligible.isEmpty)
                Button("清空选择") { chosen.removeAll() }
            }.disabled(job != nil)
            let available = eligible
            List(store.library.profiles) { p in
                HStack {
                    ProfileBadge(id:p.id,motif:.sea)
                    Toggle(p.name,isOn:Binding(get:{ chosen.contains(p.id) && available.contains(p.id) },set:{ on in
                        if on { chosen.insert(p.id) } else { chosen.remove(p.id) }
                    })).disabled(job != nil || !available.contains(p.id)).lineLimit(1)
                    Spacer()
                    if let failure = failures[p.id] { Text(failure).foregroundStyle(.secondary).lineLimit(2) }
                    else if let row = rows[p.id] {
                        Text("目录 " + size(row.bytes)).monospacedDigit().frame(width:140,alignment:.trailing)
                        Text("可清理 " + size(row.selected(types))).monospacedDigit().frame(width:150,alignment:.trailing)
                    } else { Text("待统计").foregroundStyle(.secondary) }
                }.padding(.vertical,4)
            }
            HStack {
                Text(status).lineLimit(2).foregroundStyle(.secondary)
                Spacer()
                if job != nil {
                    ProgressView().controlSize(.small)
                    Button("取消后续任务") { job?.cancel() }
                } else {
                    Button("重新统计") { run(clean:false) }
                    Button("清理所选 \(targets.count) 项…",role:.destructive) { confirm = true }
                        .disabled(targets.isEmpty)
                }
            }
        }.padding(22).frame(width:760,height:510)
        .onAppear { if job == nil { run(clean:false) } }
        .onDisappear { job?.cancel() }.interactiveDismissDisabled(job != nil)
        .alert("清理 \(targets.count) 个环境的缓存？",isPresented:$confirm) {
            Button("取消",role:.cancel) {}
            Button("清理",role:.destructive) { run(clean:true) }
        } message: { Text("预计释放 \(size(selectedSize))。已清理的缓存无法撤销，之后访问网站可能需要重新下载资源。") }
    }

    private func run(clean:Bool) {
        guard job == nil else { return }
        let ids = clean ? targets : Set(store.library.profiles.map(\.id))
        let scope = types
        if !clean { rows = [:]; failures = [:] }
        chosen.removeAll()
        job = Task { @MainActor in
            defer { job = nil }
            var count = 0, failed = 0
            var reclaimed:Int64 = 0
            for id in ids {
                if Task.isCancelled || store.closing { break }
                status = "\(clean ? "正在清理" : "正在统计") \(count + 1) / \(ids.count)"
                do {
                    if clean {
                        let report = try await store.vaultCaches(id,clearing:scope)
                        reclaimed += report.values.reduce(0) { $0 + $1.bytes }
                    }
                    rows[id] = try await store.diskUsage(id)
                    failures[id] = nil
                } catch {
                    rows[id] = nil
                    failures[id] = error.localizedDescription
                    failed += 1
                }
                count += 1
            }
            status = (Task.isCancelled ? "已取消 · " : "") + "已处理 \(count) 项，跳过或失败 \(failed) 项 · " +
                (clean ? "已清理 " + size(reclaimed) : "目录共 " + size(rows.values.reduce(0) { $0 + $1.bytes }))
        }
    }
}
