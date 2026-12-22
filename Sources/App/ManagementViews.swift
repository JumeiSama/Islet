import SwiftUI
import ApplicationServices

struct BatchEditor: View {
    @ObservedObject var store:Store
    @Environment(\.dismiss) private var dismiss
    @State private var create = true
    @State private var prefix = "工作区"
    @State private var count = 3
    @State private var first = 1
    @State private var templateID:UUID?
    private var template:EnvironmentTemplate? { store.library.templates?.first { $0.id == templateID } }
    @State private var browser:Browser = .isletGecko
    @State private var group = ""
    @State private var homepage = ""
    @State private var size = ""
    @State private var changeGroup = false
    @State private var changeHome = false
    @State private var changeSize = false
    @State private var rename = false
    @State private var changeTags = false
    @State private var changeNote = false
    @State private var changeProxy = false
    @State private var tags = ""
    @State private var note = ""
    @State private var proxy: UUID?
    @State private var selection = Set<UUID>()
    @State private var search = ""
    @State private var error = ""
    // 从环境表带入选择时直接进入修改页，使用副本使取消操作不影响原选择。
    init(store:Store,selected:Set<UUID> = []) {
        self.store = store
        _selection = State(initialValue:selected)
        _create = State(initialValue:selected.isEmpty)
    }
    private var names:[String] {
        (first..<(first+count)).map { prefix.trimmed + String(format:" %03d",$0) }
    }
    private var choices:[Profile] {
        store.library.profiles.filter {
            store.states[$0.id] == nil && store.testing != $0.id && !store.maintenance.contains($0.id) &&
            (search.isEmpty || $0.group.localizedCaseInsensitiveContains(search) || $0.name.localizedCaseInsensitiveContains(search))
        }
    }
    private func save() {
        do {
            let fields = BatchFields(group:create || changeGroup ? group : nil,
                                     homepage:create || changeHome ? homepage : nil,
                                     size:create || changeSize ? size : nil,
                                     tags:changeTags ? Profile.parseTags(tags) : nil,
                                     note:changeNote ? note : nil, prefix:rename && !create ? prefix : nil,
                                     first:first, changeProxy:changeProxy, proxy:proxy)
            if create { try store.createProfiles(names,browser:browser,fields:fields,template:template) }
            else { try store.editProfiles(selection,fields:fields) }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            Text("批量管理").font(.title2.bold())
            LensPicker(label:"操作",value:$create,items:[(true,"新建环境"),(false,"修改环境")])
                .onChange(of:create) { _,_ in error = "" }
            if create {
                Grid(alignment:.leading,horizontalSpacing:16,verticalSpacing:12) {
                    if let items = store.library.templates, !items.isEmpty {
                        GridRow {
                            Text("配置模板")
                            Picker("模板",selection:$templateID) {
                                Text("空白环境").tag(nil as UUID?)
                                ForEach(items) { t in Text(t.name).tag(Optional(t.id)) }
                            }.labelsHidden().onChange(of:templateID) { _,_ in
                                let base = template?.settings ?? Profile(browser:.isletGecko)
                                browser = base.browser; group = base.group; size = base.size; homepage = base.homepage
                            }
                        }
                    }
                    GridRow { Text("名称前缀"); TextField("工作区",text:$prefix) }
                    GridRow {
                        Text("连续编号")
                        HStack {
                            Stepper("起始 \(first)",value:$first,in:1...9999)
                            Stepper("数量 \(count)",value:$count,in:1...100)
                        }
                    }
                    GridRow {
                        Text("浏览器")
                        Picker("浏览器",selection:$browser) {
                            ForEach(Browser.allCases,id:\.self) { b in
                                Text(b.rawValue + (store.binaryFor(b) == nil ? " · 未安装" : "")).tag(b)
                            }
                        }.labelsHidden().disabled(template != nil)
                    }
                }
                Text("\(names.first ?? "")  →  \(names.last ?? "")").foregroundStyle(Color.sea).lineLimit(1)
                Text("使用独立空目录，未指定代理时使用系统网络。").foregroundStyle(.secondary)
            } else {
                HStack {
                    TextField("筛选已停止的环境或分组",text:$search)
                    Button("全选结果") { selection.formUnion(choices.map(\.id)) }
                    Button("清空") { selection.removeAll() }
                }
                List(choices,selection:$selection) { p in
                    HStack { Text(p.name); Spacer(); Text(p.group).foregroundStyle(.secondary) }.tag(p.id)
                }.frame(height:100)
                Text("已选 \(selection.count) 个环境，含隐藏的选择。只改勾选项，留空会清除该项。").foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                if !create { Toggle("修改分组",isOn:$changeGroup) }
                TextField("分组",text:$group).disabled(!create && !changeGroup)
            }
            HStack {
                if !create { Toggle("修改首页",isOn:$changeHome) }
                TextField("启动首页（http 或 https）",text:$homepage).disabled(!create && !changeHome)
            }
            HStack {
                if !create { Toggle("修改尺寸",isOn:$changeSize) }
                Picker("窗口大小",selection:$size) {
                    Text("浏览器默认").tag("")
                    ForEach(Profile.sizes,id:\.self) { Text($0).tag($0) }
                }.disabled(!create && !changeSize)
            }
            if !create {
                HStack {
                    Toggle("批量改名",isOn:$rename)
                    TextField("名称前缀",text:$prefix).disabled(!rename)
                    Stepper("起始 \(first)",value:$first,in:1...9999).disabled(!rename)
                }
            }
            HStack {
                Toggle("设置标签",isOn:$changeTags)
                TextField("替换全部标签，用逗号分隔",text:$tags).disabled(!changeTags)
            }
            HStack {
                Toggle("设置备注",isOn:$changeNote)
                TextField("备注",text:$note).disabled(!changeNote)
            }
            HStack {
                Toggle("设置代理",isOn:$changeProxy)
                Picker("网络出口",selection:$proxy) {
                    Text("系统网络（同时关闭自动地区匹配）").tag(nil as UUID?)
                    ForEach(store.library.groups) { item in
                        Text("代理组 · \(item.name) · \(item.members.count) 个节点").tag(Optional(item.id))
                    }
                    ForEach(store.library.nodes) { node in
                        Text("\(node.name) · \(node.server):\(String(node.port))").tag(Optional(node.id))
                    }
                }.disabled(!changeProxy)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red).lineLimit(2) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.buttonStyle(ActionStyle(primary:false)).keyboardShortcut(.cancelAction)
                Button(create ? "创建 \(count) 个环境" : "修改 \(selection.count) 个环境") { save() }
                    .buttonStyle(ActionStyle())
                    .disabled(create ? prefix.trimmed.isEmpty : selection.isEmpty || !(changeGroup || changeHome || changeSize || changeProxy || changeTags || changeNote || rename))
            }
        }.textFieldStyle(.roundedBorder).padding(20).frame(width:610).tint(Color.sea)
    }
}

