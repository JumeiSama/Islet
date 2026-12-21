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
    private(set) var token = ""
    private var server:NWListener?
    private weak var store:Store?
    private var clients:[UUID:NWConnection] = [:]
    private var busy = false
    func start(_ store:Store, allowControl:Bool) throws {
        guard !active, !store.closing else { return }
        let options = NWParameters.tcp
        options.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:.any)
        let listener = try NWListener(using:options)
        server = listener
        self.store = store
        active = true
        control = allowControl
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
                conn.start(queue:.main)
                self.read(id,Data())
                // 限制不完整请求的寿命，避免一直占住连接。连接关闭不撤销已经确认的操作。
                try? await Task.sleep(nanoseconds:30_000_000_000)
                self.close(id)
            }
        }
        listener.start(queue:.main)
    }

    func stop() {
        server?.cancel(); server = nil
        for connection in clients.values { connection.cancel() }
        clients.removeAll()
        active = false; control = false; port = nil; token = ""; message = "未开启"
    }
    private func close(_ id:UUID) { clients.removeValue(forKey:id)?.cancel() }
    private func read(_ id:UUID,_ previous:Data) {
        clients[id]?.receive(minimumIncompleteLength:1,maximumLength:8192) { [weak self] chunk,_,done,error in
            Task { @MainActor in
                guard let self, let client = self.clients[id] else { return }
                guard error == nil, let chunk, !chunk.isEmpty else { self.close(id); return }
                let bytes = previous + chunk
                guard bytes.count <= 8192 else { self.close(id); return }
                guard bytes.range(of:Data("\r\n\r\n".utf8)) != nil else {
                    if done { self.close(id) } else { self.read(id,bytes) }
                    return
                }
                let (status,payload) = await self.route(String(decoding:bytes,as:UTF8.self))
                guard self.clients[id] != nil else { return }
                let header = "HTTP/1.1 \(status) \(status == 200 ? "OK" : "Error")\r\nContent-Type: application/json\r\nContent-Length: \(payload.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
                client.send(content:Data(header.utf8) + payload,completion:.contentProcessed { [weak self] _ in
                    Task { @MainActor in self?.close(id) }
                })
            }
        }
    }
    private func route(_ request:String) async -> (Int,Data) {
        func reply(_ status:Int,_ object:Any) -> (Int,Data) {
            (status,(try? JSONSerialization.data(withJSONObject:object)) ?? Data("{}".utf8))
        }
        let invalid = reply(400,["error":"invalid request"])
        guard active, let port, let store, !store.closing, request.hasSuffix("\r\n\r\n") else { return invalid }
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
              fields["transfer-encoding"] == nil, fields["content-length"] ?? "0" == "0" else { return invalid }
        guard !token.isEmpty, fields["authorization"] == "Bearer " + token else { return reply(401,["error":"unauthorized"]) }
        // 输出白名单有意排除主页、备注、节点和用户目录，避免状态查询泄露个人信息。
        if start[0] == "GET", start[1] == "/v1/status" {
            return reply(200,["running":store.states.count,"profiles":store.library.profiles.count])
        }
        if start[0] == "GET", start[1] == "/v1/profiles" {
            let items = store.library.profiles.map { p in
                ["id":p.id.uuidString,"name":p.name,"browser":p.browser.rawValue,"state":store.states[p.id] ?? "未启动"]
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
        if path[3] == "start" { await store.start(p,reportError:false) } else { await store.stop(id) }
        let ok = path[3] == "start" ? store.states[id] == "运行中" : store.states[id] == nil
        return reply(ok ? 200 : 409,["state":store.states[id] ?? "未启动"])
    }
}
