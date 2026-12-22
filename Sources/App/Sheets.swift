import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
import zlib

// 表格是明确列出的常规配置交换格式。不要对 Profile 或 Library 做通用 Codable 映射，
// 否则以后新增的本机字段（例如版本锁定、运行历史）也可能被意外导出。
enum EnvironmentSheets {
    enum Format:String, CaseIterable { case xlsx, csv }

    struct Row {
        let number:Int
        let cells:[String]
    }

    struct Change:Identifiable {
        let number:Int
        let sourceID:UUID?
        let before:Profile?
        let after:Profile
        let proxyName:String
        var id:UUID { after.id }
    }

    struct Plan {
        let changes:[Change]
        var created:Int { changes.filter { $0.before == nil }.count }
        var summary:String { "新建 \(created) 个，更新 \(changes.count - created) 个" }
    }

    static let headers = ["ID","名称","分组","浏览器","首页","尺寸","语言","时区","标签","备注","代理名"]
    private static let english = ["id","name","group","browser","homepage","size","language","timezone","tags","note","proxy"]
    static let maxRows = 5000
    static let maxFile = 8 * 1024 * 1024
    static let maxCell = 8192

    // 先限制实际读取的字节数，即使文件在选择后被替换或增长，也不会无界读入。
    static func read(_ url:URL) throws -> [Row] {
        guard url.isFileURL, let format = Format(rawValue:url.pathExtension.lowercased()),
              try url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile == true
        else { throw Problem("请选择本地 .xlsx 或 .csv 文件。") }
        let handle = try FileHandle(forReadingFrom:url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount:maxFile+1) ?? Data()
        return try decode(data,format:format)
    }

    static func decode(_ data:Data,format:Format) throws -> [Row] {
        guard !data.isEmpty, data.count <= maxFile else { throw Problem("文件为空或超过 8 MiB。") }
        switch format {
        case .csv: return try SheetCSV.read(data)
        case .xlsx: return try SheetXML.read(data)
        }
    }

    // 首页是明文列。除模型已有的协议和用户信息检查外，阻止把常见登录链接
    // 及其令牌作为配置传播。报错不回显可能含有私密信息的原文。
    static func checkHome(_ text:String) throws {
        guard !text.isEmpty else { return }
        guard let parts = URLComponents(string:text), parts.user == nil, parts.password == nil,
              ["http","https"].contains(parts.scheme?.lowercased()), parts.host?.isEmpty == false,
              !text.contains("\\") else { throw Problem("首页须为不含账号密码的 HTTP 或 HTTPS 地址。") }
        let secrets = ["token","password","passwd","secret","apikey","api_key","session","cookie","authorization","signature","auth","code","key"]
        let keys = (parts.queryItems ?? []).map { $0.name.lowercased() } + [(parts.fragment ?? "").lowercased()]
        guard !keys.contains(where:{ key in secrets.contains { key.contains($0) } })
        else { throw Problem("首页疑似含登录或授权信息，请移除敏感参数。") }
    }

    private static func checkText(_ value:String) throws {
        guard value.utf8.count <= maxCell, !value.unicodeScalars.contains(where:{
            ($0.value < 32 && ![9,10,13].contains($0.value)) || $0.value == 0xfffe || $0.value == 0xffff
        }) else { throw Problem("单元格超过 8192 字节或含非法控制字符。") }
    }

    // 仅使用代理显示名。匹配不唯一时不能猜测节点，否则会悄悄改变网络出口。
    private struct Proxies {
        let names:[UUID:String]
        let ids:[String:[UUID]]
        init(_ library:Library) {
            names = Dictionary(uniqueKeysWithValues:library.exits.map { ($0.id,$0.name.trimmed) })
            ids = Dictionary(grouping:library.exits,by:{ $0.name.trimmed }).mapValues { $0.map(\.id) }
        }
        func resolve(_ name:String) throws -> UUID? {
            if name.isEmpty { return nil }
            guard let matches = ids[name], matches.count == 1 else {
                throw Problem("代理名未找到或对应多个节点，请先检查本机代理池。")
            }
            return matches[0]
        }
    }

