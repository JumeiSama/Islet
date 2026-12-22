// 用法  xcrun swift scripts/verify-kernel-provenance.swift dist [dist/KernelChannel]
// 仅检查项目指定的应用和公开签名材料，不运行浏览器，不使用钥匙串或任何个人环境。
// 独立验证版本、来源和签名，避免把上游版本、Islet 补丁修订和本机编译时间混为一谈。
import Foundation
import CryptoKit

struct Expected: Decodable {
    let version, bundleID, sourceStamp, sourceURL: String
    let revision: Int
    let sourceSHA512: String?
    let markers: [String: String]
}

struct Release: Codable {
    let browser, version, sha256: String
    let revision, bytes: Int
}

struct Envelope: Decodable {
    let payload, signature: Data
}

struct AuditError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

let fm = FileManager.default
let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

func contents(_ url: URL) throws -> String {
    try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
}

func check(_ condition: Bool, _ message: String) throws {
    if !condition { throw AuditError(message) }
}

// 大文件以流式读取核对 SHA-256，不要求内存容纳两份几百 MB 的内核压缩包。
func digest(_ url: URL) throws -> String {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    var hash = SHA256()
    while let chunk = try file.read(upToCount: 1 << 20), !chunk.isEmpty { hash.update(data: chunk) }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
}

func tool(_ command: String, _ args: [String], allowed: [Int32] = [0]) throws -> (Int32, String) {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: command)
    process.arguments = args
    process.environment = ["LC_ALL": "C", "PATH": "/usr/bin:/bin"]
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    try check(allowed.contains(process.terminationStatus), "\(command) 校验失败 \(output.prefix(500))")
    return (process.terminationStatus, output)
}

