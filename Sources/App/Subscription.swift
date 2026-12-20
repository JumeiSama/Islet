import Foundation

enum Subscription {
    static let limit = 4 * 1024 * 1024
    static func file(_ url: URL) throws -> Data {
        let file = try FileHandle(forReadingFrom:url)
        defer { try? file.close() }
        let bytes = try file.read(upToCount:limit + 1) ?? Data()
        guard !bytes.isEmpty, bytes.count <= limit else { throw Problem("文件为空或超过 4 MiB。") }
        return bytes
    }
    static func validate(_ text: String) throws -> URL {
        guard let url = URL(string:text.trimmed), url.scheme?.lowercased() == "https",
              url.host?.isEmpty == false, url.user == nil, url.password == nil else {
            throw Problem("请使用 HTTPS 订阅地址，或从本地文件导入。")
        }
        return url
    }
    static func fetch(_ text: String) async throws -> Data {
        let url = try validate(text)
        // URL 常常包含令牌。使用临时会话，不持久化 URL、响应缓存、认证或 Cookie；
        // 不跟随跳转，以免跨域转交令牌。请直接粘贴最终的 HTTPS 地址。
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 45
        let session = URLSession(configuration:config, delegate:NoRedirect(), delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url:url)
        request.setValue("clash.meta/1.19.35 Islet/0.6", forHTTPHeaderField:"User-Agent")
        do {
            let (stream, response) = try await session.bytes(for:request)
            guard let http = response as? HTTPURLResponse else { throw Problem("响应格式错误。") }
            guard http.statusCode == 200 else {
                throw Problem("订阅返回 HTTP \(http.statusCode)，请检查订阅或使用最终地址。")
            }
            guard http.expectedContentLength <= limit else { throw Problem("订阅超过 4 MiB。") }
            var data = Data()
            for try await byte in stream {
                guard data.count < limit else { throw Problem("订阅超过 4 MiB。") }
                data.append(byte)
            }
            return data
        } catch let error as Problem { throw error }
        catch { throw Problem("订阅请求失败，请检查 HTTPS 地址和网络。") }
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