    static func export(_ library:Library,format:Format) throws -> Data {
        guard library.profiles.count <= maxRows else { throw Problem("一次最多导出 5000 个环境。") }
        let proxies = Proxies(library)
        var rows = [headers]
        var bytes = 0
        for (index,p) in library.profiles.enumerated() {
            do {
                try checkHome(p.homepage)
                let name = p.proxy.flatMap { proxies.names[$0] } ?? ""
                guard try proxies.resolve(name) == p.proxy else { throw Problem("绑定的代理已失效。") }
                let cells = [p.id.uuidString,p.name,p.group,p.browser.rawValue,p.homepage,p.size,
                             p.language,p.timezone,(p.tags ?? []).joined(separator:","),p.note ?? "",name]
                for cell in cells {
                    try checkText(cell)
                    bytes += cell.utf8.count
                }
                guard bytes <= maxFile else { throw Problem("内容超过 8 MiB。") }
                rows.append(cells)
            } catch { throw Problem("第 \(index+1) 个环境：\(error.localizedDescription)") }
        }
        let data = format == .csv ? SheetCSV.write(rows) : try SheetXML.write(rows)
        guard data.count <= maxFile else { throw Problem("导出文件超过 8 MiB，请缩减表格。") }
        return data
    }

    // 允许精简列和重排列。缺列沿用旧值，已提供的空白可选列表示明确清空。
    // 未知列（包括密码、Cookie 等）一律拒绝，避免导错文件却仍显示成功。
    @MainActor static func preview(_ rows:[Row],store:Store) throws -> Plan {
        guard let head = rows.first, !head.cells.isEmpty, rows.count <= maxRows+1 else {
            throw Problem("需要表头，最多导入 5000 行。")
        }
        var columns = [String:Int]()
        for (index,cell) in head.cells.enumerated() {
            let title = cell.trimmed
            let alias = ["环境ID":"ID","环境名称":"名称","窗口尺寸":"尺寸","代理":"代理名","代理名称":"代理名","proxyname":"代理名"]
            guard let key = alias[title] ?? headers.first(where:{ $0 == title }) ??
                    english.firstIndex(of:title.lowercased()).map({ headers[$0] }),
                  columns.updateValue(index,forKey:key) == nil else {
                throw Problem("表头第 \(index+1) 列未知或重复，请使用导出表的列名。")
            }
        }
        guard columns["名称"] != nil || columns["ID"] != nil else { throw Problem("需要名称或 ID 列。") }
        let profiles = Dictionary(uniqueKeysWithValues:store.library.profiles.map { ($0.id,$0) })
        let proxies = Proxies(store.library)
        var seen = Set<UUID>()
        var changes = [Change]()
        for row in rows.dropFirst() {
            do {
                guard row.cells.count <= head.cells.count else { throw Problem("存在没有表头的额外列。") }
                try row.cells.forEach(checkText)
                func field(_ key:String) -> String? {
                    guard let i = columns[key] else { return nil }
                    let text = i < row.cells.count ? row.cells[i] : ""
                    return key == "备注" ? text : text.trimmed
                }
                var source:UUID?
                if let raw = field("ID"), !raw.isEmpty {
                    guard let id = UUID(uuidString:raw), seen.insert(id).inserted else {
                        throw Problem("环境 ID 无效或重复。")
                    }
                    source = id
                }
                let old = source.flatMap { profiles[$0] }
                // 外来 ID 只用于查找；新环境始终生成本地 UUID，不能借此接管残留目录。
                var p = old ?? Profile()
                if let name = field("名称") { p.name = name }
                if let group = field("分组") { p.group = group }
                if let browser = field("浏览器"), !browser.isEmpty {
                    guard let match = Browser.allCases.first(where:{ $0.rawValue.caseInsensitiveCompare(browser) == .orderedSame })
                    else { throw Problem("浏览器名称无效，请使用导出表中的完整名称。") }
                    p.browser = match
                }
                if let home = field("首页") { try checkHome(home); p.homepage = home }
                if let size = field("尺寸") { p.size = size }
                if let language = field("语言") { p.language = language }
                if let zone = field("时区") { p.timezone = zone }
                if let tags = field("标签") {
                    let parsed = Profile.parseTags(tags)
                    guard parsed.count <= 12, parsed.allSatisfy({ $0.count <= 24 }) else {
                        throw Problem("最多 12 个标签，每个最多 24 字。")
                    }
                    p.tags = parsed.isEmpty ? nil : parsed
                }
                if let note = field("备注") {
                    guard note.count <= 500 else { throw Problem("备注最多 500 字。") }
                    p.note = note.isEmpty ? nil : note
                }
                if let proxy = field("代理名") { p.proxy = try proxies.resolve(proxy) }
                let proxyName = p.proxy.flatMap { proxies.names[$0] } ?? ""
                changes.append(Change(number:row.number,sourceID:source,before:old,after:p,proxyName:proxyName))
            } catch { throw Problem("第 \(row.number) 行：\(error.localizedDescription)") }
        }
        let plan = Plan(changes:changes)
        try validate(plan,store:store)
        return plan
    }

