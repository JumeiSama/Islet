import Darwin
import Foundation

struct SiteRecord: Identifiable, Codable, Equatable {
    let host: String
    let total: Int64
    let secure: Int64
    let httpOnly: Int64
    var id: String { host }
}

private final class SiteRows {
    var rows = [SiteRecord]()
    var valid = true
}

enum SiteInventory {
    static let batchLimit = 100

    // 用同一段连续的 UTF-8 存储承载整个批次。地址仅在 withUnsafeBufferPointer
    // 内有效，避免逐个 strdup，也不会把悬空的临时指针传给 C++17 接口。
    private static func clear(_ rows: [SiteRecord], path: String, gecko: Bool) throws {
        guard (1...batchLimit).contains(rows.count), Set(rows.map(\.id)).count == rows.count,
            rows.allSatisfy({ !$0.host.utf8.contains(0) && $0.host.utf8.count <= 1024 })
        else {
            throw Problem("一次最多清除 \(batchLimit) 个不同的域。")
        }
        var buffer = [CChar]()
        let offsets = rows.map { row in
            let offset = buffer.count
            buffer.append(contentsOf: row.host.utf8CString)
            return offset
        }
        let result = buffer.withUnsafeBufferPointer { text in
            let batch = zip(rows, offsets).map { row, offset in
                ISSiteRemoval(
                    host: text.baseAddress?.advanced(by: offset), total: row.total, secure: row.secure,
                    httpOnly: row.httpOnly)
            }
            return ISClearSites(path, gecko, batch, Int32(batch.count))
        }
        guard result == 0 else {
            throw Problem("本批次未清除。站点统计已变化、资料被占用或数据库版本不支持，请刷新后重试。")
        }
    }

    /// 只在应用自己的固定相对路径查找。SQLite 可能打开日志与共享内存，
    /// 因此主文件和所有边文件都必须通过与快照相同的路径检查。
    static func read(_ base: URL, gecko: Bool, clearing: [SiteRecord]) throws -> [SiteRecord] {
        let choices = gecko ? ["cookies.sqlite"] : ["Default/Cookies", "Default/Network/Cookies"]
        var found: [URL] = []
        for choice in choices {
            let url = base.appendingPathComponent(choice)
            guard let parent = try VaultIO.directory(url.deletingLastPathComponent()) else { continue }
            defer { close(parent) }
            for suffix in ["", "-wal", "-shm", "-journal"] {
                if let item = try VaultIO.info(parent, url.lastPathComponent + suffix) {
                    try VaultIO.regular(item)
                    if suffix.isEmpty { found.append(url) }
                }
            }
        }
        guard found.count < 2 else { throw Problem("发现两份站点数据库，请在浏览器中管理。") }
        guard let file = found.first else {
            if !clearing.isEmpty { throw Problem("Cookie 列表已变化，请刷新。") }
            return []
        }
        let path = try VaultIO.path(file)
        if !clearing.isEmpty { try clear(clearing, path: path, gecko: gecko) }
        let result = SiteRows()
        let code = ISVisitSites(path, gecko, Unmanaged.passUnretained(result).toOpaque()) {
            context, host, total, secure, httpOnly in
            guard let context else { return }
            let output = Unmanaged<SiteRows>.fromOpaque(context).takeUnretainedValue()
            guard let host, let name = String(validatingUTF8: host), name.rangeOfCharacter(from: .controlCharacters) == nil
            else {
                output.valid = false
                return
            }
            output.rows.append(SiteRecord(host: name, total: total, secure: secure, httpOnly: httpOnly))
        }
        guard code == 0, result.valid, Set(result.rows.map(\.host)).count == result.rows.count else {
            throw Problem("无法读取站点统计，请确认环境已关闭且数据库版本受支持。")
        }
        return result.rows
    }
}

