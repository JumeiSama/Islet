import Foundation
import XCTest
import IsletShared

// 直接通过 UTF-8 协议测试，避免测试重用实现里的 CodingKeys 而漏掉与 C#
// 的大小写差异。所有 ID、网址和扩展清单均为模拟数据，不读写用户目录。
final class WorkspaceTests: XCTestCase {
    private typealias Object = [String: Any]
    private let a = "aaaaaaaa-0000-4000-8000-111111111111"
    private let b = "bbbbbbbb-0000-4000-8000-222222222222"

    private var sample: Object {
        ["id": a, "name": "工作区", "group": "甲", "browser": "Edge",
         "homepage": "https://example.org/", "language": "zh-CN", "timezone": "Asia/Shanghai",
         "size": "1280x800", "proxyId": b, "theme": "dark", "cpu": 4,
         "blockWebGL": true, "blockRTC": true, "blockAudio": false, "blockLocation": true,
         "blockNotifications": false, "blockOfflineAudio": true,
         "blockCanvas": true, "blockWebGL2": false, "blockWebGPU": true, "blockMedia": true,
         "blockPrompts": false, "blockRendererInfo": true, "blockDeviceMemory": false]
    }

    // 比较实际 JSON，避免不同平台对 NSDictionary 中 NSNumber 和 Bool
    // 的相等判断掩盖协议类型错误。键顺序不属于协议的一部分。
    private func canonical(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    }

    private func request(_ input: Object, ok: Bool = true, status: String = "",
                         file: StaticString = #filePath, line: UInt = #line) throws -> [Object] {
        let data = try JSONSerialization.data(withJSONObject: input)
        let result = try JSONSerialization.jsonObject(with: WorkspacePolicy.respond(to: data))
        let reply = try XCTUnwrap(result as? Object)
        XCTAssertEqual(Set(reply.keys), ["ok", "error", "profiles", "status"], file: file, line: line)
        XCTAssertEqual(reply["ok"] as? Bool, ok, "\(reply["error"] ?? "")", file: file, line: line)
        XCTAssertEqual((reply["error"] as? String)?.isEmpty, ok, file: file, line: line)
        XCTAssertEqual(reply["status"] as? String, status, file: file, line: line)
        let profiles = try XCTUnwrap(reply["profiles"] as? [Object])
        if !ok { XCTAssertTrue(profiles.isEmpty, file: file, line: line) }
        return profiles
    }

