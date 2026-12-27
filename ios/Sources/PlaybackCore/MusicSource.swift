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

public protocol MusicSource: Sendable {
    var id: String { get }
    func search(_ query: String) async throws -> [Track]
    /// May contain short-lived authorization parameters. Never log or persist.
    func streamURL(for track: Track) async throws -> URL
    func coverURL(coverArtID: String, size: Int) async -> URL?
    func lyrics(for track: Track) async -> Lyrics?
    func ping() async throws
    func recentAlbums(limit: Int) async throws -> [Album]
    func albumTracks(_ album: Album) async throws -> [Track]
    func playlists() async throws -> [Playlist]
    func playlistTracks(_ playlist: Playlist) async throws -> [Track]
}

public extension MusicSource {
    func coverURL(coverArtID: String, size: Int) async -> URL? { nil }
    func lyrics(for track: Track) async -> Lyrics? { nil }
    func ping() async throws {}
    func recentAlbums(limit: Int) async throws -> [Album] { [] }
    func albumTracks(_ album: Album) async throws -> [Track] { [] }
    func playlists() async throws -> [Playlist] { [] }
    func playlistTracks(_ playlist: Playlist) async throws -> [Track] { [] }
}
