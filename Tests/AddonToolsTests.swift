import Foundation
import zlib

extension Tests {
    // 在内存中构造普通 STORE 记录，测试可单独改变文件名、类型和压缩标志，
    // 无需调用外部解压器，也无需访问真实浏览器目录或用户下载文件。
    private static func addonFixture(_ entries:[(String,String)], mode:Int = 0x81a4, flags:Int = 0) -> Data {
        func bytes(_ value:Int, _ count:Int = 2) -> Data {
            Data((0..<count).map { UInt8(truncatingIfNeeded:value >> (8 * $0)) })
        }
        var records = Data(), central = Data()
        for (name,body) in entries {
            let path = Data(name.utf8), contents = Data(body.utf8)
            let crc = contents.withUnsafeBytes { crc32(0,$0.bindMemory(to:Bytef.self).baseAddress,uInt($0.count)) }
            var header = bytes(20) + bytes(flags) + Data(repeating:0,count:6)
            header += bytes(Int(crc),4) + bytes(contents.count,4) + bytes(contents.count,4)
            header += bytes(path.count) + bytes(0)
            central += bytes(0x02014b50,4) + bytes(0x314) + header
            central += Data(repeating:0,count:8) + bytes(mode) + bytes(records.count,4) + path
            records += bytes(0x04034b50,4) + header + path + contents
        }
        var end = bytes(0x06054b50,4) + bytes(0,4) + bytes(entries.count) + bytes(entries.count)
        end += bytes(central.count,4) + bytes(records.count,4) + bytes(0)
        return records + central + end
    }

