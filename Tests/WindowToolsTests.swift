import AppKit

extension Tests {
    @MainActor static func windowToolsTests(_ storage: Storage) async throws {
        // 只使用合成的逻辑点坐标，不依赖测试机的显示器数量、权限和浏览器。
        // 副屏位于左上角，涵盖负坐标以及两屏各自预留菜单栏、程序坞后的工作区。
        let area = WindowDisplay.visibleArea(CGRect(x: -1280, y: 920, width: 1280, height: 700), primaryTop: 900)
        try check(area == CGRect(x: -1280, y: -720, width: 1280, height: 700), "副屏纵轴翻转错误")
        let first = WindowDisplay(id: 7, name: "内屏", area: CGRect(x: 0, y: 25, width: 1513, height: 901))
        let second = WindowDisplay(id: 9, name: "外屏", area: area)
        let screens = [first, second]
        var layout = WindowArrangement(columns: 2, margin: 10, gap: 6)
        let grid = try layout.plan(count: 4, displays: screens, target: 7)
        try WindowArrangement.checkSize(grid)
        try check(grid[0].frame.origin == CGPoint(x: 10, y: 35) &&
                  grid[3].frame.maxX == 1503 && grid[3].frame.maxY == 916, "边距或奇数尺寸产生漂移")
        try check(grid[1].frame.minX - grid[0].frame.maxX == 6 &&
                  grid[2].frame.minY - grid[0].frame.maxY == 6, "水平或垂直间距错误")
        let spread = try layout.plan(count: 5, displays: screens, target: 0)
        try check(spread.map(\.screen) == [7,7,7,9,9] && spread.map(\.index) == Array(0..<5), "跨屏分组或序号错误")
        try check(spread.allSatisfy { ($0.screen == 7 ? first : second).area.contains($0.frame) }, "窗口越过屏幕边缘")
        try check(try layout.plan(count: 1, displays: screens, target: 0).count == 1, "屏幕多于窗口时产生空窗口")
        try rejects("空选择") { _ = try layout.plan(count: 0, displays: screens, target: 7) }
        try rejects("屏幕断开") { _ = try layout.plan(count: 3, displays: [first], target: 9) }
        try rejects("没有屏幕") { _ = try layout.plan(count: 1, displays: [], target: 0) }

        // 左右停靠共用中线，在奇数宽度下也不能重叠或漏出一条缝。快捷操作不改动原方案。
        let left = try layout.dock(.left, count: 1, displays: screens, target: 7)[0].frame
        let right = try layout.dock(.right, count: 1, displays: screens, target: 7)[0].frame
        try check(left.maxX == right.minX && layout.mode == .grid && layout.slots.isEmpty, "快捷停靠覆盖布局或中线错位")
        try check(try layout.dock(.fill, count: 1, displays: screens, target: 9)[0].frame == area, "铺满未使用屏幕可用区")
        let centered = try layout.dock(.center, count: 1, displays: screens, target: 9)[0].frame
        try check(centered.midX == area.midX && centered.midY == area.midY, "快捷居中偏移")
        try rejects("多窗口停靠") { _ = try layout.dock(.left, count: 2, displays: screens, target: 7) }
        try rejects("停靠目标屏幕不明确") { _ = try layout.dock(.left, count: 1, displays: screens, target: 0) }

        layout.columns = 0
        // 自动网格针对横屏和竖屏分别选列，检查排布完整、互不覆盖且都在可用范围内。
        let portrait = WindowDisplay(id: 1, name: "竖屏", area: CGRect(x: 1550, y: -50, width: 900, height: 1600))
        for display in [first, portrait] {
            for count in 1...12 {
                let tiles = try layout.plan(count: count, displays: [display], target: display.id)
                try check(tiles.count == count, "自动网格遗漏窗口")
                for tile in tiles {
                    try check(display.area.contains(tile.frame) &&
                              !tiles.prefix(tile.index).contains { $0.frame.intersects(tile.frame) }, "自动网格重叠或越界")
                }
            }
        }
        layout.mode = .cascade
        let cascade = try layout.plan(count: 3, displays: screens, target: 9)
        try check(cascade[1].frame == cascade[0].frame.offsetBy(dx: 32, dy: 32), "层叠偏移错误")
        layout.offset = 96
        let dense = try layout.plan(count: 20, displays: screens, target: 9)
        try check(dense.allSatisfy { area.contains($0.frame) && $0.frame.height > 400 }, "密集层叠窗口过小或越界")

        layout.mode = .custom
        layout.margin = 0
        layout.slots[0] = WindowSlot(x: 25, y: 10, width: 50, height: 80)
        let custom = try layout.plan(count: 1, displays: screens, target: 9)
        try check(custom[0].frame == CGRect(x: -960, y: -650, width: 640, height: 560), "百分比布局位置错误")
        let saved = try JSONEncoder().encode(layout)
        try check(try JSONDecoder().decode(WindowArrangement.self, from: saved) == layout, "布局保存后参数丢失")
        layout.slots[0]?.width = 1
        try rejects("区域太小") {
            try WindowArrangement.checkSize(layout.plan(count: 1, displays: screens, target: 9))
        }
        layout.slots[0]?.width = Int.max
        try rejects("百分比溢出") { _ = try layout.plan(count: 1, displays: screens, target: 9) }
        layout.slots = [:]
        layout.gap = -1
        try rejects("负间距") { _ = try layout.plan(count: 1, displays: screens, target: 9) }
        print("PASS: 窗口坐标转换、网格与层叠、跨屏分组、自定义布局和参数边界")

        // 使用测试根目录的独立空库。不给 AX 发送请求，即使填入当前有效 PID，
        // 只要不属于 Store 正在运行的环境，就必须在触及系统窗口之前拒绝。
        let isolated = Storage(root: storage.root.appendingPathComponent("WindowTools-\(UUID().uuidString)"))
        let store = try Store(storage: isolated)
        let id = store.library.profiles.first?.id ?? UUID()
        let owner = WindowOwner(id: id, pid: ProcessInfo.processInfo.processIdentifier)
        try rejects("未启动的环境") { try owner.verify(store) }
        let frame = CGRect(x:-1000,y:80,width:800,height:600)
        let pair = try WindowInput.click(CGPoint(x:0.25,y:0.5)).events(in:frame)
        try check(pair.map(\.type) == [.leftMouseDown,.leftMouseUp] &&
                  pair.allSatisfy({$0.location == CGPoint(x:-800,y:380)}),"多屏鼠标事件坐标不符")
        try rejects("标题栏点击") { _ = try WindowInput.click(CGPoint(x:0.3,y:0.02)).events(in:frame) }
        try rejects("多行文本") { _ = try WindowInput.text("提交\n").events(in:frame) }
        let keys = try WindowInput.text("同步 A").events(in:frame)
        var buffer = [UniChar](repeating:0,count:20)
        var count = 0
        keys[0].keyboardGetUnicodeString(maxStringLength:20,actualStringLength:&count,unicodeString:&buffer)
        try check(keys.map(\.type) == [.keyDown,.keyUp] && String(decoding:buffer.prefix(count),as:UTF16.self) == "同步 A","键盘文本错误")
        print("PASS: 键鼠面板的跨屏坐标、Unicode 按键和无效输入拦截")
        var wheel = ReadingPage.Wheel()
        try check(wheel.turn(30,precise:true,time:1) == nil &&
                  wheel.turn(36,precise:true,time:1.03) == .previous &&
                  wheel.turn(90,precise:true,time:1.08) == nil &&
                  wheel.turn(-1,precise:false,time:1.5) == .next &&
                  wheel.turn(.infinity,precise:true,time:2) == nil,"滚轮方向和节流")
        try rejects("目标与源重复") { _ = try ReadingPage.destinations(source:id,targets:[id],store:store) }
        try rejects("目标未运行") { _ = try ReadingPage.destinations(source:id,targets:[UUID()],store:store) }
        try rejects("没有翻页目标") { _ = try ReadingPage.destinations(source:id,targets:[],store:store) }
        print("PASS: 翻页控制区的滚轮方向、节流和无效目标拒绝")
        store.closing = true
        try rejects("管理器退出时发出新指令") { try owner.verify(store) }
        print("PASS: 窗口工具拒绝未持有进程与退出期间操作")
    }
}
