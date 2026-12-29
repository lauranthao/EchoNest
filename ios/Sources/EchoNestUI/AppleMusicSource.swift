import Foundation
import PlaybackCore
#if os(iOS) && canImport(MediaPlayer)
import MediaPlayer
#endif
#if canImport(MusicKit) && os(iOS)
import MusicKit
private typealias MKSong = MusicKit.Song
private typealias MKAlbum = MusicKit.Album
private typealias MKArtist = MusicKit.Artist
private typealias MKPlaylist = MusicKit.Playlist
#endif

/// Apple Music 直连：MusicKit 授权后播自己订阅曲库/资料库。
/// 歌曲没有直链，只能用系统 ApplicationMusicPlayer 播（AppModel
/// 播放时特判），所以 streamURL 抛 unsupportedTrack，不冒充直链。
/// 前提：App 要有 MusicKit entitlement 且开发者账号开通 MusicKit
/// App Service；自签包 entitlement 可能被剥离，授权/播放会失败，
/// 界面已写明，不假装成功。不绕 DRM/订阅，只播自己账号能播的。
public actor AppleMusicSource: ServerMusicSource {
    public nonisolated let id: String

    public init(id: String) {
        self.id = id
    }

    public static var isAvailable: Bool {
        #if canImport(MusicKit) && os(iOS)
        return true
        #else
        return false
        #endif
    }

    /// 当前授权状态文案（设置页显示）。
    public static func authorizationText() -> String {
        #if canImport(MusicKit) && os(iOS)
        switch MusicAuthorization.currentStatus {
        case .authorized: return "已授权"
        case .denied: return "已拒绝（到系统设置里打开媒体与 Apple Music 权限）"
        case .restricted: return "受限制（家长控制/企业策略）"
        case .notDetermined: return "未授权"
        @unknown default: return "未知状态"
        }
        #else
        return "此平台不支持 MusicKit"
        #endif
    }

    /// 请求授权并返回订阅状态文案；未授权/无订阅如实说明。
    public static func requestAuthorization() async -> (ok: Bool, message: String) {
        #if canImport(MusicKit) && os(iOS)
        let status = await MusicAuthorization.request()
        guard status == .authorized else {
            return (false, "Apple Music 未授权：\(authorizationText())")
        }
        do {
            let subscription = try await MusicSubscription.current
            if subscription.canPlayCatalogContent {
                return (true, "已授权，可播订阅曲库")
            }
            if subscription.hasCloudLibraryEnabled {
                return (true, "已授权，可播资料库（无订阅，曲库歌曲播不了）")
            }
            return (true, "已授权，但当前账号没有 Apple Music 订阅，"
                + "只能播资料库里已有的歌")
        } catch {
            return (false, "授权成功但读不到订阅状态：\(error.localizedDescription)。"
                + "自签包可能缺 MusicKit entitlement")
        }
        #else
        return (false, "此平台不支持 MusicKit")
        #endif
    }

    public func ping() async throws {
        #if canImport(MusicKit) && os(iOS)
        guard MusicAuthorization.currentStatus == .authorized else {
            throw MusicSourceError.unauthorized
        }
        _ = try await MusicSubscription.current
        #else
        throw MusicSourceError.unsupportedTrack
        #endif
    }

    public func streamURL(for track: PlaybackCore.Track) async throws -> URL {
        // Apple Music 歌曲无直链，播放走 ApplicationMusicPlayer。
        throw MusicSourceError.unsupportedTrack
    }

    public func setStarred(_ track: PlaybackCore.Track, starred: Bool) async throws {
        // MusicKit 没有收藏写入接口：本地我喜欢照常记，不报错回滚。
    }

    public func starredTracks() async throws -> [PlaybackCore.Track] { [] }

    #if canImport(MusicKit) && os(iOS)
    // 缓存搜到/拉到的对象，专辑/歌单/歌手详情按 id 取回。
    private var songsByID: [String: MKSong] = [:]
    private var albumsByID: [String: MKAlbum] = [:]
    private var artistsByID: [String: MKArtist] = [:]
    private var playlistsByID: [String: MKPlaylist] = [:]

    private func mapSong(_ song: MKSong, origin: String) -> PlaybackCore.Track {
        songsByID["\(origin):\(song.id.rawValue)"] = song
        return PlaybackCore.Track(
            sourceID: id, sourceTrackID: "\(origin):\(song.id.rawValue)",
            title: song.title, artist: song.artistName,
            album: song.albumTitle,
            durationSeconds: song.duration.map { Int($0) },
            coverArtID: song.artwork?.url(width: 600, height: 600)?.absoluteString
                ?? "am-song:\(origin):\(song.id.rawValue)",
            albumID: song.albums?.first.map { "\(origin):\($0.id.rawValue)" },
            artistID: song.artists?.first.map { "\(origin):\($0.id.rawValue)" },
            trackNumber: song.trackNumber,
            year: song.releaseDate.map {
                Calendar.current.component(.year, from: $0)
            },
            genre: song.genreNames.first)
    }

    private func mapAlbum(_ album: MKAlbum, origin: String) -> PlaybackCore.Album {
        albumsByID["\(origin):\(album.id.rawValue)"] = album
        return PlaybackCore.Album(
            sourceID: id, sourceAlbumID: "\(origin):\(album.id.rawValue)",
            title: album.title, artist: album.artistName,
            year: album.releaseDate.map {
                Calendar.current.component(.year, from: $0)
            },
            coverArtID: album.artwork?.url(width: 600, height: 600)?.absoluteString
                ?? "am-album:\(origin):\(album.id.rawValue)",
            songCount: album.trackCount)
    }

    private func mapArtist(_ artist: MKArtist, origin: String) -> PlaybackCore.Artist {
        artistsByID["\(origin):\(artist.id.rawValue)"] = artist
        return PlaybackCore.Artist(
            sourceID: id, sourceArtistID: "\(origin):\(artist.id.rawValue)",
            name: artist.name,
            coverArtID: artist.artwork?.url(width: 600, height: 600)?.absoluteString
                ?? "am-artist:\(origin):\(artist.id.rawValue)")
    }

    private func mapPlaylist(_ playlist: MKPlaylist, origin: String)
        -> PlaybackCore.Playlist {
        playlistsByID["\(origin):\(playlist.id.rawValue)"] = playlist
        return PlaybackCore.Playlist(
            sourceID: id, sourcePlaylistID: "\(origin):\(playlist.id.rawValue)",
            name: playlist.name,
            coverArtID: playlist.artwork?.url(width: 600, height: 600)?.absoluteString
                ?? "am-playlist:\(origin):\(playlist.id.rawValue)")
    }

    private static func splitID(_ text: String) -> (origin: String, raw: String) {
        let parts = text.split(separator: ":", maxSplits: 1).map(String.init)
        return parts.count == 2 ? (parts[0], parts[1]) : ("catalog", text)
    }
    #endif

    public func recentAlbums(limit: Int) async throws -> [PlaybackCore.Album] {
        #if canImport(MusicKit) && os(iOS)
        var request = MusicLibraryRequest<MKAlbum>()
        request.limit = min(100, max(1, limit))
        let response = try await request.response()
        return response.items.map { mapAlbum($0, origin: "library") }
        #else
        return []
        #endif
    }

    public func albumTracks(_ album: PlaybackCore.Album) async throws -> [PlaybackCore.Track] {
        #if canImport(MusicKit) && os(iOS)
        let (origin, raw) = Self.splitID(album.sourceAlbumID)
        let detailed: MKAlbum
        if let cached = albumsByID[album.sourceAlbumID] {
            detailed = try await cached.with([.tracks])
        } else if origin == "library" {
            var request = MusicLibraryRequest<MKAlbum>()
            request.filter(matching: \.id, equalTo: MusicItemID(raw))
            guard let found = try await request.response().items.first else {
                return []
            }
            detailed = try await found.with([.tracks])
        } else {
            // 曲库专辑不走 MusicCatalog（自签开发者令牌必失败）：
            // iTunes lookup 按 collectionId 取曲目。
            return await iTunesAlbumTracks(collectionID: raw)
        }
        return (detailed.tracks ?? []).compactMap { item in
            if case .song(let song) = item {
                return mapSong(song, origin: origin)
            }
            return nil
        }
        #else
        return []
        #endif
    }

    public func playlists() async throws -> [PlaybackCore.Playlist] {
        #if canImport(MusicKit) && os(iOS)
        var request = MusicLibraryRequest<MKPlaylist>()
        request.limit = 100
        let response = try await request.response()
        return response.items.map { mapPlaylist($0, origin: "library") }
        #else
        return []
        #endif
    }

    public func playlistTracks(_ playlist: PlaybackCore.Playlist) async throws -> [PlaybackCore.Track] {
        #if canImport(MusicKit) && os(iOS)
        let (origin, raw) = Self.splitID(playlist.sourcePlaylistID)
        let detailed: MKPlaylist
        if let cached = playlistsByID[playlist.sourcePlaylistID] {
            detailed = try await cached.with([.tracks])
        } else if origin == "library" {
            var request = MusicLibraryRequest<MKPlaylist>()
            request.filter(matching: \.id, equalTo: MusicItemID(raw))
            guard let found = try await request.response().items.first else {
                return []
            }
            detailed = try await found.with([.tracks])
        } else {
            return []
        }
        return (detailed.tracks ?? []).compactMap { item in
            if case .song(let song) = item {
                return mapSong(song, origin: origin)
            }
            return nil
        }
        #else
        return []
        #endif
    }

    public func artists() async throws -> [PlaybackCore.Artist] {
        #if canImport(MusicKit) && os(iOS)
        var request = MusicLibraryRequest<MKArtist>()
        request.limit = 200
        let response = try await request.response()
        return response.items.map { mapArtist($0, origin: "library") }
        #else
        return []
        #endif
    }

    public func artistAlbums(_ artist: PlaybackCore.Artist) async throws
        -> [PlaybackCore.Album] {
        // 不走 MusicCatalog（自签开发者令牌必失败）：资料库专辑
        // 按歌手名简体过滤 + iTunes 专辑兜底（美区优先）。
        var result: [PlaybackCore.Album] = []
        var seen = Set<String>()
        func append(_ album: PlaybackCore.Album) {
            let key = Self.simplified(album.title)
            if seen.insert(key).inserted { result.append(album) }
        }
        #if canImport(MusicKit) && os(iOS)
        var request = MusicLibraryRequest<MKAlbum>()
        request.limit = 200
        if let response = try? await request.response() {
            for album in response.items
            where Self.simplified(album.artistName) == Self.simplified(artist.name) {
                append(mapAlbum(album, origin: "library"))
            }
        }
        #endif
        let (origin, raw) = Self.splitID(artist.sourceArtistID)
        if origin == "catalog", raw.allSatisfy(\.isNumber) {
            for album in await iTunesLookupAlbums(artistID: raw) {
                append(album)
            }
        } else {
            for album in await iTunesSearchAlbums(artist: artist.name) {
                append(album)
            }
        }
        return result
    }

    public func randomSongs(limit: Int) async throws -> [PlaybackCore.Track] {
        #if canImport(MusicKit) && os(iOS)
        var request = MusicLibraryRequest<MKSong>()
        request.limit = min(100, max(1, limit))
        let response = try await request.response()
        return response.items.map { mapSong($0, origin: "library") }.shuffled()
        #else
        return []
        #endif
    }

    public func search(_ query: String) async throws -> [PlaybackCore.Track] {
        try await searchCatalog(query).tracks
    }

    public func searchCatalog(_ query: String) async throws -> SearchCatalog {
        // 不走 MusicCatalogSearch（自签开发者令牌必失败）：
        // 本地资料库过滤 + iTunes Search（美区优先）合并。
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return SearchCatalog() }
        var tracks: [PlaybackCore.Track] = []
        var albums: [PlaybackCore.Album] = []
        var artists: [PlaybackCore.Artist] = []
        #if canImport(MusicKit) && os(iOS)
        let needle = Self.simplified(term)
        var songRequest = MusicLibraryRequest<MKSong>()
        songRequest.limit = 100
        if let response = try? await songRequest.response() {
            tracks += response.items.filter {
                Self.simplified($0.title).contains(needle)
                    || Self.simplified($0.artistName).contains(needle)
                    || Self.simplified($0.albumTitle ?? "").contains(needle)
            }.map { mapSong($0, origin: "library") }
        }
        var albumRequest = MusicLibraryRequest<MKAlbum>()
        albumRequest.limit = 100
        if let response = try? await albumRequest.response() {
            albums += response.items.filter {
                Self.simplified($0.title).contains(needle)
                    || Self.simplified($0.artistName).contains(needle)
            }.map { mapAlbum($0, origin: "library") }
        }
        var artistRequest = MusicLibraryRequest<MKArtist>()
        artistRequest.limit = 200
        if let response = try? await artistRequest.response() {
            artists += response.items.filter {
                Self.simplified($0.name).contains(needle)
            }.map { mapArtist($0, origin: "library") }
        }
        #endif
        let remote = await iTunesSearchCatalog(term: term)
        var seenTracks = Set(tracks.map(\.id))
        tracks += remote.tracks.filter { seenTracks.insert($0.id).inserted }
        var seenAlbums = Set(albums.map { Self.simplified($0.title) })
        albums += remote.albums.filter {
            seenAlbums.insert(Self.simplified($0.title)).inserted
        }
        var seenArtists = Set(artists.map { Self.simplified($0.name) })
        artists += remote.artists.filter {
            seenArtists.insert(Self.simplified($0.name)).inserted
        }
        return SearchCatalog(tracks: tracks, albums: albums, artists: artists)
    }

    // MARK: - iTunes Search 兜底（无开发者令牌，美区优先）

    private static func simplified(_ text: String) -> String {
        OnlineMetadataService.normalizedForMatching(text)
            .replacingOccurrences(of: " ", with: "")
    }

    private struct ITunesItem: Decodable {
        let wrapperType: String?
        let kind: String?
        let trackId: Int?
        let collectionId: Int?
        let artistId: Int?
        let trackName: String?
        let collectionName: String?
        let artistName: String?
        let artworkUrl100: String?
        let trackTimeMillis: Int?
        let trackNumber: Int?
        let releaseDate: String?
        let primaryGenreName: String?
        let trackCount: Int?
    }

    private func iTunesFetch(_ components: URLComponents) async -> [ITunesItem] {
        struct Response: Decodable { let results: [ITunesItem] }
        guard let url = components.url,
              let (data, response) = try? await URLSession.shared.data(from: url),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(Response.self, from: data)
        else { return [] }
        return decoded.results
    }

    private func iTunesSearch(term: String, entity: String,
                              country: String, limit: Int = 25) async -> [ITunesItem] {
        var components = URLComponents(string: "https://itunes.apple.com/search")
        components?.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: entity),
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "country", value: country),
        ]
        guard let components else { return [] }
        return await iTunesFetch(components)
    }

    private func mapITunesTrack(_ item: ITunesItem) -> PlaybackCore.Track? {
        guard let trackId = item.trackId, let title = item.trackName,
              let artist = item.artistName else { return nil }
        return PlaybackCore.Track(
            sourceID: id, sourceTrackID: "catalog:\(trackId)",
            title: title, artist: artist, album: item.collectionName,
            durationSeconds: item.trackTimeMillis.map { $0 / 1000 },
            coverArtID: item.artworkUrl100.flatMap { URL(string: $0) }.map {
                Self.resizedArtworkURL($0, size: 600).absoluteString
            },
            albumID: item.collectionId.map { "catalog:\($0)" },
            artistID: item.artistId.map { "catalog:\($0)" },
            trackNumber: item.trackNumber,
            year: item.releaseDate.flatMap { Int($0.prefix(4)) },
            genre: item.primaryGenreName)
    }

    private func mapITunesAlbum(_ item: ITunesItem) -> PlaybackCore.Album? {
        guard let collectionId = item.collectionId,
              let title = item.collectionName,
              let artist = item.artistName else { return nil }
        return PlaybackCore.Album(
            sourceID: id, sourceAlbumID: "catalog:\(collectionId)",
            title: title, artist: artist,
            year: item.releaseDate.flatMap { Int($0.prefix(4)) },
            coverArtID: item.artworkUrl100.flatMap { URL(string: $0) }.map {
                Self.resizedArtworkURL($0, size: 600).absoluteString
            },
            songCount: item.trackCount)
    }

    private func iTunesSearchCatalog(term: String) async -> SearchCatalog {
        for country in ["US", "TW", "HK"] {
            async let songs = iTunesSearch(term: term, entity: "song",
                                           country: country)
            async let albums = iTunesSearch(term: term, entity: "album",
                                            country: country)
            async let artists = iTunesSearch(term: term, entity: "musicArtist",
                                             country: country, limit: 10)
            let (songItems, albumItems, artistItems) =
                await (songs, albums, artists)
            let tracks = songItems.compactMap(mapITunesTrack)
            if !tracks.isEmpty || !albumItems.isEmpty {
                return SearchCatalog(
                    tracks: tracks,
                    albums: albumItems.compactMap(mapITunesAlbum),
                    artists: artistItems.compactMap { item in
                        guard let artistId = item.artistId,
                              let name = item.artistName else { return nil }
                        return PlaybackCore.Artist(
                            sourceID: id,
                            sourceArtistID: "catalog:\(artistId)",
                            name: name)
                    })
            }
        }
        return SearchCatalog()
    }

    private func iTunesSearchAlbums(artist: String) async -> [PlaybackCore.Album] {
        for country in ["US", "TW", "HK"] {
            let items = await iTunesSearch(term: artist, entity: "album",
                                           country: country, limit: 50)
            let albums = items.compactMap(mapITunesAlbum)
            if !albums.isEmpty { return albums }
        }
        return []
    }

    private func iTunesLookupAlbums(artistID: String) async -> [PlaybackCore.Album] {
        for country in ["US", "TW", "HK"] {
            var components = URLComponents(
                string: "https://itunes.apple.com/lookup")
            components?.queryItems = [
                URLQueryItem(name: "id", value: artistID),
                URLQueryItem(name: "entity", value: "album"),
                URLQueryItem(name: "limit", value: "100"),
                URLQueryItem(name: "country", value: country),
            ]
            guard let components else { continue }
            let albums = await iTunesFetch(components)
                .filter { $0.wrapperType == "collection" }
                .compactMap(mapITunesAlbum)
            if !albums.isEmpty { return albums }
        }
        return []
    }

    private func iTunesAlbumTracks(collectionID: String) async -> [PlaybackCore.Track] {
        for country in ["US", "TW", "HK"] {
            var components = URLComponents(
                string: "https://itunes.apple.com/lookup")
            components?.queryItems = [
                URLQueryItem(name: "id", value: collectionID),
                URLQueryItem(name: "entity", value: "song"),
                URLQueryItem(name: "limit", value: "200"),
                URLQueryItem(name: "country", value: country),
            ]
            guard let components else { continue }
            let tracks = await iTunesFetch(components)
                .filter { $0.wrapperType == "track" }
                .compactMap(mapITunesTrack)
                .sorted { ($0.trackNumber ?? 0) < ($1.trackNumber ?? 0) }
            if !tracks.isEmpty { return tracks }
        }
        return []
    }

    // 封面兜底缓存：成功 URL 长缓存，失败只记 10 分钟后重试，
    // 不让一次没读到就永久没封面。
    private var coverURLCache: [String: URL] = [:]
    private var coverMissUntil: [String: Date] = [:]

    private static func resizedArtworkURL(_ url: URL, size: Int) -> URL {
        var text = url.absoluteString
        if let range = text.range(of: "[0-9]+x[0-9]+bb",
                                  options: .regularExpression) {
            text.replaceSubrange(range, with: "\(max(60, size))x\(max(60, size))bb")
        }
        return URL(string: text) ?? url
    }

    public func coverURL(coverArtID: String, size: Int) async -> URL? {
        if coverArtID.hasPrefix("http"), let url = URL(string: coverArtID) {
            return Self.resizedArtworkURL(url, size: size)
        }
        if let cached = coverURLCache[coverArtID] {
            return Self.resizedArtworkURL(cached, size: size)
        }
        if let until = coverMissUntil[coverArtID], until > Date() { return nil }
        let resolved = await resolveArtworkURL(coverArtID: coverArtID, size: size)
        if let resolved {
            coverURLCache[coverArtID] = resolved
            coverMissUntil[coverArtID] = nil
        } else {
            coverMissUntil[coverArtID] = Date().addingTimeInterval(10 * 60)
        }
        return resolved
    }

    /// artwork 为空时按类型回 MusicKit 取详情：歌曲用专辑图、
    /// 专辑/歌单用首曲图、歌手用专辑图；曲库 id 再走 iTunes lookup。
    private func resolveArtworkURL(coverArtID: String, size: Int) async -> URL? {
        #if canImport(MusicKit) && os(iOS)
        let parts = coverArtID.split(separator: ":", maxSplits: 2).map(String.init)
        guard parts.count == 3 else { return nil }
        let (kind, origin, raw) = (parts[0], parts[1], parts[2])
        let px = max(60, size)
        do {
            switch kind {
            case "am-song":
                let song = try await fetchSong(origin: origin, raw: raw)
                if let url = song?.artwork?.url(width: px, height: px) { return url }
                if let song, let detailed = try? await song.with([.albums]),
                   let url = detailed.albums?.first?.artwork?
                    .url(width: px, height: px) { return url }
            case "am-album":
                let album = try await fetchAlbum(origin: origin, raw: raw)
                if let url = album?.artwork?.url(width: px, height: px) { return url }
                if let album, let detailed = try? await album.with([.tracks]) {
                    for item in detailed.tracks ?? [] {
                        if case .song(let song) = item,
                           let url = song.artwork?.url(width: px, height: px) {
                            return url
                        }
                    }
                }
            case "am-artist":
                let artist = try await fetchArtist(origin: origin, raw: raw)
                if let url = artist?.artwork?.url(width: px, height: px) { return url }
                if let artist, let detailed = try? await artist.with([.albums]),
                   let url = detailed.albums?.first?.artwork?
                    .url(width: px, height: px) { return url }
                // 资料库歌手常无 artwork：落到 AppModel 的 iTunes 兜底。
            case "am-playlist":
                let playlist = try await fetchPlaylist(origin: origin, raw: raw)
                if let url = playlist?.artwork?.url(width: px, height: px) {
                    return url
                }
                // 自建歌单常无 artwork：用第一首歌的封面。
                if let playlist,
                   let detailed = try? await playlist.with([.tracks]) {
                    for item in detailed.tracks ?? [] {
                        if case .song(let song) = item,
                           let url = song.artwork?.url(width: px, height: px) {
                            return url
                        }
                    }
                }
            default:
                return nil
            }
        } catch {
            // 落到 iTunes lookup 兜底。
        }
        if origin == "catalog" {
            return await Self.iTunesLookupArtwork(id: raw, size: px)
        }
        return nil
        #else
        return nil
        #endif
    }

    #if canImport(MusicKit) && os(iOS)
    private func fetchSong(origin: String, raw: String) async throws -> MKSong? {
        if let cached = songsByID["\(origin):\(raw)"] { return cached }
        if origin == "library" {
            var request = MusicLibraryRequest<MKSong>()
            request.filter(matching: \.id, equalTo: MusicItemID(raw))
            return try await request.response().items.first
        }
        // 曲库对象不走 MusicCatalog（开发者令牌必失败）。
        return nil
    }

    private func fetchAlbum(origin: String, raw: String) async throws -> MKAlbum? {
        if let cached = albumsByID["\(origin):\(raw)"] { return cached }
        if origin == "library" {
            var request = MusicLibraryRequest<MKAlbum>()
            request.filter(matching: \.id, equalTo: MusicItemID(raw))
            return try await request.response().items.first
        }
        // 曲库对象不走 MusicCatalog（开发者令牌必失败）。
        return nil
    }

    private func fetchArtist(origin: String, raw: String) async throws -> MKArtist? {
        if let cached = artistsByID["\(origin):\(raw)"] { return cached }
        if origin == "library" {
            var request = MusicLibraryRequest<MKArtist>()
            request.filter(matching: \.id, equalTo: MusicItemID(raw))
            return try await request.response().items.first
        }
        // 曲库对象不走 MusicCatalog（开发者令牌必失败）。
        return nil
    }

    private func fetchPlaylist(origin: String, raw: String) async throws -> MKPlaylist? {
        if let cached = playlistsByID["\(origin):\(raw)"] { return cached }
        if origin == "library" {
            var request = MusicLibraryRequest<MKPlaylist>()
            request.filter(matching: \.id, equalTo: MusicItemID(raw))
            return try await request.response().items.first
        }
        // 曲库对象不走 MusicCatalog（开发者令牌必失败）。
        return nil
    }
    #endif

    /// iTunes lookup 兜底（美区优先，依次 TW/HK/CN/JP/SG）。
    private static func iTunesLookupArtwork(id: String, size: Int) async -> URL? {
        guard id.allSatisfy(\.isNumber) else { return nil }
        struct Response: Decodable {
            struct Item: Decodable { let artworkUrl100: String? }
            let results: [Item]
        }
        for country in ["US", "TW", "HK", "CN", "JP", "SG"] {
            var components = URLComponents(string: "https://itunes.apple.com/lookup")
            components?.queryItems = [
                URLQueryItem(name: "id", value: id),
                URLQueryItem(name: "country", value: country),
            ]
            guard let url = components?.url,
                  let (data, response) = try? await URLSession.shared.data(from: url),
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let decoded = try? JSONDecoder().decode(Response.self, from: data),
                  let artwork = decoded.results.first?.artworkUrl100,
                  let artworkURL = URL(string: artwork) else { continue }
            return resizedArtworkURL(artworkURL, size: size)
        }
        return nil
    }

    /// Apple Music 音质文案：系统不给正在播的实际档位，只按歌曲
    /// 可用变体如实标「无损可用/杜比全景声可用」，拿不到只标来源。
    public func qualityText(sourceTrackID: String) async -> String {
        #if canImport(MusicKit) && os(iOS)
        if let cached = qualityByID[sourceTrackID] { return cached }
        let (origin, raw) = Self.splitID(sourceTrackID)
        var song = songsByID[sourceTrackID]
        if song == nil {
            song = try? await fetchSong(origin: origin, raw: raw)
        }
        if let song {
            // audioVariants 默认不带，必须 with(.audioVariants) 现取，
            // 旧版直接读永远 nil，所以只显示 Apple Music。
            let detailed = (try? await song.with(.audioVariants)) ?? song
            songsByID[sourceTrackID] = detailed
            let variants = detailed.audioVariants ?? []
            var parts = ["Apple Music"]
            if variants.contains(.dolbyAtmos)
                || variants.contains(.spatialAudio) {
                parts.append("杜比全景声可用")
            }
            if variants.contains(.highResolutionLossless) {
                parts.append("高解析无损可用")
            } else if variants.contains(.lossless) {
                parts.append("无损可用")
            }
            if parts.count == 1, variants.contains(.lossyStereo) {
                parts.append("AAC")
            }
            if parts.count > 1 {
                let text = parts.joined(separator: " · ")
                qualityByID[sourceTrackID] = text
                return text
            }
        }
        #endif
        return "Apple Music · 档位探测中"
    }

    private var qualityByID: [String: String] = [:]

    /// 当前是否在用 MediaPlayer 播曲库歌（iTunes 兜底的 catalog
    /// 歌没有 MusicKit 对象，用 storeID 队列播，不走开发者令牌）。
    private static var usingMediaPlayer = false

    /// 播放一首 Apple Music 歌（系统播放器）。资料库歌走
    /// ApplicationMusicPlayer；曲库歌（iTunes 兜底）走
    /// MPMusicPlayerController storeID 队列。
    public func playSong(sourceTrackID: String, startAt: Double) async throws {
        #if canImport(MusicKit) && os(iOS)
        let (origin, raw) = Self.splitID(sourceTrackID)
        if origin == "catalog", songsByID[sourceTrackID] == nil {
            #if canImport(MediaPlayer)
            Self.usingMediaPlayer = true
            ApplicationMusicPlayer.shared.stop()
            let player = MPMusicPlayerController.applicationQueuePlayer
            player.setQueue(with: [raw])
            if startAt > 0 { player.currentPlaybackTime = startAt }
            player.play()
            return
            #else
            throw MusicSourceError.unsupportedTrack
            #endif
        }
        Self.usingMediaPlayer = false
        let song: MKSong
        if let cached = songsByID[sourceTrackID] {
            song = cached
        } else if origin == "library" {
            var request = MusicLibraryRequest<MKSong>()
            request.filter(matching: \.id, equalTo: MusicItemID(raw))
            guard let found = try await request.response().items.first else {
                throw MusicSourceError.notFound
            }
            song = found
        } else {
            throw MusicSourceError.notFound
        }
        let player = ApplicationMusicPlayer.shared
        player.queue = ApplicationMusicPlayer.Queue(for: [song])
        if startAt > 0 {
            player.playbackTime = startAt
        }
        try await player.play()
        #else
        throw MusicSourceError.unsupportedTrack
        #endif
    }

    public static func pausePlayback() {
        #if os(iOS) && canImport(MediaPlayer)
        if usingMediaPlayer {
            MPMusicPlayerController.applicationQueuePlayer.pause()
            return
        }
        #endif
        #if canImport(MusicKit) && os(iOS)
        ApplicationMusicPlayer.shared.pause()
        #endif
    }

    public static func resumePlayback() async throws {
        #if os(iOS) && canImport(MediaPlayer)
        if usingMediaPlayer {
            MPMusicPlayerController.applicationQueuePlayer.play()
            return
        }
        #endif
        #if canImport(MusicKit) && os(iOS)
        try await ApplicationMusicPlayer.shared.play()
        #endif
    }

    public static func stopPlayback() {
        #if os(iOS) && canImport(MediaPlayer)
        if usingMediaPlayer {
            MPMusicPlayerController.applicationQueuePlayer.stop()
            usingMediaPlayer = false
            return
        }
        #endif
        #if canImport(MusicKit) && os(iOS)
        ApplicationMusicPlayer.shared.stop()
        #endif
    }

    public static func seekPlayback(to seconds: Double) {
        #if os(iOS) && canImport(MediaPlayer)
        if usingMediaPlayer {
            MPMusicPlayerController.applicationQueuePlayer
                .currentPlaybackTime = seconds
            return
        }
        #endif
        #if canImport(MusicKit) && os(iOS)
        ApplicationMusicPlayer.shared.playbackTime = seconds
        #endif
    }

    /// 系统播放器当前进度/状态（AppModel 轮询同步界面）。
    public static func playbackSnapshot() -> (time: Double, isPlaying: Bool) {
        #if os(iOS) && canImport(MediaPlayer)
        if usingMediaPlayer {
            let player = MPMusicPlayerController.applicationQueuePlayer
            return (player.currentPlaybackTime,
                    player.playbackState == .playing)
        }
        #endif
        #if canImport(MusicKit) && os(iOS)
        let player = ApplicationMusicPlayer.shared
        return (player.playbackTime,
                player.state.playbackStatus == .playing)
        #else
        return (0, false)
        #endif
    }

}
