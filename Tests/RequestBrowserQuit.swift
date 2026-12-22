// 只用于 Tests/chromium_shutdown.py 创建的普通窗口。按已持有的 PID、包 ID 和
// 规范化路径三项核对，避免请求其他安装位置的浏览器退出。terminate() 是正常
// 的 AppKit 退出请求，应用仍可拒绝。最终结果由父测试进程 wait 和重开检查。
import AppKit

guard CommandLine.arguments.count == 3, let pid = Int32(CommandLine.arguments[1]), pid > 0,
      let app = NSRunningApplication(processIdentifier: pid),
      app.bundleIdentifier == "local.islet.chromium",
      app.bundleURL?.resolvingSymlinksInPath().path ==
        URL(fileURLWithPath: CommandLine.arguments[2]).resolvingSymlinksInPath().path
else { exit(2) }
exit(app.terminate() ? 0 : 1)