    // 预览与确认之间可能发生启动、维护或代理变更。重验与 update 在同一主线程
    // 同步执行，中间没有 await；所有行通过后才让 Store 原子替换索引一次。
    @MainActor private static func validate(_ plan:Plan,store:Store) throws {
        guard !store.closing, !plan.changes.isEmpty else { throw Problem("没有可导入的数据或应用正在关闭。") }
        let current = Dictionary(uniqueKeysWithValues:store.library.profiles.map { ($0.id,$0) })
        let proxies = Proxies(store.library)
        let changed = Set(plan.changes.map(\.id))
        var names = Set(current.values.filter { !changed.contains($0.id) }.map { $0.name.trimmed.lowercased() })
        // 新建环境即使尚无浏览器目录，也可能已经分配了本地扩展。
        // 与编辑器统一保护两种分配，避免表格导入留下无法加载的跨内核绑定。
        let assigned = store.library.assignedBrowsers
        for change in plan.changes {
            do {
                let p = change.after
                guard current[p.id] == change.before, change.sourceID.flatMap({ current[$0] }) == change.before,
                      p.proxy.flatMap({ proxies.names[$0] }) ?? "" == change.proxyName,
                      try proxies.resolve(change.proxyName) == p.proxy else {
                    throw Problem("环境或代理已改变，请重新预览。")
                }
                guard store.states[p.id] == nil, store.testing != p.id, !store.maintenance.contains(p.id)
                else { throw Problem("请先停止环境并等待测试或维护结束。") }
                if change.before?.browser != p.browser {
                    guard !assigned.contains(p.id),
                          !FileManager.default.fileExists(atPath:store.storage.browserData(p.id).path)
                    else { throw Problem("已有浏览器目录或扩展分配，不能更换浏览器。") }
                }
                try p.validate()
                guard names.insert(p.name.trimmed.lowercased()).inserted else { throw Problem("环境名称重复。") }
            } catch { throw Problem("第 \(change.number) 行：\(error.localizedDescription)") }
        }
    }

    @MainActor static func apply(_ plan:Plan,store:Store) throws {
        try validate(plan,store:store)
        let edits = Dictionary(uniqueKeysWithValues:plan.changes.map { ($0.id,$0.after) })
        try store.update { library in
            library.profiles = plan.changes.filter { $0.before == nil }.map(\.after) +
                library.profiles.map { edits[$0.id] ?? $0 }
        }
    }
}

