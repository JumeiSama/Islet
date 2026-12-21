import Foundation

// 仅在用户选择“设为启动范围”时保存约 0.1 度精度的出口中心。使用整数存储，
// 防止经 JSON 往返后浮点比较误判。它不是用户设备的精确位置。
struct ExitArea: Codable, Equatable {
    let lat10: Int
    let lon10: Int
    var radius: Int = 100
    static let distances = [50,100,300,500]
    var valid: Bool {
        (-900...900).contains(lat10) && (-1800...1800).contains(lon10) && Self.distances.contains(radius)
    }
    var description: String {
        String(format:"%.1f°, %.1f°",locale:Locale(identifier:"en_US_POSIX"),Double(lat10)/10,Double(lon10)/10)
    }
    // 球面距离自然处理国际日期变更线。接近对跖点时约束舍入误差，避免 asin 返回 NaN。
    func contains(_ other: ExitArea?) -> Bool {
        guard valid, let other, other.valid else { return false }
        let scale = Double.pi / 1800
        let dLat = Double(other.lat10-lat10)*scale
        let dLon = Double(other.lon10-lon10)*scale
        let lat = sin(dLat/2), lon = sin(dLon/2)
        let a = lat*lat + cos(Double(lat10)*scale)*cos(Double(other.lat10)*scale)*lon*lon
        return 12742 * asin(sqrt(min(1,max(0,a)))) <= Double(radius)
    }
}

// 调用方只在用户开启自动匹配、当前环境的 Mihomo 就绪后调用 fetch。
// 结果只供本次启动使用，不持有原始响应，也不读写环境配置。
struct ProxyRegion {
    let country: String
    let timezone: String
    let language: String
    // 显示值与启动值分离。内核只接收整数形式的 0.1 度网格中心。
    var coordinates: String? = nil
    var area: ExitArea?

    #if ISLET_TESTS
    static let target = "http://islet.invalid/region"
    private static let allowedProtocol = "=http"
    #else
    // https://ipwhois.io/documentation 支持按字段筛选，省略地址即查询请求出口。
    // 只取成功标记、国家代码和时区标识，按需追加坐标。
    static let target = "https://ipwho.is/?fields=success,country_code,timezone.id"
    private static let allowedProtocol = "=https"
    #endif

