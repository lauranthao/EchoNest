import Foundation

public enum MusicSourceError: Error, Equatable, Sendable {
    case unsupportedTrack
    case invalidServerURL
    case unauthorized
    case serverUnavailable
    case malformedResponse
    case providerError(code: Int, message: String)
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
        self.title = title; self.artist = artist; self.year = year
        self.coverArtID = coverArtID; self.songCount = songCount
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
    func coverURL(coverArtID: String, size: Int) async -> URL?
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
}

public extension MusicSource {
    func streamHeaders(for track: Track) async -> [String: String] { [:] }
    func coverURL(coverArtID: String, size: Int) async -> URL? { nil }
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
}

/// 云盘音源共用面：WebDAV 与私有接口直连都走同一套目录浏览/选目录扫描/
/// 封面/下载，App 层不用区分。条目类型复用 WebDAVEntry（path 对直连是
/// 文件夹/文件 id，对百度是目录路径）。
public protocol CloudMusicSource: MusicSource {
    func list(path: String) async throws -> [WebDAVEntry]
    func track(for entry: WebDAVEntry) async -> Track
    func scan(roots: [String]) async -> [Track]
    func setIndex(_ tracks: [Track]) async
    func coverData(for track: Track) async -> Data?
    func downloadData(for track: Track) async throws -> Data
}
