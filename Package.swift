// swift-tools-version: 5.9
import PackageDescription

// 只有与窗口和操作系统无关的代码进入此包。macOS 应用仍用 scripts/build.sh
// 编译；Windows 上可以先独立运行 swift test，再逐步增添平台适配器。
let package = Package(name:"IsletShared",
    products:[.library(name:"IsletShared",targets:["IsletShared"])],
    targets:[
        .target(name:"IsletShared",path:"Sources/Shared"),
        .testTarget(name:"SharedTests",dependencies:["IsletShared"],path:"Tests/Shared")
    ])
