import Foundation
import PlaybackCore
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
            coverArtID: song.artwork?.url(width: 600, height: 600)?.absoluteString,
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
            coverArtID: album.artwork?.url(width: 600, height: 600)?.absoluteString,
            songCount: album.trackCount)
    }

    private func mapArtist(_ artist: MKArtist, origin: String) -> PlaybackCore.Artist {
        artistsByID["\(origin):\(artist.id.rawValue)"] = artist
        return PlaybackCore.Artist(
            sourceID: id, sourceArtistID: "\(origin):\(artist.id.rawValue)",
            name: artist.name,
            coverArtID: artist.artwork?.url(width: 600, height: 600)?.absoluteString)
    }

    private func mapPlaylist(_ playlist: MKPlaylist, origin: String)
        -> PlaybackCore.Playlist {
        playlistsByID["\(origin):\(playlist.id.rawValue)"] = playlist
        return PlaybackCore.Playlist(
            sourceID: id, sourcePlaylistID: "\(origin):\(playlist.id.rawValue)",
            name: playlist.name,
            coverArtID: playlist.artwork?.url(width: 600, height: 600)?.absoluteString)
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
            var request = MusicCatalogResourceRequest<MKAlbum>(
                matching: \.id, equalTo: MusicItemID(raw))
            request.properties = [.tracks]
            guard let found = try await request.response().items.first else {
                return []
            }
            detailed = found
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
            var request = MusicCatalogResourceRequest<MKPlaylist>(
                matching: \.id, equalTo: MusicItemID(raw))
            request.properties = [.tracks]
            guard let found = try await request.response().items.first else {
                return []
            }
            detailed = found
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
        #if canImport(MusicKit) && os(iOS)
        let (origin, raw) = Self.splitID(artist.sourceArtistID)
        if origin == "library" {
            // 资料库歌手专辑：从资料库专辑按歌手名过滤。
            var request = MusicLibraryRequest<MKAlbum>()
            request.limit = 200
            let response = try await request.response()
            return response.items
                .filter { $0.artistName == artist.name }
                .map { mapAlbum($0, origin: "library") }
        }
        let detailed: MKArtist
        if let cached = artistsByID[artist.sourceArtistID] {
            detailed = try await cached.with([.albums])
        } else {
            var request = MusicCatalogResourceRequest<MKArtist>(
                matching: \.id, equalTo: MusicItemID(raw))
            request.properties = [.albums]
            guard let found = try await request.response().items.first else {
                return []
            }
            detailed = found
        }
        return (detailed.albums ?? []).map { mapAlbum($0, origin: "catalog") }
        #else
        return []
        #endif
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
        #if canImport(MusicKit) && os(iOS)
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return SearchCatalog() }
        var request = MusicCatalogSearchRequest(
            term: term, types: [MKSong.self, MKAlbum.self, MKArtist.self])
        request.limit = 25
        let response = try await request.response()
        return SearchCatalog(
            tracks: response.songs.map { mapSong($0, origin: "catalog") },
            albums: response.albums.map { mapAlbum($0, origin: "catalog") },
            artists: response.artists.map { mapArtist($0, origin: "catalog") })
        #else
        return SearchCatalog()
        #endif
    }

    public func coverURL(coverArtID: String, size: Int) async -> URL? {
        coverArtID.hasPrefix("http") ? URL(string: coverArtID) : nil
    }

    /// 播放一首 Apple Music 歌（系统播放器）。返回是否真正开始播。
    public func playSong(sourceTrackID: String, startAt: Double) async throws {
        #if canImport(MusicKit) && os(iOS)
        let (origin, raw) = Self.splitID(sourceTrackID)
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
            var request = MusicCatalogResourceRequest<MKSong>(
                matching: \.id, equalTo: MusicItemID(raw))
            guard let found = try await request.response().items.first else {
                throw MusicSourceError.notFound
            }
            song = found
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
        #if canImport(MusicKit) && os(iOS)
        ApplicationMusicPlayer.shared.pause()
        #endif
    }

    public static func resumePlayback() async throws {
        #if canImport(MusicKit) && os(iOS)
        try await ApplicationMusicPlayer.shared.play()
        #endif
    }

    public static func stopPlayback() {
        #if canImport(MusicKit) && os(iOS)
        ApplicationMusicPlayer.shared.stop()
        #endif
    }

    public static func seekPlayback(to seconds: Double) {
        #if canImport(MusicKit) && os(iOS)
        ApplicationMusicPlayer.shared.playbackTime = seconds
        #endif
    }

    /// 系统播放器当前进度/状态（AppModel 轮询同步界面）。
    public static func playbackSnapshot() -> (time: Double, isPlaying: Bool) {
        #if canImport(MusicKit) && os(iOS)
        let player = ApplicationMusicPlayer.shared
        return (player.playbackTime,
                player.state.playbackStatus == .playing)
        #else
        return (0, false)
        #endif
    }
}
