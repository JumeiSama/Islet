import SwiftUI

// NSColor 的动态提供器跟随窗口外观切换。主按钮用固定的深海色，
// 浅底文字与暗底文字则单独取色，避免暗色模式下白字落在浅青色上。
extension Color {
    static func rgb(_ value:Int) -> NSColor {
        NSColor(srgbRed:CGFloat(value >> 16)/255,green:CGFloat((value >> 8)&255)/255,
                blue:CGFloat(value&255)/255,alpha:1)
    }
    static func adaptive(_ day:Int, _ night:Int) -> Color {
        Color(nsColor:NSColor(name:nil) { appearance in
            rgb(appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua ? night : day)
        })
    }
    static let ink = adaptive(0x202932,0xEFF2F4)
    static let secondaryInk = adaptive(0x526377,0xB2C0CF)
    static let pane = adaptive(0xF4F6F7,0x1A1C20)
    static let surface = adaptive(0xFFFFFF,0x24282C)
    static let sea = adaptive(0x006F78,0x68E4DC)
    static let action = Color(nsColor:rgb(0x00757D))
    static let hairline = adaptive(0xDFE3E6,0x383E44)
    // 玻璃与不透明样式共用操作语义色，深浅模式单独取色。
    static let secondaryFill = adaptive(0xEDF1F2,0x31393C)
    static let stopFill = adaptive(0xF8ECEE,0x352F39)
    static let danger = adaptive(0xB33142,0xFF9E9E)
    static let online = adaptive(0x06734B,0x62E0AE)
}

// 在行或按钮内部维护悬停状态。鼠标移动时无须重算整张表格的筛选结果。
private struct HoverFill: ViewModifier {
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var still
    func body(content: Content) -> some View {
        content.background(hovered ? Color.sea.opacity(0.065) : .clear,in:RoundedRectangle(cornerRadius:9))
            .animation(still ? nil : .easeOut(duration:0.12),value:hovered)
            .onHover { hovered = $0 }
    }
}

struct Mark: View {
    // 独立的渲染程序没有资源包，显式取工程原稿，正式应用仅信任包内资源。
    private static let logo:NSImage = {
        #if ISLET_RENDER
        return NSImage(contentsOfFile:"Resources/Islet.svg")!
        #else
        return Bundle.main.url(forResource:"Islet",withExtension:"svg").flatMap(NSImage.init(contentsOf:)) ?? NSApp.applicationIconImage
        #endif
    }()
    var body:some View {
        Image(nsImage:Self.logo).resizable().frame(width:40,height:40).accessibilityHidden(true)
    }
}

// 主题只描述工作区的三个表面与环境图案。按钮、状态、焦点仍由上面的语义色负责，
// 防止选了另一种侧栏颜色后，原本熟悉的操作突然出现另一种强调色。
enum WorkspaceTheme: String, CaseIterable {
    case system, white, graphite, blue, sage, iris, sand
    var name:String {
        switch self {
        case .system: "跟随系统"
        case .white: "瓷白"
        case .graphite: "石墨"
        case .blue: "雾蓝"
        case .sage: "松绿"
        case .iris: "藤紫"
        case .sand: "砂金"
        }
    }
    var scheme:ColorScheme? {
        switch self {
        case .system: nil
        case .graphite: .dark
        default: .light
        }
    }
    // 仅跟随系统时需要从当前窗口解析明暗。彩色工作区均以浅色控件为基准。
    func resolved(_ scheme:ColorScheme) -> WorkspaceTheme {
        self == .system ? (scheme == .dark ? .graphite : .white) : self
    }
    private var values:(rail:Int, canvas:Int, heading:Int, motif:Int) {
        switch self {
        case .system,.white: (0xEFF2F3,0xF9FAFB,0xF3F5F6,0x327D88)
        case .graphite: (0x1E2226,0x16191D,0x2B3035,0xADC2D9)
        case .blue: (0xDFEAF8,0xF2F6FC,0xEBF2FA,0x416896)
        case .sage: (0xDDEDE6,0xF1F7F4,0xEBF4EF,0x396B60)
        case .iris: (0xEAE5F5,0xF7F5FB,0xF1EFF9,0x6B5C91)
        case .sand: (0xF1E7D9,0xFAF7F2,0xF6F1E9,0x896747)
        }
    }
    var rail:Color { Color(nsColor:Color.rgb(values.rail)) }
    var canvas:Color { Color(nsColor:Color.rgb(values.canvas)) }
    var heading:Color { Color(nsColor:Color.rgb(values.heading)) }
    var motif:Color { Color(nsColor:Color.rgb(values.motif)) }
}

