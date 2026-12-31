import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 弱网下幂等请求自动重试一次。写操作不重试，避免重复建歌单或重复记录播放。
enum EchoRetry {
    static func isTransient(_ error: Error) -> Bool {
        guard let code = (error as? URLError)?.code else { return false }
        return [.timedOut, .networkConnectionLost, .cannotConnectToHost, .dnsLookupFailed].contains(code)
    }

    static func isIdempotent(_ request: URLRequest) -> Bool {
        let method = (request.httpMethod ?? "GET").uppercased()
        guard ["GET", "HEAD", "PROPFIND"].contains(method) else { return false }
        // Subsonic 和 Plex 有些写操作也走 GET。
        let path = (request.url?.path ?? "").lowercased()
        let writes = ["createplaylist", "updateplaylist", "deleteplaylist", "scrobble", "star", "setrating",
                      "playlists", "timeline", "/:/"]
        return !writes.contains { path.contains($0) }
    }
}

extension URLSession {
    func echoData(for request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await data(for: request)
        } catch where EchoRetry.isTransient(error) && EchoRetry.isIdempotent(request) {
            try await Task.sleep(nanoseconds: 700_000_000)
            return try await data(for: request)
        }
    }
}
