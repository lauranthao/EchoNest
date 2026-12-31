import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import CryptoKit

public actor SubsonicMusicSource: ServerMusicSource {
    public nonisolated let id: String
    private let baseURL: URL
    private let username: String
    private let password: String
    private let session: URLSession
    private let clientName: String
    private let apiVersion: String

    public init(id: String = "subsonic", baseURL: URL, username: String, password: String,
                session: URLSession = .shared, clientName: String = "EchoNest",
                apiVersion: String = "1.16.1") throws {
        guard Self.isAllowed(baseURL), !username.isEmpty, !password.isEmpty else {
            throw MusicSourceError.invalidServerURL
        }
        self.id = id; self.baseURL = baseURL; self.username = username
        self.password = password; self.session = session
        self.clientName = clientName; self.apiVersion = apiVersion
    }

    public static func usingStoredCredentials(
        id: String = "subsonic", baseURL: URL, serverID: String,
        credentialStore: SubsonicCredentialStore, session: URLSession = .shared,
        clientName: String = "EchoNest", apiVersion: String = "1.16.1"
    ) async throws -> SubsonicMusicSource {
        guard let credentials = try await credentialStore.load(for: serverID) else {
            throw MusicSourceError.unauthorized
        }
        return try SubsonicMusicSource(id: id, baseURL: baseURL,
            username: credentials.username, password: credentials.password,
            session: session, clientName: clientName, apiVersion: apiVersion)
    }

    /// HTTPS anywhere; plain HTTP only on loopback / private LAN / .local hosts,
    /// where a home Navidrome/Subsonic server normally lives.
    public nonisolated static func isAllowed(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return false }
        if scheme == "https" { return true }
        guard scheme == "http" else { return false }
        return isLocalHost(host)
    }

    public nonisolated static func isLocalHost(_ host: String) -> Bool {
        let h = host.lowercased()
        if h == "localhost" || h == "::1" || h.hasSuffix(".local") { return true }
        let parts = h.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }) else { return false }
        if parts[0] == 127 || parts[0] == 10 { return true }
        if parts[0] == 192 && parts[1] == 168 { return true }
        if parts[0] == 172 && (16...31).contains(parts[1]) { return true }
        if parts[0] == 169 && parts[1] == 254 { return true }
        return false
    }

    public func ping() async throws {
        let data = try await request(path: "rest/ping.view", parameters: [])
        try Self.validateEnvelope(data)
    }

    public func cacheVersion(for track: Track) async -> String? {
        "endpoint:\(baseURL.absoluteString)"
    }

    public func search(_ query: String) async throws -> [Track] {
        try await searchCatalog(query).tracks
    }

    /// One search3 round trip for songs, albums and artists, so local and
    /// server results can be shown as one unified library.
    public func searchCatalog(_ query: String) async throws -> SearchCatalog {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return SearchCatalog() }
        let data = try await request(path: "rest/search3.view", parameters: [
            URLQueryItem(name: "query", value: normalized),
            URLQueryItem(name: "songCount", value: "50"),
            URLQueryItem(name: "albumCount", value: "20"),
            URLQueryItem(name: "artistCount", value: "20")
        ])
        return try Self.decodeSearchCatalog(data, sourceID: id)
    }

    public func streamURL(for track: Track) async throws -> URL {
        guard track.sourceID == id else { throw MusicSourceError.unsupportedTrack }
        return try makeURL(path: "rest/stream.view",
                           parameters: [URLQueryItem(name: "id", value: track.sourceTrackID)])
    }

    public func coverURL(coverArtID: String, size: Int) async -> URL? {
        try? makeURL(path: "rest/getCoverArt.view", parameters: [
            URLQueryItem(name: "id", value: coverArtID),
            URLQueryItem(name: "size", value: String(max(64, size)))
        ])
    }

    public func lyrics(for track: Track) async -> Lyrics? {
        // OpenSubsonic structured lyrics first, classic getLyrics as fallback.
        if let data = try? await request(path: "rest/getLyricsBySongId.view",
                parameters: [URLQueryItem(name: "id", value: track.sourceTrackID)]),
           let parsed = Self.decodeStructuredLyrics(data), !parsed.isEmpty {
            return parsed
        }
        if let data = try? await request(path: "rest/getLyrics.view", parameters: [
                URLQueryItem(name: "artist", value: track.artist),
                URLQueryItem(name: "title", value: track.title)]),
           let parsed = Self.decodeClassicLyrics(data), !parsed.isEmpty {
            return parsed
        }
        return nil
    }

    public func recentAlbums(limit: Int) async throws -> [Album] {
        let data = try await request(path: "rest/getAlbumList2.view", parameters: [
            URLQueryItem(name: "type", value: "newest"),
            URLQueryItem(name: "size", value: String(min(100, max(1, limit))))
        ])
        return try Self.decodeAlbumList(data, sourceID: id)
    }

    public func albumTracks(_ album: Album) async throws -> [Track] {
        let data = try await request(path: "rest/getAlbum.view",
            parameters: [URLQueryItem(name: "id", value: album.sourceAlbumID)])
        return try Self.decodeAlbumTracks(data, sourceID: id)
    }

    public func playlists() async throws -> [Playlist] {
        let data = try await request(path: "rest/getPlaylists.view", parameters: [])
        return try Self.decodePlaylists(data, sourceID: id)
    }

    public func playlistTracks(_ playlist: Playlist) async throws -> [Track] {
        let data = try await request(path: "rest/getPlaylist.view",
            parameters: [URLQueryItem(name: "id", value: playlist.sourcePlaylistID)])
        return try Self.decodePlaylistTracks(data, sourceID: id)
    }

    public func artists() async throws -> [Artist] {
        let data = try await request(path: "rest/getArtists.view", parameters: [])
        return try Self.decodeArtists(data, sourceID: id)
    }

    public func artistAlbums(_ artist: Artist) async throws -> [Album] {
        let data = try await request(path: "rest/getArtist.view",
            parameters: [URLQueryItem(name: "id", value: artist.sourceArtistID)])
        return try Self.decodeArtistAlbums(data, sourceID: id)
    }

    public func randomSongs(limit: Int) async throws -> [Track] {
        let data = try await request(path: "rest/getRandomSongs.view", parameters: [
            URLQueryItem(name: "size", value: String(min(100, max(1, limit))))])
        return try Self.decodeRandomSongs(data, sourceID: id)
    }

    public func starredTracks() async throws -> [Track] {
        let data = try await request(path: "rest/getStarred2.view", parameters: [])
        return try Self.decodeStarredTracks(data, sourceID: id)
    }

    public func setStarred(_ track: Track, starred: Bool) async throws {
        let data = try await request(
            path: starred ? "rest/star.view" : "rest/unstar.view",
            parameters: [URLQueryItem(name: "id", value: track.sourceTrackID)])
        try Self.validateEnvelope(data)
    }

    public func scrobble(_ track: Track, submission: Bool) async {
        _ = try? await request(path: "rest/scrobble.view", parameters: [
            URLQueryItem(name: "id", value: track.sourceTrackID),
            URLQueryItem(name: "submission", value: submission ? "true" : "false")])
    }

    // MARK: - Transport

    private func makeURL(path: String, parameters: [URLQueryItem]) throws -> URL {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        components?.queryItems = authItems() + parameters
        guard let url = components?.url else { throw MusicSourceError.invalidServerURL }
        return url
    }

    private func request(path: String, parameters: [URLQueryItem]) async throws -> Data {
        let url = try makeURL(path: path, parameters: parameters)
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.echoData(for: request)
            guard let http = response as? HTTPURLResponse else { throw MusicSourceError.malformedResponse }
            guard (200..<300).contains(http.statusCode) else {
                throw MusicSourceError.forHTTPStatus(http.statusCode)
            }
            return data
        } catch is CancellationError { throw CancellationError() }
        catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as MusicSourceError { throw error }
        catch { throw MusicSourceError.serverUnavailable }
    }

    private func authItems() -> [URLQueryItem] {
        let salt = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let digest = Insecure.MD5.hash(data: Data((password + salt).utf8))
        let token = digest.map { String(format: "%02x", $0) }.joined()
        return [
            URLQueryItem(name: "u", value: username),
            URLQueryItem(name: "t", value: token),
            URLQueryItem(name: "s", value: salt),
            URLQueryItem(name: "v", value: apiVersion),
            URLQueryItem(name: "c", value: clientName),
            URLQueryItem(name: "f", value: "json")
        ]
    }

    // MARK: - Decoding (static for tests)

    public nonisolated static func validateEnvelope(_ data: Data) throws {
        let envelope = try decodeEnvelope(data)
        if envelope.response.status != "ok" { throw providerError(envelope) }
    }

    public nonisolated static func decodeSearchResponse(_ data: Data, sourceID: String) throws -> [Track] {
        let envelope = try decodeEnvelope(data)
        guard envelope.response.status == "ok" else { throw providerError(envelope) }
        return (envelope.response.searchResult?.songs ?? []).map { track(from: $0, sourceID: sourceID) }
    }

    public nonisolated static func decodeAlbumList(_ data: Data, sourceID: String) throws -> [Album] {
        let envelope = try decodeEnvelope(data)
        guard envelope.response.status == "ok" else { throw providerError(envelope) }
        return (envelope.response.albumList?.albums ?? []).map {
            Album(sourceID: sourceID, sourceAlbumID: $0.id, title: $0.name ?? $0.title ?? "未知专辑",
                  artist: $0.artist ?? "未知艺术家", year: $0.year, coverArtID: $0.coverArt,
                  songCount: $0.songCount)
        }
    }

    public nonisolated static func decodeAlbumTracks(_ data: Data, sourceID: String) throws -> [Track] {
        let envelope = try decodeEnvelope(data)
        guard envelope.response.status == "ok" else { throw providerError(envelope) }
        return (envelope.response.album?.songs ?? []).map { track(from: $0, sourceID: sourceID) }
    }

    public nonisolated static func decodePlaylists(_ data: Data, sourceID: String) throws -> [Playlist] {
        let envelope = try decodeEnvelope(data)
        guard envelope.response.status == "ok" else { throw providerError(envelope) }
        return (envelope.response.playlists?.playlists ?? []).map {
            Playlist(sourceID: sourceID, sourcePlaylistID: $0.id, name: $0.name,
                     songCount: $0.songCount, coverArtID: $0.coverArt)
        }
    }

    public nonisolated static func decodePlaylistTracks(_ data: Data, sourceID: String) throws -> [Track] {
        let envelope = try decodeEnvelope(data)
        guard envelope.response.status == "ok" else { throw providerError(envelope) }
        return (envelope.response.playlist?.entries ?? []).map { track(from: $0, sourceID: sourceID) }
    }

    public nonisolated static func decodeStructuredLyrics(_ data: Data) -> Lyrics? {
        guard let envelope = try? decodeEnvelope(data),
              let all = envelope.response.lyricsList?.structuredLyrics,
              !all.isEmpty else { return nil }
        // 优先带逐字 cue 的那份，其次同步行，最后第一份。
        let structured = all.first { $0.hasCues }
            ?? all.first { ($0.line ?? []).allSatisfy { $0.start != nil }
                            && !($0.line ?? []).isEmpty }
            ?? all[0]
        guard let lines = structured.line, !lines.isEmpty else { return nil }
        // OpenSubsonic cueLine 是真实逐字时间：拼增强 LRC 原文保留，
        // 渲染层解析出逐字，不在这里降成行级。
        if structured.hasCues,
           lines.allSatisfy({ $0.start != nil }) {
            let raw = lines.map { line -> String in
                guard let cues = line.cueLine, !cues.isEmpty,
                      cues.allSatisfy({ $0.start != nil }) else {
                    return Self.lrcTag(ms: line.start ?? 0) + (line.value ?? "")
                }
                var text = cues.map {
                    Self.lrcTag(ms: $0.start ?? 0) + ($0.value ?? "")
                }.joined()
                if let end = cues.compactMap(\.end).max() {
                    text += Self.lrcTag(ms: end)
                }
                return text
            }.joined(separator: "\n")
            let parsed = lines.map {
                LyricLine(time: Double($0.start ?? 0) / 1000.0,
                          text: $0.value ?? "")
            }
            return Lyrics(lines: parsed, isSynced: true, rawText: raw)
        }
        // 全部行都有 start 才是同步歌词；缺时间戳就静态展示，不伪造。
        if lines.allSatisfy({ $0.start != nil }) {
            let parsed = lines.map {
                LyricLine(time: Double($0.start ?? 0) / 1000.0, text: $0.value ?? "")
            }
            return Lyrics(lines: parsed, isSynced: true)
        }
        let plain = lines.map { LyricLine(time: 0, text: $0.value ?? "") }
            .filter { !$0.text.isEmpty }
        return plain.isEmpty ? nil : Lyrics(lines: plain, isSynced: false)
    }

    private nonisolated static func lrcTag(ms: Int) -> String {
        let total = max(0, ms)
        return String(format: "[%02d:%02d.%03d]",
                      total / 60000, (total / 1000) % 60, total % 1000)
    }

    public nonisolated static func decodeClassicLyrics(_ data: Data) -> Lyrics? {
        guard let envelope = try? decodeEnvelope(data),
              let value = envelope.response.lyrics?.value, !value.isEmpty else { return nil }
        return Lyrics.parseSyncedOrPlain(value)
    }

    public nonisolated static func decodeSearchCatalog(_ data: Data, sourceID: String) throws -> SearchCatalog {
        let envelope = try decodeEnvelope(data)
        guard envelope.response.status == "ok" else { throw providerError(envelope) }
        let result = envelope.response.searchResult
        return SearchCatalog(
            tracks: (result?.songs ?? []).map { track(from: $0, sourceID: sourceID) },
            albums: (result?.albums ?? []).map { album(from: $0, sourceID: sourceID) },
            artists: (result?.artists ?? []).map { artist(from: $0, sourceID: sourceID) })
    }

    public nonisolated static func decodeArtists(_ data: Data, sourceID: String) throws -> [Artist] {
        let envelope = try decodeEnvelope(data)
        guard envelope.response.status == "ok" else { throw providerError(envelope) }
        return (envelope.response.artists?.index ?? [])
            .flatMap { $0.artists ?? [] }
            .map { artist(from: $0, sourceID: sourceID) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public nonisolated static func decodeArtistAlbums(_ data: Data, sourceID: String) throws -> [Album] {
        let envelope = try decodeEnvelope(data)
        guard envelope.response.status == "ok" else { throw providerError(envelope) }
        return (envelope.response.artist?.albums ?? []).map { album(from: $0, sourceID: sourceID) }
    }

    public nonisolated static func decodeRandomSongs(_ data: Data, sourceID: String) throws -> [Track] {
        let envelope = try decodeEnvelope(data)
        guard envelope.response.status == "ok" else { throw providerError(envelope) }
        return (envelope.response.randomSongs?.songs ?? []).map { track(from: $0, sourceID: sourceID) }
    }

    public nonisolated static func decodeStarredTracks(_ data: Data, sourceID: String) throws -> [Track] {
        let envelope = try decodeEnvelope(data)
        guard envelope.response.status == "ok" else { throw providerError(envelope) }
        return (envelope.response.starred?.songs ?? []).map { track(from: $0, sourceID: sourceID) }
    }

    private nonisolated static func album(from value: SubsonicAlbum, sourceID: String) -> Album {
        Album(sourceID: sourceID, sourceAlbumID: value.id,
              title: value.name ?? value.title ?? "未知专辑",
              artist: value.artist ?? "未知艺术家", year: value.year,
              coverArtID: value.coverArt, songCount: value.songCount)
    }

    private nonisolated static func artist(from value: SubsonicArtist, sourceID: String) -> Artist {
        Artist(sourceID: sourceID, sourceArtistID: value.id, name: value.name,
               albumCount: value.albumCount, coverArtID: value.coverArt)
    }

    private nonisolated static func track(from song: SubsonicSong, sourceID: String) -> Track {
        Track(sourceID: sourceID, sourceTrackID: song.id, title: song.title,
              artist: song.artist ?? "未知艺术家", album: song.album,
              durationSeconds: song.duration, coverArtID: song.coverArt,
              albumID: song.albumId, artistID: song.artistId,
              trackNumber: song.track, year: song.year, genre: song.genre)
    }

    private nonisolated static func decodeEnvelope(_ data: Data) throws -> SubsonicEnvelope {
        do { return try JSONDecoder().decode(SubsonicEnvelope.self, from: data) }
        catch { throw MusicSourceError.malformedResponse }
    }

    private nonisolated static func providerError(_ envelope: SubsonicEnvelope) -> MusicSourceError {
        if let error = envelope.response.error {
            return .providerError(code: error.code, message: error.message)
        }
        return .malformedResponse
    }
}

// Flexible single-object-or-array decoding, as Subsonic servers vary.
private struct FlexArray<Element: Decodable>: Decodable {
    let values: [Element]
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let array = try? container.decode([Element].self) { values = array }
        else if let single = try? container.decode(Element.self) { values = [single] }
        else { values = [] }
    }
}

