import Foundation

public enum MusicSourceError: Error, Equatable, Sendable {
    case unsupportedTrack
    /// 系统播放器解不了的格式（ogg/opus/ape/wma 等），带格式名报人话。
    case unsupportedFormat(String)
    /// 播放/转码失败，已是人话说明（含真实原因），界面直接显示。
    case playbackFailed(String)
    /// 直链过期/登录失效：服务器回了错误页或残缺文件。协调器收到后
    /// 自动刷新凭证、重新向来源取新鲜直链重试，不直接报给用户。
    case staleStream(String)
    case invalidServerURL
    case unauthorized
    case forbidden
    case notFound
    case serverUnavailable
    case malformedResponse
    case httpStatus(Int)
    case providerError(code: Int, message: String)

    /// 非 2xx 统一映射：401 未授权、403 无权限、404 不存在、5xx 服务器错，
    /// 其余保留状态码，不再一律吞成 serverUnavailable。
    public static func forHTTPStatus(_ status: Int) -> MusicSourceError {
        switch status {
        case 401: return .unauthorized
        case 403: return .forbidden
        case 404: return .notFound
        default: return .httpStatus(status)
        }
    }
}

public struct Album: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let sourceID: String
    public let sourceAlbumID: String
    public let title: String
    public let artist: String
    public let year: Int?
    public let coverArtID: String?
    public let songCount: Int?
    public init(sourceID: String, sourceAlbumID: String, title: String, artist: String,
                year: Int? = nil, coverArtID: String? = nil, songCount: Int? = nil) {
        self.id = "\(sourceID):album:\(sourceAlbumID)"
        self.sourceID = sourceID; self.sourceAlbumID = sourceAlbumID
        // 上游脏数据 Optional("...") 包装剥掉再显示/搜封面。
        let cleanTitle = MetadataCandidate.cleanedText(title)
        let cleanArtist = MetadataCandidate.cleanedText(artist)
        self.title = cleanTitle.isEmpty ? "未知专辑" : cleanTitle
        self.artist = cleanArtist.isEmpty ? "未知艺术家" : cleanArtist
        self.year = year
        self.coverArtID = coverArtID; self.songCount = songCount
    }

    private enum CodingKeys: String, CodingKey {
        case id, sourceID, sourceAlbumID, title, artist, year, coverArtID, songCount
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sourceID = try c.decodeIfPresent(String.self, forKey: .sourceID) ?? "unknown"
        sourceAlbumID = try c.decodeIfPresent(String.self, forKey: .sourceAlbumID) ?? ""
        id = try c.decodeIfPresent(String.self, forKey: .id)
            ?? "\(sourceID):album:\(sourceAlbumID)"
        let decodedTitle = MetadataCandidate.cleanedText(
            try c.decodeIfPresent(String.self, forKey: .title) ?? "")
        title = decodedTitle.isEmpty ? "未知专辑" : decodedTitle
        let decodedArtist = MetadataCandidate.cleanedText(
            try c.decodeIfPresent(String.self, forKey: .artist) ?? "")
        artist = decodedArtist.isEmpty ? "未知艺术家" : decodedArtist
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        coverArtID = try c.decodeIfPresent(String.self, forKey: .coverArtID)
        songCount = try c.decodeIfPresent(Int.self, forKey: .songCount)
    }
}

