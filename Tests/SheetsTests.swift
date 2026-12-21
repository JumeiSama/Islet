import Foundation
import CryptoKit

extension Tests {
    @MainActor static func sheetsTests(_ storage:Storage) async throws {
        // 只操作调用方指定的临时测试库。代理使用随机内存密钥，绝不调用钥匙串或启动浏览器。
        let db = Storage(root:storage.root.appendingPathComponent("表格-\(UUID().uuidString)"))
        let store = try Store(storage:db)
        let secret = "synthetic-secret-123"
        let node = try Candidate(["name":"节点,甲","type":"http","server":"private.invalid","port":1234,"password":secret])
        let key = SymmetricKey(size:.bits256)
        let saved = try SavedNode(node,key:key)
        var old = Profile(name:"中文, \"引号\" & <文字>",group:"@分组",browser:.isletGecko,proxy:saved.id,
                          homepage:"https://example.org/?a=1&b=2",language:"zh-CN",timezone:"Asia/Shanghai",size:"1280x800")
        old.tags = ["甲","乙"]
        old.note = "  =1+1\r\n第二行，\"原文\""
        old.launchCount = 37
        old.kernelPin = "bundled"
        old.disableWebGL = true
        try store.update { $0.profiles = [old]; $0.nodes = [saved] }
        let initial = store.library.profiles

        @MainActor func plan(_ csv:String) throws -> EnvironmentSheets.Plan {
            try EnvironmentSheets.preview(EnvironmentSheets.decode(Data(csv.utf8),format:.csv),store:store)
        }
        for format in EnvironmentSheets.Format.allCases {
            let data = try EnvironmentSheets.export(store.library,format:format)
            for token in [secret,"private.invalid","bundled","launchCount","kernelPin",saved.id.uuidString,saved.encrypted.base64EncodedString()] {
                try check(data.range(of:Data(token.utf8)) == nil,"导出泄漏本机字段或节点数据")
            }
            if format == .csv {
                let text = String(decoding:data,as:UTF8.self)
                try check(text.hasPrefix("\u{feff}") && text.contains("\"'@分组\"") && text.contains("\"'  =1+1"),"CSV 公式未转义")
            }
            let rows = try EnvironmentSheets.decode(data,format:format)
            let result = try EnvironmentSheets.preview(rows,store:store)
            try check(result.created == 0 && result.changes.map(\.after) == initial,"中文、引号、多行、标签或代理未能往返")
        }

        let id = old.id.uuidString
        for csv in [
            "名称,密码\n甲,abc","名称,name\na,b","名称\n\"没有闭合","名称\n\"甲\"多余",
            "名称,备注\n甲","名称\n=1+1","名称\n\t+123","名称\n  -123","名称\n@SUM(1)",
            "名称\nA\na","ID,名称\n非法,甲","ID,名称\n\(id),甲\n\(id),乙",
            "名称,代理名\n甲,未保存","名称,浏览器\n甲,/tmp/fake","名称,尺寸\n甲,1x1",
            "名称,时区\n甲,No/Such","名称,语言\n甲,???","名称,首页\n甲,file:///tmp/x",
            "名称,首页\n甲,https://a:b@example.org/","名称,首页\n甲,https://example.org/?access_token=secret",
            "名称,标签\n甲," + String(repeating:"字",count:25),
            "名称,标签\n甲," + (1...13).map(String.init).joined(separator:"；"),
            "名称,备注\n甲," + String(repeating:"文",count:501),
            "ID,名称,首页\n\(id),先改,\n,后错,javascript:bad"
        ] {
            try rejects("非法表格") { _ = try plan(csv) }
        }
        try rejects("非 UTF-8") { _ = try EnvironmentSheets.decode(Data([0xff,0xff]),format:.csv) }
        try rejects("文件上限") { _ = try EnvironmentSheets.decode(Data(count:EnvironmentSheets.maxFile+1),format:.csv) }
        try check(store.library.profiles == initial && (try db.load()).profiles == initial,"预览或失败行修改了资料库")

        let foreign = UUID()
        let edits = try plan("ID,名称,分组,标签,备注,代理名\r\n\(id),重命名,,甲；甲、乙,'=纯文本,\"节点,甲\"\r\n\(foreign),外来,新组,,,\r\n,新环境,,,,")
        try check(edits.created == 2 && edits.changes[1].id != foreign,"外来 ID 被用作本机环境目录")
        store.maintenance.insert(old.id)
        try rejects("维护期间预览") { _ = try plan("ID,名称\n\(id),改名") }
        try rejects("预览后进入维护") { try EnvironmentSheets.apply(edits,store:store) }
        store.maintenance.remove(old.id)
        try check(try db.load().profiles == initial && store.library.profiles == initial,"维护状态未阻止整批变更")
        try EnvironmentSheets.apply(edits,store:store)
        let result = try db.load().profiles
        guard let edited = result.first(where:{ $0.id == old.id }) else { throw Problem("更新丢失原 ID") }
        try check(result.count == 3 && edited.name == "重命名" && edited.group.isEmpty && edited.tags == ["甲","乙"] &&
                  edited.note == "=纯文本" && edited.proxy == saved.id && edited.homepage == old.homepage &&
                  edited.launchCount == 37 && edited.kernelPin == "bundled" && edited.disableWebGL == true,"精简列覆盖了本机配置")
        try rejects("过期预览重复提交") { try EnvironmentSheets.apply(edits,store:store) }
        let switching = try plan("ID,浏览器\n\(id),IsletChromium")
        try db.prepare(db.browserData(old.id))
        try rejects("预览后初始化了浏览器目录") { try EnvironmentSheets.apply(switching,store:store) }
        let duplicate = try SavedNode(Candidate(["name":"节点,甲","type":"http","server":"other.invalid","port":4321]),key:key)
        try store.update { $0.nodes.append(duplicate) }
        try rejects("代理重名") { _ = try plan("名称,代理名\n测试,\"节点,甲\"") }
        try check(try db.load().profiles == result && store.library.profiles == result,"失败后写入了部分环境")

        // 模拟其他编辑器的共享字符串、富文本、稀疏列；公式有缓存值也必须拒绝。
        let book = #"<workbook xmlns:r="urn:r"><sheets><sheet r:id="r1"/></sheets></workbook>"#
        let links = #"<Relationships><Relationship Id="r1" Type="urn:test/worksheet" Target="/xl/worksheets/sheet2.xml"/></Relationships>"#
        let shared = "<sst><si><t>名称</t></si><si><r><t>共</t></r><r><t>享</t></r></si></sst>"
        func workbook(_ extra:String = "",prefix:String = "",path:String = "xl/worksheets/sheet2.xml") -> Data {
            let xml = """
            \(prefix)<worksheet><sheetData>
            <row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="str"><v>分组</v></c><c r="C1" t="str"><v>备注</v></c></row>
            <row r="2"><c r="A2" t="s"><v>1</v></c><c r="C2" t="str">\(extra)<v>文本</v></c></row>
            </sheetData></worksheet>
            """
            return SheetArchive.pack([("xl/workbook.xml",book),("xl/_rels/workbook.xml.rels",links),
                                      ("xl/sharedStrings.xml",shared),(path,xml)])
        }
        let rows = try EnvironmentSheets.decode(workbook(),format:.xlsx)
        try check(rows.last?.cells == ["共享","","文本"],"共享字符串或稀疏单元格错位")
        var corrupt = workbook()
        corrupt[50] ^= 1
        var bomb = workbook()
        // 中央目录第一个条目的明文长度改为 0x7fffffff，必须在分配缓冲前拒绝。
        guard let dir = bomb.range(of:Data([0x50,0x4b,1,2]))?.lowerBound else { throw Problem("没有中央目录") }
        bomb[dir+27] = 0x7f
        for bad in [corrupt,bomb,Data(workbook().dropLast()),workbook("<f>1+1</f>"),
                    workbook(prefix:#"<!DOCTYPE worksheet [<!ENTITY ext SYSTEM "file:///invalid">]>"#),
                    workbook(path:"../escape.xml"),workbook(path:"/xl/worksheets/sheet2.xml"),
                    workbook(path:"xl/../x.xml"),workbook(path:"xl\\evil.xml"),workbook(path:"xl/workbook.xml")] {
            try rejects("不安全的 XLSX") { _ = try EnvironmentSheets.decode(bad,format:.xlsx) }
        }
        print("PASS: Excel / CSV 往返、代理引用、字段隔离、原子更新、维护复验与恶意文件拒绝")
    }
}