func signature(_ app: URL) throws -> String {
    _ = try tool("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
    let (_, text) = try tool("/usr/bin/codesign", ["--display", "--verbose=4", app.path])
    guard let line = text.split(separator: "\n").first(where: { $0.hasPrefix("CDHash=") }) else {
        throw AuditError("无法读取 \(app.lastPathComponent) 的签名摘要。")
    }
    return String(line.dropFirst(7))
}

// 按管理器相同的顺序，先以固定公钥验证原始载荷，再解码版本与文件清单。
// 整个流程仅持有公钥。资料库、内核更新私钥和真实浏览器配置均不在脚本输入中。
func catalog(_ channel: URL) throws -> [Release] {
    let raw = try Data(contentsOf: channel.appendingPathComponent("catalog.json"))
    try check(raw.count <= 65536, "内核更新清单过大。")
    let message = try JSONDecoder().decode(Envelope.self, from: raw)
    guard let bytes = Data(base64Encoded: try contents(project.appendingPathComponent("Resources/KernelFeed.pub"))) else {
        throw AuditError("无效的更新公钥。")
    }
    let key = try Curve25519.Signing.PublicKey(rawRepresentation: bytes)
    try check(key.isValidSignature(message.signature, for: message.payload), "更新清单未通过 Ed25519 签名验证。")
    let releases = try JSONDecoder().decode([Release].self, from: message.payload)
    try check(releases.count == 2 && Set(releases.map(\.browser)) == ["IsletGecko", "IsletChromium"], "清单须包含两个常规内核。")
    return releases
}

func audit() throws -> Data {
    let args = CommandLine.arguments
    try check((2...3).contains(args.count), "请指定双内核目录，可选第二个参数为签名更新目录。")
    let dist = URL(fileURLWithPath: args[1], isDirectory: true)
    let channel = args.count == 3 ? URL(fileURLWithPath: args[2], isDirectory: true) : nil
    let releases = try channel.map(catalog) ?? []
    let pins = try JSONDecoder().decode([String:Expected].self,
        from: Data(contentsOf: project.appendingPathComponent("Kernel/upstream.json")))
    let scratch = fm.temporaryDirectory.appendingPathComponent("Islet-audit-" + UUID().uuidString)
    try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: scratch) }
    var result = [[String: Any]]()
    for (browser, qa) in [("IsletGecko", false), ("IsletChromium", false), ("IsletGecko", true)] {
        guard let pin = pins[browser] else { throw AuditError("缺少 \(browser) 的版本约束。") }
        let folder = (qa ? "Gecko-QA/" : "") + browser + ".app"
        let app = dist.appendingPathComponent(folder)
        let meta = app.appendingPathComponent("Contents/Info.plist")
        let resources = app.appendingPathComponent("Contents/Resources")
        guard let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: meta), format: nil) as? [String:Any],
              info["CFBundleShortVersionString"] as? String == pin.version,
              info["CFBundleIdentifier"] as? String == pin.bundleID else {
            throw AuditError("\(folder) 的版本号或应用标识不匹配。")
        }
        let code = try signature(app)
        var evidence: [String: Any] = ["bundle": folder, "version": pin.version, "sourceStamp": pin.sourceStamp,
                                       "sourceURL": pin.sourceURL, "bundleID": pin.bundleID, "cdHash": code,
                                       "strictCodeSignature": true, "qa": qa]
        if browser == "IsletGecko" {
            let ini = try contents(resources.appendingPathComponent("application.ini"))
            let lines = ini.components(separatedBy: .newlines)
            guard lines.contains("Version=" + pin.version), lines.contains("SourceStamp=" + pin.sourceStamp),
                  let build = lines.first(where: { $0.hasPrefix("BuildID=") }) else {
                throw AuditError("\(folder) 的 application.ini 与版本约束不符。")
            }
            evidence["buildID"] = String(build.dropFirst(8))
            let script = try contents(project.appendingPathComponent("Kernel/prepare.sh"))
            let embedded = try contents(resources.appendingPathComponent("IsletSource/prepare.sh"))
            guard let sha = pin.sourceSHA512, !sha.isEmpty, script.contains(pin.sourceURL), script.contains(sha),
                  embedded.contains(pin.sourceURL), embedded.contains(sha) else {
                throw AuditError("Gecko 构建脚本、随包来源和上游归档摘要不一致。")
            }
            evidence["pinnedSourceSHA512"] = sha
            // 常规浏览器必须排除测试专用接口。只检查固定标记，不执行目标二进制。
            let xul = app.appendingPathComponent("Contents/MacOS/XUL")
            let (status, _) = try tool("/usr/bin/grep", ["-aFq", "islet.qa.fixture", xul.path], allowed: [0, 1])
            try check((status == 0) == qa, "\(folder) 的 QA 隔离检查失败。")
            evidence["qaFixtureInXUL"] = status == 0
        } else {
            let script = try contents(project.appendingPathComponent("Kernel/Chromium/customize.py"))
            guard let scm = info["SCMRevision"] as? String,
                  scm == pin.sourceStamp || scm.hasPrefix(pin.sourceStamp + "-"),
                  script.contains("revision = '" + pin.sourceStamp + "'") else {
                throw AuditError("Chromium 的构建提交与实际 SCMRevision 不一致。")
            }
            evidence["scmRevision"] = scm
            // 完整源码构建和本地兼容包共用上游版本与修复能力。单独验证构建
            // 路径，防止把重链的 r4 误报为已正式发布或已签署的 r5 更新包。
            let kind = try contents(resources.appendingPathComponent("IsletShutdownBuild"))
            let library = app.appendingPathComponent(
                "Contents/Frameworks/IsletChromium Framework.framework/Versions/" + pin.version +
                "/Libraries/libIsletScheduling.dylib")
            let local = kind == "r4-local-relink"
            try check(local || kind == "gn-source", "无法识别 Chromium 退出修复的构建来源。")
            try check(fm.fileExists(atPath: library.path) == local, "Chromium 构建标记和兼容库不一致。")
            evidence["shutdownBuild"] = kind
            if local {
                try check(channel == nil, "本地 r4 重链验证包没有对应的发布清单。")
                evidence["baseRevision"] = 4
                evidence["localCandidate"] = true
            }
        }
        for (name, value) in pin.markers {
            let marker = resources.appendingPathComponent(name)
            if qa { try check(!fm.fileExists(atPath: marker.path), "QA 中发现常规能力标记 \(name)。") }
            else { try check(try contents(marker) == value, "\(folder) 能力标记 \(name) 不符。") }
        }
        if !qa {
            evidence["markers"] = pin.markers
            if evidence["localCandidate"] as? Bool != true {
                evidence["expectedRevision"] = pin.revision
            }
        }
        if let channel, !qa {
            guard let release = releases.first(where: { $0.browser == browser }),
                  release.version == pin.version, release.revision == pin.revision else {
                throw AuditError("签名清单中的 \(browser) 修订号或版本不符。")
            }
            let name = "\(browser)-\(pin.version)-r\(pin.revision)-arm64.zip"
            let file = channel.appendingPathComponent(name)
            let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize
            try check(size == release.bytes, "\(name) 文件大小不符。")
            try check(try digest(file) == release.sha256, "\(name) SHA-256 不符。")
            // 通过签名和摘要校验后才解压。用两份经过严格验证的代码目录摘要做对照，
            // 避免将“同一个上游版本号”错误当成“同一个 Islet 补丁版本”。
            _ = try tool("/usr/bin/ditto", ["-x", "-k", file.path, scratch.path])
            let copy = scratch.appendingPathComponent(browser + ".app")
            try check(try signature(copy) == code, "\(name) 与双内核目录中的签名内容不同。")
            evidence["matchedChannelArchive"] = name
            evidence["channelSHA256"] = release.sha256
        }
        result.append(evidence)
    }
    let report: [String:Any] = [
        "verifiedAtUTC": ISO8601DateFormatter().string(from: Date()),
        "verifiedSignedChannel": channel != nil, "kernels": result,
        "scope": "核对版本、固定来源、能力标记与代码签名。没有重新编译上游源码，未验证 Apple 公证。"
    ]
    return try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
}

do { print(String(decoding: try audit(), as: UTF8.self)) }
catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(1)
}
