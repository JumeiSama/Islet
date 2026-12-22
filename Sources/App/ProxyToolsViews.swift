import SwiftUI

// 两个标签页共用关闭入口。耗时任务归当前页管理，关闭面板或切走时取消后续工作。
struct ProxyToolsPanel: View {
    @ObservedObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var sources = true

    init(store:Store) { self.store = store }

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text("代理池管理").font(.title2.bold())
                Spacer()
                LensPicker(label:"代理池管理",value:$sources,items:[(true,"订阅源"),(false,"节点与测速")],expand:false)
                Spacer()
                Button("关闭") { dismiss() }.buttonStyle(ActionStyle(primary:false,compact:true))
                    .keyboardShortcut(.cancelAction)
            }
            if sources { ProxySourceList(store:store) }
            else { ProxyNodeList(store:store) }
        }
        .padding(20).frame(width:860,height:566).background(Color.pane)
        .textFieldStyle(.roundedBorder).tint(Color.sea)
    }
}

private struct ProxySourceList: View {
    @ObservedObject var store:Store
    @State private var editing:ProxySource?
    @State private var showEditor = false
    @State private var removing:ProxySource?
    @State private var preview:ProxyUpdate?
    @State private var loading:UUID?
    @State private var job:Task<Void,Never>?
    @State private var message = ""
    @State private var failed = false

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text("定时检查仅在 Islet 运行时通过系统网络获取订阅。应用变更前需手动确认。")
                    .foregroundStyle(Color.secondaryInk)
                Spacer()
                Button("添加订阅") { editing = nil; showEditor = true }
                    .buttonStyle(ActionStyle(compact:true))
            }
            ScrollView {
                LazyVStack(spacing:0) {
                    ForEach(store.proxyConfig.sources) { source in
                        row(source)
                        Divider()
                    }
                }
            }
            .overlay {
                if store.proxyConfig.sources.isEmpty {
                    ContentUnavailableView("尚未保存订阅",systemImage:"link",
                                           description:Text("添加 HTTPS 地址，保存后点「检查并预览」导入节点。"))
                }
            }.board()
            HStack {
                if loading != nil {
                    ProgressView().controlSize(.small)
                    Text("检查中…")
                    Button("取消检查") { job?.cancel() }
                } else {
                    Text(message.isEmpty ? "订阅地址加密保存在本机。移除订阅会保留节点、备注和环境绑定。" : message)
                        .foregroundStyle(failed ? Color.danger : Color.secondaryInk).lineLimit(2)
                }
                Spacer()
            }.frame(minHeight:26)
        }
        .sheet(isPresented:$showEditor) { ProxySourceEditor(store:store,source:editing) }
        .sheet(item:$preview) { plan in
            ProxyUpdateView(store:store,plan:plan) { count in
                message = "已应用 \(count) 项变更，原环境绑定已保留。"
                failed = false
            }
        }
        .alert("移除订阅源？",isPresented:Binding(get:{ removing != nil },set:{ if !$0 { removing = nil } }),
               presenting:removing) { source in
            Button("取消",role:.cancel) {}
            Button("移除",role:.destructive) {
                do { try store.removeProxySource(source.id); failed = false; message = "已移除订阅，原节点仍可使用。" }
                catch { failed = true; message = error.localizedDescription }
            }
        } message:{ source in Text("将删除「\(source.name)」的加密地址并停止检查，所有节点和绑定都会保留。") }
        .onDisappear { job?.cancel() }
    }

    private func row(_ source:ProxySource) -> some View {
        HStack(spacing:12) {
            VStack(alignment:.leading,spacing:6) {
                HStack {
                    Text(source.name).font(.headline).lineLimit(1)
                    Text(source.hours == 0 ? "仅手动" : "每 \(source.hours) 小时")
                        .font(.caption).foregroundStyle(Color.sea)
                }
                Text("\(source.members.count) 个关联节点  ·  " +
                     (source.checked.map { "上次检查 " + $0.formatted(date:.abbreviated,time:.shortened) } ?? "尚未检查"))
                    .foregroundStyle(Color.secondaryInk).font(.callout)
                if let failure = source.failure {
                    Text("检查失败 · \(failure)").foregroundStyle(Color.danger).lineLimit(2)
                } else if source.checked != nil {
                    Text("待处理 \(source.pending)  ·  源中缺失 \(source.missing.count)  ·  提示 \(source.warnings)")
                        .foregroundStyle(source.missing.isEmpty && source.warnings == 0 ? Color.sea : Color.orange)
                }
            }
            Spacer()
            Button(loading == source.id ? "正在检查…" : "检查并预览") {
                loading = source.id
                failed = false
                message = ""
                job = Task {
                    defer { loading = nil; job = nil }
                    do { preview = try await store.previewProxySource(source.id) }
                    catch { if !Task.isCancelled { failed = true; message = error.localizedDescription } }
                }
            }.buttonStyle(ActionStyle(primary:false,compact:true)).disabled(loading != nil)
            Button("编辑") { editing = source; showEditor = true }.disabled(loading == source.id)
            Button("移除",role:.destructive) { removing = source }.disabled(loading == source.id)
        }.padding(15)
    }
}

