import Foundation
import CryptoKit

extension Tests {
    @MainActor static func proxyToolsTests(_ storage:Storage) async throws {
        // 只使用调用方的临时目录。固定不存在的内核路径，批量测速只验证队列与失败处理，
        // 不访问外网、不启动浏览器，也不读写系统钥匙串。
        let store = try Store(storage:storage,binary:storage.root.appendingPathComponent("no-mihomo"))
        let key = SymmetricKey(size:.bits256)
        store.useTestKey(key)
        let now = Date(timeIntervalSince1970:1_800_000_000)
        let url = "https://example.invalid/private-feed?token=only-in-memory"
        func yaml(_ lines:[String]) -> Data {
            Data(("proxies:\n" + lines.map { "  - {" + $0 + "}" }.joined(separator:"\n")).utf8)
        }
        let a = "name: A, type: http, server: a.invalid, port: 8001, password: test-password"
        let b = "name: B, type: http, server: b.invalid, port: 8002"
        let c = "name: C, type: http, server: c.invalid, port: 8003"
        let changed = "name: A, type: http, server: new.invalid, port: 443, password: new-password"
        let original = yaml([a,b,c,a])

        try rejects("HTTP 订阅") { try store.saveProxySource(name:"不安全",address:"http://example.invalid",hours:1) }
        try rejects("非法检查间隔") { try store.saveProxySource(name:"间隔",address:url,hours:-1) }
        let id = try store.saveProxySource(name:"测试订阅",address:url,hours:1)
        try rejects("重复地址") { try store.saveProxySource(name:"重复",address:url,hours:24) }
        let second = try store.saveProxySource(name:"仅手动",address:"https://two.invalid/",hours:0)
        let stored = try storage.load().proxyTools!.sources
        try check(try stored[0].address(key) == url,"加密地址无法恢复")
        try rejects("错误密钥") { _ = try stored[0].address(SymmetricKey(size:.bits256)) }
        var swapped = stored[1]
        swapped.sealedAddress = stored[0].sealedAddress
        try rejects("调换订阅密文") { _ = try swapped.address(key) }

        var requests = [String]()
        for instant in [now,now.addingTimeInterval(3599)] {
            await store.checkProxySources(now:instant) { link in requests.append(link); return original }
        }
        try check(requests == [url] && store.library.nodes.isEmpty,"手动源发起请求、定时检查过频或自动导入节点")
        try check(store.proxyConfig.sources[0].pending == 3,"订阅去重或计数异常")
        let first = try await store.previewProxySource(id,now:now) { _ in original }
        let initial = Set(first.changes.map(\.id))
        try rejects("未明确确认") { try store.applyProxyUpdate(first,selected:initial,confirmed:false) }
        try store.applyProxyUpdate(first,selected:initial,confirmed:true)
        let local = store.library.nodes
        try check(local.count == 3,"重复导入")
        let node = local[0].id
        var profile = store.library.profiles[0]
        profile.proxy = node
        try store.save(profile)
        let memo = ProxyNote(group:" 甲 ",tags:[" 线路 ","线路","VIP","vip"],memo:" 示例 ",expiry:now)
        try store.saveProxyNote(memo,for:node)
        let cal = Calendar(identifier:.gregorian)
        let saved = try storage.load().proxyTools!.notes[node]!
        try check(saved.tags == ["线路","VIP"] && saved.group == "甲" && saved.memo == "示例","节点标签清理异常")
        try check(saved.reminder(on:now,calendar:cal) == "今天到期" &&
                  saved.reminder(on:cal.date(byAdding:.day,value:-7,to:now)!,calendar:cal) == "7 天后到期" &&
                  saved.reminder(on:cal.date(byAdding:.day,value:-8,to:now)!,calendar:cal) == nil &&
                  saved.reminder(on:cal.date(byAdding:.day,value:1,to:now)!,calendar:cal) == "已到期","到期日边界错误")
        try rejects("超长备注") { try store.saveProxyNote(ProxyNote(memo:String(repeating:"字",count:501)),for:node) }

        // 顺序调整、单纯改名、地址变化、密码变化和节点消失可同时发生。
        // 所有分支都必须先做预览，拒绝维护中的替换时不能写入另外一条已选节点。
        let renamed = b.replacingOccurrences(of:"name: B",with:"name: 新B")
        let revised = yaml([renamed,changed])
        let plan = try await store.previewProxySource(id,now:now) { _ in revised }
        let replace = Set(plan.changes.filter { $0.action == .replace }.map(\.id))
        try check(replace.count == 2 && plan.source.missing == [local[2].id],"改名匹配、失效提示错误")
        try check(plan.changes.contains { $0.old?.id == node && $0.profiles == [profile.name] },"预览缺少绑定环境")
        store.maintenance.insert(profile.id)
        try rejects("维护中的环境被更新") { try store.applyProxyUpdate(plan,selected:replace,confirmed:true) }
        store.maintenance.remove(profile.id)
        try check(try storage.load().nodes.map(\.encrypted) == local.map(\.encrypted),"拒绝时发生部分写入")
        try store.applyProxyUpdate(plan,selected:replace,confirmed:true)
        let library = try storage.load()
        try check(library.profiles[0].proxy == node && library.nodes.map(\.id) == local.map(\.id) &&
                  library.proxyTools?.notes[node] == saved && library.nodes[1].name == "新B","更新丢失绑定、标记或本地 UUID")
        try check(try library.nodes[0].plaintext(key) == Preview(yaml([changed])).nodes[0].raw,"新节点未用原 UUID 认证")
        try rejects("重放旧预览") { try store.applyProxyUpdate(plan,selected:replace,confirmed:true) }
        let index = String(decoding:try Data(contentsOf:storage.index),as:UTF8.self)
        for secret in ["example.invalid","only-in-memory","private-feed","test-password","new-password"] {
            try check(!index.contains(secret),"索引泄露了订阅或节点秘密")
        }

        // 故障不会清空上次成功检查的状态，定时检查也不能把错误描述内的链接写入本机索引。
        await store.checkProxySources(now:now.addingTimeInterval(3600)) { _ in
            throw NSError(domain:"模拟",code:1,userInfo:[NSLocalizedDescriptionKey:url])
        }
        let failure = store.proxyConfig.sources[0]
        try check(failure.failure != nil && failure.failure?.contains("only-in-memory") == false &&
                  failure.missing == [local[2].id] && !failure.due(now.addingTimeInterval(3601)),"失败提示、重试间隔或缺失标记异常")
        let foreign = try await store.previewProxySource(second) { _ in yaml([changed]) }
        try check(foreign.changes.first?.action == .foreign,"跨源接管已有节点")
        let risk = try await store.previewProxySource(id) { _ in yaml([changed + ", skip-cert-verify: true"]) }
        let changes = Set(risk.changes.filter(\.editable).map(\.id))
        try check(changes.count == 1 && risk.changes.allSatisfy { !$0.safeDefault },"风险项被默认选中")
        try rejects("关闭证书校验未确认") { try store.applyProxyUpdate(risk,selected:changes,confirmed:true) }
        profile.proxy = nil
        try store.save(profile)
        try rejects("绑定变化后仍可使用旧预览") {
            try store.applyProxyUpdate(risk,selected:changes,confirmed:true,allowInsecure:true)
        }
        var measured = [UUID]()
        await store.measureProxies([node,node,UUID(),local[1].id]) { id,ms in
            if ms == nil { measured.append(id) }
        }
        try check(measured == [node,local[1].id] && store.checking == nil,"批量测速未跳过重复、失效项或未回收状态")
        try check(try storage.load().proxyTools?.history?[node]?.count == 1,"未持久化节点失败记录")
        for i in 1...14 { store.recordHealth([node:ProxySample(milliseconds:i)]) }
        let recent = try storage.load().proxyTools?.history?[node] ?? []
        try check(recent.count == 12 && recent.first?.milliseconds == 14 && recent.last?.milliseconds == 3,"测速历史轮换错误")
        print("PASS: 测速记录持久化、失败状态与最近 12 条轮换")
        try store.removeProxySource(id)
        try check(store.library.nodes.count == 3 && store.proxyConfig.notes[node] == saved,"移除订阅误删本机节点或备注")
        let link = try await store.previewProxySource(second) { _ in yaml([changed]) }
        try check(link.changes.first?.action == .link,"未识别已有独立节点")
        try store.applyProxyUpdate(link,selected:Set(link.changes.map(\.id)),confirmed:true)
        try check(store.library.nodes.count == 3 && store.proxyConfig.sources[0].members == [node],"重复创建相同节点")
        print("PASS: 订阅加密与定时检查、预览确认、绑定与失效保护、标签到期提醒及批量测速队列")
    }
}
