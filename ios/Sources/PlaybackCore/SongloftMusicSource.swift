import Foundation

/// Songloft 自托管音乐服务器源（默认端口 58091，账号 admin/admin）。
/// 接口 /api/v1：POST /auth/login 拿 JWT，之后 Bearer 头；播放/封面
/// 用 ?access_token=（AVPlayer 不带自定义头）。专辑/歌手是歌曲分面
/// 聚合（/songs/facets），收藏是内置歌单 id=1。token 只在内存，
/// 401 重登重试一次。
public actor SongloftMusicSource: ServerMusicSource {
    public nonisolated let id: String
    private let apiBase: URL
    private let username: String
    private let password: String
    private let session: URLSession
    private var token: String?
    private var loginTask: Task<String, Error>?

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
        var path = baseURL.path
        while path.hasSuffix("/") { path.removeLast() }
        if path.hasSuffix("/api/v1") {
            self.apiBase = baseURL
        } else {
            self.apiBase = baseURL.appendingPathComponent("api")
                .appendingPathComponent("v1")
        }
    }

    // MARK: - 登录 / 请求

    public func ping() async throws {
        _ = try await authenticate(force: true)
        _ = try await call("songs", query: [
            URLQueryItem(name: "limit", value: "1")])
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
            base: apiBase, path: "auth/login"))
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "username": username, "password": password
        ])
        let data: Data
        do {
            data = try await ServerJSON.send(request, session: session)
        } catch MusicSourceError.unauthorized {
            throw MusicSourceError.unauthorized
        }
        guard let json = ServerJSON.jsonObject(data),
              let access = json["access_token"] as? String, !access.isEmpty
        else { throw MusicSourceError.unauthorized }
        token = access
        return access
    }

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
        let current = try await authenticate()
        var request = URLRequest(url: ServerJSON.endpoint(
            base: apiBase, path: path, query: query))
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue("Bearer \(current)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data = try await ServerJSON.send(request, session: session)
        if data.isEmpty { return nil }
        if let json = ServerJSON.jsonObject(data) {
            if let message = json["error"] as? String {
                throw MusicSourceError.providerError(code: 0, message: message)
            }
            return json
        }
        return String(data: data, encoding: .utf8)
    }

    private func songs(query: [URLQueryItem]) async throws -> [[String: Any]] {
        let data = try await call("songs", query: query)
        guard let payload = ServerJSON.dict(data) else {
            throw MusicSourceError.malformedResponse
        }
        return ServerJSON.dicts(payload["songs"])
    }

    private func facets(field: String, keyword: String? = nil,
                        limit: Int) async throws -> [[String: Any]] {
        var query = [
            URLQueryItem(name: "field", value: field),
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "sort", value: "name"),
            URLQueryItem(name: "order", value: "asc")
        ]
        if let keyword { query.append(URLQueryItem(name: "keyword", value: keyword)) }
        let data = try await call("songs/facets", query: query)
        guard let payload = ServerJSON.dict(data) else {
            throw MusicSourceError.malformedResponse
        }
        return ServerJSON.dicts(payload["facets"])
    }

    // MARK: - 曲库

    public func recentAlbums(limit: Int) async throws -> [Album] {
        let items = try await songs(query: [
            URLQueryItem(name: "sort", value: "added_at"),
            URLQueryItem(name: "order", value: "desc"),
            URLQueryItem(name: "limit", value: "200")
        ])
        return Self.albums(fromSongs: items.compactMap { track(from: $0) },
                           sourceID: id, limit: limit)
    }

    public func albumTracks(_ album: Album) async throws -> [Track] {
        let items = try await songs(query: [
            URLQueryItem(name: "album", value: album.title),
            URLQueryItem(name: "limit", value: "500")
        ])
        return items.compactMap { track(from: $0) }
            .filter { $0.artist == album.artist || album.artist == "未知艺术家" }
    }

    public func playlists() async throws -> [Playlist] {
        let data = try await call("playlists")
        let items: [[String: Any]]
        if let payload = ServerJSON.dict(data) {
            items = ServerJSON.dicts(payload["playlists"])
        } else { items = [] }
        return items.compactMap { item -> Playlist? in
            // 内置收藏/电台收藏不重复展示（收藏走我喜欢）。
            let labels = item["labels"] as? [String] ?? []
            if labels.contains("built_in") { return nil }
            guard let pid = ServerJSON.string(item["id"]),
                  let name = item["name"] as? String else { return nil }
            return Playlist(
                sourceID: id, sourcePlaylistID: pid, name: name,
                songCount: ServerJSON.int64(item["song_count"]).map(Int.init),
                coverArtID: item["cover_url"] as? String)
        }
    }

    public func playlistTracks(_ playlist: Playlist) async throws -> [Track] {
        let data = try await call("playlists/\(playlist.sourcePlaylistID)/songs",
                                  query: [URLQueryItem(name: "limit", value: "1000")])
        guard let payload = ServerJSON.dict(data) else { return [] }
        return ServerJSON.dicts(payload["songs"]).compactMap { track(from: $0) }
    }

    public func artists() async throws -> [Artist] {
        let items = try await facets(field: "artist", limit: 2000)
        return items.compactMap { item in
            guard let name = item["value"] as? String, !name.isEmpty else { return nil }
            return Artist(sourceID: id, sourceArtistID: name, name: name,
                          coverArtID: item["cover_url"] as? String)
        }
    }

    public func artistAlbums(_ artist: Artist) async throws -> [Album] {
        let items = try await songs(query: [
            URLQueryItem(name: "artist", value: artist.name),
            URLQueryItem(name: "limit", value: "500")
        ])
        return Self.albums(fromSongs: items.compactMap { track(from: $0) },
                           sourceID: id, limit: 200)
    }

    public func randomSongs(limit: Int) async throws -> [Track] {
        let data = try await call("songs/random", query: [
            URLQueryItem(name: "limit", value: String(min(100, max(1, limit))))])
        guard let payload = ServerJSON.dict(data) else { return [] }
        return ServerJSON.dicts(payload["songs"]).compactMap { track(from: $0) }
    }

    public func starredTracks() async throws -> [Track] {
        // 内置收藏歌单 id=1。
        let data = try await call("playlists/1/songs", query: [
            URLQueryItem(name: "limit", value: "1000")])
        guard let payload = ServerJSON.dict(data) else { return [] }
        return ServerJSON.dicts(payload["songs"]).compactMap { track(from: $0) }
    }

    public func setStarred(_ track: Track, starred: Bool) async throws {
        guard let songID = Int64(track.sourceTrackID) else {
            throw MusicSourceError.unsupportedTrack
        }
        if starred {
            _ = try await call("playlists/1/songs", method: "POST",
                               body: ["song_ids": [songID]])
        } else {
            _ = try await call("playlists/1/songs/\(songID)", method: "DELETE")
        }
    }

    public func search(_ query: String) async throws -> [Track] {
        try await searchCatalog(query).tracks
    }

    public func searchCatalog(_ query: String) async throws -> SearchCatalog {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return SearchCatalog() }
        async let trackItems = songs(query: [
            URLQueryItem(name: "keyword", value: term),
            URLQueryItem(name: "limit", value: "50")])
        async let albumFacets = facets(field: "album", keyword: term, limit: 20)
        async let artistFacets = facets(field: "artist", keyword: term, limit: 20)
        let tracks = try await trackItems.compactMap { track(from: $0) }
        let albums = try await albumFacets.compactMap { item -> Album? in
            guard let name = item["value"] as? String, !name.isEmpty else { return nil }
            let artist = tracks.first { $0.album == name }?.artist ?? "未知艺术家"
            return Album(sourceID: id, sourceAlbumID: "\(artist)|\(name)",
                         title: name, artist: artist,
                         coverArtID: item["cover_url"] as? String,
                         songCount: ServerJSON.int64(item["count"]).map(Int.init))
        }
        let artists = try await artistFacets.compactMap { item -> Artist? in
            guard let name = item["value"] as? String, !name.isEmpty else { return nil }
            return Artist(sourceID: id, sourceArtistID: name, name: name,
                          coverArtID: item["cover_url"] as? String)
        }
        return SearchCatalog(tracks: tracks, albums: albums, artists: artists)
    }

    // MARK: - 歌单写操作（AppModel 直连用）

    public func createPlaylist(name: String, trackIDs: [String]) async throws -> Playlist {
        let data = try await call("playlists", method: "POST",
                                  body: ["name": name, "type": "normal"])
        guard let payload = ServerJSON.dict(data),
              let pid = ServerJSON.string(payload["id"]) else {
            throw MusicSourceError.malformedResponse
        }
        if !trackIDs.isEmpty {
            try await addToPlaylist(playlistID: pid, trackIDs: trackIDs)
        }
        return Playlist(sourceID: id, sourcePlaylistID: pid, name: name,
                        songCount: trackIDs.count)
    }

    public func renamePlaylist(_ playlist: Playlist, name: String) async throws {
        _ = try await call("playlists/\(playlist.sourcePlaylistID)",
                           method: "PUT", body: ["name": name])
    }

    public func deletePlaylist(_ playlist: Playlist) async throws {
        _ = try await call("playlists/\(playlist.sourcePlaylistID)", method: "DELETE")
    }

    public func addToPlaylist(playlistID: String, trackIDs: [String]) async throws {
        let ids = trackIDs.compactMap { Int64($0) }
        guard !ids.isEmpty else { throw MusicSourceError.unsupportedTrack }
        _ = try await call("playlists/\(playlistID)/songs", method: "POST",
                           body: ["song_ids": ids])
    }

    public func removeFromPlaylist(_ playlist: Playlist, index: Int) async throws {
        let tracks = try await playlistTracks(playlist)
        guard tracks.indices.contains(index) else { throw MusicSourceError.notFound }
        _ = try await call(
            "playlists/\(playlist.sourcePlaylistID)/songs/\(tracks[index].sourceTrackID)",
            method: "DELETE")
    }

    /// 最近播放/常听：播放历史接口形状不稳，退回最近添加专辑，不造假数据。
    public func historyAlbums(frequent: Bool, limit: Int) async throws -> [Album] {
        try await recentAlbums(limit: limit)
    }

    // MARK: - 播放 / 封面 / 歌词

    /// 清 token 重新登录，下一遍取流用新 token。
    public func refreshCredentials() async {
        token = nil
        _ = try? await authenticate(force: true)
    }

    public func streamURL(for track: Track) async throws -> URL {
        guard track.sourceID == id else { throw MusicSourceError.unsupportedTrack }
        let current = try await authenticate()
        return ServerJSON.endpoint(
            base: apiBase, path: "songs/\(track.sourceTrackID)/play",
            query: [URLQueryItem(name: "access_token", value: current)])
    }

    public func coverURL(coverArtID: String, size: Int) async -> URL? {
        guard let current = try? await authenticate() else { return nil }
        if coverArtID.hasPrefix("http") {
            return URL(string: coverArtID)
        }
        // cover_url 可能是 /api/v1/songs/{id}/cover 相对路径。
        var text = coverArtID
        if text.hasPrefix("/") {
            let origin = "\(apiBase.scheme ?? "http")://\(apiBase.host ?? "")"
                + (apiBase.port.map { ":\($0)" } ?? "")
            text = origin + text
        } else if !text.contains("/") {
            text = ServerJSON.endpoint(
                base: apiBase, path: "songs/\(text)/cover").absoluteString
        } else {
            text = ServerJSON.endpoint(base: apiBase, path: text).absoluteString
        }
        guard var components = URLComponents(string: text) else { return nil }
        var query = components.queryItems ?? []
        query.append(URLQueryItem(name: "access_token", value: current))
        components.queryItems = query
        return components.url
    }

    public func lyrics(for track: Track) async -> Lyrics? {
        guard let data = try? await call("songs/\(track.sourceTrackID)/lyric")
        else { return nil }
        if let text = data as? String {
            return Lyrics.parseSyncedOrPlain(text)
        }
        if let payload = ServerJSON.dict(data) {
            for key in ["lyric", "lyrics", "content", "text", "lrc"] {
                if let text = payload[key] as? String,
                   let parsed = Lyrics.parseSyncedOrPlain(text), !parsed.isEmpty {
                    return parsed
                }
            }
        }
        return nil
    }

    public func cacheVersion(for track: Track) async -> String? {
        "endpoint:\(apiBase.absoluteString)"
    }

    // MARK: - 映射

    private func track(from item: [String: Any]) -> Track? {
        guard let songID = ServerJSON.string(item["id"]),
              let title = item["title"] as? String else { return nil }
        let artist = item["artist"] as? String ?? "未知艺术家"
        let album = item["album"] as? String
        let trackText = item["track"] as? String ?? ""
        return Track(
            sourceID: id, sourceTrackID: songID, title: title, artist: artist,
            album: album,
            durationSeconds: ServerJSON.double(item["duration"]).map { Int($0) },
            coverArtID: (item["cover_url"] as? String) ?? songID,
            albumID: album.map { "\(artist)|\($0)" },
            artistID: artist,
            trackNumber: Int(trackText.split(separator: "/").first ?? ""),
            year: ServerJSON.int64(item["year"]).map(Int.init),
            genre: item["genre"] as? String)
    }

    private static func albums(fromSongs tracks: [Track], sourceID: String,
                               limit: Int) -> [Album] {
        var seen = Set<String>()
        var result: [Album] = []
        for track in tracks {
            guard let album = track.album, !album.isEmpty else { continue }
            let key = "\(track.artist)|\(album)"
            guard seen.insert(key).inserted else { continue }
            result.append(Album(
                sourceID: sourceID, sourceAlbumID: key, title: album,
                artist: track.artist, year: track.year,
                coverArtID: track.coverArtID))
            if result.count >= limit { break }
        }
        return result
    }
}