private struct ProxySourceEditor: View {
    @ObservedObject var store:Store
    let source:ProxySource?
    @Environment(\.dismiss) private var dismiss
    @State private var name:String
    @State private var hours:Int
    @State private var address = ""
    @State private var error = ""

    init(store:Store,source:ProxySource?) {
        self.store = store
        self.source = source
        _name = State(initialValue:source?.name ?? "")
        _hours = State(initialValue:source?.hours ?? 0)
    }

    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            Text(source == nil ? "添加订阅" : "编辑订阅").font(.title2.bold())
            TextField("订阅别名（本地明文，请勿填写令牌）",text:$name)
            // 编辑时不把已有秘密解密回填，留空表示仅改变别名或计划。
            SecureField(source == nil ? "https://…" : "留空保留原地址，粘贴新地址可替换",text:$address)
            Picker("自动检查",selection:$hours) {
                ForEach(ProxySource.intervals,id:\.self) { n in
                    Text(n == 0 ? "关闭，仅手动" : "每 \(n) 小时").tag(n)
                }
            }
            Text("地址使用本机钥匙串密钥加密。仅接受最终 HTTPS 地址，不跟随重定向。开启后，到期会在管理器运行时检查，不会自动替换节点。")
                .foregroundStyle(Color.secondaryInk).fixedSize(horizontal:false,vertical:true)
            if !error.isEmpty { Text(error).foregroundStyle(Color.danger) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    do {
                        try store.saveProxySource(id:source?.id,name:name,address:address,hours:hours)
                        address = ""
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.buttonStyle(ActionStyle(compact:true)).disabled(name.trimmed.isEmpty || (source == nil && address.trimmed.isEmpty))
            }
        }.padding(22).frame(width:480).textFieldStyle(.roundedBorder)
    }
}

extension ProxyUpdate: Identifiable {
    var id:UUID { source.id }
}