    @MainActor static func addonToolsTests(_ storage:Storage) async throws {
        try storage.prepare(storage.root)
        let chrome = Profile(name:"清点甲",browser:.chromium)
        let firefox = Profile(name:"清点乙",browser:.firefox)
        let code = String(repeating:"a",count:32)
        let first = AddonBookmark(label:"商店甲",code:code,gecko:false)
        let second = AddonBookmark(label:"商店乙",code:"demo",gecko:true)
        var library = Library()
        library.profiles = [chrome,firefox]
        library.addonBookmarks = [first,second]
        library.deployments = [
            AddonDeployment(id:first.id,targets:[chrome.id],minimum:"2.0",identifier:code,pending:[]),
            AddonDeployment(id:second.id,targets:[firefox.id],minimum:"1",identifier:"demo@example.org",pending:[firefox.id])
        ]
        try storage.save(library)
        let store = try Store(storage:storage)
        try check(store.library.addonTools == nil,"旧资料库默认状态异常")
        try store.tagAddon(first.id.uuidString,text:" 工作，开发、工作 ,  ")
        try check(try storage.load().addonTools?.tags[first.id.uuidString] == ["工作","开发"],"标签归一化或保存失败")
        try rejects("标签长度") { try store.tagAddon("a",text:String(repeating:"字",count:21)) }

        func scan() -> [AddonAudit] { AddonAudit.scan(library,storage:storage) }
        let missing = scan()
        try check(missing.count == 2 && missing[0].issues.first?.contains("商店配置") == true &&
                  missing[1].issues.first?.contains("正常启动") == true,"未安装诊断缺失")
        let chromeRoot = storage.browserData(chrome.id).appendingPathComponent("Default/Extensions/" + code)
        let geckoRoot = storage.browserData(firefox.id)
        try storage.prepare(geckoRoot)
        let geckoFile = geckoRoot.appendingPathComponent("extensions.json")
        try Data(#"{"addons":[{"type":"extension","location":"app-profile","id":"demo@example.org","version":"2.3","active":false,"userPermissions":{"permissions":["tabs"],"origins":["https://example.org/*"]}}]}"#.utf8)
            .write(to:geckoFile)
        let manifest = #"{"manifest_version":3,"name":"Demo","version":"1.10","permissions":["storage"],"optional_permissions":["tabs"]}"#
        let old = chromeRoot.appendingPathComponent("1.9_0")
        let new = chromeRoot.appendingPathComponent("1.10_0")
        try storage.prepare(old)
        try storage.prepare(new)
        try Data(#"{"version":"1.9","permissions":["history"]}"#.utf8).write(to:old.appendingPathComponent("manifest.json"))
        let file = new.appendingPathComponent("manifest.json")
        try Data(manifest.utf8).write(to:file)
        let initial = scan()
        try check(initial[0].versions.count == 2 && initial[0].snapshot?.version == "1.10" &&
                  initial[0].status.contains("需升级"),"多版本比较或最低版本判断异常")
        try check(initial[1].snapshot?.permissions.count == 2 && initial[1].status.contains("停用"),"Firefox 清点失败")
        try store.recordAddonChecks(initial)
        let key = initial[0].id
        try Data(#"{"version":"1.10","permissions":["storage","tabs"],"host_permissions":["<all_urls>"]}"#.utf8).write(to:file)
        let changed = scan()
        try store.recordAddonChecks(changed)
        let baseline = try storage.load().addonTools?.baselines[key]
        let delta = changed[0].snapshot?.changes(from:baseline) ?? []
        try check(delta.count == 3 && delta.contains("新增 · 必需 · tabs") && delta.contains("移除 · 可选 · tabs"),
                  "同版本提权未提醒或刷新覆盖了基线")
        try store.recordAddonChecks([changed[0]],acknowledge:true)
        try check(store.addonConfig.baselines[key] == changed[0].snapshot,"确认后基线未更新")
        try Data("broken".utf8).write(to:geckoFile)
        try FileManager.default.removeItem(at:file)
        try FileManager.default.createSymbolicLink(at:file,withDestinationURL:old.appendingPathComponent("manifest.json"))
        let broken = scan()
        try store.recordAddonChecks(broken)
        try check(broken.allSatisfy { $0.snapshot == nil && !$0.issues.isEmpty } &&
                  store.addonConfig.baselines[key] == changed[0].snapshot,"链接或损坏清单改变了权限记录")
        print("PASS: 扩展标签、分配诊断、多版本清点、权限确认及异常隔离")

        let zip = storage.root.appendingPathComponent("fixture.zip")
        let root = ("manifest.json",manifest)
        let valid = addonFixture([root])
        try valid.write(to:zip)
        let v1 = try await store.importAddonZIP(zip)
        do {
            _ = try await store.importAddonZIP(zip)
            throw Problem("重复归档未拒绝")
        } catch let error as Problem {
            try check(error.localizedDescription.contains("已归档"),"重复导入错误类型不符")
        }
        let folder = storage.root.appendingPathComponent("AddonArchives")
        try check(try FileManager.default.contentsOfDirectory(atPath:folder.path).count == 1,"拒绝重复导入后残留临时包")
        // 标准 DEFLATE 样本含两项，验证清单以外的文件也会被完整解码及校验。
        let compressed = Data(base64Encoded:"UEsDBBQAAAAIABEvlV2ECXc0ZwAAAIIAAAANAAAAbWFuaWZlc3QuanNvbl2MMQrDMBAE/7KlEZZJOtX5hTHmAhdb4NMJ3RECIX+P0qRwOTPLviFU8oPN1yc3y1qQrgGFhJFwY1EE/Asu49S5cpNsP2VIM5zu1q25NtoYS8Cu/e+02t2rpRj5RVIPHrVtccDy+QJQSwMEFAAAAAgAES+VXUMmk7wMAAAACgAAAAcAAAB0ZXN0Lmpz09dXyE9Ly8nMSwUAUEsBAhQDFAAAAAgAES+VXYQJdzRnAAAAggAAAA0AAAAAAAAAAAAAAIABAAAAAG1hbmlmZXN0Lmpzb25QSwECFAMUAAAACAARL5VdQyaTvAwAAAAKAAAABwAAAAAAAAAAAAAAgAGSAAAAdGVzdC5qc1BLBQYAAAAAAgACAHAAAADDAAAAAAA=")!
        try compressed.write(to:zip)
        let v2 = try await store.importAddonZIP(zip)
        try check(store.addonConfig.archives.filter(\.selected).map(\.id) == [v2.id],"当前版本不唯一")
        guard let historical = store.addonConfig.archives.first(where:{ $0.id == v1.id }) else { throw Problem("旧版本丢失") }
        try await store.restoreAddonArchive(historical)
        try check(try storage.load().addonTools?.archives.filter(\.selected).map(\.id) == [v1.id],"恢复未持久化")
        let exported = storage.root.appendingPathComponent("export.zip")
        try historical.export(to:exported,storage:storage)
        try check(try Data(contentsOf:exported) == valid,"导出破坏原包字节")
        try rejects("导出覆盖") { try v2.export(to:exported,storage:storage) }
        try valid.write(to:folder.appendingPathComponent(v2.filename))
        try rejects("归档被替换") { _ = try v2.verified(storage) }

        func invalid(_ data:Data,_ reason:String) throws {
            try data.write(to:zip)
            try rejects(reason) { _ = try AddonArchive.stage(zip,storage:storage) }
        }
        for name in ["../escape","/abs","x/../y","a\\b","c:/path","a//b","MANIFEST.JSON","manifest.json/sub"] {
            try invalid(addonFixture([root,(name,"x")]),"不安全路径 \(name)")
        }
        try invalid(addonFixture([root],mode:0xa1ff),"符号链接")
        try invalid(addonFixture([root],flags:1),"加密包")
        try invalid(addonFixture([("sub/manifest.json",manifest)]),"非根清单")
        try invalid(addonFixture([("manifest.json","{}")]),"清单无效")
        try invalid(addonFixture([root,root]),"重复清单")
        try invalid(valid.dropLast(),"截断")
        var corrupt = valid
        corrupt[30] ^= 1
        try invalid(corrupt,"本地头与中央目录路径不一致")
        corrupt = compressed
        corrupt[185] ^= 1
        try invalid(corrupt,"非清单文件损坏")
        corrupt = valid
        let central = 30 + root.0.utf8.count + manifest.utf8.count
        corrupt[central+27] = 127
        try invalid(corrupt,"展开长度超限")
        try check(try FileManager.default.contentsOfDirectory(atPath:folder.path).count == 2,"无效包进入归档")
        print("PASS: ZIP 双格式、版本留存和恢复、原包导出、路径/链接/结构/体积/篡改校验")
    }
}
