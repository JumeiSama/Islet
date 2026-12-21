import Foundation
import CryptoKit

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
        func fetch(_ port:UInt16,_ route:String,_ token:String,_ method:String = "GET",web:Bool = false) async throws -> (Int,String) {
            var req = URLRequest(url:URL(string:"http://127.0.0.1:\(port)/v1/\(route)")!)
            req.httpMethod = method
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
        try check(try await fetch(port,start,token,"POST").0 == 403,"只读状态允许启动")
        api.stop()
        try api.start(store,allowControl:true)
        let port2 = try await waitPort()
        try check(try await fetch(port2,"status",token).0 == 401,"旧令牌仍生效")
        if Browser.isletGecko.binary != nil {
            try check(try await fetch(port2,start,api.token,"POST").0 == 200,"本机 API 启动失败")
            try check(try await fetch(port2,"profiles/\(id.uuidString)/stop",api.token,"POST").0 == 200 && store.states.isEmpty,"本机 API 停止失败")
        }
        print("PASS: 本机 HTTP 接口、临时令牌轮换、拒绝网页请求、只读和授权启停")
    }
}
