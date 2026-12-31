import Foundation

/// 新服务器源共用的 JSON 取值小工具（飞牛 / Songloft / Audiobookshelf）。
enum ServerJSON {
    static func int64(_ value: Any?) -> Int64? {
        if let number = value as? NSNumber { return number.int64Value }
        if let text = value as? String { return Int64(text) }
        return nil
    }

    static func double(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let text = value as? String { return Double(text) }
        return nil
    }

    static func string(_ value: Any?) -> String? {
        if let text = value as? String, !text.isEmpty { return text }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    static func dict(_ value: Any?) -> [String: Any]? {
        value as? [String: Any]
    }

    static func dicts(_ value: Any?) -> [[String: Any]] {
        value as? [[String: Any]] ?? []
    }

    /// base + path 段 + query，path 段逐个 append 不被斜杠吞掉。
    static func endpoint(base: URL, path: String,
                         query: [URLQueryItem] = []) -> URL {
        var url = base
        for part in path.split(separator: "/") {
            url.appendPathComponent(String(part))
        }
        guard !query.isEmpty,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return url }
        components.queryItems = query
        return components.url ?? url
    }

    /// 发请求拿 Data：非 2xx 抛分类错误，取消透传，其余网络错归服务器不可用。
    static func send(_ request: URLRequest,
                     session: URLSession) async throws -> Data {
        do {
            let (data, response) = try await session.echoData(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw MusicSourceError.malformedResponse
            }
            guard (200..<300).contains(http.statusCode) else {
                throw MusicSourceError.forHTTPStatus(http.statusCode)
            }
            return data
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as MusicSourceError {
            throw error
        } catch {
            throw MusicSourceError.serverUnavailable
        }
    }

    static func jsonObject(_ data: Data) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}