public struct Playlist: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let sourceID: String
    public let sourcePlaylistID: String
    public let name: String
    public let songCount: Int?
    public let coverArtID: String?
    public init(sourceID: String, sourcePlaylistID: String, name: String,
                songCount: Int? = nil, coverArtID: String? = nil) {
        self.id = "\(sourceID):playlist:\(sourcePlaylistID)"
        self.sourceID = sourceID; self.sourcePlaylistID = sourcePlaylistID
        self.name = name; self.songCount = songCount; self.coverArtID = coverArtID
    }

    private enum CodingKeys: String, CodingKey {
        case id, sourceID, sourcePlaylistID, name, songCount, coverArtID
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sourceID = try c.decodeIfPresent(String.self, forKey: .sourceID) ?? "unknown"
        sourcePlaylistID = try c.decodeIfPresent(String.self, forKey: .sourcePlaylistID) ?? ""
        id = try c.decodeIfPresent(String.self, forKey: .id)
            ?? "\(sourceID):playlist:\(sourcePlaylistID)"
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "未命名歌单"
        songCount = try c.decodeIfPresent(Int.self, forKey: .songCount)
        coverArtID = try c.decodeIfPresent(String.self, forKey: .coverArtID)
    }
}

public struct Artist: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let sourceID: String
    public let sourceArtistID: String
    public let name: String
    public let albumCount: Int?
    public let coverArtID: String?
    public init(sourceID: String, sourceArtistID: String, name: String,
                albumCount: Int? = nil, coverArtID: String? = nil) {
        self.id = "\(sourceID):artist:\(sourceArtistID)"
        self.sourceID = sourceID; self.sourceArtistID = sourceArtistID
        self.name = name; self.albumCount = albumCount; self.coverArtID = coverArtID
    }

    private enum CodingKeys: String, CodingKey {
        case id, sourceID, sourceArtistID, name, albumCount, coverArtID
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sourceID = try c.decodeIfPresent(String.self, forKey: .sourceID) ?? "unknown"
        sourceArtistID = try c.decodeIfPresent(String.self, forKey: .sourceArtistID) ?? ""
        id = try c.decodeIfPresent(String.self, forKey: .id)
            ?? "\(sourceID):artist:\(sourceArtistID)"
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "未知艺术家"
        albumCount = try c.decodeIfPresent(Int.self, forKey: .albumCount)
        coverArtID = try c.decodeIfPresent(String.self, forKey: .coverArtID)
    }
}

public struct SearchCatalog: Equatable, Sendable {
    public let tracks: [Track]
    public let albums: [Album]
    public let artists: [Artist]
    public init(tracks: [Track] = [], albums: [Album] = [], artists: [Artist] = []) {
        self.tracks = tracks; self.albums = albums; self.artists = artists
    }
}

public protocol MusicSource: Sendable {
    var id: String { get }
    func search(_ query: String) async throws -> [Track]
    /// May contain short-lived authorization parameters. Never log or persist.
    func streamURL(for track: Track) async throws -> URL
    /// 播放请求要带的鉴权头（WebDAV Basic/Digest），默认无。
    func streamHeaders(for track: Track) async -> [String: String]
    /// 凭证可能过期时调用：清掉缓存 token/挑战并重新登录刷新，
    /// 之后 streamURL/streamHeaders 给出新鲜直链与鉴权头。默认无事可做
    /// （本地/Subsonic 每次现算签名、Cookie 类云盘无刷新通道）。
    func refreshCredentials() async
    func coverURL(coverArtID: String, size: Int) async -> URL?
    /// 封面下载要带的鉴权头（飞牛音乐封面接口要 authorization 头），默认无。
    func coverHeaders(coverArtID: String) async -> [String: String]
    func lyrics(for track: Track) async -> Lyrics?
    func ping() async throws
    func recentAlbums(limit: Int) async throws -> [Album]
    func albumTracks(_ album: Album) async throws -> [Track]
    func playlists() async throws -> [Playlist]
    func playlistTracks(_ playlist: Playlist) async throws -> [Track]
    func artists() async throws -> [Artist]
    func artistAlbums(_ artist: Artist) async throws -> [Album]
    func randomSongs(limit: Int) async throws -> [Track]
    func starredTracks() async throws -> [Track]
    func setStarred(_ track: Track, starred: Bool) async throws
    func scrobble(_ track: Track, submission: Bool) async
    /// 缓存版本标识（ETag/修改时间/大小），远端换文件后变化；nil=不校验。
    func cacheVersion(for track: Track) async -> String?
}

