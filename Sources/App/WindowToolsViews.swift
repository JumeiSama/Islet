import SwiftUI
import AppKit

// 两个入口共用同一个模型。切成悬浮窗时先退出 sheet，否则管理器主窗口一直处于模态状态，
// 无法启动其他环境。重新进入管理页时收起悬浮窗，保留顺序、未保存的参数和最近一次撤销。
@MainActor
private final class WindowToolsFloat: NSObject, NSWindowDelegate {
    static let shared = WindowToolsFloat()
    private var panel: NSPanel?
    private(set) var model: WindowToolsModel?

    func show(_ tools: WindowToolsModel) {
        panel?.close()
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 328, height: 356),
                             styleMask: [.titled, .closable, .utilityWindow, .resizable],
                             backing: .buffered, defer: false)
        window.title = "Islet · 窗口管理"
        window.isFloatingPanel = true
        window.level = .floating
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 328, height: 320)
        window.delegate = self
        window.contentView = NSHostingView(rootView: WindowToolsContent(store: tools.store, tools: tools, compact: true))
        window.center()
        model = tools
        panel = window
        window.makeKeyAndOrderFront(nil)
    }

    func close() { panel?.close() }

    func windowWillClose(_ notification: Notification) {
        guard let closed = notification.object as? NSPanel, closed === panel else { return }
        model?.cancel()
        panel = nil
        model = nil
    }
}

@MainActor
struct WindowToolsPanel: View {
    @StateObject private var tools: WindowToolsModel

    init(store: Store) {
        if let floating = WindowToolsFloat.shared.model, floating.store === store {
            _tools = StateObject(wrappedValue: floating)
        } else {
            _tools = StateObject(wrappedValue: WindowToolsModel(store: store))
        }
    }

    var body: some View {
        WindowToolsContent(store: tools.store, tools: tools, compact: false)
            .frame(width: 834, height: 548)
            .onAppear { WindowToolsFloat.shared.close() }
    }
}

