// swift-tools-version: 5.9
import PackageDescription

// 只有与窗口和操作系统无关的代码进入此包。macOS 应用仍用 scripts/build.sh
// 编译。Windows 的命令行程序只负责标准输入输出，便于独立测试共享规则。
let package = Package(name:"IsletShared",
    products:[
        .library(name:"IsletShared",targets:["IsletShared"]),
        .executable(name:"IsletBridge",targets:["IsletBridge"])
    ],
    targets:[
        .target(name:"IsletShared",path:"Sources/Shared"),
        .executableTarget(name:"IsletBridge",dependencies:["IsletShared"]),
        .testTarget(name:"SharedTests",dependencies:["IsletShared"],path:"Tests/Shared")
    ])