struct ExtensionCenter: View {
    @ObservedObject var store:Store
    @State private var search = ""
    @State private var rows:[UUID:[LocalAddon]] = [:]
    @State private var failed = Set<UUID>()
    @State private var chosen:Profile?
    @State private var code = ""
    @State private var alias = ""
    @State private var feedback = ""
    @State private var refreshing = false
    @State private var deploying = false
    // 只在打开面板、停止环境或手动刷新时读取。不要在滚动中重复解码磁盘文件。
    private func refresh() async {
        refreshing = true
        let profiles = store.library.profiles, storage = store.storage
        let data = await Task.detached(priority:.utility) {
            var rows:[UUID:[LocalAddon]] = [:], failed = Set<UUID>()
            for p in profiles {
                do { rows[p.id] = try LocalAddon.inventory(profile:p,storage:storage) }
                catch { failed.insert(p.id) }
            }
            return (rows,failed)
        }.value
        guard !Task.isCancelled else { return }
        rows = data.0; failed = data.1; refreshing = false
    }
    private var matches:[Profile] {
        store.library.profiles.filter { p in
            search.isEmpty || [p.name,p.group,p.browser.rawValue].contains { $0.localizedCaseInsensitiveContains(search) } ||
                rows[p.id]?.contains { $0.name.localizedCaseInsensitiveContains(search) } == true ||
                assignments(p).contains { $0.localizedCaseInsensitiveContains(search) }
        }
    }
    // 在同一行展示分配要求和实际文件，避免把保存策略误读为安装完成。
    private func assignments(_ p:Profile) -> [String] {
        (store.library.deployments ?? []).compactMap { rule in
            guard rule.targets.contains(p.id),
                  let entry = store.library.addonBookmarks?.first(where:{ $0.id == rule.id }) else { return nil }
            let baseline = rule.minimum.isEmpty ? "" : " ≥ " + rule.minimum
            let status = rows[p.id].map { rule.status($0) } ?? "清单未知"
            return entry.label + baseline + " · " + status
        }
    }
    private func detail(_ p:Profile) -> String {
        if failed.contains(p.id) { return "清单无法读取，请在浏览器中查看" }
        let items = rows[p.id] ?? []
        return items.isEmpty ? "未发现本地扩展" : items.map { "\($0.name)  \($0.version) · \($0.state)" }.joined(separator:"\n")
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                TextField("搜索环境、分组、浏览器或扩展",text:$search).textFieldStyle(.roundedBorder)
                Button("集中部署与版本") { deploying = true }.buttonStyle(ActionStyle(primary:false)).disabled(refreshing)
                Button(refreshing ? "正在读取…" : "刷新清单") { Task { await refresh() } }.buttonStyle(ActionStyle()).disabled(refreshing)
            }
            ScrollView {
                LazyVStack(alignment:.leading,spacing:0) {
                    if matches.isEmpty { Text("没有匹配的环境").padding() }
                    ForEach(matches) { p in
                        HStack(alignment:.center,spacing:14) {
                            VStack(alignment:.leading,spacing:5) {
                                Text(p.name).bold()
                                Text(p.browser.rawValue).foregroundStyle(.secondary)
                            }.frame(width:146,alignment:.leading)
                            VStack(alignment:.leading,spacing:5) {
                                let rules = assignments(p)
                                if !rules.isEmpty {
                                    Text("已分配 · " + rules.joined(separator:"\n")).foregroundStyle(Color.sea)
                                }
                                Text(detail(p))
                            }.font(.callout).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                            if store.states[p.id] == nil {
                                // 已分配且缺失或版本过低时直接打开对应商店条目，
                                // 不要求用户再查 ID。只有本行所选环境会启动。
                                let review = (store.library.deployments ?? []).filter { rule in
                                    rule.targets.contains(p.id) && rows[p.id].map { rule.assess($0).needsReview } == true
                                }
                                if review.isEmpty {
                                    Button("商店安装") { code = ""; alias = ""; feedback = ""; chosen = p }
                                } else {
                                    Menu("安装或更新") {
                                        ForEach(review) { rule in
                                            if let item = store.library.addonBookmarks?.first(where:{ $0.id == rule.id }) {
                                                Button(item.label) { Task { await store.start(p,addon:.listing(item.code)) } }
                                            }
                                        }
                                        Divider()
                                        Button("其他商店扩展…") { code = ""; alias = ""; feedback = ""; chosen = p }
                                    }.frame(width:110)
                                }
                                Button("打开管理页") { Task { await store.start(p,addon:.manage) } }.buttonStyle(ActionStyle(primary:false))
                            } else {
                                Button("显示窗口") { store.focus(p.id) }
                            }
                        }.padding(16)
                        Divider()
                    }
                }
            }.board()
            Text("仅统计本地用户扩展。Chromium 显示 Default 目录的文件版本。请在已停止的环境打开管理页，确认权限、启停或移除扩展。")
                .font(.callout).foregroundStyle(Color.secondaryInk).fixedSize(horizontal:false,vertical:true)
        }
        .task(id:store.states) { await refresh() }
        .sheet(isPresented:$deploying) { DeploymentForm(store:store,rows:rows) }
        .sheet(item:$chosen) { p in
            VStack(alignment:.leading,spacing:14) {
                Text("为「\(p.name)」打开官方商店").font(.headline)
                let items = (store.library.addonBookmarks ?? []).filter { $0.gecko == p.browser.isGecko }
                if !items.isEmpty {
                    Picker("同内核收藏",selection:$code) {
                        Text("输入其他扩展").tag("")
                        ForEach(items) { item in Text(item.label).tag(item.code) }
                        if !code.isEmpty && !items.contains(where:{ $0.code == code }) {
                            Text("未收藏").tag(code)
                        }
                    }
                }
                TextField(p.browser.isGecko ? "Firefox 扩展短名（例如 ublock-origin）" : "Chrome 商店的 32 位扩展 ID",text:$code)
                let page = AddonPage.listing(code.trimmed)
                let link = try? page.destination(p.browser)
                Text(link ?? "从商店详情页地址复制扩展标识。安装需要在浏览器中确认。").foregroundStyle(.secondary)
                if let saved = items.first(where:{ $0.code == code.trimmed }) {
                    Button("移除收藏（保留已安装的扩展）") {
                        do { try store.forgetAddon(saved.id); feedback = "" }
                        catch { feedback = error.localizedDescription }
                    }
                } else {
                    HStack {
                        TextField("收藏名称",text:$alias)
                        Button("收藏到扩展中心") {
                            do { try store.bookmarkAddon(alias,code:code,browser:p.browser); feedback = ""; alias = "" }
                            catch { feedback = error.localizedDescription }
                        }.disabled(link == nil || alias.trimmed.isEmpty)
                    }
                }
                if !feedback.isEmpty { Text(feedback).foregroundStyle(.red) }
                HStack {
                    Spacer()
                    Button("取消") { chosen = nil }
                    Button("启动并查看") { chosen = nil; Task { await store.start(p,addon:page) } }.disabled(link == nil)
                }
            }.padding(24).frame(width:480)
        }
    }
}

