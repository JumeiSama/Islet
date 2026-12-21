import SwiftUI
import AppKit
import UniformTypeIdentifiers

// sheet 持有当前选择，所有写操作仍由 Store 按 UUID 重新确认。切换环境后销毁子视图，
// 不把密码、缓存勾选或上一个环境的快照选中状态沿用到另一个目录。
@MainActor
struct VaultPanel: View {
    @ObservedObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var selected: UUID?
    @State private var busy = false
    @State private var tab = 0

    init(store: Store) {
        self.store = store
        _selected = State(initialValue:store.library.profiles.first?.id)
    }

    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Label("备份、快照与缓存",systemImage:"externaldrive.badge.checkmark").font(.title2.bold())
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                    .buttonStyle(ActionStyle(primary:false,compact:true)).disabled(busy)
            }
            if store.library.profiles.isEmpty {
                ContentUnavailableView("暂无可维护的环境",systemImage:"rectangle.stack",
                                       description:Text("请先创建环境，或从回收站恢复原环境。"))
            } else {
                HStack {
                    Picker("环境",selection:$selected) {
                        ForEach(store.library.profiles) { p in
                            Text("\(p.name) · \(p.browser.rawValue) · \(String(p.id.uuidString.prefix(8)))")
                                .tag(Optional(p.id))
                        }
                    }.frame(maxWidth:360)
                    Spacer()
                    LensPicker(label:"功能",value:$tab,items:[(0,"历史快照"),(1,"加密备份"),(2,"缓存清理")])
                        .frame(width:300)
                }.disabled(busy)
                if let p = store.library.profiles.first(where:{ $0.id == selected }) {
                    VaultDetails(store:store,profile:p,tab:tab,busy:$busy).id(p.id)
                } else {
                    ContentUnavailableView("请重新选择环境",systemImage:"arrow.triangle.2.circlepath")
                }
            }
        }
        .padding(22).frame(width:766,height:536,alignment:.topLeading)
        .interactiveDismissDisabled(busy)
    }
}

@MainActor
private struct VaultDetails: View {
    @ObservedObject var store: Store
    let profile: Profile
    let tab: Int
    @Binding var busy: Bool
    @State private var rows = [VaultSnapshot]()
    @State private var daily = false
    @State private var password = ""
    @State private var repeatPassword = ""
    @State private var stats: [VaultCache:VaultCacheStats]?
    @State private var selection = Set<VaultCache>()
    @State private var message = ""
    @State private var failed = false
    @State private var confirmation: Action?

    private enum Action {
        case restore(UUID), file(URL), delete(UUID), clean
        var title: String {
            switch self {
            case .restore, .file: return "恢复到原环境？"
            case .delete: return "永久删除此快照？"
            case .clean: return "清理所选缓存？"
            }
        }
    }