// CSV 全字段加引号并转义双引号。普通 CSV 引号无法阻止 Excel 解释公式，
// 危险前缀再加单引号；原文若以单引号开头也转义，保证往返可逆。
private enum SheetCSV {
    private static func risky(_ text:String) -> Bool {
        let skip = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        guard let first = text.unicodeScalars.first(where:{ !skip.contains($0) }) else { return false }
        return "=+-@＝＋－＠".unicodeScalars.contains(first)
    }

    static func write(_ rows:[[String]]) -> Data {
        var output = "\u{feff}"
        for row in rows {
            output += row.map { cell in
                let escaped = cell.hasPrefix("'") || risky(cell) || cell.first?.isNewline == true || cell.hasPrefix("\t")
                return "\"" + (escaped ? "'" : "") + cell.replacingOccurrences(of:"\"",with:"\"\"") + "\""
            }.joined(separator:",") + "\r\n"
        }
        return Data(output.utf8)
    }

    // 在 UTF-8 字节上处理 ASCII 分隔符，避免 Swift 将 CRLF 合并为单个字符，
    // 也避免按行 split 破坏带换行的备注。拒绝截断引号和缺列，防止误清空旧值。
    static func read(_ data:Data) throws -> [EnvironmentSheets.Row] {
        let bytes = [UInt8](data)
        var i = bytes.starts(with:[239,187,191]) ? 3 : 0
        var rows = [EnvironmentSheets.Row]()
        var number = 0
        while i < bytes.count {
            number += 1
            var cells = [String]()
            repeat {
                var field = [UInt8]()
                let quoted = i < bytes.count && bytes[i] == 34
                if quoted { i += 1 }
                while true {
                    guard field.count <= EnvironmentSheets.maxCell + 1 else { throw Problem("CSV 单元格过长。") }
                    if i == bytes.count {
                        if quoted { throw Problem("CSV 第 \(number) 行引号未闭合。") }
                        break
                    }
                    let b = bytes[i]
                    if b == 34 {
                        guard quoted else { throw Problem("CSV 第 \(number) 行引号位置错误。") }
                        i += 1
                        if i == bytes.count || bytes[i] != 34 { break }
                    } else if !quoted && [44,13,10].contains(b) { break }
                    field.append(b)
                    i += 1
                }
                guard var value = String(bytes:field,encoding:.utf8), !risky(value) else {
                    throw Problem("CSV 第 \(number) 行编码错误或疑似公式，请使用 UTF-8 并用单引号标记公式文本。")
                }
                if value.hasPrefix("'") {
                    let rest = String(value.dropFirst())
                    if rest.hasPrefix("'") || risky(rest) || rest.first?.isNewline == true || rest.hasPrefix("\t") { value = rest }
                }
                cells.append(value)
                guard cells.count <= EnvironmentSheets.headers.count else { throw Problem("CSV 列数过多。") }
                if i == bytes.count || bytes[i] != 44 { break }
                i += 1
            } while true
            if i < bytes.count {
                guard [13,10].contains(bytes[i]) else { throw Problem("CSV 第 \(number) 行引号后有多余内容。") }
                if bytes[i] == 13 && i+1 < bytes.count && bytes[i+1] == 10 { i += 1 }
                i += 1
            }
            guard number <= EnvironmentSheets.maxRows+1 else { throw Problem("CSV 最多 5000 行数据。") }
            if cells.allSatisfy(\.isEmpty) { continue }
            if let first = rows.first, cells.count != first.cells.count { throw Problem("CSV 第 \(number) 行列数与表头不一致。") }
            rows.append(.init(number:number,cells:cells))
        }
        return rows
    }
}

// MARK: - 仅供 XLSX 使用的 ZIP 子集
// 不执行 shell、不解包到临时目录。只支持单卷 ZIP32 的存储和 Deflate 两种方式。
// 中央目录用于定位，实际内容仍须通过本地头、边界、解压长度和 CRC 四项校验。
enum SheetArchive {
    private static let invalid = Problem("Excel 压缩包损坏、加密或格式不受支持。")
    private static let limit = 16 * 1024 * 1024

