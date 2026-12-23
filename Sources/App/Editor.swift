import SwiftUI
import UniformTypeIdentifiers

struct EditProfile: View {
    @ObservedObject var store: Store
    @State var profile = Profile()
    @State var section = 0
    @Environment(\.dismiss) private var dismiss
    @State private var problem: String?
    @State private var importing = false
    @State private var search = ""
    @State private var result: KernelReadings?
    @State private var testing = false
    private var isExisting: Bool { store.library.profiles.contains { $0.id == profile.id } }
    private var options: [SavedNode] {
        store.library.nodes.filter { n in
            n.id == profile.proxy || search.isEmpty || n.name.localizedCaseInsensitiveContains(search) ||
            n.server.localizedCaseInsensitiveContains(search)
        }
    }
    var body: some View {
        let report = store.compatibility(profile)
        let initialized = isExisting && FileManager.default.fileExists(atPath:store.storage.browserData(profile.id).path)
        let assigned = isExisting && store.library.assignedBrowsers.contains(profile.id)
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:10) {
                Image(systemName:"slider.horizontal.3").foregroundStyle(Color.sea)
                Text(isExisting ? "编辑环境" : "新建环境").font(.title2.bold())
                Spacer()
                Text(profile.browser.rawValue).font(.callout).foregroundStyle(Color.secondaryInk)
                if KernelFeed.browsers.contains(profile.browser) {
                    KernelOriginButton(browser: profile.browser, binary: try? store.resolveBrowser(profile))
                }
            }.padding(.horizontal,22).padding(.top,18)
            LensPicker(label:"设置类别",value:$section,
                       items:[(0,"基本信息"),(1,"指纹参数"),(2,"隐私保护"),(3,"代理地区"),(5,"内核 QA"),(4,"离线演示")])
                .padding(.horizontal,20).padding(.vertical,12).disabled(testing)
            if section == 0 {
                Form {
                    Section("基本信息") {
                        TextField("环境名称",text:$profile.name,prompt:Text("例如：工作空间 A"))
                        TextField("分组",text:$profile.group,prompt:Text("未分组"))
                        Picker("浏览器",selection:$profile.browser) {
                            ForEach(Browser.allCases,id:\.self) { b in
                                Text(b.rawValue + (store.binaryFor(b) == nil ? " · 未安装" : "")).tag(b)
                            }
                        }.disabled(initialized || assigned)
                            .help(initialized ? "已有浏览器资料。请复制配置后再更换内核。" :
                                  assigned ? "请先撤销这个环境的商店和本地扩展分配。" : "选择环境使用的浏览器。")
                        if profile.browser == .isletGecko {
                            Text("可在「内核管理」更新版本，或安装包含 IsletGecko 的双内核版。")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        if profile.browser == .isletChromium {
                            Text("需要 IsletChromium.app 自编译版。普通 Chromium 不支持专用接口开关。")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        TextField("启动首页",text:$profile.homepage,prompt:Text("留空打开本地环境检测页"))
                        Toggle("启动时另开默认书签页",isOn:Binding(
                            get:{ profile.openLinks ?? (!isExisting && store.library.linksForNew == true) },
                            set:{ profile.openLinks = $0 }))
                            .help("在工具中的「默认书签」统一编辑内容。清单为空时不会打开空白页。")
                        ProfileDetailsFields(store:store,profile:$profile)
                    }
                    Section("网络出口") {
                        if store.library.nodes.count + store.library.groups.count > 12 {
                            TextField("查找出口",text:$search,prompt:Text("输入组名、节点或服务器地址"))
                        }
                        Picker("代理",selection:$profile.proxy) {
                            Text("系统网络（不指定代理）").tag(nil as UUID?)
                            ForEach(store.library.groups.filter { $0.id == profile.proxy || search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) { g in
                                Text("代理组 · \(g.name) · \(g.members.count) 个节点").tag(Optional(g.id))
                            }
                            ForEach(options) { n in
                                Text("\(n.name)  ·  \(n.kind.uppercased())  ·  \(n.server):\(String(n.port))  ·  \(String(n.id.uuidString.prefix(4)))").tag(Optional(n.id))
                            }
                        }
                        if let group = store.library.group(profile.proxy) {
                            Text(group.policy.title + " · " + (group.live && !profile.needsRegion ? "运行中允许故障切换" : "启动时检测，运行中固定出口"))
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        if store.library.node(profile.proxy)?.insecure == true {
                            Label("此节点跳过 TLS 证书校验，请确认来源。",systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
                        }
                        Button { importing = true } label: { Label("导入 Clash 代理",systemImage:"square.and.arrow.down") }
                            .buttonStyle(.link)
                    }
                    Text(profile.browser.isGecko
                         ? "Gecko 使用独立目录和原生指纹保护。请在「隐私保护」中调整音频、画布、WebGL 和 CPU。"
                         : "IsletChromium 可限制硬件信息和离线音频。需要限制实时音频和 CPU 上限时，请选择 Gecko。")
                        .font(.callout).foregroundStyle(.secondary)
                }.formStyle(.grouped).workspaceSwitch()
            } else if section == 1 {
                parameters
            } else if section == 3 {
                RegionPanel(store:store,profile:$profile)
            } else if section == 5 {
                KernelPanel(settings:$profile.kernelSettings,result:result,testing:testing)
                    .onChange(of:profile.kernelSettings) { _,_ in result = nil; problem = nil }
            } else if section == 4 {
                ExperimentPanel(settings:$profile.offlineExperiment,
                                blocked:profile.browser.isGecko && profile.firefoxPrivacy.blockAudio)
            } else if profile.browser.isGecko {
                FirefoxPanel(settings:$profile.firefoxPrivacy,proxied:profile.proxy != nil,custom:profile.browser == .isletGecko, device:profile.activeDevice)
            } else {
                ProtectionPanel(fingerprint:$profile.fingerprint,proxied:profile.proxy != nil,custom:profile.browser == .isletChromium)
            }
            if let problem {
                Text(problem).foregroundStyle(Color.danger).padding(.horizontal,20).padding(.bottom,10)
            } else if section != 4 && section != 5 {
                HStack(alignment:.top,spacing:8) {
                    let blocked = report.level == .incompatible || report.level == .missing
                    Image(systemName:blocked ? "exclamationmark.triangle" : report.level == .review ? "info.circle" : "checkmark.circle")
                        .foregroundStyle(blocked ? Color.danger : Color.sea)
                    VStack(alignment:.leading,spacing:2) {
                        Text(report.title).fontWeight(.medium)
                        Text(report.detail).foregroundStyle(Color.secondaryInk).fixedSize(horizontal:false,vertical:true)
                    }
                }.font(.callout).padding(.horizontal,20).padding(.vertical,8).accessibilityElement(children:.combine)
            }
            Divider()
            HStack {
                if section == 1 {
                    Button("还原本页默认值") {
                        profile.browsingDevice = KernelSettings()
                        profile.language = ""
                        profile.timezone = ""
                        profile.size = ""
                        profile.fingerprint.scale = ""
                        profile.fingerprint.theme = .system
                        if !profile.browser.isGecko {
                            profile.fingerprint.userAgent = ""
                            profile.fingerprint.disableWebGL2 = nil
                        }
                    }.buttonStyle(.link)
                }
                Spacer()
                Button(testing ? "停止测试" : "关闭") {
                    if testing { store.cancelKernelTest() } else { dismiss() }
                }.buttonStyle(ActionStyle(primary:false)).keyboardShortcut(.cancelAction)
                if section == 5 {
                    Button("运行内核测试") {
                        result = nil
                        problem = nil
                        testing = true
                        let sample = profile
                        Task {
                            defer { testing = false }
                            do { result = try await store.runKernelTest(sample) }
                            catch is CancellationError { problem = "测试已停止。" }
                            catch { problem = error.localizedDescription }
                        }
                    }.buttonStyle(ActionStyle(primary:false)).disabled(testing || !KernelQA.available)
                } else {
                    Button("保存并检测") { save(inspect:true) }.buttonStyle(ActionStyle(primary:false))
                        .disabled(profile.name.trimmed.isEmpty || report.level == .missing || report.level == .incompatible)
                        .help("本次启动仅打开检测页，保留原来的启动首页")
                }
                Button("保存环境") { save(inspect:false) }.buttonStyle(ActionStyle())
                    .keyboardShortcut(.defaultAction).disabled(profile.name.trimmed.isEmpty || testing)
            }.padding(.horizontal,18).padding(.vertical,12)
        }.frame(width:610,height:630).background(Color.pane).tint(.sea)
            .interactiveDismissDisabled(testing)
            .onChange(of:profile) { _,_ in problem = nil }
            .sheet(isPresented:$importing) { ImportView(store:store) }
    }

    private func save(inspect:Bool) {
        do {
            profile.name = profile.name.trimmed
            profile.group = profile.group.trimmed
            profile.homepage = profile.homepage.trimmed
            profile.kernelSettings = profile.kernelSettings.normalized
            profile.browsingDevice = profile.browsingDevice.normalized
            profile.fingerprint.userAgent = profile.fingerprint.userAgent.trimmed
            profile.offlineExperiment.gpu = profile.offlineExperiment.gpu.trimmed
            profile.offlineExperiment.memory = profile.offlineExperiment.memory.trimmed
            try store.save(profile)
            let saved = profile
            dismiss()
            if inspect { Task { await store.start(saved,inspect:true) } }
        } catch { problem = error.localizedDescription }
    }

    private var parameters: some View {
        Form {
            if KernelFeed.browsers.contains(profile.browser) {
                BrowsingDeviceFields(settings:$profile.browsingDevice, blocked:profile.webGPUBlocked)
            }
            Section("语言与地区") {
                Picker("首选语言",selection:$profile.language) {
                    Text("跟随系统").tag("")
                    ForEach(Profile.languages,id:\.self) { code in
                        Text("\(Locale(identifier:"zh-Hans").localizedString(forIdentifier:code) ?? code) · \(code)").tag(code)
                    }
                }
                .disabled(profile.autoLanguage == true)
                Picker("时区",selection:$profile.timezone) {
                    Text("跟随系统").tag("")
                    ForEach(TimeZone.knownTimeZoneIdentifiers,id:\.self) { zone in Text(zone).tag(zone) }
                }
                .disabled(profile.autoTimezone == true)
                if profile.autoLanguage == true || profile.autoTimezone == true {
                    Text("已在「代理地区」启用自动匹配。灰色字段保留手动值。").font(.callout).foregroundStyle(Color.sea)
                }
            }
            Section("显示") {
                Picker("窗口大小",selection:$profile.size) {
                    Text("浏览器默认").tag("")
                    ForEach(Profile.sizes,id:\.self) { size in Text(size.replacingOccurrences(of:"x",with:" × ")).tag(size) }
                }
                Picker("设备像素比",selection:$profile.fingerprint.scale) {
                    Text("跟随显示器").tag("")
                    ForEach(Fingerprint.scales,id:\.self) { Text($0 + " ×").tag($0) }
                }
                Picker("网页颜色偏好",selection:$profile.fingerprint.theme) {
                    Text("跟随系统").tag(Fingerprint.Theme.system)
                    Text("浅色").tag(Fingerprint.Theme.light)
                    Text("深色").tag(Fingerprint.Theme.dark)
                }
            }
            if !profile.browser.isGecko {
                Section("浏览器标识 · User-Agent") {
                    TextField("浏览器标识",text:$profile.fingerprint.userAgent,prompt:Text("留空使用浏览器默认值"))
                        .labelsHidden().font(.system(size:12,design:.monospaced))
                        .autocorrectionDisabled()
                    Toggle("单独禁用 WebGL 2",isOn:Binding(get:{ profile.fingerprint.disableWebGL2 == true },
                                                    set:{ profile.fingerprint.disableWebGL2 = $0 }))
                        .disabled(profile.fingerprint.blocked.contains(.webgl))
                        .help("「隐私保护」中禁用全部 WebGL 时优先使用该设置")
                }
            } else {
                Text("Gecko 使用自身浏览器标识。内存接口、音频和图形设置请查看「隐私保护」。")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped).workspaceSwitch()
    }
}

private struct BrowsingDeviceFields: View {
    @Binding var settings: KernelSettings
    let blocked: Bool

    var body: some View {
        Section {
            TextField("GPU 型号",text:$settings.gpu,prompt:Text("留空使用内核默认值"))
            if !settings.gpu.trimmed.isEmpty {
                LabeledContent("WebGPU 匹配") {
                    Text(blocked ? "已禁用，仅 WebGL 使用该型号" : GPUIdentity(settings.gpu.trimmed).summary)
                        .foregroundStyle(.secondary).textSelection(.enabled)
                        .fixedSize(horizontal:false,vertical:true)
                }
            }
            TextField("内存容量（GiB）",text:$settings.memory,prompt:Text("0.25 至 1024，例如 12.5"))
            Picker("离线音频加噪",selection:$settings.noise) {
                ForEach(OfflineExperiment.Noise.allCases,id:\.self) { level in
                    Text(level == .off ? "关闭" : "\(level.rawValue) dBFS").tag(level)
                }
            }
        } header: {
            HStack {
                Label("日常浏览 · 虚拟设备",systemImage:"cpu")
                Spacer()
                Button("恢复内核默认值") { settings = KernelSettings() }
                    .buttonStyle(.link).disabled(settings == KernelSettings())
            }
        } footer: {
            Text("重启环境后对普通网页生效。WebGPU 按型号匹配厂商、架构与设备 ID。多种 ID 对应同一型号时使用固定参考值。安全上下文可读取内存。加噪会影响网页导出的离线音频，实时播放保持原样。")
                .fixedSize(horizontal:false,vertical:true)
        }
    }
}

// 仅拒绝定位不需要代理。只有用户明确选择出口定位时，才向内核提供查询结果。
private struct RegionPanel: View {
    @ObservedObject var store: Store
    @Binding var profile: Profile
    @State private var preview: ProxyRegion?
    @State private var failure: String?
    @State private var query: Task<Void,Never>?

    private func compareExit() {
        guard let id = profile.proxy, query == nil else { return }
        failure = nil
        preview = nil
        query = Task { @MainActor in
            // 仅显示本次选中节点的结果。网络查询可能晚于切换面板或关闭窗口才返回，
            // 取消后不能覆盖新一轮查询的状态，也不能自动把坐标写入 Profile。
            defer { if !Task.isCancelled { query = nil } }
            do {
                let region = try await store.previewExitRegion(id)
                if !Task.isCancelled && profile.proxy == id { preview = region }
            } catch {
                if !Task.isCancelled && profile.proxy == id { failure = error.localizedDescription }
            }
        }
    }

    private func clearPreview() {
        query?.cancel()
        query = nil
        preview = nil
        failure = nil
    }

    var body: some View {
        Form {
            Section("网页定位 · 仅此环境") {
                if KernelFeed.browsers.contains(profile.browser) || profile.useExitLocation == true {
                    Toggle("向已获定位授权的网站提供出口 IP 估算位置",isOn:Binding(
                        get:{profile.useExitLocation == true},set:{profile.useExitLocation = $0}))
                        .disabled(profile.useExitLocation != true && (profile.proxy == nil || profile.rejectLocationRequests))
                    Text("需要绑定代理。每次启动查询一次，取 0.1° 网格中心，报告精度 50 公里。实际偏差可能更大。网站仍须获得定位权限。")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                Toggle(profile.browser.isGecko ? "禁用网页定位" : profile.browser == .isletChromium ? "拒绝网站定位（包括已授权网站）" : "拒绝新的定位及其他权限弹窗",
                       isOn:$profile.rejectLocationRequests).disabled(profile.useExitLocation == true)
                Text(profile.browser.isGecko
                     ? "下次启动后网页将无法使用定位接口。关闭后仍由浏览器和系统决定是否授权。"
                     : profile.browser == .isletChromium
                     ? "仅拒绝定位，不改变相机、麦克风和已保存的网站授权。关闭并重启后恢复原权限。"
                     : "与「隐私保护」中的弹窗开关联动，也会拒绝新的相机和麦克风请求。已授权网站仍能定位，请在浏览器的网站设置中撤销授权。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            Section("出口 IP 估算对照") {
                HStack {
                    Button("查询一次并对照") { compareExit() }
                        .disabled(profile.proxy == nil || query != nil)
                    if query != nil { ProgressView().controlSize(.small) }
                    Spacer()
                    if preview != nil { Button("清除结果") { clearPreview() }.buttonStyle(.link) }
                }
                Text("点击后通过所选代理访问 ipwho.is，服务方可见出口 IP。单次结果离开本页即清除。可选择把粗略中心用于启动检查，不改变网页定位。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                if let failure { Text(failure).foregroundStyle(.red) }
                if let preview {
                    LabeledContent("出口地区 · 估算纬度、经度",value:preview.country + " · " + (preview.coordinates ?? "未知"))
                    LabeledContent("出口时区 / 环境时区",value:preview.timezone + " / " +
                        (profile.autoTimezone == true ? "启动时匹配" : profile.timezone.isEmpty ? "跟随系统" : profile.timezone))
                    LabeledContent("推断语言 / 环境语言",value:preview.language + " / " +
                        (profile.autoLanguage == true ? "启动时匹配" : profile.language.isEmpty ? "跟随系统" : profile.language))
                }
            }
            Section("启动前核对出口范围") {
                if let area = profile.exitArea {
                    LabeledContent("出口中心（约）",value:area.description)
                    Picker("允许半径",selection:Binding(get:{ profile.exitArea?.radius ?? 100 },
                                                     set:{ profile.exitArea?.radius = $0 })) {
                        ForEach(ExitArea.distances,id:\.self) { km in Text("\(km) 公里").tag(km) }
                    }
                    Button("取消范围限制") { profile.exitArea = nil }
                }
                if let area = preview?.area {
                    Button(profile.exitArea == nil ? "将本次出口设为启动范围" : "改用本次查询的出口中心") {
                        var updated = area
                        updated.radius = profile.exitArea?.radius ?? 100
                        profile.exitArea = updated
                    }
                } else if profile.exitArea == nil {
                    Text("先查询一次出口，再选择是否限制启动范围。").foregroundStyle(.secondary)
                }
                Text("仅在设置范围后保存粗略中心。每次启动前检查出口，超出范围或查询失败将停止启动。IP 估算可能有偏差，不能代替设备定位。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            Section("启动时通过代理查询出口地区") {
                Toggle("根据出口时区自动设置时区",isOn:Binding(
                    get:{profile.autoTimezone == true},set:{profile.autoTimezone = $0}))
                    .disabled(profile.proxy == nil && profile.autoTimezone != true)
                Toggle("根据出口国家或地区推断首选语言",isOn:Binding(
                    get:{profile.autoLanguage == true},set:{profile.autoLanguage = $0}))
                    .disabled(profile.proxy == nil && profile.autoLanguage != true)
                Toggle("显示出口 IP 的估算坐标（仅在管理器中）",isOn:Binding(
                    get:{profile.showCoordinates == true},set:{profile.showCoordinates = $0}))
                    .disabled(profile.proxy == nil && profile.showCoordinates != true)
                if profile.proxy == nil {
                    Label("查询出口地区前，请在「基本信息」中选择节点。",systemImage:"info.circle")
                        .foregroundStyle(.orange)
                }
            }
            Section("数据与启动行为") {
                Label("启用启动范围或任一自动查询选项后，启动或检测时将通过当前节点访问 ipwho.is。Islet 不保存出口 IP。",systemImage:"network")
                Label("仅对本次启动生效，保留手动值。多语言地区可能推断不准，可只匹配时区。",systemImage:"globe")
                Label("启动时查询一次，运行中不会跟随动态 IP 变化。查询失败会停止启动，不会改为直连。",systemImage:"exclamationmark.shield")
            }.foregroundStyle(Color.secondaryInk).lineSpacing(3).fixedSize(horizontal:false,vertical:true)
        }.formStyle(.grouped).workspaceSwitch()
            .onChange(of:profile.proxy) { _,_ in clearPreview() }
            .onDisappear { clearPreview() }
    }
}

private struct KernelPanel: View {
    @Binding var settings: KernelSettings
    let result: KernelReadings?
    let testing: Bool

    var body: some View {
        Form {
            Section {
                HStack {
                    Label("Gecko 本机内核测试",systemImage:"cpu").font(.headline)
                    Spacer()
                    Button("恢复默认") { settings = KernelSettings() }
                        .disabled(testing || settings == KernelSettings())
                }
                Text("参数随当前环境单独保存。测试只打开专用本地文件，不使用环境代理、首页或浏览数据。日常浏览请在「指纹参数」中设置。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            Section {
                TextField("GPU 型号",text:$settings.gpu,prompt:Text("留空使用默认值"))
                TextField("内存容量（GiB）",text:$settings.memory,prompt:Text("0.25 至 1024，留空关闭"))
                Picker("离线音频噪声",selection:$settings.noise) {
                    ForEach(OfflineExperiment.Noise.allCases,id:\.self) { level in
                        Text(level == .off ? "关闭" : "\(level.rawValue) dBFS").tag(level)
                    }
                }
            }.disabled(testing)
            Section {
                if testing {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("正在启动 QA 内核并检查主页面与子框架…")
                    }
                } else if let result {
                    Label("三项读数和子框架隔离均通过",systemImage:"checkmark.circle.fill")
                        .foregroundStyle(Color.sea)
                    LabeledContent("WebGL 1 / 2",value:result.gpuText)
                    LabeledContent("设备内存",value:result.memoryText)
                    LabeledContent("噪声电平（左 / 右）",value:result.noiseText)
                } else if KernelQA.available {
                    Label("QA 内核已就绪",systemImage:"checkmark.circle").foregroundStyle(Color.sea)
                    Text("可先试运行再保存。GPU 名称带 Islet QA 标记，音频测试不播放声音。")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("缺少 QA 内核。请重新安装双内核版，使用 ZIP 时需保留同级的 Gecko-QA 文件夹。")
                        .foregroundStyle(.orange)
                }
            }
        }.formStyle(.grouped)
    }
}

private struct ExperimentPanel: View {
    @Binding var settings: OfflineExperiment
    let blocked: Bool
    var body: some View {
        Form {
            Section {
                Label("仅用于本地检测页",systemImage:"desktopcomputer").font(.headline)
                Text("「保存并检测」会在实测结果上方展示实验数据。GPU 和内存是样例标签，不改变硬件性能或网站读取的值。")
                    .fixedSize(horizontal:false,vertical:true).foregroundStyle(.secondary)
            }
            Section("模拟设备") {
                TextField("GPU 型号",text:$settings.gpu,prompt:Text("例如 Apple M2 Pro"))
                TextField("内存容量（GiB）",text:$settings.memory,prompt:Text("0.25 至 1024"))
                Text("两项可单独填写，留空即不显示该项。").font(.callout).foregroundStyle(.secondary)
            }
            Section("离线音频对比") {
                Picker("白噪声均方根电平",selection:$settings.noise) {
                    ForEach(OfflineExperiment.Noise.allCases,id:\.self) { level in
                        Text(level == .off ? "关闭" : "\(level.rawValue) dBFS").tag(level)
                    }
                }
                Text(blocked ? "当前已禁用 Web Audio，实验不会运行。可在「隐私保护」中调整。"
                    : "用 1 秒测试音对比加噪前后的波形和信噪比。不播放、不录音，不处理其他页面的音频。")
                    .font(.callout).foregroundStyle(blocked ? Color.orange : Color.secondary)
                    .fixedSize(horizontal:false,vertical:true)
            }
            Button("清空实验设置") { settings = OfflineExperiment() }
                .disabled(settings == OfflineExperiment())
        }.formStyle(.grouped)
    }
}

private struct FirefoxPanel: View {
    @Binding var settings: FirefoxPrivacy
    let proxied: Bool
    let custom: Bool
    let device: KernelSettings
    // 保留旧配置中的 nil，只有用户操作时才写入新字段。
    private func flag(_ property: WritableKeyPath<FirefoxPrivacy,Bool?>) -> Binding<Bool> {
        Binding(get:{ settings[keyPath:property] == true },set:{ settings[keyPath:property] = $0 })
    }
    var body: some View {
        Form {
            Section {
                HStack {
                    Label("Gecko 原生指纹保护",systemImage:"shield.lefthalf.filled").font(.headline)
                    Spacer()
                    if custom {
                        Button("硬件保护") {
                            // 保留 WebGL 绘制与实时音频。用户更严格的禁用选择不应被预设放宽。
                            settings.blockGPU = true
                            settings.blockOffline = true
                        }.help("关闭 WebGPU 和离线音频。Gecko 默认限制 WebGL 调试信息且不提供内存读数。")
                    }
                    Button("基础") { settings = FirefoxPrivacy() }
                    Button("严格") { settings = .strict }
                }
                Toggle("Canvas 限制交互前和第三方读取",isOn:$settings.guardCanvas)
                Toggle("禁用实时和离线 AudioContext",isOn:$settings.blockAudio)
                if custom {
                    Toggle("单独禁用离线音频，保留实时播放",isOn:flag(\.blockOffline))
                        .disabled(settings.blockAudio)
                }
                Picker("实时音频默认采样率",selection:$settings.effectiveRate) {
                    Text("44.1 kHz").tag(FirefoxPrivacy.SampleRate.standard)
                    Text("48 kHz").tag(FirefoxPrivacy.SampleRate.video)
                }.disabled(settings.blockAudio)
                Picker("WebGL",selection:$settings.graphics) {
                    Text(device.gpu.isEmpty ? "保留渲染，关闭调试信息" : "保留渲染，使用虚拟型号").tag(FirefoxPrivacy.Graphics.limited)
                    Text("禁用 WebGL 及 WebGL 2").tag(FirefoxPrivacy.Graphics.disabled)
                }
                Picker("CPU 并发报告上限",selection:$settings.cpu) {
                    Text("浏览器分档（最多 8）").tag(FirefoxPrivacy.CPU.tiered)
                    Text("最多 4").tag(FirefoxPrivacy.CPU.four)
                    Text("最多 2").tag(FirefoxPrivacy.CPU.two)
                }
                LabeledContent("设备内存",value:device.memory.isEmpty
                    ? (custom ? "默认不提供，可在指纹参数设置" : "Firefox 不提供 deviceMemory")
                    : device.memory + " GiB")
                Toggle("关闭游戏手柄接口",isOn:flag(\.blockGamepads))
                Toggle("关闭媒体元素的音频输出选择",isOn:flag(\.blockAudioOutput))
            }
            Section {
                // 两行展示关联限制，保持「严格」下 WebRTC 联动原因可见。
                VStack(alignment:.leading,spacing:12) {
                    HStack(spacing:14) {
                        Toggle("禁用 WebGPU",isOn:flag(\.blockGPU))
                        Toggle("禁用网页定位",isOn:flag(\.blockLocation))
                        Toggle("禁用网页通知",isOn:$settings.blockNotifications)
                    }
                    HStack(spacing:14) {
                        Toggle("禁用媒体设备及屏幕共享",isOn:flag(\.blockMedia))
                        Toggle("禁用 WebRTC",isOn:Binding(get:{ settings.rtcDisabled(proxied:proxied) },
                                                          set:{ settings.blockRTC = $0 }))
                            .disabled(proxied || settings.mediaDisabled)
                    }
                }.padding(.vertical,3)
                Text("绑定代理或禁用媒体设备时会同时禁用 WebRTC。严格模式可能影响图片导出、音频和地图。CPU 上限只影响网页报告值。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
        }.formStyle(.grouped).workspaceSwitch()
    }
}

private struct ProtectionPanel: View {
    @Binding var fingerprint: Fingerprint
    let proxied: Bool

    let custom:Bool
    private var total:Int {
        let count = fingerprint.blocked.union(proxied ? [.rtc] : []).count
        let extra = [fingerprint.blockDebugRenderer,fingerprint.blockDeviceMemory,fingerprint.blockOfflineAudio,
                     fingerprint.blockLocation,fingerprint.blockWebGPU]
        return count + (custom ? extra.filter { $0 == true }.count : 0)
    }
    private func flag(_ key:WritableKeyPath<Fingerprint,Bool?>) -> Binding<Bool> {
        Binding(get:{ fingerprint[keyPath:key] == true },set:{ fingerprint[keyPath:key] = $0 })
    }
    private func tile(_ key:Protection, _ label:String, _ description:String) -> some View {
        let fixed = proxied && key == .rtc
        // 代理强制的网络策略只影响当前显示，切换回系统网络时保留用户原来的选择。
        let enabled = Binding(get:{ fixed || fingerprint.blocked.contains(key) },set:{ value in
            if value { fingerprint.blocked.insert(key) } else { fingerprint.blocked.remove(key) }
        })
        return VStack(alignment:.leading,spacing:6) {
            HStack {
                Text(label).font(.system(size:13,weight:.medium))
                Spacer()
                if fixed { Image(systemName:"lock.fill").foregroundStyle(Color.secondaryInk).accessibilityLabel("已锁定") }
                Toggle(label,isOn:enabled).labelsHidden().workspaceSwitch().disabled(fixed)
            }
            Text(description).font(.system(size:11)).foregroundStyle(Color.secondaryInk).lineLimit(2)
        }.padding(.horizontal,13).frame(height:64)
            .background(Color.sea.opacity(enabled.wrappedValue ? 0.055 : 0),in:RoundedRectangle(cornerRadius:14))
            .background(Color.surface,in:RoundedRectangle(cornerRadius:14))
            .overlay(RoundedRectangle(cornerRadius:14).strokeBorder(enabled.wrappedValue ? Color.sea.opacity(0.44) : Color.hairline).allowsHitTesting(false))
            .animation(.easeOut(duration:0.16),value:enabled.wrappedValue)
    }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text("已开启 \(total) 项保护").font(.headline)
                Spacer()
                Button("默认") {
                    fingerprint.blocked = []
                    if custom {
                        fingerprint.blockDeviceMemory = nil
                        fingerprint.blockDebugRenderer = nil
                        fingerprint.blockLocation = nil
                        fingerprint.blockWebGPU = nil
                        fingerprint.blockOfflineAudio = nil
                    }
                }
                if custom {
                    Button("硬件保护") {
                        fingerprint.blockDebugRenderer = true
                        fingerprint.blockDeviceMemory = true
                        fingerprint.blockWebGPU = true
                        fingerprint.blockOfflineAudio = true
                    }.help("限制网页和请求头中的硬件信息，保留 WebGL 绘制和实时音频")
                }
                Button("基础保护") {
                    fingerprint.blocked = Protection.basic
                    if custom {
                        fingerprint.blockDebugRenderer = true
                        fingerprint.blockDeviceMemory = true
                        fingerprint.blockLocation = nil
                        fingerprint.blockWebGPU = nil
                        fingerprint.blockOfflineAudio = nil
                    }
                }
                Button("全部开启") {
                    fingerprint.blocked = Protection.strict
                    if custom {
                        fingerprint.blockDeviceMemory = true
                        fingerprint.blockDebugRenderer = true
                        fingerprint.blockLocation = true
                        fingerprint.blockWebGPU = true
                        fingerprint.blockOfflineAudio = true
                    }
                }
            }
            if custom {
                VStack(alignment:.leading,spacing:8) {
                    HStack {
                        Text("禁用").foregroundStyle(.secondary)
                        Toggle("WebGL 调试信息",isOn:flag(\.blockDebugRenderer))
                        Toggle("WebGPU 适配器",isOn:flag(\.blockWebGPU))
                        Toggle("离线音频",isOn:flag(\.blockOfflineAudio))
                    }
                    HStack {
                        Toggle("设备内存（网页及请求头）",isOn:flag(\.blockDeviceMemory))
                        Toggle("网页定位（含已授权网站）",isOn:flag(\.blockLocation))
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
            // 预设按钮固定在顶部，保护项在小屏幕内独立滚动，保留下方保存操作。
            ScrollView {
              Grid(horizontalSpacing:10,verticalSpacing:8) {
                GridRow {
                    tile(.canvas,"阻止 Canvas 读取","保留绘图，可能影响图片导出或编辑")
                    tile(.webgl,"禁用 WebGL","可能影响三维渲染与地图")
                }
                GridRow {
                    tile(.fonts,"限制本地字体访问","关闭字体枚举接口，仍可渲染文字")
                    tile(.pressure,"关闭 CPU 压力监测","限制网页读取处理器负载状态")
                }
                GridRow {
                    tile(.peripherals,"限制外设访问","关闭蓝牙、USB、HID 和串口接口")
                    tile(.xr,"关闭 WebXR","限制网页访问虚拟现实设备")
                }
                GridRow {
                    tile(.capture,"限制屏幕捕获","关闭网页共享屏幕接口")
                    tile(.notifications,"关闭网页通知","限制网站使用通知接口")
                }
                GridRow {
                    tile(.prompts,"拒绝新的定位及其他权限弹窗","含相机和麦克风，保留已有授权")
                    tile(.rtc,"限制 WebRTC 非代理 UDP",proxied ? "已绑定代理，此项强制开启" : "可能影响浏览器语音和视频通话")
                }
                GridRow {
                    tile(.casting,"关闭投屏与演示入口","限制远程播放和外部演示设备发现")
                    tile(.audioOutput,"限制媒体元素输出选择","关闭音视频元素切换扬声器的接口")
                }
                GridRow {
                    tile(.eyeDropper,"关闭屏幕取色器","限制网页调用系统取色工具")
                    tile(.sharing,"关闭系统分享入口","限制网页调用系统分享面板")
                }
              }.padding(.trailing,6)
            }
            Text("开关在下次启动时生效。若网站功能受影响，可逐项关闭保护。检测页只核对无需请求权限或联网就能验证的项目。")
                .foregroundStyle(Color.secondaryInk).font(.callout).fixedSize(horizontal:false,vertical:true)
        }.padding(.horizontal,22).padding(.top,6).workspaceSwitch()
    }
}

struct ImportView: View {
    @ObservedObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var mode = 0
    @State private var source = ""
    @State private var address = ""
    @State private var preview: Preview?
    @State private var selected = Set<UUID>()
    @State private var showFile = false
    @State private var problem: String?
    @State private var task: Task<Void,Never>?
    private var busy: Bool { task != nil }

    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            HStack {
                Text(preview == nil ? "导入代理" : "确认节点").font(.title2.bold())
                Spacer()
                if busy { ProgressView().controlSize(.small) }
            }
            if let preview { results(preview) } else { sources.disabled(busy) }
            if let problem { Text(problem).foregroundStyle(.red).lineLimit(3) }
            Divider()
            HStack {
                if preview != nil {
                    Button("返回修改") { preview = nil; problem = nil; selected.removeAll() }
                }
                Spacer()
                Button("取消") { task?.cancel(); dismiss() }.buttonStyle(ActionStyle(primary:false)).keyboardShortcut(.cancelAction)
                if let preview {
                    Button("导入 \(selected.count) 个节点") {
                        do {
                            try store.add(preview.nodes.filter { selected.contains($0.id) })
                            dismiss()
                        } catch { problem = error.localizedDescription }
                    }.buttonStyle(ActionStyle()).disabled(selected.isEmpty).keyboardShortcut(.defaultAction)
                } else {
                    Button("解析预览") { parse() }.buttonStyle(ActionStyle())
                        .disabled(busy || (mode == 0 ? source : address).trimmed.isEmpty)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }.padding(24).frame(width:630,height:506).background(Color.pane).tint(.sea)
            .onDisappear { task?.cancel() }
            .fileImporter(isPresented:$showFile,allowedContentTypes:[.yaml,.plainText,.json,.data]) { result in
                do {
                    let url = try result.get()
                    let data = try Subscription.file(url)
                    guard let value = String(data:data,encoding:.utf8) else { throw Problem("文件应为 UTF-8 文本。") }
                    source = value; problem = nil
                } catch { problem = error.localizedDescription }
            }
    }
    private var sources: some View {
        VStack(alignment:.leading,spacing:13) {
            LensPicker(label:"导入方式",value:$mode,items:[(0,"粘贴文本 / 文件"),(1,"HTTPS 订阅")])
            if mode == 0 {
                HStack {
                    Text("Clash YAML、SS 链接或 Base64 内容").foregroundStyle(Color.secondaryInk)
                    Spacer()
                    Button("选择文件…") { showFile = true }
                }
                TextEditor(text:$source).font(.system(size:12,design:.monospaced))
                    .scrollContentBackground(.hidden).padding(10)
                    .background(Color.surface,in:RoundedRectangle(cornerRadius:9))
                    .overlay(RoundedRectangle(cornerRadius:9).stroke(Color.hairline))
            } else {
                Text("订阅地址").fontWeight(.medium).padding(.top,8)
                SecureField("https://…",text:$address).textFieldStyle(.roundedBorder)
                Text("使用系统网络获取一次，不保存链接，不跟随重定向。").foregroundStyle(Color.secondaryInk)
                Spacer()
            }
            Text("只导入 proxies 中的内联节点。不会执行原有规则、脚本、策略组或远程 provider。")
                .font(.callout).foregroundStyle(Color.secondaryInk)
        }
    }
    private func parse() {
        problem = nil
        let useURL = mode == 1, text = useURL ? address : source
        task = Task {
            defer { task = nil }
            do {
                let bytes = useURL ? try await Subscription.fetch(text) : Data(text.utf8)
                let output = try await Task.detached { try Preview(bytes) }.value
                try Task.checkCancellation()
                selected = Set(output.nodes.filter { !$0.insecure }.map(\.id))
                preview = output
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }
    private func results(_ preview: Preview) -> some View {
        VStack(alignment:.leading,spacing:11) {
            HStack {
                Text("可导入 \(preview.nodes.count) 个  ·  提示 \(preview.issues.count) 条").fontWeight(.medium)
                Spacer()
                Button("全选") { selected = Set(preview.nodes.map(\.id)) }
                Button("清空") { selected.removeAll() }
            }
            if !preview.issues.isEmpty {
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:5) {
                        ForEach(preview.issues.indices,id:\.self) { i in Text(preview.issues[i]) }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }.frame(maxHeight:77).foregroundStyle(.orange)
            }
            ScrollView {
                LazyVStack(spacing:0) {
                    ForEach(preview.nodes) { n in
                        Toggle(isOn:Binding(get:{ selected.contains(n.id) },set:{ on in
                            if on { selected.insert(n.id) } else { selected.remove(n.id) }
                        })) {
                            HStack {
                                Text(n.name).lineLimit(1)
                                if n.insecure { Text("跳过证书校验").font(.caption).foregroundStyle(.orange) }
                                Spacer()
                                Text(n.kind.uppercased()).foregroundStyle(Color.sea)
                                Text("\(n.server):\(String(n.port))").lineLimit(1).frame(width:185,alignment:.trailing)
                            }
                        }.toggleStyle(.checkbox).padding(10)
                        Divider()
                    }
                }
            }.background(Color.surface,in:RoundedRectangle(cornerRadius:8))
            Text("相同配置自动去重，不替换已绑定节点。解析通过不代表代理可连接。")
                .font(.callout).foregroundStyle(Color.secondaryInk)
        }
    }
}
