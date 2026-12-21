import AppKit
import ApplicationServices

// 所有坐标都以逻辑点为单位。AppKit 以主屏左下角为原点，辅助功能以主屏左上角为原点。
// 只在获取屏幕时翻转一次，预览和实际排布随后就能使用同一张布局表，混合缩放的屏幕也无需乘像素倍率。
struct WindowDisplay: Identifiable, Equatable {
    let id: UInt32
    let name: String
    let area: CGRect

    static func visibleArea(_ frame: CGRect, primaryTop: CGFloat) -> CGRect {
        CGRect(x: frame.minX, y: primaryTop - frame.maxY, width: frame.width, height: frame.height)
    }

    @MainActor static func current() -> [Self] {
        let screens = NSScreen.screens
        // screens.first 是菜单栏基准屏，NSScreen.main 会随键盘焦点改变。
        guard let primary = screens.first else { return [] }
        return screens.enumerated().compactMap { index, screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  number.uint32Value != 0 else { return nil }
            return Self(id: number.uint32Value, name: "\(index + 1) · \(screen.localizedName)",
                        area: visibleArea(screen.visibleFrame, primaryTop: primary.frame.maxY))
        }
    }
}

// 自定义位置与大小使用屏内百分比，保存方案无需记录屏幕名称、环境标识或任何窗口内容。
// 移动起点时保留宽高，调整宽高时保留起点，防止右边缘或下边缘被推出可用区域。
struct WindowSlot: Codable, Equatable {
    var x: Int
    var y: Int
    var width: Int
    var height: Int

    var valid: Bool {
        (1...100).contains(width) && (1...100).contains(height) &&
        (0...100-width).contains(x) && (0...100-height).contains(y)
    }
}

struct WindowTile: Equatable {
    let index: Int
    let screen: UInt32
    let frame: CGRect
    let slot: WindowSlot
}

struct WindowArrangement: Codable, Equatable {
    enum Mode: String, CaseIterable, Codable {
        case grid = "网格", cascade = "层叠", custom = "自定义"
    }
    var mode = Mode.grid
    var columns = 0
    var margin = 12
    var gap = 8
    var offset = 32
    var slots: [Int: WindowSlot] = [:]

    // 对从偏好设置解码的值也做边界检查，避免异常整数参与几何计算或进入 Stepper 的范围。
    var valid: Bool {
        (0...12).contains(columns) && (0...80).contains(margin) && (0...64).contains(gap) &&
        (8...96).contains(offset) && slots.allSatisfy { $0.key >= 0 && $0.value.valid }
    }

    // 自动列数兼顾横竖屏比例和最后一行的空位。显式列数不会为不存在的窗口留出整列。
    private func columnCount(_ count: Int, in area: CGRect) -> Int {
        if columns > 0 { return min(count, columns) }
        func cost(_ cols: Int) -> Double {
            let rows = (count + cols - 1) / cols
            let aspect = area.width / area.height * CGFloat(rows) / CGFloat(cols)
            let waste = Double(cols * rows - count) / Double(count)
            return abs(log(Double(aspect) / 1.45)) + waste * 0.75
        }
        return (1...count).min { cost($0) < cost($1) } ?? 1
    }