    private static func checksum(_ data:Data) -> UInt32 {
        data.withUnsafeBytes { bytes in
            UInt32(crc32(0,bytes.bindMemory(to:UInt8.self).baseAddress,UInt32(bytes.count)))
        }
    }

    // 额外留一个字节检测虚报长度。即使恶意流声明只含几个字节，
    // zlib 也没有机会在固定缓冲区之外继续产生输出。
    private static func inflateRaw(_ data:Data,size:Int) throws -> Data {
        var stream = z_stream()
        guard inflateInit2_(&stream,-15,ZLIB_VERSION,Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw invalid }
        defer { inflateEnd(&stream) }
        var output = Data(count:size+1)
        let result = data.withUnsafeBytes { (input:UnsafeRawBufferPointer) in
            output.withUnsafeMutableBytes { (buffer:UnsafeMutableRawBufferPointer) -> Int32 in
                stream.next_in = UnsafeMutablePointer(mutating:input.bindMemory(to:UInt8.self).baseAddress)
                stream.avail_in = UInt32(input.count)
                stream.next_out = buffer.bindMemory(to:UInt8.self).baseAddress
                stream.avail_out = UInt32(buffer.count)
                return inflate(&stream,Z_FINISH)
            }
        }
        guard result == Z_STREAM_END, stream.total_out == size, stream.total_in == data.count else { throw invalid }
        output.removeLast()
        return output
    }

