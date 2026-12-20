import Foundation
import IsletShared

// 一次进程只处理一个请求。读取到 EOF，允许 C# 写入带缩进或跨多行的 JSON。
// 直接传输 UTF-8 字节，避免控制台代码页影响中文；标准输出不混入日志。
let request = FileHandle.standardInput.readDataToEndOfFile()
let response = WorkspacePolicy.respond(to: request)
FileHandle.standardOutput.write(response)
