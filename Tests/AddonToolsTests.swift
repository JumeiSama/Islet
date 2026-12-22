import Foundation
import zlib
import CryptoKit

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

extension Tests {
    @MainActor static func packageTests(_ storage:Storage) async throws {
        let root = URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
        let engine = root.appendingPathComponent(".build/deps/mihomo")
        let store = try Store(storage:storage,binary:engine)
        store.useTestKey(SymmetricKey(size:.bits256))
        try storage.prepare(storage.root)
        let server = Process(), output = Pipe()
        let report = storage.root.appendingPathComponent("package.result")
        server.executableURL = URL(fileURLWithPath:"/usr/bin/python3")
        server.arguments = [root.appendingPathComponent("Tests/fixtures.py").path,report.path]
        server.standardOutput = output
        try server.run()
        defer { if server.isRunning { server.terminate() } }
        let ports = String(decoding:output.fileHandleForReading.availableData,as:UTF8.self).split(separator:" ")
        guard let first = ports.first, let port = Int(first) else { throw Problem("未就绪的本机测试代理") }
        let node = try Preview(Data(sample(port,"本地扩展测试").utf8)).nodes[0]
        try store.add([node])
        let a = Profile(name:"本地部署甲",browser:.isletChromium,proxy:node.id,homepage:"http://islet.invalid/package-test")
        let b = Profile(name:"本地部署乙",browser:.isletChromium)
        try store.save(a)
        try store.save(b)
        func archive(_ version:String) async throws -> AddonArchive {
            let data = addonFixture([("manifest.json","""
            {"manifest_version":3,"name":"Islet Sample","version":"\(version)","permissions":["storage"],
             "content_scripts":[{"matches":["http://islet.invalid/*"],"js":["src/page.js"]}]}
            """),("src/page.js","document.title='sample-\(version)'")])
            let path = storage.root.appendingPathComponent(version+".zip")
            try data.write(to:path)
            return try await store.importAddonZIP(path)
        }
        let page = "https://site.example/中文?next=%2Fa%3Fx%3D2&n=1#锚点"
        let prepared = try LaunchPlan.preparedHomepage(page)
        try check(prepared.split(separator:"#").count == 2 &&
                  prepared.split(separator:"#").last.flatMap({ String($0).removingPercentEncoding }) == page,
                  "首页中地址片段、Unicode 或百分号发生变化")
        let v1 = try await archive("1.0")
        try await store.assignPackage(v1,targets:[a.id,b.id],enabled:true)
        var inconsistent = store.library
        inconsistent.packages?.append(store.library.packages![0])
        try rejects("重复的安装槽和所有者") { try inconsistent.validateLocalPackages() }
        inconsistent = store.library
        inconsistent.packages?[0].owner = UUID()
        try rejects("不存在的环境仍分配扩展") { try inconsistent.validateLocalPackages() }
        let switchEngine = "ID,浏览器\n\(a.id.uuidString),IsletGecko"
        let sheet = try EnvironmentSheets.decode(Data(switchEngine.utf8),format:.csv)
        try check(!FileManager.default.fileExists(atPath:storage.browserData(a.id).path),"准备阶段不应创建浏览器目录")
        try rejects("表格跨内核改写已有本地分配的空环境") { _ = try EnvironmentSheets.preview(sheet,store:store) }
        var changed = a
        changed.browser = .isletGecko
        try rejects("编辑器跨内核改写已有本地分配的空环境") { try store.save(changed) }
        try store.recycle([a.id])
        try store.restoreProfiles([a.id])
        try check(try storage.load().packages?.contains(where:{ $0.owner == a.id && $0.enabled }) == true,
                  "回收站恢复后本地扩展分配丢失")
        print("PASS: 初次启动前表格和编辑器均保护本地扩展分配，回收站恢复后仍保留绑定")
        let dir = try await store.managedPackagePaths(a)
        let second = try await store.managedPackagePaths(b)
        try check(dir.count == 1 && second.count == 1 && second != dir,"扩展目录未按环境隔离")
        let v2 = try await archive("2.0")
        _ = try await store.managedPackagePaths(a)
        let script = dir[0] + "/src/page.js"
        try check(try String(contentsOfFile:script).contains("1.0"),"导入不应自动更新")
        try await store.assignPackage(v2,targets:[a.id],enabled:true)
        let newer = try await store.managedPackagePaths(a)
        let source = try String(contentsOfFile:script)
        try check(newer == dir && source.contains("2.0"),"更新未替换文件或改变了路径")
        try await store.assignPackage(v2,targets:[a.id],enabled:false)
        try check(try await store.managedPackagePaths(a).isEmpty,"停用仍加载")
        try check(try await store.managedPackagePaths(b) == second,"停用影响其他环境")
        try await store.assignPackage(v1,targets:[a.id],enabled:true)
        // 走和界面相同的启动与停止路径。页面在 document_idle 后回送一个固定标题，
        // 不使用 --dump-dom 的提前退出路径，也不借助浏览器调试端口判断是否真的加载。
        @MainActor func verifyTitle(_ manager:Store,_ profile:Profile,_ expected:String) async throws {
            if FileManager.default.fileExists(atPath:report.path) { try FileManager.default.removeItem(at:report) }
            let firstPage = report.appendingPathExtension("initial")
            if FileManager.default.fileExists(atPath:firstPage.path) { try FileManager.default.removeItem(at:firstPage) }
            await manager.start(profile)
            let args = manager.testBrowserArguments(profile.id)
            var actual = ""
            for _ in 0..<200 {
                if let result = try? String(contentsOf:report,encoding:.utf8) { actual = result; break }
                if manager.states[profile.id] == nil { break }
                try await Task.sleep(nanoseconds:50_000_000)
            }
            await manager.stop(profile.id)
            try check(manager.states[profile.id] == nil && manager.port(profile.id) == nil && manager.error == nil,
                      manager.error ?? "扩展测试启动或停止失败")
            try check(args.contains(where:{ $0.hasPrefix("--load-extension=") }) == (expected != "plain"),
                      "实际启动参数与扩展分配不一致")
            let initial = try String(contentsOf:firstPage,encoding:.utf8)
            print("  MV3 预期 \(expected)，冷启动页 \(initial)，正常导航 \(actual)")
            try check(initial == expected,"冷启动首页与分配版本不一致")
            try check(args.contains(where: { $0.contains("extension-start.html#") }) == (expected != "plain"),
                "只有启用本地扩展的网页首页应使用准备页")
            try check(actual == expected,"实际扩展状态不符，期望 \(expected)，得到 \(actual)")
        }
        if Browser.isletChromium.binary != nil {
            for (item,active,title) in [(v1,true,"sample-1.0"),(v2,true,"sample-2.0"),(v2,false,"plain"),(v1,true,"sample-1.0")] {
                try await store.assignPackage(item,targets:[a.id],enabled:active)
                try await verifyTitle(store,a,title)
            }
            print("PASS: 经管理器启动 IsletChromium，在隔离页面安装、升级、停用及重新启用 MV3")
        }
        // 两个环境绑定同一归档，跨库恢复应只复制一个 ZIP，并要求用户再次确认。
        let backup = storage.root.deletingLastPathComponent().appendingPathComponent("packages.isletenv")
        let testPassword = "本地扩展备份-仅供单元测试-4567"
        _ = try await store.backupEnvironments([a.id,b.id],to:backup,password:testPassword)
        let restored = try Store(storage:Storage(root:storage.root.deletingLastPathComponent().appendingPathComponent("restored-packages")),binary:engine)
        restored.useTestKey(SymmetricKey(size:.bits256))
        let restoredReport = try await restored.importEnvironments(from:backup,password:testPassword)
        guard let newA = restored.library.profiles.first(where:{$0.name == a.name}),
              let item = restored.addonConfig.archives.first else { throw Problem("未还原本地扩展") }
        try check(restoredReport.pausedPackages == 2 && restored.addonConfig.archives.count == 1 && item.digest == v1.digest,"恢复的扩展原包或去重错误")
        try check(try await restored.managedPackagePaths(newA).isEmpty,"未确认的恢复包被启用")
        if Browser.isletChromium.binary != nil { try await verifyTitle(restored,newA,"plain") }
        try await restored.assignPackage(item,targets:[newA.id],enabled:true)
        if Browser.isletChromium.binary != nil { try await verifyTitle(restored,newA,"sample-1.0") }
        try check(try await restored.managedPackagePaths(newA).count == 1,"恢复后授权未生效")
        _ = try await restored.importEnvironments(from:backup,password:testPassword)
        try check(restored.addonConfig.archives.count == 1 && restored.library.packages?.count == 4,"重复恢复复用了原环境或重复写入 ZIP")
        print("PASS: 从真实 IsletChromium 目录备份，跨库恢复、ZIP 去重和恢复后重新确认")
        try await store.assignPackage(v1,targets:[a.id,b.id],enabled:false,remove:true)
        try check(!FileManager.default.fileExists(atPath:dir[0]) && !FileManager.default.fileExists(atPath:second[0]),"撤销后遗留展开副本")
        try check(store.library.packages?.isEmpty == true,"未撤销本地扩展")
        print("PASS: 目标隔离、归档与部署分离、原子更新与版本还原")
    }
}
