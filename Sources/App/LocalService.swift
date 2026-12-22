import Foundation
import Network
import Combine
import CryptoKit

// 本机接口仅供用户主动接入桌面工具。每次开启生成独立密钥，不写配置、日志或 URL。
// 只对 127.0.0.1 监听，不提供网页跨域访问、浏览数据读取或任意启动参数。
@MainActor final class LocalService: ObservableObject {
    @Published private(set) var port:UInt16?
    @Published private(set) var message = "未开启"
    @Published private(set) var active = false
    @Published private(set) var control = false
    @Published private(set) var writeProfiles = false
    private(set) var token = ""
    private var server:NWListener?
    private weak var store:Store?
    private var clients:[UUID:NWConnection] = [:]
    private var awaitingRequest = Set<UUID>()
    private var busy = false
    func start(_ store:Store, allowControl:Bool, allowEdits:Bool = false) throws {
        guard !active, !store.closing else { return }
        let options = NWParameters.tcp
        options.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:.any)
        let listener = try NWListener(using:options)
        server = listener
        self.store = store
        active = true
        control = allowControl
        writeProfiles = allowEdits
        token = SymmetricKey(size:.bits256).withUnsafeBytes { Data($0).base64EncodedString() }
        message = "正在启动…"
        listener.stateUpdateHandler = { [weak self,weak listener] state in
            Task { @MainActor in
                guard let self, let listener, self.server === listener else { return }
                switch state {
                case .ready:
                    self.port = listener.port?.rawValue
                    self.message = "已开启"
                case .failed(_), .cancelled:
                    self.stop()
                    self.message = "监听已停止，请重试。"
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [weak self,weak listener] conn in
            Task { @MainActor in
                guard let self, let listener, self.server === listener, self.clients.count < 12, self.port != nil else {
                    conn.cancel(); return
                }
                let id = UUID()
                self.clients[id] = conn
                self.awaitingRequest.insert(id)
                conn.start(queue:.main)
                self.read(id,Data())
                // 仅限制未收完整的请求。组内多个出口依次检测时，正常启动可能超过 30 秒，
                // 不应在操作已经受理后断开客户端，让它在未知状态下重复调用。
                try? await Task.sleep(nanoseconds:30_000_000_000)
                if self.awaitingRequest.contains(id) { self.close(id) }
            }
        }
        listener.start(queue:.main)
    }

    func stop() {
        server?.cancel(); server = nil
        for connection in clients.values { connection.cancel() }
        clients.removeAll()
        awaitingRequest.removeAll()
        active = false; control = false; writeProfiles = false; port = nil; token = ""; message = "未开启"
    }
    private func close(_ id:UUID) {
        awaitingRequest.remove(id)
        clients.removeValue(forKey:id)?.cancel()
    }
    private func read(_ id:UUID,_ previous:Data) {
        clients[id]?.receive(minimumIncompleteLength:1,maximumLength:8192) { [weak self] chunk,_,done,error in
            Task { @MainActor in
                guard let self, let client = self.clients[id] else { return }
                guard error == nil, let chunk, !chunk.isEmpty else { self.close(id); return }
                let bytes = previous + chunk
                // TCP 可能分段。只有收到完整、限长、无分块编码的请求才交给路由。
                // 不接受流水线请求，以免第二条命令继承第一条命令的授权。
                let limit = 8192
                guard bytes.count <= limit * 2 else { self.close(id); return }
                guard let split = bytes.range(of:Data("\r\n\r\n".utf8)) else {
                    if done || bytes.count > limit { self.close(id) } else { self.read(id,bytes) }
                    return
                }
                let head = String(decoding:bytes[..<split.upperBound],as:UTF8.self)
                let body = Data(bytes[split.upperBound...])
                let lengths = head.components(separatedBy:"\r\n").filter { $0.lowercased().hasPrefix("content-length:") }
                let count = lengths.first.map { Int(String($0.dropFirst(15)).trimmed) ?? -1 } ?? 0
                if lengths.count <= 1 && split.upperBound <= limit && count <= limit && body.count < count && !done {
                    self.read(id,bytes)
                    return
                }
                self.awaitingRequest.remove(id)
                let (status,payload) = await self.route(head,body:body)
                guard self.clients[id] != nil else { return }
                let reason = [200:"OK",201:"Created",400:"Bad Request",401:"Unauthorized",403:"Forbidden",404:"Not Found",409:"Conflict"][status] ?? "Error"
                let header = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json\r\nContent-Length: \(payload.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
                // 写响应也单独限时，防止不再读取数据的调用方长期占用连接名额。
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds:30_000_000_000)
                    self?.close(id)
                }
                client.send(content:Data(header.utf8) + payload,completion:.contentProcessed { [weak self] _ in
                    Task { @MainActor in self?.close(id) }
                })
            }
        }
    }
    private func route(_ request:String,body:Data) async -> (Int,Data) {
        func reply(_ status:Int,_ object:Any) -> (Int,Data) {
            (status,(try? JSONSerialization.data(withJSONObject:object)) ?? Data("{}".utf8))
        }
        let invalid = reply(400,["error":"invalid request"])
        guard active, let port, let store, !store.closing, request.utf8.count <= 8192, body.count <= 8192, request.hasSuffix("\r\n\r\n") else { return invalid }
        let lines = request.components(separatedBy:"\r\n")
        let start = lines[0].split(separator:" ")
        guard start.count == 3, start[2] == "HTTP/1.1" else { return invalid }
        var fields:[String:String] = [:]
        for line in lines.dropFirst().dropLast(2) {
            let pair = line.split(separator:":",maxSplits:1)
            guard pair.count == 2 else { return invalid }
            let key = pair[0].lowercased()
            guard fields[key] == nil else { return invalid }
            fields[key] = String(pair[1]).trimmed
        }
        guard fields["host"] == "127.0.0.1:\(port)", fields["origin"] == nil,
              fields["transfer-encoding"] == nil, fields["content-length"] ?? "0" == String(body.count) else { return invalid }
        guard !token.isEmpty, fields["authorization"] == "Bearer " + token else { return reply(401,["error":"unauthorized"]) }
        let method = String(start[0]), url = String(start[1])
        guard !url.contains("//"), !url.hasSuffix("/"), url.hasPrefix("/v1/") else { return invalid }
        let parts = url.split(separator:"/")
        let resource = parts.count == 3 && parts[1] == "profiles" ? UUID(uuidString:String(parts[2])) : nil
        let create = url == "/v1/profiles" && method == "POST"
        let patch = resource != nil && ["PUT","PATCH"].contains(method)
        if !body.isEmpty && !create && !patch { return invalid }
        if resource != nil && method == "GET" {
            guard let p = store.library.profiles.first(where:{ $0.id == resource }) else { return reply(404,["error":"not found"]) }
            return reply(200,["id":p.id.uuidString,"name":p.name,"group":p.group,"browser":p.browser.rawValue,
                              "state":store.workspaceStatus(p.id),"size":p.size,"language":p.language,"timezone":p.timezone])
        }
        if method == "GET" && url == "/v1/exits" {
            guard writeProfiles else { return reply(403,["error":"edit permission required"]) }
            return reply(200,["exits":store.library.exits.map { ["id":$0.id.uuidString,"name":$0.name] }])
        }
        if create || patch || (method == "DELETE" && resource != nil) {
            guard writeProfiles else { return reply(403,["error":"edit permission required"]) }
            guard !busy, store.batch?.finished != false else { return reply(409,["error":"busy"]) }
            var p = Profile(browser:.isletGecko)
            if let id = resource {
                guard let found = store.library.profiles.first(where:{ $0.id == id }) else { return reply(404,["error":"not found"]) }
                guard store.states[id] == nil, !store.maintenance.contains(id), store.testing != id else {
                    return reply(409,["error":"busy"])
                }
                p = found
                if method == "DELETE" {
                    do {
                        try store.recycle([id])
                        return reply(200,["id":id.uuidString,"recycled":true])
                    } catch { return reply(409,["error":"cannot recycle"]) }
                }
            }
            // 白名单不允许写入存储目录、命令行、内核路径、订阅或令牌。字符串字段
            // 缺省表示沿用，显式空字符串表示清除，避免部分更新误改代理或登录环境。
            let allowed:Set<String> = ["name","browser","group","size","language","timezone","homepage","proxy"]
            guard fields["content-type"]?.lowercased().split(separator:";").first == "application/json",
                  let values = try? JSONDecoder().decode([String:String].self,from:body),
                  !values.isEmpty, allowed.isSuperset(of:values.keys),
                  values.values.allSatisfy({ $0.rangeOfCharacter(from:.controlCharacters) == nil }) else { return invalid }
            if let browser = values["browser"] {
                guard let b = Browser(rawValue:browser), create || b == p.browser else { return invalid }
                p.browser = b
            }
            p.name = values["name"]?.trimmed ?? p.name
            p.group = values["group"]?.trimmed ?? p.group
            p.size = values["size"] ?? p.size
            p.language = values["language"] ?? p.language
            p.timezone = values["timezone"] ?? p.timezone
            if let home = values["homepage"] {
                guard (try? EnvironmentSheets.checkHome(home)) != nil else { return invalid }
                p.homepage = home
            }
            if let exit = values["proxy"] {
                if exit.isEmpty {
                    guard !p.needsRegion else { return reply(409,["error":"region requires proxy"]) }
                    p.proxy = nil
                } else {
                    guard let id = UUID(uuidString:exit), store.library.hasExit(id) else { return invalid }
                    p.proxy = id
                }
            }
            guard !store.library.profiles.contains(where:{ $0.id != p.id && $0.name.trimmed.caseInsensitiveCompare(p.name) == .orderedSame })
            else { return reply(409,["error":"duplicate name"]) }
            guard (try? p.validate()) != nil else { return invalid }
            do {
                try store.save(p)
                return reply(create ? 201 : 200,["id":p.id.uuidString,"name":p.name])
            } catch { return reply(409,["error":"save failed"]) }
        }
        // 输出白名单有意排除主页、备注、节点和用户目录，避免状态查询泄露个人信息。
        if start[0] == "GET", start[1] == "/v1/status" {
            return reply(200,["running":store.states.values.filter { $0 == "运行中" }.count,"profiles":store.library.profiles.count])
        }
        if start[0] == "GET", start[1] == "/v1/profiles" {
            let items = store.library.profiles.map { p in
                ["id":p.id.uuidString,"name":p.name,"browser":p.browser.rawValue,"state":store.workspaceStatus(p.id)]
            }
            return reply(200,["profiles":items])
        }
        let path = start[1].split(separator:"/")
        guard start[0] == "POST", path.count == 4, path[0] == "v1", path[1] == "profiles",
              let id = UUID(uuidString:String(path[2])), path[3] == "start" || path[3] == "stop" else { return invalid }
        guard control else { return reply(403,["error":"read only"]) }
        guard let p = store.library.profiles.first(where:{ $0.id == id }) else { return reply(404,["error":"not found"]) }
        guard !busy, store.batch?.finished != false, !store.maintenance.contains(id), store.testing != id else {
            return reply(409,["error":"busy"])
        }
        busy = true
        defer { busy = false }
        let ok: Bool
        if path[3] == "start" {
            await store.start(p,reportError:false)
            ok = store.states[id] == "运行中"
        } else {
            // 崩溃后目录已释放不代表数据成功保存，调用端必须收到非成功状态。
            ok = await store.stop(id)
        }
        return reply(ok ? 200 : 409,["state":store.states[id] ?? "未启动"])
    }
}