private struct ProxyUpdateView: View {
    @ObservedObject var store:Store
    let plan:ProxyUpdate
    let applied:(Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selection:Set<UUID>
    @State private var confirming = false
    @State private var risk = false
    @State private var error = ""
    @State private var hideSame = true

    init(store:Store,plan:ProxyUpdate,applied:@escaping (Int) -> Void) {
        self.store = store
        self.plan = plan
        self.applied = applied
        // 替换旧出口和关闭证书校验都要显式选择；完全相同的独立节点可选择关联。
        _selection = State(initialValue:Set(plan.changes.filter(\.safeDefault).map(\.id)))
    }

    private var chosen:[ProxyChange] { plan.changes.filter { selection.contains($0.id) } }
    private var unsafe:Bool { chosen.contains { $0.item?.insecure == true } }
    private var summary:String {
        let updates = chosen.filter { $0.action == .replace }
        let count = updates.reduce(0) { $0 + $1.profiles.count }
        return "共 \(chosen.count) 项，其中替换 \(updates.count) 个节点，影响 \(count) 个已绑定环境（含回收站）。保留原绑定，后续启动使用更新后的配置。缺失节点不会删除。"
    }

    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("更新预览 · " + plan.source.name).font(.title2.bold()).lineLimit(1)
                Spacer()
                Toggle("隐藏相同项",isOn:$hideSame)
                Button("选全部安全项") {
                    selection = Set(plan.changes.filter { $0.editable && $0.item?.insecure == false }.map(\.id))
                }
                Button("清空") { selection.removeAll() }
            }
            Text("可选 \(plan.source.pending) 项  ·  源中缺失 \(plan.source.missing.count) 项  ·  提示 \(plan.source.warnings) 条。仅更新勾选项，缺失或归属其他源的节点保持原样。")
                .foregroundStyle(Color.secondaryInk).lineLimit(2)
            ScrollView {
                LazyVStack(alignment:.leading,spacing:0) {
                    ForEach(plan.issues.indices,id:\.self) { i in
                        Text(plan.issues[i]).foregroundStyle(.orange).padding(6)
                    }
                    ForEach(plan.changes.filter { !hideSame || $0.action != .unchanged }) { row in
                        changeRow(row)
                        Divider()
                    }
                    if hideSame && plan.changes.allSatisfy({ $0.action == .unchanged }) {
                        Text("节点配置与本地相同。").foregroundStyle(.secondary).padding()
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }.board()
            if unsafe {
                Toggle("我了解所选节点会跳过证书校验，仍要应用",isOn:$risk).foregroundStyle(.orange)
            }
            if !error.isEmpty { Text(error).foregroundStyle(Color.danger).lineLimit(2) }
            HStack {
                Text("已选 \(selection.count) 项").monospacedDigit()
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("核对并应用…") { confirming = true }.buttonStyle(ActionStyle(compact:true))
                    .disabled(selection.isEmpty || (unsafe && !risk))
            }
        }.padding(20).frame(width:790,height:510).background(Color.pane)
        .onChange(of:selection) { _,_ in risk = false }
        .alert("确认更新「\(plan.source.name)」？",isPresented:$confirming) {
            Button("取消",role:.cancel) {}
            Button("确认应用") {
                do {
                    try store.applyProxyUpdate(plan,selected:selection,confirmed:true,allowInsecure:risk)
                    applied(selection.count)
                    dismiss()
                } catch { self.error = error.localizedDescription }
            }
        } message:{ Text(summary) }
    }

    private func changeRow(_ row:ProxyChange) -> some View {
        HStack(alignment:.top,spacing:10) {
            Toggle(row.action.rawValue,isOn:Binding(get:{ selection.contains(row.id) },set:{ on in
                if on { selection.insert(row.id) } else { selection.remove(row.id) }
            })).toggleStyle(.checkbox).disabled(!row.editable).frame(width:108,alignment:.leading)
            VStack(alignment:.leading,spacing:4) {
                if let old = row.old {
                    Text("\(old.name) · \(old.kind.uppercased()) · \(old.server):\(String(old.port))")
                        .foregroundStyle(row.action == .replace ? Color.secondaryInk : Color.primary)
                }
                if let new = row.item, row.action == .replace || row.action == .add {
                    Text((row.action == .replace ? "→ " : "") + "\(new.name) · \(new.kind.uppercased()) · \(new.server):\(String(new.port))")
                    if let old = row.old, old.name == new.name && old.server == new.server && old.port == new.port {
                        Text("认证或其他连接参数有变化").foregroundStyle(.orange)
                    }
                }
                if row.item?.insecure == true { Text("跳过证书校验").foregroundStyle(.orange) }
                if !row.profiles.isEmpty {
                    Text("绑定环境 · " + row.profiles.joined(separator:"、")).foregroundStyle(Color.sea)
                }
            }.fixedSize(horizontal:false,vertical:true)
            Spacer(minLength:0)
        }.padding(10).textSelection(.enabled)
    }
}

private struct ProxyNodeList: View {
    @ObservedObject var store:Store
    @State private var search = ""
    @State private var attention = false
    @State private var selection = Set<UUID>()
    @State private var editing:SavedNode?
    @State private var job:Task<Void,Never>?
    @State private var failed = Set<UUID>()
    @State private var detail:SavedNode?
    @State private var completed = 0
    @State private var total = 0
    @State private var failures = 0

