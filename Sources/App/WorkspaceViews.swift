import SwiftUI

struct TemplateForm:View {
    @ObservedObject var store:Store
    let source:Profile
    @State var name:String
    @State private var problem = ""
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            Text("存为环境模板").font(.title2.bold())
            TextField("模板名称",text:$name).textFieldStyle(.roundedBorder)
            Text("保存「\(source.name)」的浏览器、分组、首页、语言、时区、显示及隐私设置。不保存登录数据、代理、自动地区或测试参数。")
                .fixedSize(horizontal:false,vertical:true).foregroundStyle(Color.secondaryInk)
            if !problem.isEmpty { Text(problem).foregroundStyle(Color.danger) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.buttonStyle(ActionStyle(primary:false)).keyboardShortcut(.cancelAction)
                Button("保存模板") {
                    do { try store.saveTemplate(name:name,source:source); store.notice = "模板已保存，可从环境模板或批量管理使用。"; dismiss() }
                    catch { problem = error.localizedDescription }
                }.buttonStyle(ActionStyle()).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width:440)
    }
}

struct TemplateCenter:View {
    @ObservedObject var store:Store
    @Binding var editing:Profile?
    @State private var deleting:EnvironmentTemplate?
    @State private var change:TemplateChange?
    struct TemplateChange:Identifiable {
        var id = UUID()
        let item:EnvironmentTemplate
        let profile:Profile
        let replace:Bool
    }
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:12) {
                HStack {
                    Text("新建环境使用独立目录，默认使用系统网络。").foregroundStyle(Color.secondaryInk)
                    Spacer()
                    Menu("从环境创建") {
                        ForEach(store.library.profiles) { p in
                            Button(p.name) { saving = p }
                        }
                    }.frame(width:148).disabled(store.library.profiles.isEmpty)
                }
                if (store.library.templates ?? []).isEmpty {
                    ContentUnavailableView("暂无模板",systemImage:"square.on.square",description:Text("选择上方「从环境创建」，或在环境行菜单中选择「存为模板」。")).frame(height:260)
                }
                ForEach(store.library.templates ?? []) { item in
                    HStack(spacing:15) {
                        Image(systemName:"rectangle.stack").font(.title2).foregroundStyle(Color.sea)
                        VStack(alignment:.leading,spacing:5) {
                            Text(item.name).font(.headline)
                            Text([item.settings.browser.rawValue,item.settings.group,item.settings.language,item.settings.size].filter{ !$0.isEmpty }.joined(separator:" · ")).foregroundStyle(Color.secondaryInk)
                            if !item.settings.homepage.isEmpty { Text(item.settings.homepage).font(.callout).lineLimit(1) }
                        }
                        Spacer()
                        Button("新建环境") { editing = item.instantiate(String(item.name.prefix(57)) + " 副本") }.buttonStyle(ActionStyle(primary:false))
                        Menu("更多") {
                            Menu("应用到已停止的同类环境") {
                                ForEach(store.library.profiles.filter{ store.states[$0.id] == nil && $0.browser == item.settings.browser }) { p in
                                    Button(p.name) { change = TemplateChange(item:item,profile:p,replace:false) }
                                }
                            }
                            Menu("从环境更新模板") {
                                ForEach(store.library.profiles) { p in
                                    Button(p.name) { change = TemplateChange(item:item,profile:p,replace:true) }
                                }
                            }
                            Button("删除模板",role:.destructive) { deleting = item }
                        }.frame(width:82)
                    }.padding(18).board()
                }
            }
        }
        .sheet(item:$saving) { p in TemplateForm(store:store,source:p,name:p.name) }
        .alert("确认替换设置？",isPresented:Binding(get:{change != nil},set:{if !$0 { change = nil }}),presenting:change) { c in
            Button("取消",role:.cancel) {}
            Button("替换") {
                do {
                    if c.replace { try store.saveTemplate(name:c.item.name,source:c.profile,replacing:c.item.id) }
                    else { try store.applyTemplate(c.item,to:c.profile) }
                    store.notice = c.replace ? "模板已更新，现有环境不变。" : "已更新环境偏好，保留原网络绑定。"
                } catch { store.error = error.localizedDescription }
            }
        } message:{ c in
            Text(c.replace ? "使用「\(c.profile.name)」更新模板「\(c.item.name)」。" : "用「\(c.item.name)」替换「\(c.profile.name)」的分组、首页、语言、时区、显示和隐私设置。")
        }
        .alert("移除模板？",isPresented:Binding(get:{deleting != nil},set:{if !$0 { deleting = nil }}),presenting:deleting) { item in
            Button("取消",role:.cancel) {}
            Button("删除",role:.destructive) {
                do { try store.update { $0.templates?.removeAll { $0.id == item.id } } }
                catch { store.error = error.localizedDescription }
            }
        } message:{ item in Text("移除「\(item.name)」不会删除任何环境。") }
    }
    @State private var saving:Profile?
}

