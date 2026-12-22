import Foundation
import CryptoKit
import Darwin

extension Tests {
    @MainActor static func profileOpsTests(_ storage:Storage) async throws {
        let store = try Store(storage:storage,landing:URL(fileURLWithPath:"Resources/inspect.html"))
        let secret = SymmetricKey(size:.bits256)
        store.useTestKey(secret)
        try store.add(Preview(Data(sample(3128).utf8)).nodes)
        let node = store.library.nodes[0]
        try store.createProfiles(["环境一","环境二"],browser:.isletGecko,fields:BatchFields())
        let profiles = Array(store.library.profiles.prefix(2))
        let ids = Set(profiles.map(\.id))
        let tags = Profile.parseTags("团队，Mac, mac, 团队 ")
        try check(tags == ["团队","Mac"],"标签输入未按大小写去重")
        try store.editProfiles(ids,fields:BatchFields(tags:tags,note:"内部备注",prefix:"开发",first:2,changeProxy:true,proxy:node.id))
        let saved = try storage.load().profiles
        try check(saved[0].name=="开发 002" && saved[1].name=="开发 003" && saved[1].proxy == node.id,"批量名称或代理不符")
        try rejects("超长标签") { try store.editProfiles(ids,fields:BatchFields(tags:[String(repeating:"a",count:25)])) }
        try rejects("不存在的代理") { try store.editProfiles(ids,fields:BatchFields(changeProxy:true,proxy:UUID())) }
        let first = saved[0]
        store.maintenance.insert(first.id)
        try rejects("维护期间修改") { try store.editProfiles(ids,fields:BatchFields(note:"不应保存")) }
        try rejects("维护期间回收") { try store.recycle(ids) }
        store.maintenance.remove(first.id)
        try check(try storage.load().profiles == saved,"批改失败写入了部分结果")
        let dir = storage.browserData(first.id)
        try storage.prepare(dir)
        let marker = dir.appendingPathComponent("marker")
        try Data([1]).write(to:marker)
        let cache = dir.appendingPathComponent("cache2")
        try storage.prepare(cache)
        try Data([2,3,4]).write(to:cache.appendingPathComponent("entry"))
        let initial = try await store.diskUsage(first.id)
        try check(initial.bytes == 4 && initial.selected([.web]) == 3 && initial.selected([.graphics]) == 0,"环境空间分类有误")
        _ = try await store.vaultCaches(first.id,clearing:[.web])
        let final = try await store.diskUsage(first.id)
        try check(final.bytes == 1 && final.selected([.web]) == 0,"缓存清理后未保留其他文件")
        print("PASS: 环境目录占用统计、分类清理复查及资料保留")
        try store.bookmarkAddon("演示",code:"example",browser:.isletGecko)
        try store.deploy(store.library.addonBookmarks![0],targets:ids,minimum:"1",identifier:"example@example.org")
        try store.recycle(ids)
        try check(store.library.deployments?.isEmpty == true,"回收后仍有部署")
        try rejects("回收项的代理被移除") { try store.removeNode(node.id) }
        try rejects("编辑已删除环境") { try store.save(first) }
        let reopened = try Store(storage:storage,landing:store.landing)
        try reopened.save(Profile(name:first.name))
        try reopened.restoreProfiles(ids)
        try check(reopened.library.profiles.first(where:{ $0.id == first.id })?.name != first.name &&
                  reopened.library.deployments?.first?.targets == ids && reopened.library.recycled?.isEmpty == true,"重名恢复或部署重建失败")
        try check(try Data(contentsOf:marker) == Data([1]),"回收或恢复改变了目录内容")
        try reopened.editProfiles(ids,fields:BatchFields(homepage:"http://127.0.0.1:1/",changeProxy:true))
        try reopened.deploy(reopened.library.addonBookmarks![0],targets:[],minimum:"",identifier:"")
        print("PASS: 标签、备注、批量改名与改绑、维护互斥、回收站重开、重名恢复及部署关系")
        if Browser.isletGecko.binary != nil {
            await reopened.runBatch(ids,start:true)
            try check(reopened.batch?.problems.isEmpty == true && reopened.states.count == 2,"双环境批量启动失败")
            await reopened.runBatch(ids,start:false)
            try check(reopened.states.isEmpty && reopened.batch?.completed == 2,"批量停止失败")
            try check(try storage.load().profiles.filter { ids.contains($0.id) }.allSatisfy { $0.launchCount == 1 && $0.updated != nil },"启动计数丢失")
            print("PASS: 批量真实启动与停止、使用记录持久化")
        }
        try await localAPITests(reopened,first.id)
    }