    var body: some View {
        let config = store.proxyConfig
        // 每次界面刷新只构建一次来源索引，避免在每个节点行内遍历整个订阅列表。
        let sources = Dictionary(config.sources.flatMap { source in source.members.map { ($0,source) } },
                                 uniquingKeysWith:{ first,_ in first })
        let nodes = store.library.nodes.filter { node in
            let note = config.notes[node.id]
            let source = sources[node.id]
            let lastFailed = config.history?[node.id]?.first.map { $0.milliseconds == nil } ?? false
            if attention && !lastFailed && !failed.contains(node.id) && note?.reminder() == nil &&
                source?.missing.contains(node.id) != true && source?.failure == nil { return false }
            guard !search.trimmed.isEmpty else { return true }
            let fields = [node.name,node.server,node.kind,source?.name,note?.group,note?.memo,note?.tags.joined(separator:" ")]
            return fields.compactMap { $0 }.contains { $0.localizedCaseInsensitiveContains(search.trimmed) }
        }
        VStack(alignment:.leading,spacing:10) {
            HStack {
                TextField("搜索名称、地址、来源、分组、标签或备注",text:$search)
                Toggle("仅看提醒",isOn:$attention)
                Button("全选结果") { selection = Set(nodes.map(\.id)) }
                Button("清空") { selection.removeAll() }
            }.disabled(job != nil)
            ScrollView {
                LazyVStack(spacing:0) {
                    ForEach(nodes) { node in
                        nodeRow(node,note:config.notes[node.id] ?? ProxyNote(),source:sources[node.id])
                        Divider()
                    }
                }
            }.board().overlay {
                if nodes.isEmpty { ContentUnavailableView("没有符合条件的节点",systemImage:"network") }
            }
            Text("通过所选节点依次请求 \(ProxyCheck.target)，显示 HTTP 204 耗时。失败也可能是检测站点不可达。")
                .font(.caption).foregroundStyle(Color.secondaryInk)
            HStack {
                Text("已选 \(selection.count) 项（含隐藏项）").monospacedDigit()
                if total > 0 { Text("已测 \(completed)/\(total) · 失败 \(failures)").monospacedDigit() }
                Spacer()
                if job != nil {
                    ProgressView().controlSize(.small)
                    Button("停止后续测速") { job?.cancel() }
                } else {
                    Button("测速所选节点") { start() }.buttonStyle(ActionStyle(compact:true))
                        .disabled(selection.isEmpty || store.checking != nil || !store.ready)
                }
            }
            if !store.ready { Text("未找到内置 Mihomo，无法测速。").foregroundStyle(Color.danger) }
        }
        .onDisappear { job?.cancel() }
        .sheet(item:$editing) { node in ProxyNoteEditor(store:store,node:node) }
        .sheet(item:$detail) { node in ProxyHistory(store:store,node:node) }
    }

    private func nodeRow(_ node:SavedNode,note:ProxyNote,source:ProxySource?) -> some View {
        HStack(spacing:12) {
            Toggle("选取 \(node.name)",isOn:Binding(get:{ selection.contains(node.id) },set:{ on in
                if on { selection.insert(node.id) } else { selection.remove(node.id) }
            })).labelsHidden().toggleStyle(.checkbox).disabled(job != nil)
            VStack(alignment:.leading,spacing:4) {
                HStack {
                    Text(node.name).font(.headline).lineLimit(1)
                    if let label = note.reminder() { Text(label).foregroundStyle(.orange) }
                    if source?.missing.contains(node.id) == true { Text("源中缺失").foregroundStyle(Color.danger) }
                    if source?.failure != nil { Text("订阅检查失败").foregroundStyle(Color.danger) }
                }
                Text([node.kind.uppercased(),node.server + ":" + String(node.port),source?.name ?? "",note.group,
                      note.tags.map { "#" + $0 }.joined(separator:" ")].filter { !$0.isEmpty }.joined(separator:" · "))
                    .lineLimit(1).foregroundStyle(Color.secondaryInk)
                if !note.memo.isEmpty { Text(note.memo).font(.callout).lineLimit(1).help(note.memo) }
            }
            Spacer()
            if store.checking == node.id { Text("测速中…") }
            else if failed.contains(node.id) { Text("未连通").foregroundStyle(Color.danger) }
            else if let ms = store.latency[node.id] { Text("\(ms) ms").foregroundStyle(Color.sea) }
            else if let sample = store.proxyConfig.history?[node.id]?.first {
                Text(sample.milliseconds.map { "上次 \($0) ms" } ?? "上次未连通").foregroundStyle(.secondary)
            }
            Button("记录") { detail = node }.help("查看测速历史和环境绑定")
            Button("编辑") { editing = node }
        }.padding(12)
    }