struct WindowPanel: View {
    @ObservedObject var store:Store
    @State private var source:UUID?
    @State private var targets = Set<UUID>()
    @State private var status = ""
    @State private var follow = false
    @State private var paging: Task<Void,Never>?
    @State private var reading = false
    @State private var message = ""
    private func endReading() {
        reading = false
        message = ""
        if status.hasPrefix("源窗口和所选目标") || status.hasPrefix("已向") { status = "" }
        paging?.cancel()
    }
    private func turn(_ direction:ReadingPage) { send(.page(direction)) }
    private func send(_ input:WindowInput) {
        guard reading, paging == nil else { return }
        paging = Task { @MainActor in
            defer { paging = nil }
            do {
                let count = try await input.send(source:source,targets:targets,store:store)
                status = "已向 \(count) 个窗口投递操作，请核对页面结果。"
                if case .text = input { message = "" }
            } catch is CancellationError { }
            catch { status = error.localizedDescription; reading = false }
        }
    }
    private var running:[Profile] { store.library.profiles.filter { store.states[$0.id] == "运行中" } }
    private func apply() {
        guard let source else { follow = false; return }
        do {
            let count = try store.synchronizeSize(source,to:targets)
            status = "已调整 \(count) / \(targets.count) 个窗口。"
            if count != targets.count { follow = false; status += "请检查窗口是否可调整大小。" }
        } catch { follow = false; status = error.localizedDescription }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Picker("源窗口",selection:$source) {
                Text("选择运行中的环境").tag(nil as UUID?)
                ForEach(running) { Text($0.name).tag(Optional($0.id)) }
            }.disabled(follow || reading).onChange(of:source) { _,_ in targets.removeAll(); status = "" }
            HStack {
                Text("目标窗口").bold()
                Spacer()
                if !AXIsProcessTrusted() {
                    Button("打开辅助功能设置") {
                        if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                            NSWorkspace.shared.open(url)
                        }
                    }.buttonStyle(.link)
                }
            }
            List(running.filter { $0.id != source },selection:$targets) { p in
                Text(p.name).tag(p.id)
            }.disabled(follow || reading)
            HStack {
                Toggle("键鼠同步",isOn:$reading).workspaceSwitch()
                    .disabled(!reading && (follow || source == nil || targets.isEmpty))
                    .onChange(of:reading) { _, active in
                        if !active { endReading(); return }
                        status = "源窗口和所选目标会一起操作。请对齐页面，不要发送密码或验证码。"
                    }
                if reading {
                    Button("上一页") { turn(.previous) }.keyboardShortcut(.pageUp,modifiers:[])
                    Button("下一页") { turn(.next) }.keyboardShortcut(.pageDown,modifiers:[])
                    Label("在此滚动翻页",systemImage:"computermouse")
                        .frame(maxWidth:.infinity).padding(.vertical,10)
                        .background(Color.sea.opacity(0.12),in:RoundedRectangle(cornerRadius:9))
                        .overlay(ReadingWheel(onTurn:turn))
                }
            }
            if reading {
                HStack(spacing:12) {
                    GeometryReader { geo in
                        ZStack {
                            RoundedRectangle(cornerRadius:9).fill(Color.sea.opacity(0.1))
                            Label("按窗口比例点击",systemImage:"cursorarrow.click")
                        }.contentShape(Rectangle())
                            .onTapGesture { point in
                                send(.click(CGPoint(x:point.x / geo.size.width,y:point.y / geo.size.height)))
                            }
                    }.frame(width:190,height:92)
                    VStack(alignment:.leading,spacing:8) {
                        HStack {
                            ForEach(WindowInput.Arrow.allCases,id:\.rawValue) { arrow in
                                Button { send(.arrow(arrow)) } label: { Image(systemName:"arrow." + arrow.rawValue) }
                            }
                            Text("只处理本面板的输入").font(.caption)
                        }
                        HStack {
                            TextField("单行短文本",text:$message)
                            Button("发送到所选窗口") { send(.text(message)) }.disabled(message.isEmpty)
                        }
                    }
                }.disabled(paging != nil)
            }
            HStack {
                Button("同步一次尺寸") { apply() }.buttonStyle(ActionStyle()).disabled(follow)
                Toggle("持续跟随尺寸",isOn:$follow).workspaceSwitch()
            }.disabled(reading || source == nil || targets.isEmpty)
            Text(status.isEmpty ? "至少启动两个环境。按住 ⌘ 选择多个目标。同步需要辅助功能权限。启用键鼠同步后可在面板中点击、翻页或发送文本。" : status)
                .foregroundStyle(Color.secondaryInk).fixedSize(horizontal:false,vertical:true)
        }.padding(20).board()
        .task(id:follow) {
            while follow && !Task.isCancelled {
                apply()
                do { try await Task.sleep(nanoseconds:900_000_000) } catch { return }
            }
        }.onChange(of:running.map(\.id)) { _,ids in
            if let id = source, !ids.contains(id) { follow = false; source = nil }
            if !targets.isSubset(of:ids) || source == nil { endReading() }
            targets.formIntersection(ids)
            if targets.isEmpty { follow = false }
        }.onReceive(NotificationCenter.default.publisher(for:NSApplication.didResignActiveNotification)) { _ in
            endReading()
        }.onDisappear { follow = false; endReading() }
    }
}

// 鼠标滚轮仅在这块可见区域生效。键盘使用 SwiftUI 的页面快捷键，不安装全局事件监听。
private struct ReadingWheel: NSViewRepresentable {
    var onTurn: (ReadingPage) -> Void
    final class Surface: NSView {
        var wheel = ReadingPage.Wheel()
        var onTurn: ((ReadingPage) -> Void)?
        override func scrollWheel(with event:NSEvent) {
            guard window?.isKeyWindow == true, event.momentumPhase.isEmpty,
                  event.modifierFlags.intersection([.command,.control,.option,.shift]).isEmpty else { return }
            if let page = wheel.turn(Double(event.scrollingDeltaY),precise:event.hasPreciseScrollingDeltas,time:event.timestamp) {
                onTurn?(page)
            }
        }
    }
    func makeNSView(context:Context) -> Surface { Surface() }
    func updateNSView(_ view:Surface,context:Context) { view.onTurn = onTurn }
}
