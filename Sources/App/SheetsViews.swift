import SwiftUI
import UniformTypeIdentifiers

// 由主窗口以 .sheet 呈现。文件选择和错误提示都留在当前面板，
// 只有用户确认预览后才写入资料库，关闭或换文件不会沿用上次的导入计划。
struct SheetsPanel:View {
    @ObservedObject var store:Store
    @Environment(\.dismiss) private var dismiss
    @State private var plan:EnvironmentSheets.Plan?
    @State private var selected:UUID?
    @State private var fileName = ""
    @State private var error = ""
    @State private var status = ""
    @State private var busy = false

    init(store:Store) { self.store = store }

    private var excel:UTType { UTType(filenameExtension:"xlsx") ?? .spreadsheet }

    @MainActor private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [excel,.commaSeparatedText]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "预览"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        fileName = url.lastPathComponent
        plan = nil
        selected = nil
        busy = true
        error = ""
        status = "正在读取并校验表格…"
        Task { @MainActor in
            defer { busy = false; status = "" }
            do {
                // 只将文件解析放到后台；生成计划时再从主线程取得当前环境及维护状态。
                let rows = try await Task.detached(priority:.userInitiated) {
                    try EnvironmentSheets.read(url)
                }.value
                let result = try EnvironmentSheets.preview(rows,store:store)
                plan = result
                selected = result.changes.first?.id
            } catch { self.error = error.localizedDescription }
        }
    }

    @MainActor private func save(_ format:EnvironmentSheets.Format) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format == .xlsx ? excel : .commaSeparatedText]
        panel.nameFieldStringValue = "Islet 环境." + format.rawValue
        panel.prompt = "导出"
        panel.message = "导出全部在用环境的常规配置。首页和备注为明文，请先检查是否含有私密信息。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let snapshot = store.library
        error = ""
        status = "正在导出…"
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                try await Task.detached(priority:.userInitiated) {
                    let data = try EnvironmentSheets.export(snapshot,format:format)
                    try data.write(to:url,options:.atomic)
                }.value
                status = "已导出 \(snapshot.profiles.count) 个环境到 \(url.lastPathComponent)"
            } catch {
                status = ""
                self.error = error.localizedDescription
            }
        }
    }

    private func commit() {
        guard let plan else { return }
        do {
            try EnvironmentSheets.apply(plan,store:store)
            store.notice = "表格导入完成，\(plan.summary)。"
            dismiss()
        } catch {
            // 不重读原文件或自动刷新失效的计划，以免用户确认的是不同的一批值。
            self.error = error.localizedDescription
            status = ""
        }
    }

    private var introduction:some View {
        VStack(alignment:.leading,spacing:14) {
            Label("如何填写表格",systemImage:"tablecells").font(.headline)
            Text("先导出当前配置作为模板，可用 Excel 编辑，也可使用 UTF-8 编码的逗号分隔文件。")
            Text(EnvironmentSheets.headers.joined(separator:"　")).font(.callout.weight(.medium))
                .foregroundStyle(Color.sea).textSelection(.enabled)
            Divider()
            Grid(alignment:.leading,horizontalSpacing:20,verticalSpacing:12) {
                GridRow { Text("新建环境").bold(); Text("填写名称，ID 留空。未匹配的 ID 也会生成新的本机 ID。") }
                GridRow { Text("更新环境").bold(); Text("保留原 ID。删除整列可保留旧值，可选项留空会清除该项。") }
                GridRow { Text("代理与标签").bold(); Text("代理名需与本机唯一节点一致。标签用逗号分隔，最多 12 个。") }
                GridRow { Text("文件限制").bold(); Text("最多 5000 行、8 MiB。Excel 仅支持一张工作表，请将公式粘贴为值。") }
            }
        }
        .frame(maxWidth:.infinity,alignment:.leading).padding(20)
        .background(.quaternary.opacity(0.5),in:RoundedRectangle(cornerRadius:12))
    }

    // 表格只展示便于快速扫描的列。下方可滚动的详情允许逐行检查长备注和完整 URL，
    // 并显示修改前的名称及 ID，避免重命名时难以核实目标。
    private func preview(_ plan:EnvironmentSheets.Plan) -> some View {
        VStack(alignment:.leading,spacing:9) {
            HStack {
                Text(fileName).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(plan.summary).fontWeight(.semibold).foregroundStyle(Color.sea)
            }
            Table(plan.changes,selection:$selected) {
                TableColumn("行") { item in Text("\(item.number)").monospacedDigit() }.width(36)
                TableColumn("操作") { item in
                    Text(item.before == nil ? "新建" : "更新").foregroundStyle(item.before == nil ? Color.sea : .primary)
                }.width(48)
                TableColumn("名称") { item in Text(item.after.name) }
                TableColumn("分组") { item in Text(item.after.group) }
                TableColumn("浏览器") { item in Text(item.after.browser.rawValue) }
                TableColumn("代理") { item in Text(item.proxyName.isEmpty ? "系统网络" : item.proxyName) }
            }.frame(minHeight:125)
            if let item = plan.changes.first(where:{ $0.id == selected }) {
                ScrollView {
                    VStack(alignment:.leading,spacing:5) {
                        let p = item.after
                        Text((item.before.map { "原环境「\($0.name)」" } ?? "新环境") + " · " + p.id.uuidString)
                            .font(.caption.monospaced()).foregroundStyle(.secondary)
                        Text("首页　" + (p.homepage.isEmpty ? "默认" : p.homepage))
                        Text("尺寸　\(p.size.isEmpty ? "默认" : p.size)　　语言　\(p.language.isEmpty ? "默认" : p.language)　　时区　\(p.timezone.isEmpty ? "默认" : p.timezone)")
                        Text("标签　" + (p.tags?.joined(separator:"、") ?? "无"))
                        Text("备注　" + (p.note ?? "无"))
                    }.frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled)
                }.frame(height:110)
            }
        }
    }

    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text("环境表格").font(.title2.bold())
                Spacer()
                Menu("导出全部（\(store.library.profiles.count)）") {
                    Button("Excel 工作簿（.xlsx）") { save(.xlsx) }
                    Button("UTF-8 文本（.csv）") { save(.csv) }
                }.fixedSize()
                Button(plan == nil ? "选择文件…" : "重新选择…",action:choose)
                    .buttonStyle(ActionStyle(primary:false,compact:true))
            }.disabled(busy)
            Text("只交换常规配置和代理名称，不包含代理凭据、浏览记录或会话。分享前请检查明文首页和备注。")
                .foregroundStyle(.secondary)
            if let plan { preview(plan) } else { Spacer(); introduction; Spacer() }
            Divider()
            HStack(spacing:12) {
                if busy { ProgressView().controlSize(.small) }
                if !error.isEmpty {
                    Text(error).foregroundStyle(.red).lineLimit(3).help(error).textSelection(.enabled)
                } else {
                    Text(status.isEmpty ? "确认后一次写入全部行，任一行有误均不保存。" : status)
                        .foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(primary:false))
                Button("确认导入",action:commit).buttonStyle(ActionStyle()).disabled(busy || plan == nil)
            }
        }.padding(22).frame(width:760,height:550).tint(Color.sea)
    }
}
