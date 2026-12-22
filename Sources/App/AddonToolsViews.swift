import SwiftUI
import UniformTypeIdentifiers

// 由扩展中心以 sheet 打开。面板不启动环境，也不把本地包传给启动参数。
// 左侧选择保留在各自页签中，右侧独立滚动，长权限列表不会挤走关闭按钮。
struct AddonToolsPanel: View {
    @ObservedObject var store:Store
    @Environment(\.dismiss) private var dismiss
    @State private var local = false
    @State private var deployArchive:AddonArchive?
    @State private var query = ""
    @State private var onlyIssues = false
    @State private var selectedStore:UUID?
    @State private var selectedGroup:String?
    @State private var audits = [AddonAudit]()
    @State private var working = false
    @State private var feedback = ""
    @State private var failed = false

    private var config:AddonToolsConfig { store.addonConfig }
    private var archives:[AddonArchive] { config.archives }
    private func tags(_ key:String) -> String { config.tags[key]?.joined(separator:"、") ?? "" }
    private func matches(_ fields:[String]) -> Bool {
        query.trimmed.isEmpty || fields.contains { $0.localizedCaseInsensitiveContains(query.trimmed) }
    }
    private func needsAttention(_ row:AddonAudit) -> Bool {
        !row.issues.isEmpty || !(row.snapshot?.changes(from:config.baselines[row.id]).isEmpty ?? true)
    }
    private func rows(_ entry:AddonBookmark) -> [AddonAudit] { audits.filter { $0.rule.id == entry.id } }
    private var entries:[AddonBookmark] {
        (store.library.addonBookmarks ?? []).filter { entry in
            let checks = rows(entry)
            return (!onlyIssues || checks.contains(where:needsAttention)) &&
                matches([entry.label,entry.code,tags(entry.id.uuidString)] + checks.flatMap { [$0.profile.name,$0.rule.identifier] })
        }
    }
    private var groups:[AddonArchive] {
        archives.filter { item in
            item.selected && matches([item.name,tags(item.group)] + archives.filter { $0.group == item.group }.map { $0.snapshot.version })
        }
    }