    private var id: UUID { profile.id }
    private var occupied: Bool { store.states[id] != nil || store.testing == id || store.maintenance.contains(id) }
    // 密钥派生使用原始 UTF-8 字节。视觉相同的组合字符可能有不同编码，确认时按同一规则比较。
    private var validPassword: Bool { password.trimmed.count >= 12 && password.utf8.count <= 1024 }
    private var matches: Bool { password.utf8.elementsEqual(repeatPassword.utf8) }
    private var categories: [VaultCache] { VaultCache.allCases.filter { !$0.paths(profile.browser.isGecko).isEmpty } }
    private func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file) }
    private var selectedBytes: Int64 { selection.reduce(0) { $0 + (stats?[$1]?.bytes ?? 0) } }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            if tab != 2 {
                Text("仅恢复原环境的分组、简单首页、语言、时区、尺寸和隐私偏好。" +
                     (profile.browser.isGecko ? "不读取 Firefox 历史及书签库。" : "仅补回 Chromium 默认书签栏中缺失的简单网址，不保留标题和层级。") +
                     " 不备份登录状态、节点、备注或自定义请求头。")
                    .font(.callout).foregroundStyle(Color.secondaryInk).fixedSize(horizontal:false,vertical:true)
            }
            Group {
                switch tab {
                case 0: history
                case 1: backup
                default: cache
                }
            }.disabled(busy || occupied)
            Spacer(minLength:0)
            if occupied && !busy {
                Label("环境正在使用或维护中，请先停止浏览器和内核测试。",systemImage:"lock.fill")
                    .foregroundStyle(Color.secondaryInk)
            } else if !message.isEmpty {
                Text(message).foregroundStyle(failed ? Color.danger : Color.sea)
                    .lineLimit(2).textSelection(.enabled)
            }
        }
        .onAppear { refresh() }
        .onChange(of:tab) { _,_ in
            password = ""; repeatPassword = ""; message = ""; selection.removeAll()
            refresh()
        }
        // 扫描本身也会取得、释放维护权。只监听外部占用结束，防止每次扫描完成又启动下一轮。
        .onChange(of:occupied && !busy) { _,now in
            if !now && !busy { refresh() }
        }
        .alert(confirmation?.title ?? "",isPresented:Binding(get:{ confirmation != nil },set:{ if !$0 { confirmation = nil } }),
               presenting:confirmation) { action in
            Button("取消",role:.cancel) {}
            Button("确认",role:.destructive) { confirm(action) }
        } message: { action in
            switch action {
            case .restore, .file:
                Text("将先保存「\(profile.name)」的安全快照，再覆盖可恢复的设置。现有书签不会删除，代理绑定和登录数据保持不变。")
            case .delete: Text("此操作无法撤销，不影响当前环境。")
            case .clean: Text("将永久清理「\(profile.name)」的 \(selection.count) 类缓存，约 \(size(selectedBytes))。下次打开网页时可能需要重新下载资源。")
            }
        }
    }

    private var history: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Toggle("每天自动快照",isOn:Binding(get:{ daily },set:{ enabled in
                    do { try store.setVaultAutomatic(id,enabled:enabled); daily = enabled; message = "" }
                    catch { report(error) }
                })).toggleStyle(.switch).controlSize(.small)
                Text("管理器运行且环境停止时执行，保留最近 7 份自动快照。")
                    .font(.caption).foregroundStyle(Color.secondaryInk)
                Spacer()
                Button("创建快照") {
                    perform { try await store.vaultSnapshot(id); return "已在本机加密保存快照。" }
                }.buttonStyle(ActionStyle(compact:true))
            }
            if rows.isEmpty {
                ContentUnavailableView("暂无历史快照",systemImage:"clock.arrow.circlepath",
                                       description:Text("创建快照后，可在这里恢复之前的设置。"))
            } else {
                ScrollView {
                    LazyVStack(spacing:8) {
                        ForEach(rows) { item in
                            HStack(spacing:12) {
                                Image(systemName:"lock.doc").foregroundStyle(Color.sea)
                                Text(item.kind.title).font(.headline).frame(width:86,alignment:.leading)
                                Text(item.date.formatted(date:.numeric,time:.standard)).monospacedDigit()
                                Text(size(item.bytes)).foregroundStyle(Color.secondaryInk)
                                Spacer()
                                Button("恢复") { confirmation = .restore(item.id) }
                                    .buttonStyle(ActionStyle(primary:false,compact:true))
                                Button("删除") { confirmation = .delete(item.id) }
                                    .buttonStyle(ActionStyle(primary:false,danger:true,compact:true))
                            }.padding(12).board()
                        }
                    }
                }
            }
        }
    }

    private var backup: some View {
        VStack(alignment:.leading,spacing:15) {
            Label("仅限本机当前资料库",systemImage:"lock.shield").font(.headline)
            Text("文件使用 AES-GCM 加密。恢复需要原环境、原钥匙串和独立密码。密码不会保存，遗失后无法找回。请选择本地非同步目录和新文件名。")
                .foregroundStyle(Color.secondaryInk).fixedSize(horizontal:false,vertical:true)
            SecureField("独立备份密码（至少 12 个字符，最多 1024 字节）",text:$password)
            SecureField("再次输入密码（仅导出时需要）",text:$repeatPassword)
            HStack {
                Button("从文件恢复…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [UTType(filenameExtension:"isletbackup") ?? .data]
                    panel.resolvesAliases = false
                    panel.allowsMultipleSelection = false
                    if panel.runModal() == .OK, let file = panel.url { confirmation = .file(file) }
                }.buttonStyle(ActionStyle(primary:false)).disabled(!validPassword)
                Spacer()
                if !repeatPassword.isEmpty && !matches { Text("两次密码不一致").foregroundStyle(Color.danger) }
                Button("加密导出…") {
                    let panel = NSSavePanel()
                    panel.nameFieldStringValue = "Islet-\(id.uuidString.prefix(8)).isletbackup"
                    guard panel.runModal() == .OK, let file = panel.url else { return }
                    let secret = password
                    perform { try await store.exportVault(id,to:file,password:secret); return "已导出本机加密备份。" }
                }.buttonStyle(ActionStyle()).disabled(!validPassword || !matches)
            }
        }.textFieldStyle(.roundedBorder).padding(18).board()
    }

    private var cache: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("只清理可重新生成的缓存。保留 Cookie、站点存储、离线数据、历史和下载。")
                .foregroundStyle(Color.secondaryInk)
            ForEach(categories) { type in
                HStack {
                    Toggle(type.rawValue,isOn:Binding(get:{ selection.contains(type) },set:{ on in
                        if on { selection.insert(type) } else { selection.remove(type) }
                    })).disabled((stats?[type]?.count ?? 0) == 0)
                    Spacer()
                    if let stats {
                        Text("\(stats[type]?.count ?? 0) 个文件").foregroundStyle(Color.secondaryInk)
                        Text(size(stats[type]?.bytes ?? 0)).monospacedDigit().frame(width:110,alignment:.trailing)
                    } else { Text("待统计").foregroundStyle(Color.secondaryInk) }
                }.padding(14).board()
            }
            HStack {
                Button("重新统计") { scan() }.buttonStyle(ActionStyle(primary:false))
                Button("全选") { selection = Set(categories.filter { (stats?[$0]?.count ?? 0) > 0 }) }
                    .disabled(stats == nil)
                Spacer()
                Text("已选 \(size(selectedBytes))").foregroundStyle(Color.secondaryInk)
                Button("清理所选") { confirmation = .clean }
                    .buttonStyle(ActionStyle(primary:false,danger:true)).disabled(selection.isEmpty)
            }
        }
    }

    private func report(_ error: Error) {
        failed = true
        message = error.localizedDescription
    }

    private func refresh() {
        guard !busy else { return }
        if tab == 2 {
            stats = nil
            if !occupied { scan() }
        } else if tab == 0 {
            do { rows = try store.vaultHistory(id); daily = try store.vaultAutomatic(id) }
            catch { rows = []; report(error) }
        }
    }

    private func scan() {
        selection.removeAll()
        stats = nil
        perform {
            let result = try await store.vaultCaches(id)
            stats = result
            return "共 \(size(result.values.reduce(0) { $0 + $1.bytes }))（按文件大小统计）"
        }
    }

    private func confirm(_ action: Action) {
        switch action {
        case .delete(let snapshot):
            perform { try store.deleteVaultSnapshot(id,snapshot:snapshot); return "快照已删除。" }
        case .restore(let uuid):
            perform { try await store.restoreVault(id,from:.snapshot(uuid)); return "已恢复设置，恢复前快照已保存。" }
        case .file(let url):
            let secret = password
            perform { try await store.restoreVault(id,from:.file(url,secret)); return "已恢复备份，恢复前快照已保存。" }
        case .clean:
            let types = selection
            selection.removeAll()
            stats = nil
            perform {
                let removed = try await store.vaultCaches(id,clearing:types)
                stats = try await store.vaultCaches(id)
                return "已清理 \(removed.values.reduce(0) { $0 + $1.count }) 个缓存文件。"
            }
        }
    }

    // 在任务开始时清空输入框，防止密码跟随界面保留。异步操作期间禁止切换环境及关闭。
    private func perform(_ operation: @escaping @MainActor () async throws -> String) {
        guard !busy else { return }
        busy = true
        password = ""; repeatPassword = ""; message = ""
        Task {
            defer { busy = false }
            do { message = try await operation(); failed = false }
            catch { report(error) }
            if tab == 0 {
                do { rows = try store.vaultHistory(id) } catch { report(error) }
            }
        }
    }
}