    // 每个 ISO 3166-1 两字母代码只选一个 BCP 47 默认值，按地区代码排序。
    // 多语言地区只能推断，固定本机 Locale 对 und-地区 补全的结果，避免系统升级或
    // 用户更改语言后，同一地区的启动参数和校验结果发生变化。未知代码不猜测。
    private static let languages = [
        "ca-AD", "ar-AE", "fa-AF", "en-AG", "en-AI", "sq-AL", "hy-AM", "pt-AO", "en-AQ",
        "es-AR", "sm-AS", "de-AT", "en-AU", "nl-AW", "sv-AX", "az-AZ", "bs-BA", "en-BB",
        "bn-BD", "nl-BE", "fr-BF", "bg-BG", "ar-BH", "rn-BI", "fr-BJ", "fr-BL", "en-BM",
        "ms-BN", "es-BO", "pap-BQ", "pt-BR", "en-BS", "dz-BT", "no-BV", "en-BW", "ru-BY",
        "en-BZ", "en-CA", "ms-CC", "fr-CD", "sg-CF", "fr-CG", "de-CH", "fr-CI", "en-CK",
        "es-CL", "fr-CM", "zh-CN", "es-CO", "es-CR", "es-CU", "pt-CV", "pap-CW", "en-CX",
        "el-CY", "cs-CZ", "de-DE", "fr-DJ", "da-DK", "en-DM", "es-DO", "ar-DZ", "es-EC",
        "et-EE", "ar-EG", "ar-EH", "ti-ER", "es-ES", "am-ET", "fi-FI", "en-FJ", "en-FK",
        "en-FM", "fo-FO", "fr-FR", "fr-GA", "en-GB", "en-GD", "ka-GE", "fr-GF", "en-GG",
        "ak-GH", "en-GI", "kl-GL", "en-GM", "fr-GN", "fr-GP", "es-GQ", "el-GR", "en-GS",
        "es-GT", "en-GU", "pt-GW", "en-GY", "zh-HK", "en-HM", "es-HN", "hr-HR", "ht-HT",
        "hu-HU", "id-ID", "en-IE", "he-IL", "en-IM", "hi-IN", "en-IO", "ar-IQ", "fa-IR",
        "is-IS", "it-IT", "en-JE", "en-JM", "ar-JO", "ja-JP", "sw-KE", "ky-KG", "km-KH",
        "en-KI", "ar-KM", "en-KN", "ko-KP", "ko-KR", "ar-KW", "en-KY", "ru-KZ", "lo-LA",
        "ar-LB", "en-LC", "de-LI", "si-LK", "en-LR", "st-LS", "lt-LT", "fr-LU", "lv-LV",
        "ar-LY", "ar-MA", "fr-MC", "ro-MD", "sr-ME", "fr-MF", "mg-MG", "en-MH", "mk-MK",
        "bm-ML", "my-MM", "mn-MN", "zh-MO", "en-MP", "fr-MQ", "ar-MR", "en-MS", "mt-MT",
        "fr-MU", "dv-MV", "en-MW", "es-MX", "ms-MY", "pt-MZ", "af-NA", "fr-NC", "ha-NE",
        "en-NF", "en-NG", "es-NI", "nl-NL", "nb-NO", "ne-NP", "en-NR", "en-NU", "en-NZ",
        "ar-OM", "es-PA", "es-PE", "fr-PF", "tpi-PG", "fil-PH", "ur-PK", "pl-PL", "fr-PM",
        "en-PN", "es-PR", "ar-PS", "pt-PT", "pau-PW", "gn-PY", "ar-QA", "fr-RE", "ro-RO",
        "sr-RS", "ru-RU", "rw-RW", "ar-SA", "en-SB", "fr-SC", "ar-SD", "sv-SE", "en-SG",
        "en-SH", "sl-SI", "nb-SJ", "sk-SK", "en-SL", "it-SM", "wo-SN", "so-SO", "nl-SR",
        "ar-SS", "pt-ST", "es-SV", "en-SX", "ar-SY", "en-SZ", "en-TC", "ar-TD", "fr-TF",
        "fr-TG", "th-TH", "tg-TJ", "tkl-TK", "pt-TL", "tk-TM", "ar-TN", "to-TO", "tr-TR",
        "en-TT", "tvl-TV", "zh-TW", "sw-TZ", "uk-UA", "sw-UG", "en-UM", "en-US", "es-UY",
        "uz-UZ", "it-VA", "en-VC", "es-VE", "en-VG", "en-VI", "vi-VN", "bi-VU", "fr-WF",
        "sm-WS", "ar-YE", "fr-YT", "en-ZA", "en-ZM", "sn-ZW"
    ]
    private static let byCountry = Dictionary(uniqueKeysWithValues: languages.map { (String($0.suffix(2)), $0) })

    static func isSupportedLanguage(_ text: String) -> Bool {
        // Swift 字符串判等会考虑 Unicode 规范等价，先限定 ASCII，拒绝形似合法标签的非 ASCII 输入。
        // 空字符串沿用 Profile 的“系统语言”分支，不属于可推断的语言。
        text.utf8.allSatisfy { $0 < 128 } && languages.contains(text)
    }

    private static let bodyLimit = 4096
    private static let statusLength = 3

    static func arguments(port: Int32, coordinates:Bool = false) throws -> [String] {
        guard (1...65535).contains(port) else { throw Problem("地区查询需要有效的本机代理端口。") }
        // -q 必须放在首位才能禁用 curlrc。清空绕过列表并指定唯一的本机 HTTP 代理，
        // 目标域名交给代理处理。拒绝跳转，代理不可用时不重试、不改为直连。
        #if ISLET_TESTS
        let endpoint = target + (coordinates ? "?coordinates=1" : "")
        #else
        let endpoint = target + (coordinates ? ",latitude,longitude" : "")
        #endif
        return ["-q", "--silent", "--proto", allowedProtocol, "--no-location", "--max-redirs", "0",
                "--noproxy", "", "--proxy", "http://127.0.0.1:\(port)",
                "--connect-timeout", "6", "--max-time", "10", "--max-filesize", "\(bodyLimit)",
                "--write-out", "%{http_code}", endpoint]
    }