struct EngineCenter:View {
    @ObservedObject var store:Store
    @State private var choice:Switch?
    struct Switch:Identifiable {
        var id = UUID()
        let browser:Browser
        let release:KernelRelease?
    }
    @State private var choosingRemote = false
    @State private var remote = ""
    @State private var validating = false
    private func source(_ url:URL) {
        validating = true
        Task {
            defer { validating = false }
            do {
                try await store.changeSource(url)
                store.notice = "已验证更新清单签名并切换来源。"
                await store.scheduledChecks()
            } catch { store.error = "更新来源未更改。请检查 catalog.json 和签名。\n" + error.localizedDescription }
        }
    }
    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false
        panel.prompt = "选择更新目录"
        if panel.runModal() == .OK, let url = panel.url { source(url) }
    }
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:14) {
                HStack {
                    VStack(alignment:.leading,spacing:5) {
                        Text("更新来源").font(.headline)
                        let label = store.library.localFeed ?? store.library.remoteFeed ?? "GitHub · 最新正式版"
                        Text(validating ? "正在验证签名…" : label).lineLimit(1).truncationMode(.middle).help(label)
                    }
                    Spacer()
                    Button("本地目录…") { choose() }
                    Button("HTTPS 目录…") {
                        remote = store.library.remoteFeed ?? KernelFeed.online.absoluteString
                        choosingRemote = true
                    }
                }.padding(18).board().disabled(store.updating != nil || validating)
                ForEach(KernelFeed.browsers,id:\.self) { b in row(b).disabled(validating) }
                Text("开启后立即检查，此后每 12 小时检查一次，仅在管理器运行时执行。更新在下次启动环境时生效。回退不还原浏览器数据，旧内核可能无法读取新版资料，切换前请备份。")
                    .foregroundStyle(Color.secondaryInk).lineSpacing(3).fixedSize(horizontal:false,vertical:true)
            }
        }
        .alert("HTTPS 更新目录",isPresented:$choosingRemote) {
            TextField("HTTPS 目录地址",text:$remote)
            Button("取消",role:.cancel) {}
            Button("验证并使用") {
                do { source(try KernelFeed.remote(remote)) }
                catch { store.error = error.localizedDescription }
            }
        } message: { Text("目录中需包含由 Islet 发布密钥签名的 catalog.json 及对应压缩包。") }
        .alert("切换内核并暂停自动更新？",isPresented:Binding(get:{choice != nil},set:{if !$0 { choice = nil }}),presenting:choice) { target in
            Button("取消",role:.cancel) {}
            Button("确认切换") {
                Task {
                    do { try await store.activate(target.browser,target.release) }
                    catch { store.error = error.localizedDescription }
                }
            }
        } message:{ target in Text("将 \(target.browser.rawValue) 切换到 \(target.release?.label ?? "随包版本")。旧版本可能不兼容现有数据。") }
    }
    private func row(_ b:Browser) -> some View {
        let track = store.track(b)
        let original = KernelFeed.version(binary:b.binary)
        let busy = store.updating != nil
        return VStack(alignment:.leading,spacing:10) {
            HStack {
                Image(systemName:"shippingbox").font(.title2).foregroundStyle(Color.sea)
                VStack(alignment:.leading,spacing:4) {
                    HStack(spacing: 4) {
                        Text(b.rawValue).font(.headline)
                        KernelOriginButton(browser: b, binary: store.binaryFor(b))
                    }
                    Text(track.active?.label ?? original.map{ $0 + " · 随包或本机" } ?? "未安装")
                }
                Spacer()
                Toggle("自动更新",isOn:Binding(get:{track.automatic},set:{ on in
                    do {
                        try store.setAutomatic(b,on)
                        if on { Task { await store.checkEngine(b,automatic:true) } }
                    } catch { store.error = error.localizedDescription }
                })).workspaceSwitch()
                Menu("切换与回退") {
                    if let original { Button(original+" · 随包或本机") { choice = Switch(browser:b,release:nil) }.disabled(track.active == nil) }
                    ForEach(track.installed,id:\.sha256) { item in
                        Button(item.label) { choice = Switch(browser:b,release:item) }.disabled(item == track.active)
                    }
                }.frame(width:110).disabled(store.inUse(b) || track.installed.isEmpty)
                Button(store.updating == b ? "处理中…" : "检查并更新") {
                    Task { await store.checkEngine(b) }
                }.buttonStyle(ActionStyle(primary:false))
            }.disabled(busy)
            if let message = track.message {
                Text(message).foregroundStyle(message.hasPrefix("更新失败") ? Color.danger : Color.secondaryInk)
            }
            if let checked = track.checked { Text("上次检查 " + checked.formatted()).foregroundStyle(Color.secondaryInk) }
            if store.inUse(b) { Text("请先停止该内核的所有环境再切换版本。").foregroundStyle(Color.secondaryInk) }
        }.padding(18).board()
    }
}