    // 先生成完整方案再执行。屏幕拔出或空间不够时整批退出，避免只移动前几个窗口。
    // 0 代表均分所有屏幕。按屏幕顺序连续分组，使预览序号也能对应列表顺序。
    func plan(count: Int, displays: [WindowDisplay], target: UInt32) throws -> [WindowTile] {
        guard valid else { throw Problem("布局参数无效，请重置布局。") }
        guard count > 0 else { throw Problem("请先选择运行中的环境。") }
        let screens = displays.filter { target == 0 || $0.id == target }
        guard !screens.isEmpty else { throw Problem("目标屏幕已断开，请重新选择。") }
        var result: [WindowTile] = []
        for (screenIndex, screen) in screens.enumerated() {
            let n = count / screens.count + (screenIndex < count % screens.count ? 1 : 0)
            guard n > 0 else { continue }
            let region = screen.area.insetBy(dx: CGFloat(margin), dy: CGFloat(margin))
            guard !region.isNull, region.width >= 240, region.height >= 140 else {
                throw Problem("可用区域太小，请减小边距或更换屏幕。")
            }
            let cols = columnCount(n, in: region)
            let rows = (n + cols - 1) / cols
            let spacing = CGFloat(gap)
            // 随窗口数限制层叠步长，保留至少约三分之二的桌面给每个窗口。
            let step = min(CGFloat(offset), floor(min(region.width, region.height) / (3 * CGFloat(max(1, n-1)))))
            let span = step * CGFloat(n-1)

            for i in 0..<n {
                let index = result.count
                let col = i % cols, row = i / cols
                // 从网格进入自定义时，未手调的位置按屏幕内等分生成。相邻窗口共享百分比边界。
                func percent(_ value: Int, _ total: Int) -> Int {
                    Int((100 * Double(value) / Double(total)).rounded())
                }
                let x = percent(col, cols), y = percent(row, rows)
                let slot = slots[index] ?? WindowSlot(x: x, y: y, width: percent(col+1, cols)-x,
                                                       height: percent(row+1, rows)-y)
                let frame: CGRect
                switch mode {
                case .grid:
                    // 按边界取整而非累加已取整的单元宽度，奇数尺寸也恰好贴合最后一条边。
                    func edges(_ start: CGFloat, _ length: CGFloat, _ part: Int, _ total: Int) -> (CGFloat, CGFloat) {
                        let stride = (length + spacing) / CGFloat(total)
                        let left = (stride * CGFloat(part)).rounded()
                        let right = (stride * CGFloat(part+1)).rounded() - spacing
                        return (start + left, right - left)
                    }
                    let horizontal = edges(region.minX, region.width, col, cols)
                    let vertical = edges(region.minY, region.height, row, rows)
                    frame = CGRect(x: horizontal.0, y: vertical.0, width: horizontal.1, height: vertical.1)
                case .cascade:
                    guard step > 0 else { throw Problem("窗口过多，请分批层叠。") }
                    frame = CGRect(x: region.minX + step * CGFloat(i), y: region.minY + step * CGFloat(i),
                                   width: region.width - span, height: region.height - span)
                case .custom:
                    guard slot.valid else { throw Problem("自定义区域太小，请减少窗口数量。") }
                    func coordinate(_ length: CGFloat, _ percent: Int) -> CGFloat {
                        (length * CGFloat(percent) / 100).rounded()
                    }
                    let left = coordinate(region.width, slot.x), top = coordinate(region.height, slot.y)
                    frame = CGRect(x: region.minX + left, y: region.minY + top,
                                   width: coordinate(region.width, slot.x + slot.width) - left,
                                   height: coordinate(region.height, slot.y + slot.height) - top)
                }
                result.append(WindowTile(index: index, screen: screen.id, frame: frame, slot: slot))
            }
        }
        return result
    }

    // 浏览器另有各自的最小尺寸。这里先挡住明显不可用的区域，实际执行时再读回系统接受的尺寸。
    // 自定义编辑中仍保留过小区域的预览和控件，方便用户就地修正。
    static func checkSize(_ tiles: [WindowTile]) throws {
        if let small = tiles.first(where: { $0.frame.size.width < 240 || $0.frame.size.height < 140 }) {
            throw Problem("第 \(small.index + 1) 个区域小于 240 × 140 点，请放大区域或减少窗口。")
        }
    }

    // 快捷停靠只对一个明确选中的窗口生效，避免多窗口重叠后遮住彼此。
    // 和自定义布局共用百分比换算、边距及屏幕检查，不覆盖用户正在编辑的布局。
    enum Dock: String, CaseIterable {
        case left = "左半屏", right = "右半屏", center = "居中 80%", fill = "铺满可用区"

        var slot: WindowSlot {
            switch self {
            case .left: return WindowSlot(x: 0, y: 0, width: 50, height: 100)
            case .right: return WindowSlot(x: 50, y: 0, width: 50, height: 100)
            case .center: return WindowSlot(x: 10, y: 10, width: 80, height: 80)
            case .fill: return WindowSlot(x: 0, y: 0, width: 100, height: 100)
            }
        }
    }