// 以两行几何块区分环境。UUID 同时决定每一块的角度，分组、排序或更名均不影响图案。
// 四块沿用同一颜色的不同明度，避免图案看起来像另一组操作按钮。
struct ProfileBadge:View {
    let id:UUID
    let motif:Color
    // 不同环境沿用稳定的辅助色。与启停状态保持空间分离，颜色不承载状态含义。
    private static let palette:[Color] = [.adaptive(0x5365C4,0x9CAEFF),.adaptive(0x8C59B6,0xD5A4FF),
            .adaptive(0xA46439,0xF6B878),.adaptive(0x197C98,0x83D4EF),.adaptive(0x267765,0x78DBBF)]
    private var ink:Color {
        let index = Int(id.uuid.0) % (Self.palette.count+1)
        return index == 0 ? motif : Self.palette[index-1]
    }
    var body:some View {
        Canvas { context, _ in
            let ink = self.ink
            let seed = id.uuid.0
            for i in 0..<4 {
                let corner = Int((seed >> (2*i)) & 3)
                let x = CGFloat(i % 2)*11+5
                let y = CGFloat(i / 2)*11+5
                let box = CGRect(x:x,y:y,width:10,height:10)
                var piece = Path()
                if corner == 0 {
                    piece.addEllipse(in:box)
                } else {
                    piece.move(to:CGPoint(x:x,y:y))
                    piece.addLine(to:CGPoint(x:x+10,y:y))
                    piece.addLine(to:CGPoint(x:x+10,y:y+10))
                    piece.closeSubpath()
                    piece = piece.applying(CGAffineTransform(translationX:box.midX,y:box.midY)
                        .rotated(by:CGFloat(corner+i) * .pi/2).translatedBy(x:-box.midX,y:-box.midY))
                }
                context.fill(piece,with:.color(ink.opacity([1,0.57,0.72,0.92][i])))
            }
        }.frame(width:32,height:32).background(ink.opacity(0.09),in:RoundedRectangle(cornerRadius:8))
            .accessibilityHidden(true)
    }
}

enum Page: String, CaseIterable {
    case profiles = "浏览器环境", templates = "环境模板", proxies = "代理池", addons = "扩展中心", data = "数据管理", windows = "窗口同步", engines = "内核管理", about = "本机设置"
    var icon: String {
        switch self {
        case .data: "externaldrive"
        case .templates: "square.on.square"
        case .engines: "shippingbox"
        case .profiles: "square.grid.2x2"
        case .proxies: "point.3.connected.trianglepath.dotted"
        case .addons: "puzzlepiece.extension"
        case .windows: "macwindow.on.rectangle"
        case .about: "slider.horizontal.3"
        }
    }
}
struct RootView: View {
    @ObservedObject var store: Store
    // 外观偏好只保存在本机应用设置，不写入环境库，也不影响网页报告的浏览器配色。
    @AppStorage("workspaceTheme") private var appearance = WorkspaceTheme.system
    @Environment(\.colorScheme) private var systemScheme
    private var theme:WorkspaceTheme { appearance.resolved(systemScheme) }
    @Environment(\.accessibilityReduceMotion) private var still
    @Namespace private var sidebarSelection
    @State private var page = Page.profiles
    @State private var search = ""
    @State private var group:String?
    @State private var selection = Set<UUID>()
    @State private var collapsed = false
    @FocusState private var searching:Bool
    @State private var filtering = 0
    @State private var editing: Profile?
    @State private var creatingTemplate:Profile?
    @State private var editorTab = 0
    @State private var batching = false
    @State private var panel:WorkspacePanel?
    @State private var target:UUID?
    @State private var profileWidth:CGFloat?
    @State private var proxyWidth:CGFloat?
    @State private var browserFilter:Browser?
    @State private var tagFilter:String?
    @State private var networkFilter = 0
    @State private var sortOrder = 0
    @State private var recycleSelection = false
    @AppStorage("profiles.showNetwork") private var showNetwork = true
    @AppStorage("profiles.showBrowser") private var showBrowser = true
    @AppStorage("profiles.subtitle") private var subtitle = 0
    @State private var importing = false
    @State private var deleteProfile: Profile?
    @State private var deleteNode: SavedNode?

    init(store:Store, page:Page = .profiles) {
        self.store = store
        _page = State(initialValue:page)
    }