private struct SubsonicEnvelope: Decodable {
    let response: SubsonicResponse
    enum CodingKeys: String, CodingKey { case response = "subsonic-response" }
}
private struct SubsonicResponse: Decodable {
    let status: String
    let error: SubsonicAPIError?
    let searchResult: SubsonicSearchResult?
    let albumList: SubsonicAlbumList?
    let album: SubsonicAlbumDetail?
    let playlists: SubsonicPlaylists?
    let playlist: SubsonicPlaylistDetail?
    let lyrics: SubsonicLyrics?
    let lyricsList: SubsonicLyricsList?
    let artists: SubsonicArtists?
    let artist: SubsonicArtistDetail?
    let randomSongs: SubsonicRandomSongs?
    let starred: SubsonicStarred?
    enum CodingKeys: String, CodingKey {
        case status, error, album, playlists, playlist, lyrics, lyricsList, artists, artist, randomSongs
        case searchResult = "searchResult3"
        case albumList = "albumList2"
        case starred = "starred2"
    }
}
private struct SubsonicAPIError: Decodable { let code: Int; let message: String }
private struct SubsonicSearchResult: Decodable {
    let songs: [SubsonicSong]?
    let albums: [SubsonicAlbum]?
    let artists: [SubsonicArtist]?
    enum CodingKeys: String, CodingKey { case songs = "song", albums = "album", artists = "artist" }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        songs = try c.decodeIfPresent(FlexArray<SubsonicSong>.self, forKey: .songs)?.values
        albums = try c.decodeIfPresent(FlexArray<SubsonicAlbum>.self, forKey: .albums)?.values
        artists = try c.decodeIfPresent(FlexArray<SubsonicArtist>.self, forKey: .artists)?.values
    }
}
private struct SubsonicArtist: Decodable {
    let id: String; let name: String; let albumCount: Int?; let coverArt: String?
}
private struct SubsonicArtists: Decodable {
    let index: [SubsonicArtistIndex]?
    enum CodingKeys: String, CodingKey { case index }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        index = try c.decodeIfPresent(FlexArray<SubsonicArtistIndex>.self, forKey: .index)?.values
    }
}
private struct SubsonicArtistIndex: Decodable {
    let artists: [SubsonicArtist]?
    enum CodingKeys: String, CodingKey { case artists = "artist" }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        artists = try c.decodeIfPresent(FlexArray<SubsonicArtist>.self, forKey: .artists)?.values
    }
}
private struct SubsonicArtistDetail: Decodable {
    let albums: [SubsonicAlbum]?
    enum CodingKeys: String, CodingKey { case albums = "album" }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        albums = try c.decodeIfPresent(FlexArray<SubsonicAlbum>.self, forKey: .albums)?.values
    }
}
private struct SubsonicRandomSongs: Decodable {
    let songs: [SubsonicSong]?
    enum CodingKeys: String, CodingKey { case songs = "song" }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        songs = try c.decodeIfPresent(FlexArray<SubsonicSong>.self, forKey: .songs)?.values
    }
}
private struct SubsonicStarred: Decodable {
    let songs: [SubsonicSong]?
    enum CodingKeys: String, CodingKey { case songs = "song" }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        songs = try c.decodeIfPresent(FlexArray<SubsonicSong>.self, forKey: .songs)?.values
    }
}
private struct SubsonicAlbumList: Decodable {
    let albums: [SubsonicAlbum]?
    enum CodingKeys: String, CodingKey { case albums = "album" }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        albums = try c.decodeIfPresent(FlexArray<SubsonicAlbum>.self, forKey: .albums)?.values
    }
}
private struct SubsonicAlbum: Decodable {
    let id: String; let name: String?; let title: String?; let artist: String?
    let year: Int?; let coverArt: String?; let songCount: Int?
}
private struct SubsonicAlbumDetail: Decodable {
    let songs: [SubsonicSong]?
    enum CodingKeys: String, CodingKey { case songs = "song" }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        songs = try c.decodeIfPresent(FlexArray<SubsonicSong>.self, forKey: .songs)?.values
    }
}
private struct SubsonicPlaylists: Decodable {
    let playlists: [SubsonicPlaylist]?
    enum CodingKeys: String, CodingKey { case playlists = "playlist" }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        playlists = try c.decodeIfPresent(FlexArray<SubsonicPlaylist>.self, forKey: .playlists)?.values
    }
}
private struct SubsonicPlaylist: Decodable {
    let id: String; let name: String; let songCount: Int?; let coverArt: String?
}
private struct SubsonicPlaylistDetail: Decodable {
    let entries: [SubsonicSong]?
    enum CodingKeys: String, CodingKey { case entries = "entry" }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entries = try c.decodeIfPresent(FlexArray<SubsonicSong>.self, forKey: .entries)?.values
    }
}
private struct SubsonicLyrics: Decodable { let value: String? }
private struct SubsonicLyricsList: Decodable {
    let structuredLyrics: [SubsonicStructuredLyrics]?
    enum CodingKeys: String, CodingKey { case structuredLyrics }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        structuredLyrics = try c.decodeIfPresent(
            FlexArray<SubsonicStructuredLyrics>.self, forKey: .structuredLyrics)?.values
    }
}
private struct SubsonicStructuredLyrics: Decodable {
    let line: [SubsonicLyricLine]?
    var hasCues: Bool {
        (line ?? []).contains { !($0.cueLine ?? []).isEmpty }
    }
    enum CodingKeys: String, CodingKey { case line }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        line = try c.decodeIfPresent(FlexArray<SubsonicLyricLine>.self, forKey: .line)?.values
    }
}
private struct SubsonicLyricLine: Decodable {
    let start: Int?; let value: String?; let cueLine: [SubsonicLyricCue]?
    enum CodingKeys: String, CodingKey { case start, value, cueLine }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        start = try c.decodeIfPresent(Int.self, forKey: .start)
        value = try c.decodeIfPresent(String.self, forKey: .value)
        cueLine = try c.decodeIfPresent(
            FlexArray<SubsonicLyricCue>.self, forKey: .cueLine)?.values
    }
}
private struct SubsonicLyricCue: Decodable {
    let start: Int?; let end: Int?; let value: String?
}
private struct SubsonicSong: Decodable {
    let id: String; let title: String; let artist: String?; let album: String?
    let duration: Int?; let coverArt: String?; let albumId: String?
    let artistId: String?; let track: Int?; let year: Int?; let genre: String?
}