    func dock(_ position: Dock, count: Int, displays: [WindowDisplay], target: UInt32) throws -> [WindowTile] {
        guard count == 1 else { throw Problem("快捷停靠需要选中一个窗口。") }
        guard target != 0 || displays.count == 1 else { throw Problem("请选择一个目标屏幕。") }
        var quick = self
        quick.mode = .custom
        quick.slots = [0: position.slot]
        if position == .fill { quick.margin = 0 }
        return try quick.plan(count: count, displays: displays, target: target)
    }
}

// 只从 Store 持有的会话取得 PID。保存的是本次操作的环境与进程配对，
// 即使排队期间同一环境重启，也不能把旧指令交给新的浏览器。
struct WindowOwner: Equatable {
    let id: UUID
    let pid: pid_t

    @MainActor func verify(_ store: Store) throws {
        try Task.checkCancellation()
        guard !store.closing, pid > 0, try store.windowPID(id) == pid else {
            throw Problem("环境已停止或重新启动。")
        }
    }
}

// AX 通信可能等到超时。异步入口留在主 actor 之外，同一批按顺序处理，
// 只有核对实时会话时才回到主 actor。仅访问应用的标准窗口，不访问标题、子控件或网页。
private struct OwnedWindow {
    let owner: WindowOwner
    let element: AXUIElement