    var body: some View {
        HStack(spacing:0) {
            if !collapsed {
                sidebar.frame(width:208)
                    .background(theme.rail)
                    .transition(.move(edge:.leading).combined(with:.opacity))
                Color.hairline.frame(width:1)
            }
            VStack(alignment:.leading,spacing:16) {
                header
                if let text = store.notice { notice(text) }
                switch page {
                case .profiles: profiles
                case .data: DataCenter(store:store) { panel = $0 }
                case .templates: TemplateCenter(store:store,editing:$editing)
                case .engines: EngineCenter(store:store)
                case .proxies: proxies
                case .addons: ExtensionCenter(store:store)
                case .windows: WindowPanel(store:store)
                case .about: about
                }
            }.padding(.horizontal,24).padding(.top,36).padding(.bottom,20)
                .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
                .background(theme.canvas)
        }
        .foregroundStyle(Color.ink).tint(Color.sea)
        .frame(minWidth:1000,minHeight:620)
        // 使用 AppKit 的应用级外观，让窗口标题栏、菜单和新打开的 Sheet 同步。
        // 选择跟随系统时交回给 macOS，不改变电脑的全局外观。
        .onChange(of:appearance,initial:true) { _,choice in
            #if ISLET_RENDER
            // 测试宿主为系统模式提供独立的深浅样例。
            if choice == .system { return }
            #endif
            NSApp.appearance = choice.scheme.map { NSAppearance(named:$0 == .dark ? .darkAqua : .aqua)! }
        }
        .sheet(item:$editing,onDismiss:{ editorTab = 0 }) { p in
            EditProfile(store:store,profile:p,section:editorTab)
        }
        .sheet(item:$creatingTemplate) { p in TemplateForm(store:store,source:p,name:p.name) }
        .sheet(item:$panel,onDismiss:{ target = nil }) { item in
            item.panel(store,selection:target.map { [$0] } ?? selection)
        }
        .alert("将所选环境移入回收站？",isPresented:$recycleSelection) {
            Button("取消",role:.cancel) {}
            Button("移入回收站",role:.destructive) {
                do { try store.recycle(selection); selection.removeAll() }
                catch { store.error = error.localizedDescription }
            }
        } message: { Text("将保留所选环境的配置和浏览数据，可在「工具 → 回收站」恢复。") }
        .sheet(isPresented:$batching) { BatchEditor(store:store,selected:editableSelection) }
        .sheet(isPresented:$importing) { ImportView(store:store) }
        .alert("未完成操作",isPresented:Binding(get:{ store.error != nil },set:{ if !$0 { store.error = nil } })) {
            Button("知道了") { store.error = nil }
        } message: { Text(store.error ?? "") }
        .alert("移除这个环境？",isPresented:Binding(get:{ deleteProfile != nil },set:{ if !$0 { deleteProfile = nil } }),
               presenting:deleteProfile) { item in
            Button("取消",role:.cancel) {}
            Button("移到回收站",role:.destructive) { do { try store.remove(item) } catch { store.error = error.localizedDescription } }
        } message: { item in Text("「\(item.name)」的配置和浏览器目录将保留，可从工具菜单中的回收站恢复。") }
        .alert("删除代理节点？",isPresented:Binding(get:{ deleteNode != nil },set:{ if !$0 { deleteNode = nil } }),
               presenting:deleteNode) { item in
            Button("取消",role:.cancel) {}
            Button("删除",role:.destructive) { do { try store.removeNode(item.id) } catch { store.error = error.localizedDescription } }
        } message: { item in Text("确定从本机移除「\(item.name)」？") }
        .onChange(of:page) { _,_ in search = ""; filtering = 0; store.notice = nil; selection.removeAll() }
        .onChange(of:group) { _,_ in search = ""; filtering = 0; selection.removeAll() }
        .onChange(of:store.library.profiles.map(\.group)) { _,keys in
            if let group, !keys.contains(group) { self.group = nil }
        }
    }
    // nil 表示整个资料库，空字符串单独表示未分组，避免与用户创建的同名分组混淆。
    private var groups:[String:[Profile]] { Dictionary(grouping:store.library.profiles,by:\.group) }