struct DeploymentForm:View {
    @ObservedObject var store:Store
    let rows:[UUID:[LocalAddon]]
    @Environment(\.dismiss) private var dismiss
    @State private var entryID:UUID?
    @State private var selected = Set<UUID>()
    @State private var minimum = ""
    @State private var identifier = ""
    @State private var problem = ""
    @State private var querying = false
    @State private var suggestion:String?
    // 切换收藏后丢弃先前请求的结果，避免把旧扩展的 ID 写进新表单。
    private func lookup(_ item:AddonBookmark) {
        querying = true
        problem = ""
        Task {
            defer { querying = false }
            do {
                let info = try await MozillaListing.lookup(item.code)
                guard entryID == item.id else { return }
                guard identifier.trimmed.isEmpty || identifier.trimmed == info.guid else {
                    throw Problem("商店 ID 和已填 ID 不同，请核对后清空旧值再查询。")
                }
                identifier = info.guid
                suggestion = info.current_version.version
            } catch { if entryID == item.id { problem = error.localizedDescription } }
        }
    }
    private var entries:[AddonBookmark] { store.library.addonBookmarks ?? [] }
    private var entry:AddonBookmark? { entries.first { $0.id == entryID } }
    private func load(_ id:UUID?) {
        let old = store.library.deployments?.first { $0.id == id }
        selected = old?.targets ?? []
        minimum = old?.minimum ?? ""
        suggestion = nil
        identifier = old?.identifier ?? ""
        problem = ""
    }
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            Text("集中部署与版本维护").font(.title2.bold())
            if entries.isEmpty {
                Text("请先从「商店安装」收藏扩展，之后可以在这里按内核分配。")
            } else {
                Picker("商店收藏",selection:$entryID) {
                    ForEach(entries) { e in Text(e.label + (e.gecko ? " · Firefox" : " · Chromium")).tag(Optional(e.id)) }
                }.onChange(of:entryID) { _,id in load(id) }
                if let entry {
                    let compatible = store.library.profiles.filter { $0.browser.isGecko == entry.gecko }
                    let rule = AddonDeployment(id:entry.id,targets:selected,minimum:minimum,identifier:entry.gecko ? identifier.trimmed : entry.code,pending:[])
                    if entry.gecko {
                        HStack {
                            TextField("Firefox 扩展 ID（见 about:support）",text:$identifier).disabled(querying)
                            Button(querying ? "查询中…" : "查询 Mozilla 商店") { lookup(entry) }
                                .disabled(querying).help("通过本机网络发送商店短名，查询 ID 与版本")
                        }
                        if let suggestion {
                            HStack {
                                Text("商店版本 " + suggestion).lineLimit(1).foregroundStyle(Color.secondaryInk)
                                if ReleaseNumber(suggestion) != nil {
                                    Button("用作最低版本") { minimum = suggestion }
                                } else { Text("请手动核对非数字版本") }
                            }
                        }
                    }
                    HStack {
                        TextField("最低版本（如 1.2.0，留空只分配）",text:$minimum)
                        let versions = store.library.deployments?.first { $0.id == entry.id }?.previousMinimums ?? []
                        if !versions.isEmpty {
                            Menu("历史要求") {
                                ForEach(versions,id:\.self) { version in Button(version) { minimum = version } }
                            }.frame(width:110)
                        }
                    }
                    HStack {
                        Text("选中 \(selected.count) 个兼容环境")
                        Spacer()
                        Button("全选已停止") { selected.formUnion(compatible.filter { store.states[$0.id] == nil }.map(\.id)) }
                        Button("清空") { selected.removeAll() }
                    }
                    List(compatible) { p in
                        HStack {
                            Toggle(p.name,isOn:Binding(get:{selected.contains(p.id)},set:{ on in
                                if on { selected.insert(p.id) } else { selected.remove(p.id) }
                            })).disabled(store.states[p.id] != nil)
                            Spacer()
                            Text(store.states[p.id] ?? rows[p.id].map { rule.status($0) } ?? "清单未知")
                                .foregroundStyle(Color.secondaryInk)
                        }.padding(.vertical,4)
                    }.frame(height:170)
                    Text(entry.gecko ? "下次常规启动时，缺失或版本过低的环境将打开商店供确认。重新保存可再次提醒。查询使用本机网络。" :
                        "下次启动时写入官方商店更新配置，由浏览器检查更新与确认权限。版本依据本地文件，不代表已启用。撤销分配会移除托管配置，浏览器可能同时移除扩展。")
                        .foregroundStyle(Color.secondaryInk).fixedSize(horizontal:false,vertical:true)
                }
            }
            if !problem.isEmpty { Text(problem).foregroundStyle(Color.danger) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.buttonStyle(ActionStyle(primary:false)).keyboardShortcut(.cancelAction)
                if let entry {
                    Button(selected.isEmpty && store.library.deployments?.contains(where:{ $0.id == entry.id }) == true ? "撤销分配" : "保存分配") {
                        do {
                            try store.deploy(entry,targets:selected,minimum:minimum.trimmed,identifier:identifier)
                            store.notice = selected.isEmpty ? "已撤销扩展分配。" : "已为 \(selected.count) 个环境保存分配，下次启动时处理。"
                            dismiss()
                        } catch { problem = error.localizedDescription }
                    }.buttonStyle(ActionStyle()).disabled(querying || selected.isEmpty && store.library.deployments?.contains(where:{ $0.id == entry.id }) != true)
                }
            }
        }.padding(24).frame(width:590).textFieldStyle(.roundedBorder)
            .onAppear { entryID = entries.first?.id; load(entryID) }
    }
}

