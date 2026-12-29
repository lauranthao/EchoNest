import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// 飞牛音乐（fnOS 自带音乐）源。fnOS 没有公开音乐 API，这里走网页端
/// 私有接口 /music/api/v1：账号密码登录（密码 sha256 后提交）拿
/// userToken，之后请求头 authorization 原样带 token。接口可能随
/// fnOS 更新失效，添加界面已写明。曲库全账号共享，歌单/收藏/播放
/// 历史按账号。token 只在内存不落盘，失效自动重登重试一次。
public actor FeiniuMusicSource: ServerMusicSource {
    public nonisolated let id: String
    private let apiBase: URL
    private let username: String
    private let password: String
    private let session: URLSession
    private var token: String?
    private var loginTask: Task<String, Error>?
    /// FN ID 中继域名要带 Cookie: mode=relay，否则被跳到门户页。
    private let isRelay: Bool

    public init(id: String, baseURL: URL, username: String, password: String,
                session: URLSession = SecureURLSession.shared) throws {
        guard SubsonicMusicSource.isAllowed(baseURL),
              !username.isEmpty, !password.isEmpty else {
            throw MusicSourceError.invalidServerURL
        }
        self.id = id
        self.username = username
        self.password = password
        self.session = session
        // 地址归一：填根地址 / 带 /music / 带全路径都认。
        var path = baseURL.path
        while path.hasSuffix("/") { path.removeLast() }
        var base = baseURL
        if path.hasSuffix("/music/api/v1") {
            // 已是接口地址
        } else if path.hasSuffix("/music") {
            base = base.appendingPathComponent("api").appendingPathComponent("v1")
        } else {
            base = base.appendingPathComponent("music")
                .appendingPathComponent("api").appendingPathComponent("v1")
        }
        self.apiBase = base
        let host = baseURL.host?.lowercased() ?? ""
        self.isRelay = host.hasSuffix(".fnos.net") || host.hasSuffix(".5ddd.com")
            || host.hasSuffix(".trzznas.com")
    }

    // MARK: - 登录 / 请求

    public func ping() async throws {
        _ = try await authenticate(force: true)
        _ = try await call("user/me")
    }

    private func authenticate(force: Bool = false) async throws -> String {
        if !force, let token { return token }
        if let loginTask { return try await loginTask.value }
        let task = Task { [self] in try await self.performLogin() }
        loginTask = task
        defer { loginTask = nil }
        return try await task.value
    }

    private func performLogin() async throws -> String {
        var request = URLRequest(url: ServerJSON.endpoint(
            base: apiBase, path: "user/password-login"))
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if isRelay { request.setValue("mode=relay", forHTTPHeaderField: "Cookie") }
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "username": username,
            "password": Self.sha256Hex(password),
            "deviceId": "echonest-\(username)"
        ])
        let data = try await ServerJSON.send(request, session: session)
        guard let json = ServerJSON.jsonObject(data),
              ServerJSON.int64(json["code"]) == 0,
              let payload = ServerJSON.dict(json["data"]),
              let userToken = payload["userToken"] as? String,
              !userToken.isEmpty else {
            throw MusicSourceError.unauthorized
        }
        token = userToken
        return userToken
    }

    private static func sha256Hex(_ text: String) -> String {
        #if canImport(CryptoKit)
        return SHA256.hash(data: Data(text.utf8))
            .map { String(format: "%02x", $0) }.joined()
        #else
        return text
        #endif
    }

    /// 调接口拿 data。token 失效（99999 / 120001 / HTTP 401）重登重试一次。
    private func call(_ path: String, method: String = "GET",
                      query: [URLQueryItem] = [],
                      body: [String: Any]? = nil) async throws -> Any? {
        do {
            return try await callOnce(path, method: method, query: query, body: body)
        } catch MusicSourceError.unauthorized {
            token = nil
            _ = try await authenticate(force: true)
            return try await callOnce(path, method: method, query: query, body: body)
        }
    }

    private func callOnce(_ path: String, method: String,
                          query: [URLQueryItem],
                          body: [String: Any]?) async throws -> Any? {
        let currentToken = try await authenticate()
        var request = URLRequest(url: ServerJSON.endpoint(
            base: apiBase, path: path, query: query))
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue(currentToken, forHTTPHeaderField: "authorization")
        request.setValue("v1", forHTTPHeaderField: "X-Music-API")
        if isRelay { request.setValue("mode=relay", forHTTPHeaderField: "Cookie") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data = try await ServerJSON.send(request, session: session)
        guard let json = ServerJSON.jsonObject(data) else {
            throw MusicSourceError.malformedResponse
        }
        let code = ServerJSON.int64(json["code"]) ?? -1
        if code == 0 { return json["data"] }
        if code == 99999 || code == 120001 { throw MusicSourceError.unauthorized }
        if code == 100005 { throw MusicSourceError.notFound }
        if code == 100003 { throw MusicSourceError.forbidden }
        throw MusicSourceError.providerError(
            code: Int(code),
            message: json["msg"] as? String ?? "飞牛音乐接口报错（\(code)）")
    }

    private func list(_ path: String, query: [URLQueryItem] = [],
                      page: Int = 1, size: Int = 100) async throws
        -> (items: [[String: Any]], total: Int) {
        let data = try await call(path, query: query + [
            URLQueryItem(name: "page", value: String(page)),
            URLQueryItem(name: "size", value: String(size))
        ])
        guard let payload = ServerJSON.dict(data) else {
            throw MusicSourceError.malformedResponse
        }
        return (ServerJSON.dicts(payload["list"]),
                Int(ServerJSON.int64(payload["total"]) ?? 0))
    }

    // MARK: - 曲库

    public func recentAlbums(limit: Int) async throws -> [Album] {
        do {
            let result = try await list("album/list", query: [
                URLQueryItem(name: "sort", value: "newTrackAddedAt,desc")
            ], size: min(100, max(1, limit)))
            return result.items.compactMap { album(from: $0) }
        } catch MusicSourceError.providerError {
            // 排序字段各版本不一，被拒就退回默认排序。
            let result = try await list("album/list",
                                        size: min(100, max(1, limit)))
            return result.items.compactMap { album(from: $0) }
        }
    }

    public func albumTracks(_ album: Album) async throws -> [Track] {
        let result = try await list("track/album-detail/list", query: [
            URLQueryItem(name: "albumGUID", value: album.sourceAlbumID)
        ], size: 500)
        return result.items.compactMap { track(from: $0) }.sorted {
            ($0.trackNumber ?? 9999, $0.title) < ($1.trackNumber ?? 9999, $1.title)
        }
    }

    public func playlists() async throws -> [Playlist] {
        let result = try await list("playlist/list", size: 200)
        return result.items.compactMap { playlist(from: $0) }
    }

    public func playlistTracks(_ playlist: Playlist) async throws -> [Track] {
        let result = try await list("track/playlist-detail/list", query: [
            URLQueryItem(name: "playlistGUID", value: playlist.sourcePlaylistID),
            URLQueryItem(name: "sort", value: "trackAddedAt,asc")
        ], size: 500)
        return result.items.compactMap { track(from: $0) }
    }

    public func artists() async throws -> [Artist] {
        var all: [Artist] = []
        for page in 1...20 {
            let result = try await list("artist/list", page: page, size: 100)
            all += result.items.compactMap { artist(from: $0) }
            if result.items.count < 100 || all.count >= result.total { break }
        }
        return all
    }

    public func artistAlbums(_ artist: Artist) async throws -> [Album] {
        let result = try await list("album/artist-detail/list", query: [
            URLQueryItem(name: "artistGUID", value: artist.sourceArtistID)
        ], size: 200)
        return result.items.compactMap { album(from: $0) }
    }

    public func randomSongs(limit: Int) async throws -> [Track] {
        let probe = try await list("track/list", size: 1)
        guard probe.total > 0 else { return [] }
        let size = min(100, max(1, limit))
        // 向上取整：最后一页不足 size 时也要算进可选页数，否则永远随机不到尾部。
        let pages = max(1, (probe.total + size - 1) / size)
        let page = Int.random(in: 1...pages)
        let result = try await list("track/list", page: page, size: size)
        return result.items.compactMap { track(from: $0) }.shuffled()
    }

    public func starredTracks() async throws -> [Track] {
        let result = try await list("favorite-track/list", size: 500)
        return result.items.compactMap { track(from: $0) }
    }

    public func setStarred(_ track: Track, starred: Bool) async throws {
        _ = try await call(
            starred ? "favorite-track/create" : "favorite-track/delete",
            method: "POST", body: ["trackGuid": track.sourceTrackID])
    }

    public func search(_ query: String) async throws -> [Track] {
        try await searchCatalog(query).tracks
    }

    public func searchCatalog(_ query: String) async throws -> SearchCatalog {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return SearchCatalog() }
        async let trackResult = list("search/track", query: [
            URLQueryItem(name: "q", value: term)], size: 50)
        async let albumResult = list("search/album", query: [
            URLQueryItem(name: "q", value: term)], size: 20)
        async let artistResult = list("search/artist", query: [
            URLQueryItem(name: "q", value: term)], size: 20)
        return SearchCatalog(
            tracks: try await trackResult.items.compactMap { track(from: $0) },
            albums: try await albumResult.items.compactMap { album(from: $0) },
            artists: try await artistResult.items.compactMap { artist(from: $0) })
    }

    // MARK: - 货架 / 歌单写操作（AppModel 直连用）

    /// 最近播放 / 常听专辑：从播放历史推导（飞牛没有现成货架接口）。
    public func historyAlbums(frequent: Bool, limit: Int) async throws -> [Album] {
        let result = try await list("play-history/list", size: 200)
        var order: [String] = []
        var counts: [String: Int] = [:]
        var albumsByID: [String: Album] = [:]
        for item in result.items {
            // 历史条目可能是 track 本身，也可能包一层 track 字段。
            let trackItem = ServerJSON.dict(item["track"]) ?? item
            guard let mapped = track(from: trackItem),
                  let albumID = mapped.albumID else { continue }
            if albumsByID[albumID] == nil {
                order.append(albumID)
                albumsByID[albumID] = Album(
                    sourceID: id, sourceAlbumID: albumID,
                    title: mapped.album ?? "未知专辑", artist: mapped.artist,
                    coverArtID: mapped.coverArtID)
            }
            counts[albumID, default: 0] += 1
        }
        let ids = frequent
            ? order.sorted { (counts[$0] ?? 0) > (counts[$1] ?? 0) }
            : order
        return ids.prefix(limit).compactMap { albumsByID[$0] }
    }

    public func createPlaylist(name: String, trackIDs: [String]) async throws -> Playlist {
        let data = try await call("playlist/create", method: "POST",
                                  body: ["name": name, "coverId": ""])
        let guid = ServerJSON.dict(data)?["guid"] as? String
            ?? ServerJSON.string(ServerJSON.dict(data)?["guid"]) ?? ""
        guard !guid.isEmpty else { throw MusicSourceError.malformedResponse }
        if !trackIDs.isEmpty {
            try await addToPlaylist(playlistID: guid, trackIDs: trackIDs)
        }
        return Playlist(sourceID: id, sourcePlaylistID: guid, name: name,
                        songCount: trackIDs.count)
    }

    public func renamePlaylist(_ playlist: Playlist, name: String) async throws {
        _ = try await call("playlist/edit", method: "POST", body: [
            "guid": playlist.sourcePlaylistID, "name": name,
            "coverId": playlist.coverArtID ?? ""
        ])
    }

    public func deletePlaylist(_ playlist: Playlist) async throws {
        _ = try await call("playlist/delete", method: "POST",
                           body: ["guid": playlist.sourcePlaylistID])
    }

    public func addToPlaylist(playlistID: String, trackIDs: [String]) async throws {
        _ = try await call("playlist/add-track", method: "POST", body: [
            "guid": playlistID, "trackGUIDs": trackIDs
        ])
    }

    public func removeFromPlaylist(_ playlist: Playlist, index: Int) async throws {
        let tracks = try await playlistTracks(playlist)
        guard tracks.indices.contains(index) else {
            throw MusicSourceError.notFound
        }
        _ = try await call("playlist/remove-track", method: "POST", body: [
            "guid": playlist.sourcePlaylistID,
            "trackGUIDs": [tracks[index].sourceTrackID]
        ])
    }

    // MARK: - 播放 / 封面 / 歌词

    /// 清 token 重新登录，下一遍取流用新 token。
    public func refreshCredentials() async {
        token = nil
        _ = try? await authenticate(force: true)
    }

    public func streamURL(for track: Track) async throws -> URL {
        guard track.sourceID == id else { throw MusicSourceError.unsupportedTrack }
        _ = try await authenticate()
        return ServerJSON.endpoint(base: apiBase, path: "track/stream", query: [
            URLQueryItem(name: "guid", value: track.sourceTrackID)
        ])
    }

    public func streamHeaders(for track: Track) async -> [String: String] {
        guard let current = try? await authenticate() else { return [:] }
        var headers = ["authorization": current]
        if isRelay { headers["Cookie"] = "mode=relay" }
        return headers
    }

    public func coverURL(coverArtID: String, size: Int) async -> URL? {
        if coverArtID.hasPrefix("http") { return URL(string: coverArtID) }
        return ServerJSON.endpoint(base: apiBase, path: "static/cover", query: [
            URLQueryItem(name: "coverId", value: coverArtID),
            URLQueryItem(name: "size", value: String(max(64, size)))
        ])
    }

    public func coverHeaders(coverArtID: String) async -> [String: String] {
        if coverArtID.hasPrefix("http") { return [:] }
        guard let current = try? await authenticate() else { return [:] }
        var headers = ["authorization": current]
        if isRelay { headers["Cookie"] = "mode=relay" }
        return headers
    }

    public func lyrics(for track: Track) async -> Lyrics? {
        guard let data = try? await call("lyric/list", query: [
            URLQueryItem(name: "trackGUID", value: track.sourceTrackID)
        ]) else { return nil }
        // 歌词条目结构各版本不一：递归找像 LRC 的字符串字段。
        var candidates: [String] = []
        func collect(_ value: Any?) {
            if let text = value as? String {
                if text.contains("[") || text.contains("\n") {
                    candidates.append(text)
                }
            } else if let dict = value as? [String: Any] {
                for key in ["content", "lyric", "lyrics", "text", "lrc"] {
                    collect(dict[key])
                }
                for item in dict.values { collect(item) }
            } else if let array = value as? [Any] {
                for item in array { collect(item) }
            }
        }
        collect(data)
        for text in candidates {
            if let parsed = Lyrics.parseSyncedOrPlain(text), !parsed.isEmpty {
                return parsed
            }
        }
        return nil
    }

    public func cacheVersion(for track: Track) async -> String? {
        "endpoint:\(apiBase.absoluteString)"
    }

    // MARK: - 映射

    private func track(from item: [String: Any]) -> Track? {
        guard let guid = ServerJSON.string(item["guid"]),
              let title = item["title"] as? String else { return nil }
        let albumItem = ServerJSON.dict(item["album"])
        let artistItems = ServerJSON.dicts(item["artists"])
        let durationMs = ServerJSON.int64(item["duration"])
        return Track(
            sourceID: id, sourceTrackID: guid, title: title,
            artist: artistItems.first?["name"] as? String ?? "未知艺术家",
            album: albumItem?["name"] as? String,
            durationSeconds: durationMs.map { Int($0 / 1000) },
            coverArtID: ServerJSON.string(item["coverId"])
                ?? ServerJSON.string(albumItem?["coverId"]),
            albumID: ServerJSON.string(albumItem?["guid"]),
            artistID: ServerJSON.string(artistItems.first?["guid"]),
            trackNumber: ServerJSON.int64(item["trackNo"]).map(Int.init),
            genre: (item["genres"] as? [String])?.first)
    }

    private func album(from item: [String: Any]) -> Album? {
        guard let guid = ServerJSON.string(item["guid"]),
              let name = item["name"] as? String else { return nil }
        let artistItems = ServerJSON.dicts(item["artists"])
        let release = item["releaseDate"] as? String ?? ""
        return Album(
            sourceID: id, sourceAlbumID: guid, title: name,
            artist: artistItems.first?["name"] as? String ?? "未知艺术家",
            year: Int(release.prefix(4)),
            coverArtID: ServerJSON.string(item["coverId"]),
            songCount: ServerJSON.int64(item["trackCount"]).map(Int.init))
    }

    private func artist(from item: [String: Any]) -> Artist? {
        guard let guid = ServerJSON.string(item["guid"]),
              let name = item["name"] as? String else { return nil }
        return Artist(
            sourceID: id, sourceArtistID: guid, name: name,
            albumCount: ServerJSON.int64(item["albumCount"]).map(Int.init),
            coverArtID: ServerJSON.string(item["coverId"]))
    }

    private func playlist(from item: [String: Any]) -> Playlist? {
        guard let guid = ServerJSON.string(item["guid"]),
              let name = item["name"] as? String else { return nil }
        return Playlist(
            sourceID: id, sourcePlaylistID: guid, name: name,
            songCount: ServerJSON.int64(item["trackCount"]).map(Int.init),
            coverArtID: ServerJSON.string(item["coverId"]))
    }
}