    // 在主线程捕获值快照，目录扫描和整包解码都放到后台。忙碌时禁止重入，
    // 避免迟到的扫描结果覆盖刚确认的基线或两次导入同时改动选中版本。
    private func perform(_ job:@escaping @MainActor () async throws -> String) {
        guard !working else { return }
        working = true
        feedback = ""
        failed = false
        Task { @MainActor in
            defer { working = false }
            do { feedback = try await job() }
            catch { report(error) }
        }
    }
    private func report(_ error:Error) {
        failed = true
        feedback = error.localizedDescription
    }
    private func refresh() {
        let library = store.library, storage = store.storage
        perform {
            let result = await Task.detached(priority:.utility) { AddonAudit.scan(library,storage:storage) }.value
            audits = result
            try store.recordAddonChecks(result)
            return "已清点 \(result.count) 项环境分配，\(result.filter(needsAttention).count) 项待核对。"
        }
    }
    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.zip]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.resolvesAliases = false
        panel.prompt = "校验并归档"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform {
            let item = try await store.importAddonZIP(url)
            selectedGroup = item.group
            query = ""
            return "已留存 \(item.snapshot.version)，可在分配页选择目标环境。"
        }
    }
    private func export(_ item:AddonArchive) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        // 文件名仅使用经过验证的数字版本，不直接拼接清单中的名称。
        panel.nameFieldStringValue = "Islet-\(item.snapshot.version).zip"
        panel.prompt = "导出原包"
        panel.message = "请选择新文件名，已有文件会保留。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let storage = store.storage
        perform {
            try await Task.detached(priority:.utility) { try item.export(to:url,storage:storage) }.value
            return "已导出 \(item.snapshot.version)。请在浏览器中核对来源、签名和权限。"
        }
    }

    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            HStack(spacing:14) {
                Text("扩展统一管理").font(.title2.bold())
                Picker("来源",selection:$local) {
                    Text("商店部署").tag(false)
                    Text("本地归档").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width:210)
                Spacer()
                if working { ProgressView().controlSize(.small) }
                if local {
                    Button("导入 ZIP…",action:choose).buttonStyle(ActionStyle(compact:true))
                } else {
                    Button("刷新清点",action:refresh).buttonStyle(ActionStyle(primary:false,compact:true))
                }
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack(alignment:.top,spacing:14) {
                VStack(alignment:.leading,spacing:10) {
                    TextField(local ? "搜索名称、版本或标签" : "搜索名称、环境、ID 或标签",text:$query)
                        .textFieldStyle(.roundedBorder)
                    if !local { Toggle("只看待核对",isOn:$onlyIssues).controlSize(.small) }
                    sidebar
                }.frame(width:215)
                ScrollView {
                    VStack(alignment:.leading,spacing:14) {
                        if local {
                            if let item = groups.first(where:{ $0.group == selectedGroup }) ?? groups.first {
                                archiveDetail(item).id(item.group)
                            } else {
                                empty("暂无匹配的归档","导入根目录含 manifest.json 的 ZIP，可留存多个版本。")
                            }
                        } else if let entry = entries.first(where:{ $0.id == selectedStore }) ?? entries.first {
                            storeDetail(entry).id(entry.id)
                        } else {
                            empty("暂无匹配的扩展","请检查筛选条件，或在扩展中心收藏商店条目并分配环境。")
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading).padding(16)
                }.board()
            }
            Text(local ?
                 "归档按名称分组。更改选用版本不影响已分配的环境。点击「分配…」核对权限后，可在 IsletChromium 中启用、更新或停用本地扩展。" :
                 "首次读取记录权限，后续刷新对比声明。Chromium 仅列本地文件，按最高数字版本比较。实际启用与授权请在浏览器中确认。")
                .font(.callout).foregroundStyle(Color.secondaryInk).fixedSize(horizontal:false,vertical:true)
            Text(feedback.isEmpty ? " " : feedback).foregroundStyle(failed ? Color.danger : Color.sea)
                .lineLimit(2).help(feedback).textSelection(.enabled)
        }
        .padding(22).frame(width:820,height:548)
        .sheet(item:$deployArchive) { item in LocalPackagePanel(store:store,item:item) }
        .disabled(working).interactiveDismissDisabled(working)
        .onAppear { refresh() }
        .onChange(of:local) { _,_ in query = ""; feedback = "" }
    }

    @ViewBuilder private var sidebar:some View {
        if local {
            List(selection:$selectedGroup) {
                ForEach(groups) { item in
                    sidebarLabel(item.name,caption:"选用 " + item.snapshot.version,key:item.group).tag(item.group)
                }
            }.listStyle(.inset).board()
        } else {
            List(selection:$selectedStore) {
                ForEach(entries) { entry in
                    let checks = rows(entry)
                    let count = checks.filter(needsAttention).count
                    sidebarLabel(entry.label,caption:count > 0 ? "\(count) 项待核对" : "\(checks.count) 个环境",
                                 key:entry.id.uuidString,warning:count > 0).tag(entry.id)
                }
            }.listStyle(.inset).board()
        }
    }

    private func sidebarLabel(_ name:String, caption:String, key:String, warning:Bool = false) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(name).font(.headline).lineLimit(1)
            HStack(spacing:4) {
                if warning { Image(systemName:"exclamationmark.triangle") }
                Text(caption)
            }.font(.callout)
            if !tags(key).isEmpty { Text(tags(key)).font(.caption).lineLimit(1) }
        }.padding(.vertical,5)
    }
    private func empty(_ title:String,_ detail:String) -> some View {
        ContentUnavailableView(title,systemImage:"puzzlepiece.extension",description:Text(detail)).frame(minHeight:250)
    }

    // 编辑文本只在当前条目的子视图内保存，切换 ID 后重建输入状态。
    private func labelEditor(_ key:String) -> some View {
        AddonLabelEditor(value:tags(key)) { value in
            do {
                try store.tagAddon(key,text:value)
                failed = false
                feedback = "标签已保存。"
            } catch { report(error) }
        }.id(key)
    }
    private func storeDetail(_ entry:AddonBookmark) -> some View {
        let checks = rows(entry)
        return VStack(alignment:.leading,spacing:12) {
            Text(entry.label).font(.title3.bold()).textSelection(.enabled)
            Text((entry.gecko ? "Firefox" : "Chromium") + " · " + entry.code)
                .font(.callout).foregroundStyle(Color.secondaryInk).textSelection(.enabled)
            labelEditor(entry.id.uuidString)
            if checks.isEmpty { Text("暂无分配，请在「集中部署与版本」中选择环境。").foregroundStyle(.secondary) }
            ForEach(checks) { row in
                Divider()
                auditDetail(row)
            }
        }
    }
    private func auditDetail(_ row:AddonAudit) -> some View {
        let baseline = config.baselines[row.id]
        let changes = row.snapshot?.changes(from:baseline) ?? []
        return VStack(alignment:.leading,spacing:7) {
            HStack {
                Text(row.profile.name).font(.headline)
                Spacer()
                Text(row.status).foregroundStyle(needsAttention(row) ? Color.danger : Color.sea)
            }
            Text(row.profile.browser.rawValue + (row.rule.minimum.isEmpty ? " · 不限版本" : " · 最低 " + row.rule.minimum))
                .foregroundStyle(.secondary)
            if row.profile.browser.isGecko { Text(row.rule.identifier).textSelection(.enabled) }
            if !row.versions.isEmpty {
                Text("检测版本　" + row.versions.map(\.version).joined(separator:"、")).textSelection(.enabled)
            }
            if !row.issues.isEmpty {
                Text(row.issues.joined(separator:"\n")).foregroundStyle(Color.danger).textSelection(.enabled)
            }
            if let snapshot = row.snapshot {
                if !changes.isEmpty {
                    Text("权限变化 · \(baseline?.version ?? "") → \(snapshot.version)").bold().foregroundStyle(Color.danger)
                    Text(changes.joined(separator:"\n")).textSelection(.enabled)
                    Button("已核对，更新对比记录") {
                        do {
                            try store.recordAddonChecks([row],acknowledge:true)
                            failed = false
                            feedback = "已更新此环境的权限记录，浏览器授权保持不变。"
                        } catch { report(error) }
                    }
                }
                permissions(snapshot)
            }
        }.font(.callout)
    }
    private func permissions(_ snapshot:AddonSnapshot) -> some View {
        DisclosureGroup("版本 \(snapshot.version) · 声明权限 \(snapshot.permissions.count) 项") {
            Text(snapshot.permissions.isEmpty ? "未列出权限" : snapshot.permissions.joined(separator:"\n"))
                .frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled).padding(.vertical,5)
        }.font(.callout)
    }

    private func archiveDetail(_ active:AddonArchive) -> some View {
        VStack(alignment:.leading,spacing:12) {
            Text(active.name).font(.title3.bold()).textSelection(.enabled)
            labelEditor(active.group)
            ForEach(archives.filter { $0.group == active.group }) { item in
                Divider()
                HStack {
                    Text(item.snapshot.version).font(.headline)
                    if item.selected { Text("当前选用").foregroundStyle(Color.sea) }
                    Spacer()
                    if !item.selected {
                        Button("设为选用") {
                            perform {
                                try await store.restoreAddonArchive(item)
                                return "已选用 \(item.snapshot.version)，浏览器中的扩展保持不变。"
                            }
                        }
                    }
                    Button("导出 ZIP…") { export(item) }
                    Button("分配…") { deployArchive = item }
                }
                Text(item.date.formatted(date:.abbreviated,time:.shortened)).foregroundStyle(.secondary)
                Text("SHA-256  " + item.digest).font(.system(.caption,design:.monospaced)).textSelection(.enabled)
                let changes = item.snapshot.changes(from:active.snapshot)
                if !changes.isEmpty {
                    DisclosureGroup("相对当前选用版本的权限变化 · \(changes.count) 项") {
                        Text(changes.joined(separator:"\n")).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                    }.foregroundStyle(Color.danger)
                }
                permissions(item.snapshot)
            }
        }
    }
}

private struct AddonLabelEditor:View {
    @State var value:String
    let save:(String) -> Void
    var body:some View {
        HStack {
            TextField("分类标签，用逗号分隔",text:$value).textFieldStyle(.roundedBorder).onSubmit { save(value) }
            Button("保存标签") { save(value) }
        }
    }
}