@MainActor
private struct WindowToolsContent: View {
    @ObservedObject var store: Store
    @ObservedObject var tools: WindowToolsModel
    let compact: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var editing = 0

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 13) {
            if compact {
                modePicker
                screenPicker
                windows
            } else {
                HStack {
                    Label("窗口管理", systemImage: "macwindow.on.rectangle").font(.title2.bold())
                    Spacer()
                    Button("切换到悬浮窗") {
                        dismiss()
                        WindowToolsFloat.shared.show(tools)
                    }.disabled(tools.busy)
                    .help("保留当前布局，关闭管理面板后置顶显示快捷操作")
                }
                HStack(alignment: .top, spacing: 14) {
                    windows.frame(width: 290)
                    VStack(alignment: .leading, spacing: 11) {
                        screenPicker
                        modePicker
                        settings
                        preview
                        HStack {
                            Button("重置") { tools.layout = WindowArrangement(); editing = 0 }
                            Button("载入默认") {
                                if let saved = tools.savedLayout { tools.layout = saved }
                            }.disabled(tools.savedLayout == nil)
                            Spacer()
                            Button("保存为默认布局") { tools.save() }
                                .help("仅在本机保存布局参数，按序号套用到所选环境")
                        }
                    }.padding(14).board().disabled(tools.busy)
                }
            }
            feedback
            actions
        }
        .padding(compact ? 12 : 20)
        .background(Color.pane)
        .onAppear { tools.refresh() }
        .onChange(of: store.states) { _, _ in tools.refresh() }
        .onChange(of: tools.selected.count) { _, count in editing = min(editing, max(0, count-1)) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in tools.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in tools.refresh() }
        .onDisappear { if !compact { tools.cancel() } }
    }

    private var modePicker: some View {
        Picker("排列方式", selection: $tools.layout.mode) {
            ForEach(WindowArrangement.Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.labelsHidden().pickerStyle(.segmented).disabled(tools.busy)
    }

    private var screenPicker: some View {
        Picker("屏幕", selection: $tools.target) {
            Text("全部屏幕均分").tag(UInt32(0))
            if tools.target != 0 && !tools.displays.contains(where: { $0.id == tools.target }) {
                Text("原屏幕已断开").tag(tools.target)
            }
            ForEach(tools.displays) { display in
                Text("\(display.name) · \(Int(display.area.width)) × \(Int(display.area.height))").tag(display.id)
            }
        }.disabled(tools.busy)
    }

    private var windows: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("已选 \(tools.selected.count) / \(tools.running.count)").font(.headline).monospacedDigit()
                Spacer()
                Button("全选") { tools.selected = tools.running.map(\.id) }
                Button("清空") { tools.selected = [] }
            }
            if !compact {
                Text("按勾选顺序排列，每个环境只管理主窗口。")
                    .font(.caption).foregroundStyle(Color.secondaryInk)
            }
            Divider()
            if tools.running.isEmpty {
                Text("请先启动浏览器环境。").foregroundStyle(Color.secondaryInk)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(tools.running) { profile in
                            windowRow(profile)
                        }
                    }
                }
            }
        }.padding(compact ? 9 : 14).board().disabled(tools.busy)
    }

    private func windowRow(_ profile: Profile) -> some View {
        let id = profile.id
        let index = tools.selected.firstIndex(of: id)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 7) {
                Toggle(isOn: Binding(get: { tools.selected.contains(id) }, set: { selected in
                    if selected != tools.selected.contains(id) { tools.toggle(id) }
                })) {
                    Text(profile.name).lineLimit(1).truncationMode(.middle)
                }.toggleStyle(.checkbox).help(profile.name)
                Spacer(minLength: 2)
                if let index {
                    Text("#\(index+1)").monospacedDigit().foregroundStyle(Color.sea)
                    Menu {
                        Button("向前移动") {
                            if index > 0 { tools.selected.swapAt(index, index-1) }
                        }.disabled(index == 0)
                        Button("向后移动") {
                            if index+1 < tools.selected.count { tools.selected.swapAt(index, index+1) }
                        }.disabled(index+1 >= tools.selected.count)
                        if !compact {
                            Button("编辑此区域") { editing = index; tools.layout.mode = .custom }
                        }
                    } label: { Image(systemName: "arrow.up.arrow.down") }
                    .menuStyle(.borderlessButton).fixedSize().help("调整排列顺序")
                }
                Button { tools.focus(id) } label: { Image(systemName: "macwindow") }
                    .buttonStyle(.borderless).help("显示此环境的窗口").accessibilityLabel("显示\(profile.name)")
            }.frame(minHeight: 24)
            if let error = tools.errors[id] {
                Text(error).font(.caption).foregroundStyle(Color.danger).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var settings: some View {
        VStack(spacing: 8) {
            HStack {
                Stepper("边距 \(tools.layout.margin) 点", value: $tools.layout.margin, in: 0...80)
                Spacer(minLength: 22)
                switch tools.layout.mode {
                case .grid:
                    Stepper("间距 \(tools.layout.gap) 点", value: $tools.layout.gap, in: 0...64)
                case .cascade:
                    Stepper("偏移 \(tools.layout.offset) 点", value: $tools.layout.offset, in: 8...96, step: 4)
                case .custom:
                    Button("重置所有区域") { tools.layout.slots = [:] }
                }
            }
            if tools.layout.mode == .grid {
                Picker("每屏列数", selection: $tools.layout.columns) {
                    Text("自动").tag(0)
                    ForEach(1...12, id: \.self) { Text("\($0) 列").tag($0) }
                }
            }
        }.monospacedDigit()
    }

    // 预览中的序号直接取自执行计划。使用相同的屏幕内坐标，负原点的副屏也能正确绘制。
    @ViewBuilder private var preview: some View {
        let result = Result { try tools.layout.plan(count: tools.selected.count, displays: tools.displays, target: tools.target) }
        switch result {
        case .failure(let error):
            Text(error.localizedDescription).foregroundStyle(Color.secondaryInk)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .success(let tiles):
            if tools.layout.mode == .custom, tiles.indices.contains(editing) {
                slotEditor(tiles[editing])
            }
            GeometryReader { geometry in
                let screens = tools.displays.filter { screen in tiles.contains { $0.screen == screen.id } }
                let width = max(1, (geometry.size.width - 8 * CGFloat(screens.count-1)) / CGFloat(max(1, screens.count)))
                HStack(spacing: 8) {
                    ForEach(screens) { screen in
                        let scale = min(width / screen.area.width, geometry.size.height / screen.area.height)
                        ZStack(alignment: .topLeading) {
                            Color.pane
                            ForEach(tiles.filter { $0.screen == screen.id }, id: \.index) { tile in
                                let active = tools.layout.mode == .custom && tile.index == editing
                                let w = max(0, tile.frame.size.width * scale)
                                let h = max(0, tile.frame.size.height * scale)
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(Color.sea.opacity(active ? 0.38 : 0.16))
                                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.sea, lineWidth: active ? 2 : 1))
                                    .overlay(alignment: .topLeading) {
                                        if w > 22 && h > 17 {
                                            Text("\(tile.index + 1)").font(.caption.bold()).padding(3)
                                        }
                                    }
                                    .frame(width: w, height: h)
                                    .offset(x: (tile.frame.minX-screen.area.minX)*scale, y: (tile.frame.minY-screen.area.minY)*scale)
                            }
                        }
                        .frame(width: screen.area.width * scale, height: screen.area.height * scale)
                        .clipShape(RoundedRectangle(cornerRadius: 5)).help(screen.name)
                        .frame(width: width, height: geometry.size.height)
                    }
                }
            }
            if let small = tiles.first(where: { $0.frame.size.width < 240 || $0.frame.size.height < 140 }) {
                Text("区域 \(small.index+1) 过小，至少需要 240 × 140 点。").font(.caption).foregroundStyle(Color.danger)
            }
        }
    }

    private func slotEditor(_ tile: WindowTile) -> some View {
        let slot = tile.slot
        func field(_ title: String, _ key: WritableKeyPath<WindowSlot, Int>, _ range: ClosedRange<Int>) -> some View {
            let value = Binding<Int>(get: { slot[keyPath: key] }, set: { newValue in
                var changed = tools.layout.slots[tile.index] ?? slot
                changed[keyPath: key] = newValue
                if changed.valid { tools.layout.slots[tile.index] = changed }
            })
            return Stepper("\(title) \(value.wrappedValue)%", value: value, in: range)
        }
        return VStack(spacing: 6) {
            HStack {
                Picker("区域", selection: $editing) {
                    ForEach(tools.selected.indices, id: \.self) { Text("第 \($0+1) 个窗口").tag($0) }
                }
                Button("恢复此区域") { tools.layout.slots[tile.index] = nil }
            }
            HStack(spacing: 22) {
                field("左", \.x, 0...(100-slot.width))
                field("上", \.y, 0...(100-slot.height))
            }
            HStack(spacing: 22) {
                field("宽", \.width, 1...(100-slot.x))
                field("高", \.height, 1...(100-slot.y))
            }
        }.monospacedDigit()
    }

    @ViewBuilder private var feedback: some View {
        if tools.trusted {
            Text(tools.status.isEmpty ? "只调整窗口，不读取网页内容或转发键鼠操作。" : tools.status)
                .font(.callout).foregroundStyle(Color.secondaryInk).lineLimit(2)
        } else {
            HStack {
                Text("调整窗口需要辅助功能权限。").font(.callout)
                Button("打开设置") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Button { tools.refresh() } label: { Image(systemName: "arrow.clockwise") }.help("重新检查权限")
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if tools.busy {
                ProgressView().controlSize(.small)
                Button("停止") { tools.cancel() }
            } else {
                Menu("快捷操作") {
                    Section("单窗口停靠") {
                        ForEach(WindowArrangement.Dock.allCases, id: \.self) { position in
                            Button(position.rawValue) { tools.perform(.dock(position)) }
                                .disabled(tools.selected.count != 1)
                        }
                    }
                    Divider()
                    Button("最小化所选") { tools.perform(.minimize) }.disabled(tools.selected.isEmpty)
                    Button("还原所选") { tools.perform(.restore) }.disabled(tools.selected.isEmpty)
                    Divider()
                    Button("撤销上次排列") { tools.perform(.undo) }.disabled(!tools.canUndo)
                }.fixedSize().disabled(!tools.trusted)
                if !compact {
                    Button("撤销排列") { tools.perform(.undo) }.disabled(!tools.canUndo || !tools.trusted)
                }
            }
            Spacer(minLength: 2)
            Button("关闭") {
                tools.cancel()
                if compact { WindowToolsFloat.shared.close() } else { dismiss() }
            }.keyboardShortcut(.cancelAction)
            Button("应用布局") { tools.perform(.arrange) }
                .buttonStyle(ActionStyle(compact: true)).keyboardShortcut(.defaultAction)
                .disabled(tools.busy || tools.selected.isEmpty || !tools.trusted)
        }
    }
}