/// 信息按钮保留在版本旁边，平时不占一整行。打开时再读取成品，锁定、回退或切换
/// 全局版本后都会重新解析对应包，不会把管理器随包版的资料套在固定的旧内核上。
struct KernelOriginButton: View {
    let browser: Browser
    let binary: URL?
    @State private var expanded = false

    var body: some View {
        Button { expanded.toggle() } label: {
            Image(systemName: "info.circle").frame(width: 20, height: 20)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("\(browser.rawValue) 来源与能力")
        .help("查看所选内核的来源与能力")
        .popover(isPresented: $expanded) {
            KernelOriginSummary(browser: browser, binary: binary)
        }
    }
}

struct KernelOriginSummary: View {
    let browser: Browser
    let binary: URL?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(browser.rawValue) 来源与能力").font(.headline)
            if let origin = KernelOrigin.read(browser, binary: binary) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(origin.upstream) \(origin.version)").fontWeight(.medium)
                    if let build = origin.build { Text(build).monospacedDigit().foregroundStyle(Color.secondaryInk) }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("上游提交").foregroundStyle(Color.secondaryInk)
                    Text(origin.commit ?? "未提供可核对的提交").font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                }
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text("内核声明的能力").foregroundStyle(Color.secondaryInk)
                    Text(origin.features.isEmpty ? "未找到已知能力标记" : origin.features.joined(separator: "、"))
                }
                Text("资料来自当前所选应用包。网页实际可用的功能还取决于环境设置和授权。")
                    .font(.callout).foregroundStyle(Color.secondaryInk)
            } else {
                Text(binary == nil ? "未找到所选内核，请检查安装位置或版本锁定。" : "无法核实此应用的内核资料。")
                    .foregroundStyle(Color.secondaryInk)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20).frame(width: 392, alignment: .leading)
    }
}