    private static func read(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    private static func standard(_ element: AXUIElement, pid: pid_t) -> Bool {
        var actual: pid_t = 0
        return AXUIElementGetPid(element, &actual) == .success && actual == pid &&
            read(element, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole
    }

    static func resolve(_ owner: WindowOwner, store: Store, restoring: Bool) async throws -> Self {
        try await owner.verify(store)
        let app = AXUIElementCreateApplication(owner.pid)
        AXUIElementSetMessagingTimeout(app, 0.35)
        var main: AXUIElement?
        if let value = read(app, kAXMainWindowAttribute), CFGetTypeID(value) == AXUIElementGetTypeID() {
            main = (value as! AXUIElement)
        }
        // 最小化后某些浏览器不再提供 AXMainWindow。有多个候选时拒绝猜测，避免还原错窗口。
        if restoring, let windows = read(app, kAXWindowsAttribute) as? [AXUIElement] {
            let minimized = windows.filter {
                standard($0, pid: owner.pid) && read($0, kAXMinimizedAttribute) as? Bool == true
            }
            guard minimized.count <= 1 else { throw Problem("有多个最小化窗口，请从程序坞还原。") }
            main = minimized.first ?? main
        }
        guard let main, standard(main, pid: owner.pid) else {
            throw Problem("未找到标准主窗口，请先还原窗口或关闭对话框。")
        }
        AXUIElementSetMessagingTimeout(main, 0.35)
        return Self(owner: owner, element: main)
    }

    private func write(_ key: String, value: CFTypeRef, store: Store) async throws {
        // 读取窗口和调整尺寸之间进程可能已退出。再次核对实时 PID，且写入只使用原 AX 对象。
        try await owner.verify(store)
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid == owner.pid,
              AXUIElementSetAttributeValue(element, key as CFString, value) == .success else {
            throw Problem("窗口不可调整，请检查辅助功能权限和窗口状态。")
        }
    }

    func minimize(_ minimized: Bool, store: Store) async throws {
        if Self.read(element, kAXMinimizedAttribute) as? Bool != minimized {
            try await write(kAXMinimizedAttribute, value: minimized ? kCFBooleanTrue : kCFBooleanFalse, store: store)
        }
    }

    func frame() throws -> CGRect {
        guard Self.read(element, "AXFullScreen") as? Bool != true,
              Self.read(element, kAXMinimizedAttribute) as? Bool != true else {
            throw Problem("请先还原窗口并退出全屏。")
        }
        var point = CGPoint.zero, size = CGSize.zero
        guard let p = Self.read(element, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = Self.read(element, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID(),
              AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(s as! AXValue, .cgSize, &size),
              point.x.isFinite, point.y.isFinite, size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0 else { throw Problem("无法读取窗口位置和大小。") }
        return CGRect(origin: point, size: size)
    }

    func move(to rect: CGRect, store: Store) async throws {
        var point = rect.origin, size = rect.size
        guard let position = AXValueCreate(.cgPoint, &point), let dimensions = AXValueCreate(.cgSize, &size)
        else { throw Problem("无法生成窗口坐标。") }
        // 先缩放以便移到较小屏幕，跨屏后重设一次尺寸，消除原屏幕最大尺寸的限制。
        try await write(kAXSizeAttribute, value: dimensions, store: store)
        try await write(kAXPositionAttribute, value: position, store: store)
        try await write(kAXSizeAttribute, value: dimensions, store: store)
        let actual = try frame()
        guard abs(actual.minX - rect.minX) <= 2, abs(actual.minY - rect.minY) <= 2,
              abs(actual.width - rect.width) <= 2, abs(actual.height - rect.height) <= 2 else {
            throw Problem("系统或浏览器限制了窗口位置或尺寸。")
        }
    }
}

@MainActor
final class WindowToolsModel: ObservableObject {
    let store: Store
    @Published var selected: [UUID] = []
    @Published var layout = WindowArrangement()
    @Published var displays: [WindowDisplay] = []
    @Published var target: UInt32 = 0
    @Published var trusted = false
    @Published var status = ""
    @Published private(set) var busy = false
    @Published private(set) var errors: [UUID: String] = [:]
    @Published private var previous: [UUID: (OwnedWindow, CGRect)] = [:]
    private var job: Task<Void, Never>?
    private static let presetKey = "Islet.WindowTools.layout.v1"

    init(store: Store) {
        self.store = store
        refresh()
        selected = running.map(\.id)
        target = displays.first?.id ?? 0
        if let saved = savedLayout { layout = saved }
    }

    var running: [Profile] { store.library.profiles.filter { store.states[$0.id] == "运行中" } }
    var canUndo: Bool { !previous.isEmpty }
    var savedLayout: WindowArrangement? {
        guard let data = UserDefaults.standard.data(forKey: Self.presetKey),
              let saved = try? JSONDecoder().decode(WindowArrangement.self, from: data), saved.valid else { return nil }
        return saved
    }

    func save() {
        do {
            guard layout.valid else { throw Problem("请先修正布局参数。") }
            UserDefaults.standard.set(try JSONEncoder().encode(layout), forKey: Self.presetKey)
            status = "已保存为默认布局，下次打开时自动载入。"
        } catch { status = error.localizedDescription }
    }

    func refresh() {
        trusted = AXIsProcessTrusted()
        displays = WindowDisplay.current()
        // 拔掉显示器后保留失效目标，必须由用户重新选择，不能静默把窗口搬到别的屏幕。
        let ids = Set(running.map(\.id))
        selected.removeAll { !ids.contains($0) }
        previous = previous.filter { ids.contains($0.key) }
        errors = errors.filter { ids.contains($0.key) }
    }

    func toggle(_ id: UUID) {
        if selected.contains(id) { selected.removeAll { $0 == id } }
        else { selected.append(id) }
    }

    func focus(_ id: UUID) {
        do {
            guard !store.closing else { return }
            _ = try store.windowPID(id)
            store.focus(id)
        } catch { status = error.localizedDescription }
    }

    enum Action: Equatable {
        case arrange, minimize, restore, undo, dock(WindowArrangement.Dock)
    }

    func cancel() { job?.cancel() }

    func perform(_ action: Action) {
        guard !busy else { return }
        refresh()
        guard trusted else { status = "请先在系统设置中允许 Islet 使用辅助功能。"; return }
        do {
            let ids = action == .undo ? Array(previous.keys) : selected
            guard !ids.isEmpty else { throw Problem("没有可操作的窗口。") }
            let owners = try ids.map { WindowOwner(id: $0, pid: try store.windowPID($0)) }
            let tiles: [WindowTile]
            switch action {
            case .arrange:
                tiles = try layout.plan(count: ids.count, displays: displays, target: target)
            case .dock(let position):
                tiles = try layout.dock(position, count: ids.count, displays: displays, target: target)
            default:
                tiles = []
            }
            try WindowArrangement.checkSize(tiles)
            let screens = displays
            busy = true
            errors = [:]
            job = Task {
                defer { busy = false; job = nil }
                await execute(action, owners: owners, tiles: tiles, screens: screens)
            }
        } catch { status = error.localizedDescription }
    }

    private func execute(_ action: Action, owners: [WindowOwner], tiles: [WindowTile], screens: [WindowDisplay]) async {
        var done = 0, startedLayout = false
        for (index, owner) in owners.enumerated() {
            guard !Task.isCancelled, !store.closing else { break }
            status = "正在处理第 \(index + 1) / \(owners.count) 个窗口…"
            do {
                try owner.verify(store)
                if action == .undo {
                    // 撤销使用同一个窗口句柄，主窗口已切换也不会改动后来打开的窗口。
                    guard let (window, rect) = previous[owner.id], window.owner == owner,
                          screens.contains(where: { $0.area.intersects(rect) }) else {
                        throw Problem("原窗口或原屏幕已不可用。")
                    }
                    _ = try window.frame()
                    try await window.move(to: rect, store: store)
                    previous[owner.id] = nil
                } else {
                    let window = try await OwnedWindow.resolve(owner, store: store, restoring: action == .restore)
                    if !tiles.isEmpty {
                        let original = try window.frame()
                        guard WindowDisplay.current() == screens else { throw Problem("屏幕布局已变化，请重新应用。") }
                        // AX 不是原子操作，尺寸成功但移动失败时同样需要允许用户恢复。
                        if !startedLayout { previous = [:]; startedLayout = true }
                        previous[owner.id] = (window, original)
                        try await window.move(to: tiles[index].frame, store: store)
                    } else {
                        try await window.minimize(action == .minimize, store: store)
                    }
                }
                done += 1
            } catch is CancellationError { break }
            catch { errors[owner.id] = error.localizedDescription }
        }
        let verb = Task.isCancelled ? "已停止" : "已完成"
        status = "\(verb) \(done) / \(owners.count)" + (errors.isEmpty ? "。" : " · " + (errors.values.first ?? "请检查窗口状态。"))
    }
}

// 翻页是用户在 Islet 控制区主动发起的固定阅读动作。控制区只产生“上一页”和
// “下一页”，无需读取其他应用输入、网页内容、地址栏或剪贴板。
enum ReadingPage: Equatable {
    case previous, next

    // 触控板一个手势会送来许多小增量。反向时清空累积值，松手后的惯性不再翻页。
    struct Wheel {
        private var distance = 0.0
        private var last: TimeInterval?
        private var sampled: TimeInterval?
        mutating func turn(_ delta: Double, precise: Bool, time: TimeInterval) -> ReadingPage? {
            guard delta.isFinite, time.isFinite, delta != 0 else { return nil }
            if let sampled, time - sampled > 0.35 || time < sampled { distance = 0 }
            sampled = time
            if distance.sign != delta.sign { distance = 0 }
            distance += delta
            guard (!precise || abs(distance) >= 65), time - (last ?? -1) >= 0.30 else { return nil }
            distance = 0
            last = time
            return delta > 0 ? .previous : .next
        }
    }

    @MainActor static func destinations(source:UUID?, targets:Set<UUID>, store:Store) throws -> [WindowOwner] {
        guard !store.closing, let source, !targets.isEmpty, !targets.contains(source) else {
            throw Problem("请选择一个源窗口和至少一个其他窗口。")
        }
        let owners = try ([source]+targets).map { WindowOwner(id:$0,pid:try store.windowPID($0)) }
        guard Set(owners.map(\.pid)).count == owners.count else { throw Problem("窗口进程重复，请重新选择。") }
        return owners
    }

    @MainActor func turn(source:UUID?, targets:Set<UUID>, store:Store) async throws -> Int {
        try await WindowInput.page(self).send(source:source,targets:targets,store:store)
    }
}

// 只处理用户在可见控制面板上主动发起的单次操作。没有全局输入监听、
// 剪贴板读取、录制或后台重放。鼠标坐标以窗口左上角为原点归一化。
enum WindowInput {
    case page(ReadingPage), arrow(Arrow), click(CGPoint), text(String)

    enum Arrow: String, CaseIterable {
        case left, up, down, right
        var code: CGKeyCode {
            switch self { case .left:123; case .up:126; case .down:125; case .right:124 }
        }
    }

    func events(in frame:CGRect) throws -> [CGEvent] {
        if case .click(let unit) = self {
            let point = CGPoint(x:frame.minX + unit.x * frame.width, y:frame.minY + unit.y * frame.height)
            // 不允许控制区触及标题栏、窗口控制按钮和边缘拖拽区。
            guard unit.x.isFinite, unit.y.isFinite, point.y >= frame.minY + 96,
                  frame.insetBy(dx:8,dy:8).contains(point) else {
                throw Problem("点击超出控制区。请避开窗口边缘和上方工具栏。")
            }
            return try [CGEventType.leftMouseDown,.leftMouseUp].map { type in
                guard let event = CGEvent(mouseEventSource:nil,mouseType:type,mouseCursorPosition:point,
                                          mouseButton:.left) else { throw Problem("无法生成点击事件。") }
                event.flags = []
                event.setIntegerValueField(.mouseEventClickState,value:1)
                return event
            }
        }
        let code:CGKeyCode
        var characters = [UniChar]()
        switch self {
        case .page(let direction): code = direction == .previous ? 116 : 121
        case .arrow(let arrow): code = arrow.code
        case .text(let content):
            // 一次只发送用户明确确认的短文本，不发送回车或快捷键，防止自动提交表单。
            guard (1...20).contains(content.utf16.count), content.rangeOfCharacter(from:.controlCharacters) == nil,
                  content.rangeOfCharacter(from:.newlines) == nil else { throw Problem("请输入不超过 20 个 UTF-16 单位的单行文本。") }
            characters = Array(content.utf16)
            code = 0
        case .click: throw Problem("点击坐标无效。")
        }
        return try [true,false].map { isDown in
            guard let event = CGEvent(keyboardEventSource:nil,virtualKey:code,keyDown:isDown)
            else { throw Problem("无法生成键盘指令。") }
            event.flags = characters.isEmpty ? [.maskSecondaryFn,.maskNumericPad] : []
            if !characters.isEmpty {
                characters.withUnsafeBufferPointer {
                    event.keyboardSetUnicodeString(stringLength:$0.count,unicodeString:$0.baseAddress!)
                }
            }
            return event
        }
    }

    @MainActor func send(source:UUID?,targets:Set<UUID>,store:Store) async throws -> Int {
        let owners = try ReadingPage.destinations(source:source,targets:targets,store:store)
        guard AXIsProcessTrusted() else { throw Problem("请在系统设置中允许 Islet 使用辅助功能。") }
        // 对所有目标预先校验，避免一个窗口无效却已向其他窗口发送操作。
        var windows: [OwnedWindow] = []
        for owner in owners {
            let window = try await OwnedWindow.resolve(owner,store:store,restoring:false)
            windows.append(window)
        }
        try Task.checkCancellation()
        let deliveries = try windows.map { window in
            try window.owner.verify(store)
            try window.checkReadingWindow()
            return (window.owner,try events(in:window.frame()))
        }
        guard NSApp.isActive, AXIsProcessTrusted() else { throw Problem("请保持 Islet 控制面板在前台。") }
        for (owner, pair) in deliveries {
            try owner.verify(store)
            for event in pair { event.postToPid(owner.pid) }
        }
        return deliveries.count
    }
}

private extension OwnedWindow {
    func checkReadingWindow() throws {
        let app = AXUIElementCreateApplication(owner.pid)
        AXUIElementSetMessagingTimeout(app, 0.35)
        guard Self.read(element,kAXMinimizedAttribute) as? Bool == false,
              let focus = Self.read(app,kAXFocusedWindowAttribute), CFEqual(focus,element),
              let windows = Self.read(app,kAXWindowsAttribute) as? [AXUIElement],
              windows.filter({ Self.standard($0,pid:owner.pid) }).count == 1 else {
            throw Problem("请还原窗口，每个环境只保留一个浏览器窗口，并关闭弹窗。")
        }
    }
}