    @MainActor private static func localAPITests(_ store:Store,_ id:UUID) async throws {
        let api = store.localService
        defer { api.stop() }
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 8
        let client = URLSession(configuration:config)
        defer { client.invalidateAndCancel() }
        func waitPort() async throws -> UInt16 {
            for _ in 0..<100 {
                if let port = api.port { return port }
                try await Task.sleep(nanoseconds:30_000_000)
            }
            throw Problem("本机 API 未能就绪")
        }
        func fetch(_ port:UInt16,_ route:String,_ token:String,_ method:String = "GET",web:Bool = false,body:String? = nil) async throws -> (Int,String) {
            var req = URLRequest(url:URL(string:"http://127.0.0.1:\(port)/v1/\(route)")!)
            req.httpMethod = method
            if let body {
                req.httpBody = Data(body.utf8)
                req.setValue("application/json",forHTTPHeaderField:"Content-Type")
            }
            req.setValue("Bearer " + token,forHTTPHeaderField:"Authorization")
            if web { req.setValue("https://example.org",forHTTPHeaderField:"Origin") }
            let (data,response) = try await client.data(for:req)
            return ((response as! HTTPURLResponse).statusCode,String(decoding:data,as:UTF8.self))
        }
        try check(!api.active && api.port == nil,"默认开启了本机服务")
        try api.start(store,allowControl:false)
        let port = try await waitPort()
        let token = api.token
        let start = "profiles/\(id.uuidString)/start"
        try check(try await fetch(port,"status","missing").0 == 401,"未鉴权")
        try check(try await fetch(port,"status",token,web:true).0 == 400,"不应允许网页访问")
        let r = try await fetch(port,"profiles",token)
        try check(r.0 == 200 && r.1.contains(id.uuidString) && !r.1.contains("内部备注"),"环境列表字段异常")
        try check(try await fetch(port,"exits",token).0 == 403,"只读权限泄漏出口清单")
        try check(try await fetch(port,start,token,"POST").0 == 403,"只读状态允许启动")
        api.stop()
        try api.start(store,allowControl:true)
        let port2 = try await waitPort()
        try check(try await fetch(port2,"status",token).0 == 401,"旧令牌仍生效")
        if Browser.isletGecko.binary != nil {
            try check(try await fetch(port2,start,api.token,"POST").0 == 200,"本机 API 启动失败")
            try check(try await fetch(port2,"profiles/\(id.uuidString)/stop",api.token,"POST").0 == 200 && store.states.isEmpty,"本机 API 停止失败")
        }
        let payload = #"{"name":"API 样例","browser":"IsletGecko","group":"工作区"}"#
        try check(try await fetch(port2,"profiles",api.token,"POST",body:payload).0 == 403,"启停权限不应允许写配置")
        api.stop()
        try api.start(store,allowControl:false,allowEdits:true)
        let port3 = try await waitPort()
        let exits = try await fetch(port3,"exits",api.token)
        guard let node = store.library.nodes.first else { throw Problem("缺少测试出口") }
        try check(exits.0 == 200 && exits.1.contains(node.id.uuidString) && !exits.1.contains(node.server) &&
                  !exits.1.contains("encrypted"),"出口列表应只返回标识和显示名")
        // 用本地 TCP 把头与 JSON 的中间一段分开写入，覆盖真实客户端的分段发送。
        let serviceToken = api.token
        let created = try await Task.detached {
            let client = socket(AF_INET,SOCK_STREAM,0)
            guard client >= 0 else { throw Problem("测试套接字创建失败") }
            defer { close(client) }
            var timeout = timeval(tv_sec:5,tv_usec:0)
            var one:Int32 = 1
            setsockopt(client,SOL_SOCKET,SO_RCVTIMEO,&timeout,socklen_t(MemoryLayout<timeval>.size))
            setsockopt(client,SOL_SOCKET,SO_NOSIGPIPE,&one,socklen_t(MemoryLayout<Int32>.size))
            var local = sockaddr_in()
            local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            local.sin_family = sa_family_t(AF_INET)
            local.sin_port = port3.bigEndian
            local.sin_addr = in_addr(s_addr:inet_addr("127.0.0.1"))
            let connected = withUnsafePointer(to:&local) {
                $0.withMemoryRebound(to:sockaddr.self,capacity:1) { connect(client,$0,socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            guard connected == 0 else { throw Problem("无法连接回环服务") }
            let headers = "POST /v1/profiles HTTP/1.1\r\nHost: 127.0.0.1:\(port3)\r\nAuthorization: Bearer \(serviceToken)\r\nContent-Type: application/json\r\nContent-Length: \(payload.utf8.count)\r\n\r\n"
            for part in [Data(headers.utf8) + Data(payload.utf8.prefix(16)),Data(payload.utf8.dropFirst(16))] {
                let written = part.withUnsafeBytes { send(client,$0.baseAddress,$0.count,0) }
                guard written == part.count else { throw Problem("分段写入失败") }
                usleep(25_000)
            }
            var output = [UInt8](repeating:0,count:2048)
            let count = recv(client,&output,output.count,0)
            guard count > 0 else { throw Problem("未收到 API 响应") }
            return String(decoding:output.prefix(count),as:UTF8.self)
        }.value
        try check(created.hasPrefix("HTTP/1.1 201 Created"),"分段传输时 API 未能创建环境")
        guard let profile = store.library.profiles.first(where:{ $0.name == "API 样例" }) else { throw Problem("API 未持久化") }
        let path = "profiles/" + profile.id.uuidString
        try check(try await fetch(port3,path + "/start",api.token,"POST").0 == 403,"配置权限不应允许启停")
        store.maintenance.insert(profile.id)
        try check(try await fetch(port3,path,api.token,"DELETE").0 == 409,"维护期间被远程删除")
        try check(try await fetch(port3,path,api.token,"PATCH",body:#"{"name":"不应写入"}"#).0 == 409,"维护期间被远程改写")
        try check(try await fetch(port3,path,api.token).1.contains("维护中"),"详情的维护状态未联动")
        store.maintenance.remove(profile.id)
        let setProxy = "{\"proxy\":\"\(node.id.uuidString)\"}"
        try check(try await fetch(port3,path,api.token,"PATCH",body:setProxy).0 == 200 &&
                  store.library.profiles.first(where:{ $0.id == profile.id })?.proxy == node.id,"出口未更新")
        for invalid in [#"{"args":"--mock"}"#, #"{"browser":"IsletChromium"}"#, #"{"name":null}"#,
                        #"{"proxy":"invalid"}"#, #"{"name":"bad\nname"}"#, #"{}"#, #"{"group":false}"#] {
            try check(try await fetch(port3,path,api.token,"PATCH",body:invalid).0 == 400,
                      "未阻止非法字段、类型、跨内核改写或参数格式")
        }
        try check(try await fetch(port3,"profiles",api.token,"POST",body:payload).0 == 409,"允许通过接口创建重名环境")
        let detail = try await fetch(port3,path,api.token)
        try check(!detail.1.contains("homepage") && !detail.1.contains("proxy") && !detail.1.contains("note") &&
                  !detail.1.contains(node.server),"环境详情泄露了首页、代理或备注")
        try check(try await fetch(port3,path,api.token,"PUT",body:#"{"homepage":"file:///tmp/x"}"#).0 == 400,"允许了本地文件")
        try check(try await fetch(port3,path,api.token,"PATCH",body:#"{"name":"批改"}"#).0 == 200,"更新失败")
        try check(try await fetch(port3,path,api.token).1.contains("批改"),"详情未更新")
        try check(try await fetch(port3,path,api.token,"DELETE").0 == 200,"删除失败")
        try check(store.library.recycled?.contains(where:{$0.id == profile.id}) == true,"API 删除未保留回收项")
        print("PASS: API 分段请求、出口白名单、维护锁、环境增删改查、权限分离及可恢复删除")
        print("PASS: 本机 HTTP 接口、临时令牌轮换、拒绝网页请求、只读和授权启停")
    }
}