    static func unpack(_ data:Data) throws -> [String:Data] {
        guard data.count >= 22, data.count <= EnvironmentSheets.maxFile else { throw invalid }
        let bytes = [UInt8](data)
        // 所有偏移先转为 64 位 Int 再相加；每段读取前先检查其固定部分长度。
        func word(_ i:Int) -> Int { Int(bytes[i]) | (Int(bytes[i+1]) << 8) }
        func long(_ i:Int) -> Int { word(i) | (word(i+2) << 16) }
        guard let end = stride(from:bytes.count-22,through:max(0,bytes.count-65557),by:-1).first(where:{
            long($0) == 0x06054b50 && $0+22+word($0+20) == bytes.count
        }) else { throw invalid }
        let count = word(end+10), directory = long(end+16)
        guard long(end+4) == 0, word(end+8) == count, (1...128).contains(count),
              directory + long(end+12) == end else { throw invalid }
        var cursor = directory, total = 0
        var paths = Set<String>()
        var ranges = [Range<Int>]()
        var files = [String:Data]()
        for _ in 0..<count {
            guard cursor+46 <= end, long(cursor) == 0x02014b50 else { throw invalid }
            let flags = word(cursor+8), method = word(cursor+10), crc = long(cursor+16)
            let packed = long(cursor+20), size = long(cursor+24), length = word(cursor+28)
            let local = long(cursor+42), start = cursor+46
            let next = start+length+word(cursor+30)+word(cursor+32)
            total += size
            guard total <= limit, size <= EnvironmentSheets.maxFile else { throw Problem("Excel 解压后过大。") }
            guard next <= end, (1...255).contains(length), word(cursor+34) == 0,
                  flags & ~0x080e == 0, method == 0 || method == 8,
                  word(cursor+40) & 0xf000 != 0xa000, local+30 <= directory,
                  long(local) == 0x04034b50, word(local+6) == flags, word(local+8) == method,
                  word(local+26) == length else { throw invalid }
            let payload = local+30+length+word(local+28)
            let range = local..<(payload+packed)
            guard range.upperBound <= directory, !ranges.contains(where:{ $0.overlaps(range) }),
                  bytes[start..<start+length].elementsEqual(bytes[local+30..<local+30+length]),
                  let path = String(bytes:bytes[start..<start+length],encoding:.utf8),
                  path.range(of:#"\A[A-Za-z0-9_\[\]. /-]+\z"#,options:.regularExpression) != nil,
                  !path.hasPrefix("/"), !path.contains("//"),
                  !path.split(separator:"/").contains(where:{ $0 == "." || $0 == ".." }),
                  paths.insert(path.lowercased()).inserted else { throw Problem("Excel 包含异常、重复或越界路径。") }
            if flags & 8 == 0 {
                guard long(local+14) == crc, long(local+18) == packed, long(local+22) == size else { throw invalid }
            }
            ranges.append(range)
            cursor = next
            if path.hasSuffix("/") { continue }
            guard path.hasSuffix(".xml") || path.hasSuffix(".rels"),
                  !path.hasPrefix("xl/externalLinks/"), !path.hasPrefix("xl/embeddings/") else {
                throw Problem("请移除宏、嵌入对象或外部链接，再保存为普通工作簿。")
            }
            let compressed = Data(bytes[payload..<payload+packed])
            let raw = method == 0 ? compressed : try inflateRaw(compressed,size:size)
            guard raw.count == size, checksum(raw) == UInt32(crc) else { throw invalid }
            files[path] = raw
        }
        guard cursor == end else { throw invalid }
        return files
    }

    // 导出使用 ZIP 的存储模式，避免创建中间 XML 明文文件。所有文件均由本模块
    // 构造，长度和偏移受 8 MiB 上限约束，不需要 ZIP64 或流式数据描述符。
    static func pack(_ parts:[(String,String)]) -> Data {
        var output = Data(), directory = Data()
        func word(_ n:Int) -> [UInt8] { [UInt8(truncatingIfNeeded:n),UInt8(truncatingIfNeeded:n >> 8)] }
        func long(_ n:Int) -> [UInt8] { word(n) + word(n >> 16) }
        for (name,text) in parts {
            let path = Data(name.utf8), body = Data(text.utf8)
            let offset = output.count
            var common = Data([20,0,0,8,0,0,0,0,33,0])
            common += long(Int(checksum(body)))
            common += long(body.count) + long(body.count)
            common += word(path.count) + word(0)
            output += long(0x04034b50)
            output += common
            output += path
            output += body
            directory += long(0x02014b50) + word(20)
            directory += common
            directory += [UInt8](repeating:0,count:10)
            directory += long(offset)
            directory += path
        }
        let start = output.count
        output += directory
        output += long(0x06054b50) + long(0)
        output += word(parts.count) + word(parts.count)
        output += long(directory.count) + long(start) + word(0)
        return output
    }
}

// MARK: - 单工作表 SpreadsheetML
private final class SheetXML:NSObject, XMLParserDelegate {
    private static let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    private static let rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    private static let package = "http://schemas.openxmlformats.org/package/2006/relationships"

    static func write(_ rows:[[String]]) throws -> Data {
        // 所有值均为 inlineStr，永远不产生公式、可点击的外部关系或计算缓存。
        // 保留空格和回车，避免带格式的多行备注在 XML 规范化时改变内容。
        var sheet = "<worksheet xmlns=\"\(main)\"><sheetData>"
        for (i,row) in rows.enumerated() {
            sheet += "<row r=\"\(i+1)\">"
            for (j,cell) in row.enumerated() {
                let text = cell.replacingOccurrences(of:"&",with:"&amp;")
                    .replacingOccurrences(of:"<",with:"&lt;").replacingOccurrences(of:">",with:"&gt;")
                    .replacingOccurrences(of:"\r",with:"&#13;")
                sheet += "<c r=\"\(UnicodeScalar(65+j)!)\(i+1)\" t=\"inlineStr\"><is><t xml:space=\"preserve\">\(text)</t></is></c>"
            }
            sheet += "</row>"
            guard sheet.utf8.count <= EnvironmentSheets.maxFile else { throw Problem("工作表超过 8 MiB。") }
        }
        sheet += "</sheetData></worksheet>"
        let types = """
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Default Extension="xml" ContentType="application/xml"/>
        <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
        <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
        </Types>
        """
        let root = """
        <Relationships xmlns="\(package)"><Relationship Id="rId1" Type="\(rel)/officeDocument" Target="xl/workbook.xml"/></Relationships>
        """
        let book = """
        <workbook xmlns="\(main)" xmlns:r="\(rel)"><sheets><sheet name="环境" sheetId="1" r:id="rId1"/></sheets></workbook>
        """
        let links = """
        <Relationships xmlns="\(package)"><Relationship Id="rId1" Type="\(rel)/worksheet" Target="worksheets/sheet1.xml"/></Relationships>
        """
        return SheetArchive.pack([("[Content_Types].xml",types),("_rels/.rels",root),("xl/workbook.xml",book),
                                  ("xl/_rels/workbook.xml.rels",links),("xl/worksheets/sheet1.xml",sheet)])
    }

