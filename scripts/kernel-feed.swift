// 仅用于维护者本机构建。签名私钥固定保存在工作区外，不随软件分发。
// 更换公钥需随管理器发布，下载的清单不能自己指定信任密钥。
import Foundation
import CryptoKit

let fm = FileManager.default
// 本地验证包只用于复现退出问题，不应写入正式更新目录或请求签名私钥。
let shutdownBuild = URL(fileURLWithPath: "dist/IsletChromium.app/Contents/Resources/IsletShutdownBuild")
if fm.fileExists(atPath: shutdownBuild.path), try String(contentsOf: shutdownBuild, encoding: .utf8) != "gn-source" {
    FileHandle.standardError.write(Data("本地 Chromium 验证包不能制作正式更新清单。\n".utf8))
    exit(1)
}
let dir = fm.homeDirectoryForCurrentUser.appendingPathComponent(".config/islet-release")
let keyPath = dir.appendingPathComponent("feed.ed25519")
let publicPath = URL(fileURLWithPath:"Resources/KernelFeed.pub")
try fm.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
if !fm.fileExists(atPath:keyPath.path) {
    guard !fm.fileExists(atPath:publicPath.path), CommandLine.arguments.contains("--init") else {
        fatalError("签名密钥缺失。请恢复原密钥，不要覆盖公钥。")
    }
    let key = Curve25519.Signing.PrivateKey()
    guard fm.createFile(atPath:keyPath.path,contents:key.rawRepresentation,attributes:[.posixPermissions:0o600]) else { fatalError("无法保存签名密钥") }
    try key.publicKey.rawRepresentation.base64EncodedString().write(to:publicPath,atomically:true,encoding:.utf8)
}
let key = try Curve25519.Signing.PrivateKey(rawRepresentation:Data(contentsOf:keyPath))
let expected = try String(contentsOf:publicPath,encoding:.utf8)
guard key.publicKey.rawRepresentation.base64EncodedString() == expected else { fatalError("签名密钥不匹配") }
let out = URL(fileURLWithPath:"dist/KernelChannel")
try fm.createDirectory(at:out,withIntermediateDirectories:true)
guard let revision = Int(ProcessInfo.processInfo.environment["ISLET_KERNEL_REVISION"] ?? "1"), revision > 0 else {
    fatalError("构建序号应为正整数。")
}
// 先在同一卷准备全部产物。两包均校验完成才更新清单，防止第二个包失败时
// 原来的清单指向已经被覆盖的压缩文件。相同编号禁止重复发布。
let staging = out.appendingPathComponent(".staging-" + UUID().uuidString)
try fm.createDirectory(at:staging,withIntermediateDirectories:true)
defer { try? fm.removeItem(at:staging) }
var ready = [(URL,URL)]()
var items = [[String:Any]]()
for name in ["IsletGecko","IsletChromium"] {
    let app = URL(fileURLWithPath:"dist/\(name).app")
    let info = try NSDictionary(contentsOf:app.appendingPathComponent("Contents/Info.plist"),error:())
    let version = info["CFBundleShortVersionString"] as! String
    let filename = "\(name)-\(version)-r\(revision)-arm64.zip"
    let archive = staging.appendingPathComponent(filename)
    let target = out.appendingPathComponent(filename)
    if fm.fileExists(atPath:target.path) {
        throw NSError(domain:"Islet",code:1,userInfo:[NSLocalizedDescriptionKey:"构建编号已存在，请提高 ISLET_KERNEL_REVISION。"])
    }
    ready.append((archive,target))
    let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at:temp,withIntermediateDirectories:true)
    defer { try? fm.removeItem(at:temp) }
    let copy = temp.appendingPathComponent(app.lastPathComponent)
    for args in [["/usr/bin/ditto","--norsrc",app.path,copy.path],
                 ["/usr/bin/codesign","--verify","--deep","--strict",copy.path],
                 ["/usr/bin/ditto","-c","-k","--norsrc","--keepParent",copy.path,archive.path]] {
        let p = try Process.run(URL(fileURLWithPath:args[0]),arguments:Array(args.dropFirst()))
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { fatalError("打包失败") }
    }
    let bytes = try Data(contentsOf:archive,options:.mappedIfSafe)
    let hash = SHA256.hash(data:bytes).map { String(format:"%02x",$0) }.joined()
    items.append(["browser":name,"version":version,"revision":revision,"sha256":hash,"bytes":bytes.count])
    print(filename,hash)
}
let payload = try JSONSerialization.data(withJSONObject:items,options:.sortedKeys)
let envelope = ["payload":payload.base64EncodedString(),"signature":try key.signature(for:payload).base64EncodedString()]
for (file,target) in ready { try fm.moveItem(at:file,to:target) }
try JSONSerialization.data(withJSONObject:envelope,options:.sortedKeys).write(to:out.appendingPathComponent("catalog.json"),options:.atomic)