    private func start() {
        let ids = store.library.nodes.map(\.id).filter { selection.contains($0) }
        total = ids.count
        completed = 0
        failures = 0
        job = Task {
            defer { job = nil }
            await store.measureProxies(ids) { id,ms in
                completed += 1
                if ms == nil { failed.insert(id); failures += 1 }
                else { failed.remove(id) }
            }
        }
    }
}

private struct ProxyNoteEditor: View {
    @ObservedObject var store:Store
    let node:SavedNode
    @Environment(\.dismiss) private var dismiss
    @State private var note:ProxyNote
    @State private var tags:String
    @State private var error = ""

    init(store:Store,node:SavedNode) {
        self.store = store
        self.node = node
        let value = store.proxyConfig.notes[node.id] ?? ProxyNote()
        _note = State(initialValue:value)
        _tags = State(initialValue:value.tags.joined(separator:"，"))
    }

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text(node.name).font(.title2.bold()).lineLimit(1)
            TextField("分组",text:$note.group)
            TextField("标签，用中英文逗号分隔",text:$tags)
            TextField("备注（保存在本机，请勿填写密码）",text:$note.memo,axis:.vertical).lineLimit(3...6)
            HStack {
                Toggle("设置到期日",isOn:Binding(get:{ note.expiry != nil },set:{ note.expiry = $0 ? Date() : nil }))
                if note.expiry != nil {
                    DatePicker("到期日",selection:Binding(get:{ note.expiry ?? Date() },set:{ note.expiry = $0 }),
                               displayedComponents:.date).labelsHidden()
                }
            }
            Text("到期前 7 天起在节点列表提醒，不会自动停用或取消绑定。").foregroundStyle(Color.secondaryInk)
            if !error.isEmpty { Text(error).foregroundStyle(Color.danger) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    do {
                        note.tags = tags.components(separatedBy:CharacterSet(charactersIn:",，"))
                        try store.saveProxyNote(note,for:node.id)
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.buttonStyle(ActionStyle(compact:true))
            }
        }.padding(22).frame(width:470).textFieldStyle(.roundedBorder)
    }
}

private struct ProxyHistory:View {
    @ObservedObject var store:Store
    let node:SavedNode
    @Environment(\.dismiss) var dismiss
    var body:some View {
        let samples = store.proxyConfig.history?[node.id] ?? []
        let bound = store.library.profiles.filter { store.library.uses($0,node:node.id) }
        let times = samples.compactMap(\.milliseconds)
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Label(node.name,systemImage:"chart.bar").font(.title2.bold()).lineLimit(1)
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("绑定 \(bound.count) 个环境 · 当前运行 \(bound.filter { store.states[$0.id] != nil }.count) 个")
            if !bound.isEmpty {
                ScrollView { Text(bound.map(\.name).joined(separator:"、")).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading) }
                    .frame(maxHeight:70)
            }
            Text("最近 \(samples.count) 次检测 · 连通 \(times.count) 次" +
                 (times.isEmpty ? "" : " · 平均 \(times.reduce(0,+) / times.count) ms")).font(.headline)
            List(Array(samples.enumerated()),id:\.offset) { _,sample in
                HStack {
                    Text(sample.date.formatted(date:.abbreviated,time:.standard))
                    Spacer()
                    Text(sample.milliseconds.map { "\($0) ms" } ?? "未连通").monospacedDigit()
                }
            }.overlay { if samples.isEmpty { Text("尚无检测记录").foregroundStyle(.secondary) } }
            Text("保留最近 12 次手动检测。用时包含 HTTP 请求，检测失败也可能由目标站点引起。").font(.callout).foregroundStyle(.secondary)
        }.padding(22).frame(width:490,height:430)
    }
}