    private var sidebar: some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:10) {
                Mark()
                VStack(alignment:.leading,spacing:2) {
                    Text("Islet").font(.system(size:23,weight:.bold)).tracking(-0.7)
                    Text("屿境浏览器").font(.system(size:11)).foregroundStyle(Color.secondaryInk)
                }
            }.padding(.leading,12).padding(.bottom,16)
            sideTitle("工作空间")
            ForEach(Page.allCases,id:\.self) { item in
                let count = item == .profiles ? store.library.profiles.count : item == .proxies ? store.library.nodes.count : nil
                sideButton(item.rawValue, item.icon, count, page == item && group == nil) {
                    page = item
                    group = nil
                }
            }
            Divider().padding(.horizontal,12).padding(.vertical,12)
            sideTitle("环境分组")
            let folders = groups
            ScrollView {
                LazyVStack(spacing:1) {
                    ForEach(folders.keys.sorted(),id:\.self) { key in
                        sideButton(key.isEmpty ? "未分组" : key,"folder.fill",folders[key]?.count,group == key) {
                            page = .profiles
                            group = key
                        }
                    }
                }
            }
            Divider().padding(.horizontal,12).padding(.bottom,8)
            HStack(spacing:9) {
                Image(systemName:"internaldrive").font(.system(size:18)).foregroundStyle(Color.secondaryInk)
                VStack(alignment:.leading,spacing:4) {
                    Text("本机存储").fontWeight(.medium)
                    HStack(spacing:5) {
                        Circle().fill(store.ready ? Color.online : .orange).frame(width:6,height:6)
                        Text(store.ready ? "Mihomo 已就绪" : "未找到 Mihomo")
                            .font(.system(size:11)).foregroundStyle(Color.secondaryInk)
                    }
                }
                Spacer(minLength:0)
                Menu {
                    Picker("工作区外观",selection:$appearance) {
                        ForEach(WorkspaceTheme.allCases,id:\.self) { item in
                            Text(item.name).tag(item)
                        }
                    }.pickerStyle(.inline)
                } label: {
                    Image(systemName:"circle.lefthalf.filled").font(.system(size:16)).frame(width:30,height:30)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("工作区外观").help("工作区外观 · " + appearance.name)
            }.padding(.leading,12).padding(.vertical,8)
                .help("Mihomo v1.19.35 · Apple Silicon")
        }.padding(.horizontal,12).padding(.top,32).padding(.bottom,8)
    }
    private func sideTitle(_ title:String) -> some View {
        Text(title).font(.system(size:12,weight:.medium)).foregroundStyle(Color.secondaryInk)
            .padding(.leading,12).padding(.bottom,8)
    }
    private func sideButton(_ title:String,_ icon:String,_ count:Int?,_ selected:Bool,
                            action:@escaping () -> Void) -> some View {
        Button {
            withAnimation(still ? nil : .easeInOut(duration:0.16)) { action() }
        } label: {
            HStack(spacing:10) {
                Image(systemName:icon).symbolVariant(selected ? .fill : .none).font(.system(size:15))
                    .frame(width:20).foregroundStyle(selected ? Color.sea : Color.secondaryInk)
                Text(title).font(.system(size:14,weight:selected ? .semibold : .regular)).lineLimit(1)
                Spacer(minLength:0)
                if let count {
                    Text(String(count)).font(.system(size:12,weight:.medium)).monospacedDigit()
                        .foregroundStyle(selected ? Color.sea : Color.secondaryInk)
                }
            }.padding(.horizontal,12).frame(height:34)
                .foregroundStyle(selected ? Color.sea : Color.ink)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius:8).fill(Color.surface)
                            .matchedGeometryEffect(id:"sidebar",in:sidebarSelection)
                    }
                }
                .contentShape(Rectangle())
        }.buttonStyle(QuietPress()).help(title).accessibilityAddTraits(selected ? .isSelected : [])
    }
    private var header: some View {
        HStack {
            Button { withAnimation(still ? nil : .easeInOut(duration:0.22)) { collapsed.toggle() } } label: {
                Image(systemName:"sidebar.left").font(.system(size:17)).frame(width:28,height:36)
            }.buttonStyle(QuietPress()).foregroundStyle(Color.secondaryInk)
                .keyboardShortcut("s",modifiers:[.command,.control])
                .help("切换侧栏").accessibilityLabel("切换侧栏")
            VStack(alignment:.leading,spacing:5) {
                Text(group.map { $0.isEmpty ? "未分组" : $0 } ?? page.rawValue)
                    .font(.system(size:24,weight:.semibold)).lineLimit(1)
                if page != .profiles {
                    Text(page == .templates ? "从已有环境保存设置，用于新建、批量创建或更新同类环境。" :
                    page == .data ? "管理环境副本、站点数据和共享书签。" :
                    page == .engines ? "管理自编译浏览器版本，不改动系统浏览器或独立 QA 内核。" :
                    page == .addons ? "管理商店扩展和本地 ZIP，核对版本与权限。" :
                    page == .windows ? "同步窗口尺寸，在控制面板向所选环境发送点击、键盘和翻页操作。" :
                    (page == .proxies ? "为每个环境指定固定节点或代理组。" : "检查浏览器、代理内核与本机数据位置。"))
                    .foregroundStyle(Color.secondaryInk)
                }
            }
            Spacer()
            if page == .profiles {
                toolsMenu
                Button { batching = true } label: {
                    Label(editableSelection.isEmpty ? "批量管理" : "修改所选 (\(editableSelection.count))",systemImage:"square.stack")
                }.buttonStyle(ActionStyle(primary:false)).fixedSize()
                Button { editing = Profile(group:group ?? "") } label: { Label("新建环境",systemImage:"plus") }.buttonStyle(ActionStyle()).fixedSize().keyboardShortcut("n")
            } else if page == .windows {
                Button("排列与联动…") { panel = .windows }.buttonStyle(ActionStyle())
            } else if page == .addons {
                Button("本地扩展…") { panel = .packages }.buttonStyle(ActionStyle(primary:false))
                Button("版本与权限…") { panel = .addons }.buttonStyle(ActionStyle())
            } else if page == .proxies {
                Button("代理组…") { panel = .groups }.buttonStyle(ActionStyle(primary:false))
                Button("订阅与维护…") { panel = .proxies }.buttonStyle(ActionStyle(primary:false))
                Button { importing = true } label: { Label("导入代理",systemImage:"square.and.arrow.down") }.buttonStyle(ActionStyle())
            }
        }
    }
    private var editableSelection:Set<UUID> {
        selection.filter { store.states[$0] == nil && store.testing != $0 && !store.maintenance.contains($0) }
    }
    private var toolsMenu:some View {
        Menu {
            Button { panel = .backup } label: { Label("环境备份与恢复…",systemImage:"lock.doc") }
            Button { panel = .cookies } label: { Label("Cookie 管理…",systemImage:"globe") }
            Button { panel = .links } label: { Label("默认书签…",systemImage:"bookmark") }
            Divider()
            Button { panel = .sheets } label: { Label("表格导入与导出…",systemImage:"tablecells") }
            Button { panel = .vault } label: { Label("设置快照与缓存…",systemImage:"externaldrive") }
            Button { panel = .disk } label: { Label("空间统计与批量清理…",systemImage:"internaldrive") }
            Button { panel = .recycle } label: { Label("回收站（\(store.library.recycled?.count ?? 0)）",systemImage:"trash") }
            Divider()
            Button { panel = .service } label: { Label("本机 API…",systemImage:"network") }
            Button("最近批量任务…") { panel = .tasks }.disabled(store.batch == nil)
        } label: { Label("工具",systemImage:"wrench.and.screwdriver") }.menuStyle(.borderlessButton).fixedSize().padding(.horizontal,6)
    }
    private var filterMenu:some View {
        Menu {
            Picker("浏览器",selection:$browserFilter) {
                Text("全部浏览器").tag(nil as Browser?)
                ForEach(Browser.allCases,id:\.self) { b in Text(b.rawValue).tag(Optional(b)) }
            }
            Picker("网络出口",selection:$networkFilter) {
                Text("全部网络").tag(0); Text("已绑定代理").tag(1); Text("系统网络").tag(2)
            }
            Picker("标签",selection:$tagFilter) {
                Text("全部标签").tag(nil as String?)
                ForEach(Set(store.library.profiles.flatMap { $0.tags ?? [] }).sorted(),id:\.self) { tag in
                    Text(tag).tag(Optional(tag))
                }
            }
            Picker("排序",selection:$sortOrder) {
                Text("默认顺序").tag(0); Text("名称").tag(1); Text("最近启动").tag(2); Text("启动次数").tag(3)
            }
            Menu("显示列") {
                Toggle("浏览器与指纹",isOn:$showBrowser)
                Toggle("网络出口",isOn:$showNetwork)
                Picker("名称下方",selection:$subtitle) {
                    Text("分组与标签").tag(0); Text("备注").tag(1); Text("启动记录").tag(2)
                }
            }
            Button("重置筛选与排序") { browserFilter = nil; networkFilter = 0; tagFilter = nil; sortOrder = 0; filtering = 0; search = "" }
        } label: {
            Label(browserFilter != nil || networkFilter != 0 || tagFilter != nil || sortOrder != 0 ? "已筛选 / 排序" : "筛选",systemImage:"line.3.horizontal.decrease")
        }.menuStyle(.borderlessButton).fixedSize().padding(.horizontal,4)
    }
    private func notice(_ text: String) -> some View {
        HStack {
            Label(text,systemImage:"checkmark.circle.fill")
            Spacer()
            Button { store.notice = nil } label: { Image(systemName:"xmark") }.buttonStyle(QuietPress()).accessibilityLabel("关闭提示")
        }.foregroundStyle(Color.sea).padding(12).background(Color.sea.opacity(0.08),in:RoundedRectangle(cornerRadius:9))
    }
    private var searchBar: some View {
        HStack {
            Button { searching = true } label: {
                Image(systemName:"magnifyingglass").foregroundStyle(Color.secondaryInk)
            }.buttonStyle(QuietPress()).keyboardShortcut("f").accessibilityLabel("搜索")
            TextField(page == .profiles ? "搜索环境、标签、备注或代理" : "搜索名称、协议或服务器",text:$search).textFieldStyle(.plain).focused($searching)
            if !search.isEmpty {
                Button { search = "" } label: { Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(QuietPress()).accessibilityLabel("清除搜索")
            }
        }.padding(.horizontal,12).frame(minWidth:144,idealWidth:252,maxWidth:252,minHeight:36,maxHeight:36)
            .background(Color.surface,in:RoundedRectangle(cornerRadius:10))
            .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(searching ? Color.sea : Color.hairline,lineWidth:searching ? 2 : 1).allowsHitTesting(false))
            .animation(still ? nil : .easeOut(duration:0.16),value:searching)
    }
    // 先按组和搜索过滤，再从同一份结果计算三个计数，避免筛选后数字与行数对不上。
    private var scoped:[Profile] {
        let names = Dictionary(store.library.exits.map { ($0.id,$0.name) },uniquingKeysWith:{ first,_ in first })
        let filtered = store.library.profiles.filter { p in
            guard group == nil || group == p.group else { return false }
            guard browserFilter == nil || p.browser == browserFilter,
                  networkFilter == 0 || (networkFilter == 1) == (p.proxy != nil),
                  tagFilter.map({ p.tags?.contains($0) == true }) ?? true else { return false }
            let values = [p.name,p.group,p.browser.rawValue,p.note ?? "",p.proxy.map { names[$0] ?? "出口缺失" } ?? "系统网络"] + (p.tags ?? [])
            return search.isEmpty || values
                .contains { $0.localizedCaseInsensitiveContains(search) }
        }
        switch sortOrder {
        case 1: return filtered.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case 2: return filtered.sorted { ($0.updated ?? .distantPast) > ($1.updated ?? .distantPast) }
        case 3: return filtered.sorted { ($0.launchCount ?? 0) > ($1.launchCount ?? 0) }
        default: return filtered
        }
    }
    private func statusFilter(_ counts:[Int]) -> some View {
        LensPicker(label:"环境状态",value:$filtering,
                   items:[(0,"全部  \(counts[0])"),(1,"运行中  \(counts[1])"),(2,"未启动  \(counts[2])")] +
                        (counts[3] > 0 || filtering == 3 ? [(3,"处理中  \(counts[3])")] : []),
                   expand:false)
    }
    private var profiles: some View {
        let results = scoped
        // 区分运行、空闲和处理中。启动/停止、检测及维护中的行不会挤占运行计数。
        let active = results.filter { store.states[$0.id] == "运行中" }.count
        let idle = results.filter { store.idle($0.id) }.count
        let pending = results.count-active-idle
        let rows = results.filter { p in
            switch filtering {
            case 1: return store.states[p.id] == "运行中"
            case 2: return store.idle(p.id)
            case 3: return !store.idle(p.id) && store.states[p.id] != "运行中"
            default: return true
            }
        }
        // 允许选中运行中的环境进行停止。修改和回收仅针对闲置环境，隐藏的选择立即移除。
        let editable = Set(rows.filter { store.idle($0.id) || store.states[$0.id] == "运行中" }.map(\.id))
        return VStack(spacing:16) {
            HStack {
                statusFilter([results.count,active,idle,pending])
                filterMenu
                Spacer()
                searchBar
            }
            VStack(spacing:0) {
                HStack(spacing:10) {
                    Toggle("全选可操作的环境",isOn:Binding(get:{ !editable.isEmpty && editable.isSubset(of:selection) },
                        set:{ selection = $0 ? editable : [] }))
                        .labelsHidden().toggleStyle(.checkbox).frame(width:18).disabled(editable.isEmpty)
                        .help("全选当前列表中的可用环境")
                    Text("环境名称").padding(.leading,42).frame(maxWidth:.infinity,alignment:.leading)
                    if showBrowser { Text("浏览器与指纹").frame(width:132,alignment:.leading) }
                    if showNetwork { Text("网络出口").frame(width:138,alignment:.leading) }
                    Text("状态").frame(width:76,alignment:.leading)
                    Text("操作").padding(.leading,12).frame(width:108,alignment:.leading)
                }.tableHeading(theme.heading,width:profileWidth)
                if rows.isEmpty {
                    placeholder("square.stack.3d.up", "没有匹配的环境", "试试其他筛选条件，或创建一个新环境。")
                } else {
                    ScrollView {
                        LazyVStack(spacing:0) {
                            ForEach(rows) { p in
                                profileRow(p)
                                Divider().opacity(0.55)
                            }
                        }.onGeometryChange(for:CGFloat.self) { $0.size.width } action: { profileWidth = $0 }
                    }
                }
            }.board()
            HStack {
                Text(selection.isEmpty ? "共 \(rows.count) 个环境" : "已选 \(selection.count) 个环境")
                    .foregroundStyle(Color.secondaryInk)
                if !selection.isEmpty {
                    selectionControls
                    Button("清空选择") { selection.removeAll() }.buttonStyle(.link)
                }
                Spacer()
                if let task = store.batch, !task.finished {
                    Button("进度 \(task.completed)/\(task.ids.count)") { panel = .tasks }.buttonStyle(.link)
                } else if !store.states.isEmpty {
                    Button("停止全部环境") {
                        for id in Array(store.states.keys) { Task { await store.stop(id) } }
                    }.buttonStyle(QuietPress()).foregroundStyle(Color.sea)
                } else if store.library.nodes.isEmpty {
                    Button("导入 Clash 代理  →") { page = .proxies; group = nil; importing = true }
                        .buttonStyle(QuietPress()).foregroundStyle(Color.sea)
                }
            }.font(.system(size:12))
        }.onChange(of:editable) { _,ids in selection.formIntersection(ids) }
    }
    private var selectionControls:some View {
        let stopped = editableSelection
        let running = selection.intersection(store.states.keys)
        return HStack {
            Button("启动所选") { Task { await store.runBatch(stopped,start:true) } }.disabled(stopped.isEmpty)
            Button("停止所选") { Task { await store.runBatch(running,start:false) } }.disabled(running.isEmpty)
            Button("移入回收站") { recycleSelection = true }.disabled(stopped != selection)
        }.disabled(store.batch?.finished == false)
    }
    private func secondaryText(_ p:Profile) -> String {
        if subtitle == 1 { return p.note?.isEmpty == false ? p.note! : "无备注" }
        if subtitle == 2 { return (p.updated?.formatted() ?? "尚未启动") + " · \(p.launchCount ?? 0) 次" }
        return ([p.group.isEmpty ? "未分组" : p.group] + (p.tags ?? []).map { "#" + $0 }).joined(separator:" · ")
    }
    private func profileRow(_ p: Profile) -> some View {
        let state = store.states[p.id]
        let node = store.library.node(p.proxy)
        let pool = store.library.group(p.proxy)
        let initial = store.library.node(store.initialNodes[p.id])
        let available = store.idle(p.id)
        let running = state == "运行中"
        let region = store.regions[p.id]
        let language = p.autoLanguage == true ? region?.language ?? "自动语言" : (p.language.isEmpty ? "系统语言" : p.language)
        let timezone = p.autoTimezone == true ? region?.timezone ?? "自动时区" : p.timezone
        let count = p.fingerprint.blocked.union(p.proxy == nil ? [] : [.rtc]).count
        let detail = p.needsRegion ? [language,timezone].filter { !$0.isEmpty }.joined(separator:" · ")
            : (p.browser.isGecko || count == 0 ? language : "\(language) · \(count) 项保护")
        return HStack(spacing:10) {
            Toggle("选择\(p.name)",isOn:Binding(get:{ selection.contains(p.id) },set:{ isOn in
                if isOn { selection.insert(p.id) } else { selection.remove(p.id) }
            })).labelsHidden().toggleStyle(.checkbox).frame(width:18)
                .disabled(!available && !running).help("选择环境进行批量操作")
            HStack(spacing:10) {
                ProfileBadge(id:p.id,motif:theme.motif)
                twoLines(p.name, secondaryText(p))
            }.frame(maxWidth:.infinity,alignment:.leading)
            if showBrowser { twoLines(p.browser == .firefoxDev ? "Firefox Dev" : p.browser.rawValue, p.kernelPin == nil ? detail : "已锁定 · " + detail)
                .frame(width:132,alignment:.leading) }
            if showNetwork {
                if let pool {
                    let live = pool.live && !p.needsRegion
                    let mode = live ? "自动切换" : "固定出口"
                    let description = initial.map { (live ? "启动时 · " : "当前 · ") + $0.name } ?? "代理组 · " + mode
                    twoLines(pool.name,description).frame(width:138,alignment:.leading)
                        .help([pool.policy.title,mode,region?.coordinates,store.port(p.id).map { "127.0.0.1:\($0)" }].compactMap { $0 }.joined(separator:" · "))
                } else {
                    twoLines(node?.name ?? (p.proxy == nil ? "系统网络" : "出口缺失"),
                        region?.coordinates ?? store.port(p.id).map { "127.0.0.1:\($0)" } ?? node?.kind.uppercased() ?? "未指定代理")
                        .frame(width:138,alignment:.leading).help(region?.coordinates.map { "估算纬度、经度 " + $0 } ?? "网络出口")
                }
            }
            HStack(spacing:7) {
                Circle().fill(running ? Color.online : available ? Color.secondaryInk.opacity(0.45) : .orange).frame(width:7,height:7)
                Text(store.workspaceStatus(p.id)).font(.system(size:12,weight:running ? .medium : .regular))
            }.foregroundStyle(running ? Color.online : Color.secondaryInk)
                .frame(width:76,alignment:.leading)
            HStack(spacing:10) {
                if state == nil {
                    Button { Task { await store.start(p) } } label: { Label("启动",systemImage:"play.fill") }
                        .buttonStyle(RowActionStyle()).disabled(!available)
                } else {
                    Button { Task { await store.stop(p.id) } } label: { Label("停止",systemImage:"stop.fill") }
                        .buttonStyle(RowActionStyle(running:true)).disabled(!running)
                }
                Menu {
                    if state == "运行中" { Button("显示窗口") { store.focus(p.id) } }
                    Button("启动并检测指纹") { Task { await store.start(p,inspect:true) } }.disabled(!available)
                    Button("编辑环境") { editing = p }.disabled(!available)
                    Button("内核测试…") { editorTab = 5; editing = p }.disabled(!available)
                    Button("存为模板…") { creatingTemplate = p }
                    Button("复制配置（不复制数据）") {
                        var copy = p
                        copy.id = UUID(); copy.name += " 副本"; copy.updated = nil; copy.launchCount = nil
                        editing = copy
                    }
                    Divider()
                    Button("备份此环境…") { target = p.id; panel = .backup }.disabled(!available)
                    Button("管理 Cookie…") { target = p.id; panel = .cookies }.disabled(!available)
                    Button("显示数据目录") {
                        NSWorkspace.shared.open(store.storage.browserData(p.id))
                    }.disabled(!FileManager.default.fileExists(atPath:store.storage.browserData(p.id).path))
                    Divider()
                    Button("移除环境",role:.destructive) { deleteProfile = p }.disabled(!available)
                } label: { Image(systemName:"ellipsis").frame(width:28,height:28) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("\(p.name)的更多操作").help("更多操作")
            }.frame(width:108,alignment:.leading)
        }.padding(.horizontal,16).frame(height:64).lineLimit(1)
            .modifier(HoverFill())
            .background(selection.contains(p.id) ? Color.sea.opacity(0.06) : .clear)
    }
    private func twoLines(_ title: String, _ detail: String) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(title).font(.system(size:13,weight:.medium)).lineLimit(1).help(title)
            Text(detail).font(.system(size:12)).lineLimit(1).foregroundStyle(Color.secondaryInk).help(detail)
        }
    }
    private var proxies: some View {
        let bindings = store.library.bindingCounts
        let nodes = store.library.nodes.filter { n in
            search.isEmpty || [n.name,n.kind,n.server].contains { $0.localizedCaseInsensitiveContains(search) }
        }
        return VStack(spacing:14) {
            HStack {
                Text("\(nodes.count) 个节点 · \(store.library.groups.count) 个代理组").fontWeight(.medium)
                Spacer()
                searchBar
            }
            VStack(spacing:0) {
                HStack {
                    Text("代理名称").frame(maxWidth:.infinity,alignment:.leading)
                    Text("协议").frame(width:90,alignment:.leading)
                    Text("服务器").frame(width:195,alignment:.leading)
                    Text("绑定环境").frame(width:78,alignment:.leading)
                    Text("操作").frame(width:160)
                }.tableHeading(theme.heading,width:proxyWidth)
                if nodes.isEmpty {
                    placeholder("point.3.connected.trianglepath.dotted",
                                search.isEmpty ? "还没有代理节点" : "未找到节点",
                                search.isEmpty ? "支持 Clash YAML 文件、HTTPS 订阅与 SS 链接。" : "请更换搜索条件。")
                } else {
                    ScrollView {
                        LazyVStack(spacing:0) {
                            ForEach(nodes) { n in
                                HStack {
                                    HStack {
                                        Text(n.name).fontWeight(.medium).lineLimit(1).help(n.name)
                                        if n.insecure { Image(systemName:"exclamationmark.triangle").foregroundStyle(.orange).help("该节点跳过证书校验") }
                                    }.frame(maxWidth:.infinity,alignment:.leading)
                                    Text(n.kind.uppercased()).font(.system(size:12,weight:.semibold))
                                        .foregroundStyle(Color.sea).frame(width:90,alignment:.leading)
                                    Text("\(n.server):\(String(n.port))").lineLimit(1).truncationMode(.middle)
                                        .frame(width:195,alignment:.leading)
                                    Text(String(bindings[n.id,default:0])).frame(width:78,alignment:.leading)
                                        .help("包含通过代理组绑定的环境")
                                    HStack(spacing:12) {
                                        Button {
                                            Task { await store.checkProxy(n.id) }
                                        } label: {
                                            Text(store.checking == n.id ? "检测中…" :
                                                 store.proxyConfig.history?[n.id]?.first.map { sample in sample.milliseconds.map { "\($0) ms" } ?? "重试检测" } ?? "检测连接")
                                                .frame(width:70)
                                        }.buttonStyle(.link).disabled(store.checking != nil)
                                            .help("通过此节点请求 " + ProxyCheck.target)
                                        Button { editing = Profile(name:String(n.name.prefix(60)),proxy:n.id) } label: {
                                            Image(systemName:"plus.square").frame(width:24,height:24)
                                        }.buttonStyle(QuietPress()).help("使用此代理新建环境")
                                        Button { deleteNode = n } label: { Image(systemName:"trash").frame(width:24,height:24) }
                                            .buttonStyle(QuietPress()).foregroundStyle(Color.secondaryInk)
                                            .disabled(store.checking == n.id).help("删除节点")
                                    }.frame(width:160)
                                }.padding(.horizontal,16).frame(height:56).modifier(HoverFill())
                                Divider().opacity(0.45)
                            }
                        }.onGeometryChange(for:CGFloat.self) { $0.size.width } action: { proxyWidth = $0 }
                    }
                }
            }.board()
            Text(verbatim:"点击检测连接时会通过该节点请求 www.gstatic.com。耗时包含连接与响应时间。").font(.system(size:12))
                .foregroundStyle(Color.secondaryInk).frame(maxWidth:.infinity,alignment:.leading)
        }
    }
    private func placeholder(_ symbol: String, _ title: String, _ subtitle: String) -> some View {
        VStack(spacing:10) {
            Image(systemName:symbol).font(.system(size:35,weight:.light)).foregroundStyle(Color.sea).padding(.bottom,6)
            Text(title).font(.system(size:16,weight:.semibold))
            Text(subtitle).foregroundStyle(Color.secondaryInk)
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    private var about: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:18) {
                Text("工作区外观").font(.headline)
                HStack(spacing:12) {
                    ForEach(WorkspaceTheme.allCases,id:\.self) { item in
                        Button { appearance = item } label: {
                            VStack(spacing:7) {
                                HStack(spacing:0) {
                                    item.resolved(systemScheme).rail.frame(width:21)
                                    ZStack {
                                        item.resolved(systemScheme).canvas
                                        if item == .system {
                                            Image(systemName:"circle.lefthalf.filled")
                                        } else if item == appearance {
                                            Image(systemName:"checkmark.circle.fill")
                                                .foregroundStyle(item == .graphite ? Color.white : Color.action)
                                        }
                                    }
                                }.frame(width:77,height:46).clipShape(RoundedRectangle(cornerRadius:8))
                                    .overlay(RoundedRectangle(cornerRadius:8).stroke(
                                        item == appearance ? Color.sea : Color.hairline,lineWidth:item == appearance ? 2 : 1))
                                Text(item.name).font(.system(size:12))
                            }.padding(3).contentShape(Rectangle())
                        }.buttonStyle(QuietPress()).accessibilityLabel(item.name)
                            .accessibilityAddTraits(appearance == item ? .isSelected : [])
                    }
                }
                Divider()
                Text("可用浏览器").font(.headline)
                ForEach(Browser.allCases,id:\.self) { browser in
                    HStack {
                        Image(systemName:"globe")
                        Text(browser == .isletGecko ? "IsletGecko（自编译）" : browser.rawValue)
                        Spacer()
                        Text(KernelFeed.version(binary:store.binaryFor(browser)) ?? (store.binaryFor(browser) == nil ? "未安装" : "已检测到")).foregroundStyle(store.binaryFor(browser) == nil ? Color.secondaryInk : .sea)
                    }
                }
                Divider()
                Text("环境数据").font(.headline)
                HStack {
                    Text(store.storage.root.path).textSelection(.enabled)
                    Spacer()
                    Button("在访达中打开") {
                        do { try store.storage.prepare(store.storage.root); NSWorkspace.shared.open(store.storage.root) }
                        catch { store.error = error.localizedDescription }
                    }
                }
                Divider()
                Text("Islet  " + (Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "0.10.0") + "  ·  Mihomo  1.19.35").fontWeight(.semibold)
                Label(KernelQA.available ? "Gecko QA 内核已就绪，可在环境中运行本机测试" : "未检测到独立的 Gecko QA 内核",
                      systemImage:KernelQA.available ? "checkmark.circle" : "exclamationmark.circle")
                    .foregroundStyle(KernelQA.available ? Color.sea : Color.secondaryInk)
                Text("在编辑环境时可调整指纹参数和隐私保护。各浏览器支持程度不同，请用「启动并检测指纹」核对实测值。限制接口会影响部分网站功能。")
                    .foregroundStyle(Color.secondaryInk).lineSpacing(4).fixedSize(horizontal:false,vertical:true)
                Button("查看第三方许可") { if let url = Bundle.main.resourceURL { NSWorkspace.shared.open(url) } }
            }.padding(24).board()
        }
    }
}

private extension View {
    func tableHeading(_ background:Color,width:CGFloat?) -> some View {
        self.font(.system(size:12,weight:.medium)).foregroundStyle(Color.secondaryInk)
            .padding(.horizontal,16).frame(height:40)
            // 仅测量数据栈的宽度，不把表头的宽度再反馈给 ScrollView。
            // 窗口变宽、内容变少、滚动条消失时，表头与可见行均保持相同的列起点。
            .frame(maxWidth:width ?? .infinity,alignment:.leading)
            .frame(maxWidth:.infinity,alignment:.leading)
            .background(background)
    }
}