    private var root = ""
    private var stack = [String]()
    private var failure:Problem?
    private var sheetIDs = [String]()
    private var targets = [String:String]()
    private var shared = [String]()
    private var rows = [EnvironmentSheets.Row]()
    private var rowNumber = 0
    private var cells = [String]()
    private var kind = ""
    private var buffer = ""
    private var cellBytes = 0
    private var totalBytes = 0
    private var elements = 0

    static func read(_ data:Data) throws -> [EnvironmentSheets.Row] {
        let files = try SheetArchive.unpack(data)
        let reader = SheetXML()
        func parse(_ path:String,_ root:String) throws {
            guard let part = files[path] else { throw Problem("工作簿缺少必要组件。") }
            try reader.parse(part,as:root)
        }
        try parse("xl/workbook.xml","workbook")
        try parse("xl/_rels/workbook.xml.rels","Relationships")
        // 只接受可见的单表，按实际关系定位，避免错误读取已删除、隐藏或重排的工作表。
        guard reader.sheetIDs.count == 1, let target = reader.targets[reader.sheetIDs[0]],
              target.range(of:#"\A(?:/xl/)?worksheets/sheet[0-9]+\.xml\z"#,options:.regularExpression) != nil else {
            throw Problem("请将环境另存为仅含一张可见工作表的 .xlsx 文件。")
        }
        let path = target.hasPrefix("/") ? String(target.dropFirst()) : "xl/" + target
        if files["xl/sharedStrings.xml"] != nil { try parse("xl/sharedStrings.xml","sst") }
        try parse(path,"worksheet")
        return reader.rows
    }