public extension MusicSource {
    func streamHeaders(for track: Track) async -> [String: String] { [:] }
    func refreshCredentials() async {}
    func coverURL(coverArtID: String, size: Int) async -> URL? { nil }
    /// 封面下载要带的鉴权头（飞牛音乐封面接口要 authorization 头），默认无。
    func coverHeaders(coverArtID: String) async -> [String: String] { [:] }
    func lyrics(for track: Track) async -> Lyrics? { nil }
    func ping() async throws {}
    func recentAlbums(limit: Int) async throws -> [Album] { [] }
    func albumTracks(_ album: Album) async throws -> [Track] { [] }
    func playlists() async throws -> [Playlist] { [] }
    func playlistTracks(_ playlist: Playlist) async throws -> [Track] { [] }
    func artists() async throws -> [Artist] { [] }
    func artistAlbums(_ artist: Artist) async throws -> [Album] { [] }
    func randomSongs(limit: Int) async throws -> [Track] { [] }
    func starredTracks() async throws -> [Track] { [] }
    func setStarred(_ track: Track, starred: Bool) async throws {}
    func scrobble(_ track: Track, submission: Bool) async {}
    func cacheVersion(for track: Track) async -> String? { nil }
}

/// 音乐服务器源（Subsonic / Jellyfin）：除 MusicSource 外还能一次搜
/// 歌曲+专辑+歌手。App 层多服务器统一按这个面用，不区分协议。
public protocol ServerMusicSource: MusicSource {
    func searchCatalog(_ query: String) async throws -> SearchCatalog
}

/// 云盘扫描结果：带失败信息。只要有目录失败/被上限截断/被取消，
/// isComplete 就是 false，调用方必须保留旧索引、不落盘这次结果，
/// 不能让一次网络抖动把整个云盘索引冲成空的。
public struct CloudScanResult: Sendable {
    public let tracks: [Track]
    public let failedPaths: [String]
    public let failureMessages: [String]
    public let visitedDirectories: Int
    public let truncated: Bool
    public let cancelled: Bool

    public var isComplete: Bool {
        failedPaths.isEmpty && !truncated && !cancelled
    }

    public init(tracks: [Track], failedPaths: [String] = [],
                failureMessages: [String] = [], visitedDirectories: Int = 0,
                truncated: Bool = false, cancelled: Bool = false) {
        self.tracks = tracks
        self.failedPaths = failedPaths
        self.failureMessages = failureMessages
        self.visitedDirectories = visitedDirectories
        self.truncated = truncated
        self.cancelled = cancelled
    }
}

/// 云盘音源共用面：WebDAV 与私有接口直连都走同一套目录浏览/选目录扫描/
/// 封面/下载，App 层不用区分。条目类型复用 WebDAVEntry（path 对直连是
/// 文件夹/文件 id，对百度是目录路径）。
public protocol CloudMusicSource: MusicSource {
    func list(path: String) async throws -> [WebDAVEntry]
    func track(for entry: WebDAVEntry) async -> Track
    func scan(roots: [String]) async -> CloudScanResult
    func setIndex(_ tracks: [Track]) async
    func coverData(for track: Track) async -> Data?
    func downloadData(for track: Track) async throws -> Data
    /// 整首下载直接落盘到 destination（不整首进内存），返回响应 MIME。
    /// 失败不留残文件（实现方负责清理 destination）。
    func downloadFile(for track: Track, to destination: URL) async throws -> String?
}