struct DefaultLink: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var url: String

    static func checked(_ entries: [Self]) throws -> [Self] {
        guard entries.count <= 200, Set(entries.map(\.id)).count == entries.count else { throw Problem("最多支持 200 条不同的书签。") }
        var seen = Set<String>()
        return try entries.map { input in
            var item = input
            item.title = input.title.trimmed
            item.url = input.url.trimmed
            guard (1...80).contains(item.title.count), !item.url.isEmpty, item.url.utf8.count <= 4096,
                (item.title + item.url).rangeOfCharacter(from: .controlCharacters) == nil, seen.insert(item.url).inserted
            else { throw Problem("请检查标题和地址，不能有空项、重复网址或控制字符。") }
            try EnvironmentSheets.checkHome(item.url)
            return item
        }
    }

    /// 兼容浏览器的书签 HTML 格式。只生成静态链接，不将用户输入拼接为脚本或 CSS。
    static func page(_ entries: [Self]) throws -> Data {
        func escape(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        let rows = try checked(entries).map {
            "<DT><A HREF=\"\(escape($0.url))\" REL=\"noreferrer\">\(escape($0.title))</A>"
        }.joined(separator: "\n")
        return Data(
            """
            <!DOCTYPE NETSCAPE-Bookmark-file-1>
            <META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
            <meta name="referrer" content="no-referrer">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'">
            <TITLE>Islet · 默认书签</TITLE>
            <style>:root{color-scheme:light dark}body{font:16px/1.6 system-ui;max-width:720px;margin:10vh auto;padding:24px}h1{font-size:24px}a{display:block;color:light-dark(#006970,#79d9d8);padding:12px 0;border-bottom:1px solid #87969e55;text-decoration:none}a:hover{text-decoration:underline}</style>
            <H1>默认书签</H1>
            <DL><p>
            \(rows)
            </DL><p>
            """.utf8)
    }
}

extension Store {
    func siteRecords(_ id: UUID, clearing: [SiteRecord] = []) async throws -> [SiteRecord] {
        guard let p = library.profiles.first(where: { $0.id == id }) else { throw Problem("环境已移除。") }
        try verifyIdle(p)
        maintenance.insert(id)
        defer { maintenance.remove(id) }
        let directory = storage.browserData(id)
        return try await Task.detached { try SiteInventory.read(directory, gecko: p.browser.isGecko, clearing: clearing) }
            .value
    }

    func saveLinks(_ entries: [DefaultLink], targets: Set<UUID>, newProfiles: Bool) throws {
        let list = try DefaultLink.checked(entries)
        let known = Set(library.profiles.map(\.id))
        guard targets.isSubset(of: known) else { throw Problem("环境已变化，请重新打开书签管理。") }
        try update { lib in
            lib.defaultLinks = list
            lib.linksForNew = newProfiles
            for i in lib.profiles.indices {
                lib.profiles[i].openLinks = targets.contains(lib.profiles[i].id)
            }
        }
    }

    // 用额外的本地标签页展示公共清单，既保留各环境原首页，也不改动 Gecko 的历史数据库。
    func startupLinks(_ p: Profile) throws -> URL? {
        guard p.openLinks == true, let list = library.defaultLinks, !list.isEmpty else { return nil }
        let root = storage.browserData(p.id)
        let url = root.appendingPathComponent("Islet-Bookmarks.html")
        let current = try VaultIO.read(url)
        let fresh = try DefaultLink.page(list)
        if current != fresh { try VaultIO.write(fresh, to: url, replacing: current) }
        return url
    }

    // Chromium 只补缺少的网址，保留同名目录以及用户后来编辑的标题。
    func mergeLinks(_ id: UUID) async throws -> Int {
        guard let p = library.profiles.first(where: { $0.id == id }), !p.browser.isGecko else {
            throw Problem("Gecko 可开启默认书签页或导入 HTML 文件。")
        }
        try verifyIdle(p)
        maintenance.insert(id)
        defer { maintenance.remove(id) }
        let root = storage
        let entries = try DefaultLink.checked(library.defaultLinks ?? [])
        return try await Task.detached {
            let base = root.browserData(id)
            try root.prepare(base)
            guard let folder = try VaultIO.directory(base.appendingPathComponent("Default"), create: true) else {
                throw VaultIO.unsafe
            }
            defer { close(folder) }
            var book = try VaultBookmarks(root, p)
            let titles = Dictionary(uniqueKeysWithValues: entries.map { ($0.url, $0.title) })
            let known = book.existingURLs
            if let data = try book.merging(entries.map(\.url), titles: titles) {
                try VaultIO.write(data, to: book.url, replacing: book.original)
                return entries.filter { !known.contains($0.url) }.count
            }
            return 0
        }.value
    }
}