    private func parse(_ data:Data,as root:String) throws {
        // 先限定 UTF-8 且无 NUL，避免 UTF-16 绕过字节检查。禁止 DTD 和实体声明，
        // 再关闭外部实体解析；即使文档声明了远端地址，整个导入也不会请求网络。
        guard let xml = String(data:data,encoding:.utf8), !data.contains(0),
              data.range(of:Data("<!DOCTYPE".utf8)) == nil, data.range(of:Data("<!ENTITY".utf8)) == nil,
              xml.prefix(512).range(of:#"(?i)<\?xml\s+[^?]*encoding\s*=\s*['\"](?!utf-8['\"])"#,options:.regularExpression) == nil
        else { throw Problem("工作簿含不安全的 XML 声明或编码。") }
        self.root = root
        let parser = XMLParser(data:data)
        parser.delegate = self
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        guard parser.parse(), parser.parserError == nil, failure == nil, stack.isEmpty else {
            throw failure ?? Problem("工作簿 XML 格式错误。")
        }
    }

    private func stop(_ parser:XMLParser,_ reason:String = "工作表包含不支持的内容或异常的单元格。") {
        failure = Problem(reason)
        parser.abortParsing()
    }

    func parser(_ parser:XMLParser,didStartElement name:String,namespaceURI:String?,
                qualifiedName:String?,attributes a:[String:String] = [:]) {
        let parent = stack.last
        let tag = name.split(separator:":").last.map(String.init) ?? name
        elements += 1
        guard elements <= 400_000, stack.count < 32, a.count <= 128,
              parent != nil || tag == root else { return stop(parser) }
        stack.append(tag)
        if ["f","formula","formula1","formula2","definedName","externalReference","hyperlink","mergeCell"].contains(tag) {
            return stop(parser,"请移除公式、链接、命名区域或合并单元格后再导入。")
        }
        switch (root,tag) {
        case ("workbook","sheet"):
            guard parent == "sheets", let id = a["r:id"], (a["state"] ?? "visible") == "visible" else { return stop(parser) }
            sheetIDs.append(id)
        case ("Relationships","Relationship"):
            guard a["TargetMode"] != "External" else { return stop(parser) }
            if a["Type"]?.hasSuffix("/worksheet") == true {
                guard let id = a["Id"], let path = a["Target"], targets.updateValue(path,forKey:id) == nil else { return stop(parser) }
            }
        case ("sst","si"):
            guard parent == "sst", shared.count < 60000 else { return stop(parser) }
            buffer = ""
            cellBytes = 0
        case ("worksheet","row"):
            guard parent == "sheetData", let n = Int(a["r"] ?? String(rowNumber+1)),
                  n > rowNumber, n <= EnvironmentSheets.maxRows+1, a["hidden"] != "1", a["hidden"] != "true"
            else { return stop(parser,"存在隐藏行、重复行或行号超过 5001。") }
            rowNumber = n
            cells = []
        case ("worksheet","c"):
            guard parent == "row" else { return stop(parser) }
            // 根据 A1 坐标补齐稀疏空列；拒绝乱序及重复坐标，避免把其他列错当代理。
            var index = cells.count
            if let ref = a["r"] {
                guard let first = ref.utf8.first, first >= 65, first <= 75, ref.dropFirst() == String(rowNumber)
                else { return stop(parser) }
                index = Int(first)-65
            }
            guard index >= cells.count, index < EnvironmentSheets.headers.count else { return stop(parser) }
            while cells.count < index { cells.append("") }
            kind = a["t"] ?? "n"
            guard ["n","s","inlineStr","str","b"].contains(kind) else { return stop(parser) }
            buffer = ""
            cellBytes = 0
        case ("worksheet","v"):
            guard parent == "c", kind != "inlineStr" else { return stop(parser) }
        case ("worksheet","is"):
            guard parent == "c", kind == "inlineStr" else { return stop(parser) }
        default: break
        }
    }

    func parser(_ parser:XMLParser,foundCDATA CDATABlock:Data) { stop(parser) }

    func parser(_ parser:XMLParser,foundCharacters string:String) {
        guard (stack.last == "v" && root == "worksheet") ||
                (stack.last == "t" && (root == "sst" || root == "worksheet") && !stack.contains("rPh")) else { return }
        cellBytes += string.utf8.count
        guard cellBytes <= EnvironmentSheets.maxCell else { return stop(parser,"单元格超过 8192 字节。") }
        buffer += string
    }

    func parser(_ parser:XMLParser,didEndElement name:String,namespaceURI:String?,qualifiedName:String?) {
        guard let tag = stack.popLast() else { return stop(parser) }
        switch (root,tag) {
        case ("sst","si"): shared.append(buffer)
        case ("worksheet","c"):
            if kind == "s" {
                guard let index = Int(buffer), shared.indices.contains(index) else { return stop(parser) }
                buffer = shared[index]
            }
            // 一个长字符串可被数万单元格反复引用，故还要限制展开后的总文本量。
            totalBytes += buffer.utf8.count
            guard totalBytes <= EnvironmentSheets.maxFile else { return stop(parser,"工作表文本展开后超过 8 MiB。") }
            cells.append(buffer)
        case ("worksheet","row"):
            if !cells.allSatisfy(\.isEmpty) { rows.append(.init(number:rowNumber,cells:cells)) }
        default: break
        }
    }
}
