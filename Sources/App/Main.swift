import SwiftUI
import AppKit
import Darwin

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow?
    private var store: Store?
    private var lock: Int32 = -1

    static func main() {
        // 验收时从临时安装位置运行实际管理器，验证日常启动用的三个路径。
        // 在 AppKit 和资料库初始化前返回，不创建锁、不使用钥匙串，也不启动浏览器。
        if CommandLine.arguments.dropFirst().elementsEqual(["--check-bundled-kernels"]) {
            for browser in KernelFeed.browsers {
                guard let file = browser.binary, KernelOrigin.read(browser, binary: file) != nil else { exit(1) }
                print(file.path)
            }
            guard KernelQA.available else { exit(1) }
            print(KernelQA.binary.path)
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let storage = Storage.standard
            try storage.prepare(storage.root)
            // 从终端或访达重复启动时也不允许两个管理器同时写索引。
            lock = Darwin.open(storage.root.appendingPathComponent("manager.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
            guard lock >= 0, flock(lock,LOCK_EX | LOCK_NB) == 0 else { throw Problem("无法锁定数据目录，请确认是否已经打开 Islet。") }
            let store = try Store(storage:storage)
            self.store = store
            // 更新由管理器自身调度，退出后不安装常驻服务。未开启时不会访问网络。
            Task { [weak store] in
                while store?.closing == false {
                    await store?.scheduledVaultSnapshots()
                    await store?.scheduledChecks()
                    await store?.checkSubscriptionsIfDue()
                    do { try await Task.sleep(nanoseconds:900_000_000_000) } catch { return }
                }
            }
            createMenu()
            let w = NSWindow(contentRect:NSRect(x:0,y:0,width:1120,height:710),
                             styleMask:[.titled,.closable,.miniaturizable,.resizable,.fullSizeContentView],
                             backing:.buffered,defer:false)
            w.title = "Islet · 屿境浏览器"
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.delegate = self
            let root = NSHostingView(rootView:RootView(store:store))
            root.sizingOptions = [.minSize]
            w.contentView = root
            w.minSize = NSSize(width:1000,height:620)
            w.center()
            w.setFrameAutosaveName("IsletWindow")
            window = w
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps:true)
        } catch {
            // 索引损坏时不以空库覆盖，留给用户从备份恢复。
            let alert = NSAlert()
            alert.messageText = "无法打开本机资料库"
            alert.informativeText = error.localizedDescription
            alert.runModal()
            NSApp.terminate(nil)
        }
    }
    private func createMenu() {
        let bar = NSMenu()
        func submenu(_ name: String) -> NSMenu {
            let child = NSMenu(title:name)
            bar.addItem(withTitle:name,action:nil,keyEquivalent:"").submenu = child
            return child
        }
        let app = submenu("Islet")
        app.addItem(withTitle:"关于 Islet",action:#selector(NSApplication.orderFrontStandardAboutPanel(_:)),keyEquivalent:"")
        app.addItem(.separator())
        app.addItem(withTitle:"隐藏 Islet",action:#selector(NSApplication.hide(_:)),keyEquivalent:"h")
        app.addItem(withTitle:"退出 Islet",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        let edit = submenu("编辑")
        for (title,selector,key) in [("撤销","undo:","z"), ("剪切","cut:","x"), ("复制","copy:","c"),
                                    ("粘贴","paste:","v"), ("全选","selectAll:","a")] {
            edit.addItem(withTitle:title,action:NSSelectorFromString(selector),keyEquivalent:key)
        }
        let menu = submenu("窗口")
        menu.addItem(withTitle:"最小化",action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m")
        menu.addItem(withTitle:"关闭窗口",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        NSApp.mainMenu = bar
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        NSApp.terminate(nil)
        return false
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store, store.importingArchive || !store.states.isEmpty || store.pendingRegionPreviews > 0 || !store.maintenance.isEmpty || store.checking != nil || store.testing != nil else { return .terminateNow }
        if store.closing { return .terminateLater }
        if store.states.isEmpty {
            // 即使只有临时检测在执行，也要等待它关闭内核，防止留下孤立进程。
            Task { sender.reply(toApplicationShouldTerminate: await store.shutdown()) }
            return .terminateLater
        }
        let dialog = NSAlert()
        dialog.messageText = "退出并停止所有运行中的环境？"
        dialog.informativeText = "将关闭本应用启动的浏览器和代理进程，请先保存网页中的工作。"
        dialog.addButton(withTitle:"退出并停止")
        dialog.addButton(withTitle:"取消")
        guard dialog.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        Task { sender.reply(toApplicationShouldTerminate: await store.shutdown()) }
        return .terminateLater
    }
}