    func testEnvelopeAndErrors() throws {
        _ = try request(["action": "ping"], status: "pong")
        _ = try request([:], ok: false)
        _ = try request(["action": "other"], ok: false)
        _ = try request(["action": "save"], ok: false)
        _ = try request(["action": "batch", "count": "1"], ok: false)
        let data = WorkspacePolicy.respond(to: Data("{".utf8))
        let result = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? Object)
        XCTAssertEqual(result["ok"] as? Bool, false)
    }

    func testSaveRoundTripAndUpdate() throws {
        var form = sample
        form["id"] = ""
        form["name"] = " 工作区 "
        let items = try request(["action": "save", "profile": form])
        let saved = try XCTUnwrap(items.first)
        let id = try XCTUnwrap(saved["id"] as? String)
        XCTAssertEqual(UUID(uuidString: id)?.uuidString.lowercased(), id)
        var expected = sample
        expected["id"] = id
        XCTAssertEqual(try canonical(saved), try canonical(expected))
        expected["name"] = "修改"
        let updated = try request(["action": "save", "profile": expected, "profiles": items])
        XCTAssertEqual(updated.count, 1)
        XCTAssertEqual(updated.first?["name"] as? String, "修改")
        expected["browser"] = "Brave"
        _ = try request(["action": "save", "profile": expected, "profiles": items], ok: false)
    }

    func testWindowsDefaultsAndBrowserChoices() throws {
        let defaults = try request(["action": "save", "profile": ["name": "本地工作区"]])
        XCTAssertEqual(defaults.first?["browser"] as? String, "Edge")
        XCTAssertEqual(defaults.first?["theme"] as? String, "system")
        for browser in ["IsletGecko", "IsletChromium", "Chrome", "Edge", "Firefox", "Brave"] {
            let form = ["name": "Test", "browser": browser]
            let result = try request(["action": "save", "profile": form])
            XCTAssertEqual(result.first?["browser"] as? String, browser)
            _ = try request(["action": "save", "profiles": result, "profile": ["name": " test "]], ok: false)
        }
    }

    func testPrivacyDefaultsAndTemplateIsolation() throws {
        for field in ["blockCanvas", "blockWebGL2", "blockWebGPU", "blockMedia",
                      "blockPrompts", "blockRendererInfo", "blockDeviceMemory"] {
            let old = try request(["action": "save", "profile": ["name": "旧环境"]])
            XCTAssertEqual(old.first?[field] as? Bool, false)
            let form: Object = ["name": "新模板", "browser": "IsletChromium", field: true]
            let saved = try request(["action": "template", "profile": form])
            XCTAssertEqual(saved.first?[field] as? Bool, true)
            let items = try request(["action": "batch", "count": 2, "first": 1,
                                     "profile": try XCTUnwrap(saved.first)])
            XCTAssertEqual(items.compactMap { $0[field] as? Bool }, [true, true])
            var edited = items[0]
            edited[field] = false
            let changed = try request(["action": "save", "profiles": items, "profile": edited])
            XCTAssertEqual(changed.compactMap { $0[field] as? Bool }, [false, true])
        }
    }

    func testInvalidInputs() throws {
        let invalid: [(String, Any)] = [
            ("id", "../Profiles"), ("id", a.uppercased()), ("name", "  "),
            ("name", String(repeating: "字", count: 61)), ("group", String(repeating: "a", count: 41)),
            ("browser", "any.exe"), ("language", "--flag"), ("timezone", "Invalid/Zone"),
            ("theme", "auto"), ("cpu", 3), ("size", "0x800"), ("homepage", "file:///local"),
            ("homepage", "--help"), ("homepage", "https://user:password@example.org/"),
            ("homepage", "https://example.org:99999"), ("homepage", "https://example.org/\n--flag")
        ]
        for (field, value) in invalid {
            var form = sample
            form[field] = value
            _ = try request(["action": "save", "profile": form], ok: false)
        }
    }

    func testBatchNumbersAndAtomicity() throws {
        var input: Object = ["action": "batch", "first": 9, "count": 2, "profile": sample]
        let items = try request(input)
        XCTAssertEqual(items.compactMap { $0["name"] as? String }, ["工作区 009", "工作区 010"])
        let ids = Set(items.compactMap { $0["id"] as? String })
        XCTAssertEqual(ids.count, 2)
        XCTAssertFalse(ids.contains(a))
        input["profiles"] = [try XCTUnwrap(items.last)]
        _ = try request(input, ok: false)
        input["profiles"] = []
        input["first"] = Int.max
        _ = try request(input, ok: false)
        input["first"] = 1
        for count in [0, 101] {
            input["count"] = count
            _ = try request(input, ok: false)
        }
    }

    func testEditAndDeleteOnlySelected() throws {
        var second = sample
        second["id"] = b
        second["name"] = "乙"
        var input: Object = ["action": "edit", "profiles": [sample, second], "ids": [a],
                             "fields": ["group", "homepage", "size", "proxyId"],
                             "profile": ["group": " 新组 ", "homepage": "", "size": "1440x900",
                                         "proxyId": "", "browser": "Chrome", "name": "忽略"]]
        let result = try request(input)
        var expected = sample
        expected["group"] = "新组"
        expected["homepage"] = ""
        expected["size"] = "1440x900"
        expected["proxyId"] = ""
        XCTAssertEqual(try canonical(result), try canonical([expected, second]))
        input["fields"] = ["group"]
        let grouped = try request(input)
        var onlyGroup = sample
        onlyGroup["group"] = "新组"
        XCTAssertEqual(try canonical(grouped), try canonical([onlyGroup, second]))
        input["fields"] = ["group", "browser"]
        _ = try request(input, ok: false)
        let remaining = try request(["action": "delete", "profiles": result, "ids": [a]])
        XCTAssertEqual(try canonical(remaining), try canonical([second]))
        _ = try request(["action": "delete", "profiles": [sample], "ids": [a, b]], ok: false)
        _ = try request(["action": "delete", "profiles": [sample, sample], "ids": [a]], ok: false)
        _ = try request(["action": "delete", "profiles": result], ok: false)
    }

    func testTemplateAndApply() throws {
        let templates = try request(["action": "template", "profiles": [sample], "profile": sample])
        XCTAssertEqual(templates.count, 1)
        let template = try XCTUnwrap(templates.first)
        XCTAssertEqual(template["id"] as? String, "")
        XCTAssertEqual(template["proxyId"] as? String, "")
        var target: Object = ["id": b, "name": "目标", "proxyId": a, "browser": "Edge"]
        let result = try request(["action": "apply", "profiles": [target], "profile": template, "ids": [b]])
        var expected = sample
        expected["id"] = b
        expected["name"] = "目标"
        expected["proxyId"] = a
        XCTAssertEqual(try canonical(result), try canonical([expected]))
        target["browser"] = "Chrome"
        _ = try request(["action": "apply", "profiles": [sample, target],
                         "profile": template, "ids": [a, b]], ok: false)
    }

    func testStatusUsesDeploymentRules() throws {
        let rows = [["name": "扩展", "identifier": "addon", "version": "1.9", "state": "启用"],
                    ["name": "扩展", "identifier": "addon", "version": "1.10", "state": "停用"],
                    ["name": "扩展", "identifier": "other", "version": "9", "state": "启用"]]
        let input: Object = ["action": "status", "identifier": "addon", "minimum": "1.10.0",
                             "profiles": [sample], "rows": rows]
        let result = try request(input, status: "1.10 · 版本达标 · 停用")
        XCTAssertEqual(try canonical(result), try canonical([sample]))
        _ = try request(["action": "status", "identifier": "addon"], status: "未检测到")
    }
}