public extension CloudMusicSource {
    func downloadFile(for track: Track, to destination: URL) async throws -> String? {
        // 兜底实现（具体云盘都覆写为流式落盘）。
        let data = try await downloadData(for: track)
        do {
            try data.write(to: destination, options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        return nil
    }
}

/// 重定向安全策略：跨主机剥离 Authorization 类头；Cookie 保留——
/// 云盘直链 302 到 CDN 后靠 Cookie 认人（夸克/115），剥掉就回
/// 错误页。https 降级到 http 直接拒绝跟随。
public final class SecureRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    public static let shared = SecureRedirectDelegate()

    public func urlSession(_ session: URLSession, task: URLSessionTask,
                           willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest,
                           completionHandler: @escaping (URLRequest?) -> Void) {
        guard let from = response.url, let to = request.url else {
            completionHandler(nil)
            return
        }
        if from.scheme?.lowercased() == "https", to.scheme?.lowercased() == "http" {
            completionHandler(nil)
            return
        }
        var next = request
        // 重定向请求会丢自定义头，从原请求补回（Cookie/UA/Referer）。
        if let original = task.originalRequest {
            for (key, value) in original.allHTTPHeaderFields ?? [:]
            where next.value(forHTTPHeaderField: key) == nil {
                next.setValue(value, forHTTPHeaderField: key)
            }
        }
        if from.host?.lowercased() != to.host?.lowercased() {
            next.setValue(nil, forHTTPHeaderField: "Authorization")
            next.setValue(nil, forHTTPHeaderField: "X-Emby-Token")
            next.setValue(nil, forHTTPHeaderField: "X-Plex-Token")
        }
        completionHandler(next)
    }
}

/// 带重定向安全策略的共享 session（下载/直链/接口都走它，不用 .shared）。
public enum SecureURLSession {
    public static let shared: URLSession = URLSession(
        configuration: .default, delegate: SecureRedirectDelegate.shared,
        delegateQueue: nil)
}

/// 把一个请求流式下载落盘：校验状态码，失败删残文件并抛分类错误，
/// 取消原样透传。返回响应 MIME（判扩展名用）。
public func downloadToFile(_ request: URLRequest, to destination: URL,
                           session: URLSession = SecureURLSession.shared) async throws -> String? {
    let tempURL: URL
    let response: URLResponse
    do {
        do {
            (tempURL, response) = try await session.download(for: request)
        } catch where EchoRetry.isTransient(error) && (request.httpMethod ?? "GET") == "GET" {
            try await Task.sleep(nanoseconds: 1_000_000_000)
            (tempURL, response) = try await session.download(for: request)
        }
    } catch is CancellationError {
        throw CancellationError()
    } catch let error as URLError where error.code == .cancelled {
        throw CancellationError()
    }
    guard let http = response as? HTTPURLResponse else {
        try? FileManager.default.removeItem(at: tempURL)
        throw MusicSourceError.malformedResponse
    }
    guard (200..<300).contains(http.statusCode) else {
        try? FileManager.default.removeItem(at: tempURL)
        throw MusicSourceError.forHTTPStatus(http.statusCode)
    }
    do {
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: tempURL, to: destination)
    } catch {
        try? FileManager.default.removeItem(at: tempURL)
        try? FileManager.default.removeItem(at: destination)
        throw error
    }
    let size = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size]
        as? NSNumber)?.int64Value ?? 0
    guard size > 0 else {
        try? FileManager.default.removeItem(at: destination)
        throw MusicSourceError.malformedResponse
    }
    return http.mimeType
}

/// MIME -> 音频扩展名。判不出返回 nil，调用方再退回 URL/文件名扩展名。
public func audioExtension(forMIMEType mime: String?) -> String? {
    guard let mime = mime?.lowercased() else { return nil }
    if mime.contains("flac") { return "flac" }
    if mime.contains("mpeg") || mime.contains("mp3") { return "mp3" }
    if mime.contains("mp4") || mime.contains("m4a") || mime.contains("aac") { return "m4a" }
    if mime.contains("ogg") { return "ogg" }
    if mime.contains("opus") { return "opus" }
    if mime.contains("wav") || mime.contains("wave") { return "wav" }
    if mime.contains("aiff") { return "aiff" }
    if mime.contains("caf") { return "caf" }
    return nil
}