    static func fetch(port: Int32, coordinates:Bool = false) async throws -> ProxyRegion {
        let args = try arguments(port: port,coordinates:coordinates)
        // 与 ProxyCheck 一样，把阻塞式管道读取和进程回收移出主线程。
        return try await Task.detached {
            let client = Process(), pipe = Pipe()
            client.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            client.arguments = args
            client.environment = [:]
            client.standardInput = FileHandle.nullDevice
            client.standardOutput = pipe
            client.standardError = FileHandle.nullDevice
            let output: Data
            do {
                try client.run()
                defer {
                    // 超限或读取失败时先关闭读端，避免 curl 等待写入已满的管道。
                    try? pipe.fileHandleForReading.close()
                    client.waitUntilExit()
                }
                output = try readOutput(pipe.fileHandleForReading)
            } catch let problem as Problem {
                throw problem
            } catch {
                // 系统错误可能包含路径、进程信息等，不向调用方传递底层错误。
                throw Problem("无法运行地区查询或读取结果。")
            }
            guard client.terminationReason == .exit, client.terminationStatus == 0 else {
                throw Problem("通过代理查询地区失败，请检查节点连接或稍后重试。")
            }
            return try parse(output,coordinates:coordinates)
        }.value
    }

    private static func readOutput(_ reader: FileHandle) throws -> Data {
        // 旧版 curl 对没有 Content-Length 的响应可能无法事先限长。
        // 边读边限长，最多多读一个字节区分恰好达到上限和被截断的内容。
        let limit = bodyLimit + statusLength
        var output = Data()
        while let chunk = try reader.read(upToCount: limit + 1 - output.count), !chunk.isEmpty {
            output.append(chunk)
            guard output.count <= limit else { throw Problem("地区查询响应过大。") }
        }
        return output
    }

    private struct Response: Decodable {
        struct Zone: Decodable { let id: String }
        let success: Bool
        let country_code: String
        let timezone: Zone
    }

    static func parse(_ output: Data, coordinates:Bool = false) throws -> ProxyRegion {
        // curl 在正文末尾追加三位状态码，按字节分离，正文中的换行或数字不会改变边界。
        // HTTP 200 也可能是业务错误。仅解码所需字段，不回显服务端 message 和解码异常。
        guard output.count <= bodyLimit + statusLength, output.suffix(statusLength).elementsEqual("200".utf8),
              let response = try? JSONDecoder().decode(Response.self, from: output.dropLast(statusLength)),
              response.success, response.country_code.utf8.count == 2,
              let language = byCountry[response.country_code] else {
            throw Problem("未能获取有效的代理地区，请检查节点或稍后重试。")
        }
        // TZ 接受路径、缩写等多种形式。只允许 UTC 或系统认识的分区名称，
        // 不接受绝对路径、点号、控制字符或自行拼出的偏移量。保留原名以沿用夏令时规则。
        let zone = response.timezone.id
        let format = #"\A(?:UTC|[A-Za-z_]+(?:/[A-Za-z0-9_+-]+)+)\z"#
        guard zone.range(of: format, options: .regularExpression) != nil, TimeZone(identifier: zone) != nil else {
            throw Problem("代理地区未提供有效的时区。")
        }
        var result = ProxyRegion(country:response.country_code,timezone:zone,language:language)
        if coordinates {
            // 仅当用户主动勾选时才依赖该字段。零点与负坐标合法，不能用空值替代。
            struct Point: Decodable { let latitude, longitude: Double }
            guard let point = try? JSONDecoder().decode(Point.self,from:output.dropLast(statusLength)),
                  (-90...90).contains(point.latitude), (-180...180).contains(point.longitude)
            else { throw Problem("地区服务没有返回有效的经纬度，请稍后重试或取消显示坐标。") }
            result.area = ExitArea(lat10:Int((point.latitude * 10).rounded()),lon10:Int((point.longitude * 10).rounded()))
            result.coordinates = String(format:"%.2f°, %.2f°",locale:Locale(identifier:"en_US_POSIX"),
                                        point.latitude,point.longitude)
        }
        return result
    }
}

extension Profile {
    // 匹配只作用于本次启动的值副本；切换节点、取消勾选或查询失败不会覆盖手动设置。
    func resolved(using region: ProxyRegion) -> Profile {
        var copy = self
        if autoLanguage == true { copy.language = region.language }
        if autoTimezone == true { copy.timezone = region.timezone }
        copy.autoLanguage = nil
        copy.autoTimezone = nil
        copy.showCoordinates = nil
        copy.useExitLocation = nil
        copy.exitArea = nil
        return copy
    }
}
