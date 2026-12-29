import Foundation

/// Audiobookshelf 源（有声书/播客服务器，默认端口 13378）。
/// POST /login 拿 token，之后 Bearer 头；播放/封面用 ?token=。
/// 映射：书/播客条目=专辑，音频文件/单集=曲目，作者=歌手。
/// 没有星标概念：收藏只存本地，刷新不对齐清掉。
public actor AudiobookshelfMusicSource: ServerMusicSource {
    public nonisolated let id: String
    private let baseURL: URL
    private let username: String
    private let password: String
    private let session: URLSession
    private var token: String?
    private var loginTask: Task<String, Error>?
    private var libraryIDs: [String]?

    public init(id: String, baseURL: URL, username: String, password: String,
                session: URLSession = SecureURLSession.shared) throws {
        guard SubsonicMusicSource.isAllowed(baseURL),
              !username.isEmpty, !password.isEmpty else {
            throw MusicSourceError.invalidServerURL
        }
        self.id = id
        self.baseURL = baseURL
        self.username = username
        self.password = password
        self.session = session
    }

    // MARK: - 登录 / 请求

    public func ping() async throws {
        _ = try await authenticate(force: true)
        _ = try await libraries()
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
            base: baseURL, path: "login"))
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("true", forHTTPHeaderField: "x-return-tokens")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "username": username, "password": password
        ])
        let data = try await ServerJSON.send(request, session: session)
        guard let json = ServerJSON.jsonObject(data) else {
            throw MusicSourceError.unauthorized
        }
        let user = ServerJSON.dict(json["user"])
        guard let found = (user?["token"] as? String)
            ?? (user?["accessToken"] as? String)
            ?? (json["accessToken"] as? String), !found.isEmpty else {
            throw MusicSourceError.unauthorized
        }
        token = found
        return found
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
            base: baseURL, path: "api/" + path, query: query))
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue("Bearer \(current)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data = try await ServerJSON.send(request, session: session)
        if data.isEmpty { return nil }
        return ServerJSON.jsonObject(data)
    }

    private func libraries() async throws -> [String] {
        if let libraryIDs { return libraryIDs }
        let data = try await call("libraries")
        let items = ServerJSON.dicts(ServerJSON.dict(data)?["libraries"])
        let ids = items.compactMap { $0["id"] as? String }
        libraryIDs = ids
        return ids
    }

    private func items(libraryID: String, limit: Int, page: Int = 0,
                       sort: String? = nil) async throws
        -> (items: [[String: Any]], total: Int) {
        var query = [
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "page", value: String(page)),
            URLQueryItem(name: "minified", value: "1")
        ]
        if let sort {
            query.append(URLQueryItem(name: "sort", value: sort))
            query.append(URLQueryItem(name: "desc", value: "1"))
        }
        let data = try await call("libraries/\(libraryID)/items", query: query)
        guard let payload = ServerJSON.dict(data) else {
            throw MusicSourceError.malformedResponse
        }
        return (ServerJSON.dicts(payload["results"]),
                Int(ServerJSON.int64(payload["total"]) ?? 0))
    }

    private func allItems(limitPerLibrary: Int, sort: String? = nil) async throws
        -> [[String: Any]] {
        var result: [[String: Any]] = []
        for libraryID in try await libraries() {
            if let fetched = try? await items(
                libraryID: libraryID, limit: limitPerLibrary, sort: sort) {
                result += fetched.items
            }
        }
        return result
    }

    // MARK: - 曲库

    public func recentAlbums(limit: Int) async throws -> [Album] {
        let items = try await allItems(limitPerLibrary: limit, sort: "addedAt")
        return Array(items.compactMap { album(from: $0) }.prefix(limit))
    }

    public func albumTracks(_ album: Album) async throws -> [Track] {
        let data = try await call("items/\(album.sourceAlbumID)", query: [
            URLQueryItem(name: "expanded", value: "1")])
        guard let item = ServerJSON.dict(data) else { return [] }
        return tracks(fromExpandedItem: item)
    }

    public func playlists() async throws -> [Playlist] {
        var result: [Playlist] = []
        for libraryID in try await libraries() {
            guard let data = try? await call("libraries/\(libraryID)/playlists")
            else { continue }
            for item in ServerJSON.dicts(ServerJSON.dict(data)?["playlists"]) {
                guard let pid = item["id"] as? String,
                      let name = item["name"] as? String else { continue }
                result.append(Playlist(
                    sourceID: id, sourcePlaylistID: pid, name: name,
                    songCount: ServerJSON.dicts(item["items"]).count))
            }
        }
        return result
    }

    public func playlistTracks(_ playlist: Playlist) async throws -> [Track] {
        guard let data = try? await call("playlists/\(playlist.sourcePlaylistID)"),
              let payload = ServerJSON.dict(data) else { return [] }
        var result: [Track] = []
        for entry in ServerJSON.dicts(payload["items"]) {
            guard let itemID = entry["libraryItemId"] as? String else { continue }
            let album = Album(sourceID: id, sourceAlbumID: itemID,
                              title: "", artist: "")
            result += (try? await albumTracks(album)) ?? []
        }
        return result
    }

    public func artists() async throws -> [Artist] {
        var seen = Set<String>()
        var result: [Artist] = []
        for libraryID in try await libraries() {
            if let data = try? await call("libraries/\(libraryID)/authors"),
               let authors = ServerJSON.dict(data)?["authors"] as? [[String: Any]],
               !authors.isEmpty {
                for author in authors {
                    guard let name = author["name"] as? String,
                          seen.insert(name).inserted else { continue }
                    result.append(Artist(
                        sourceID: id, sourceArtistID: name, name: name,
                        albumCount: ServerJSON.int64(author["numBooks"]).map(Int.init)))
                }
                continue
            }
            // 作者接口拿不到就从条目作者名推导。
            let items = (try? await items(libraryID: libraryID, limit: 500))?.items ?? []
            for item in items {
                let name = Self.authorName(of: item)
                guard seen.insert(name).inserted else { continue }
                result.append(Artist(sourceID: id, sourceArtistID: name, name: name))
            }
        }
        return result.sorted { $0.name < $1.name }
    }

    public func artistAlbums(_ artist: Artist) async throws -> [Album] {
        let items = try await allItems(limitPerLibrary: 500)
        return items.filter { Self.authorName(of: $0) == artist.name }
            .compactMap { album(from: $0) }
    }

    public func randomSongs(limit: Int) async throws -> [Track] {
        let albums = try await allItems(limitPerLibrary: 100)
        guard let pick = albums.randomElement(),
              let album = album(from: pick) else { return [] }
        return Array(try await albumTracks(album).prefix(limit))
    }

    public func starredTracks() async throws -> [Track] { [] }
    public func setStarred(_ track: Track, starred: Bool) async throws {}

    public func search(_ query: String) async throws -> [Track] {
        try await searchCatalog(query).tracks
    }

    public func searchCatalog(_ query: String) async throws -> SearchCatalog {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return SearchCatalog() }
        var albums: [Album] = []
        var artists: [Artist] = []
        for libraryID in try await libraries() {
            guard let data = try? await call(
                "libraries/\(libraryID)/search", query: [
                    URLQueryItem(name: "q", value: term),
                    URLQueryItem(name: "limit", value: "20")
                ]), let payload = ServerJSON.dict(data) else { continue }
            for key in ["book", "podcast"] {
                for entry in ServerJSON.dicts(payload[key]) {
                    if let item = ServerJSON.dict(entry["libraryItem"]),
                       let mapped = album(from: item) {
                        albums.append(mapped)
                    }
                }
            }
            for author in ServerJSON.dicts(payload["authors"]) {
                if let name = author["name"] as? String {
                    artists.append(Artist(sourceID: id, sourceArtistID: name,
                                          name: name))
                }
            }
        }
        // 搜索结果以书为单位，歌曲取每本书第一轨便于直接播。
        var tracks: [Track] = []
        for album in albums.prefix(10) {
            if let fetched = try? await albumTracks(album),
               let first = fetched.first {
                tracks.append(first)
            }
        }
        return SearchCatalog(tracks: tracks, albums: albums, artists: artists)
    }

    // MARK: - 播放 / 封面

    /// 清 token 重新登录，下一遍取流用新 token。
    public func refreshCredentials() async {
        token = nil
        _ = try? await authenticate(force: true)
    }

    public func streamURL(for track: Track) async throws -> URL {
        guard track.sourceID == id else { throw MusicSourceError.unsupportedTrack }
        let parts = track.sourceTrackID.split(separator: "|", maxSplits: 1)
        guard parts.count == 2 else { throw MusicSourceError.unsupportedTrack }
        let current = try await authenticate()
        return ServerJSON.endpoint(
            base: baseURL,
            path: "api/items/\(parts[0])/file/\(parts[1])",
            query: [URLQueryItem(name: "token", value: current)])
    }

    public func coverURL(coverArtID: String, size: Int) async -> URL? {
        guard let current = try? await authenticate() else { return nil }
        return ServerJSON.endpoint(
            base: baseURL, path: "api/items/\(coverArtID)/cover",
            query: [URLQueryItem(name: "token", value: current),
                    URLQueryItem(name: "width", value: String(max(64, size)))])
    }

    public func cacheVersion(for track: Track) async -> String? {
        "endpoint:\(baseURL.absoluteString)"
    }

    // MARK: - 映射

    private static func authorName(of item: [String: Any]) -> String {
        let metadata = ServerJSON.dict(ServerJSON.dict(item["media"])?["metadata"])
        return (metadata?["authorName"] as? String)
            ?? (metadata?["author"] as? String) ?? "未知作者"
    }

    private func album(from item: [String: Any]) -> Album? {
        guard let itemID = item["id"] as? String else { return nil }
        let media = ServerJSON.dict(item["media"])
        let metadata = ServerJSON.dict(media?["metadata"])
        guard let title = metadata?["title"] as? String else { return nil }
        return Album(
            sourceID: id, sourceAlbumID: itemID, title: title,
            artist: Self.authorName(of: item),
            year: Int((metadata?["publishedYear"] as? String ?? "").prefix(4)),
            coverArtID: itemID,
            songCount: ServerJSON.int64(media?["numTracks"]).map(Int.init)
                ?? ServerJSON.dicts(media?["episodes"]).count)
    }

    private func tracks(fromExpandedItem item: [String: Any]) -> [Track] {
        guard let itemID = item["id"] as? String else { return [] }
        let media = ServerJSON.dict(item["media"])
        let metadata = ServerJSON.dict(media?["metadata"])
        let bookTitle = metadata?["title"] as? String ?? "未知书名"
        let author = Self.authorName(of: item)
        // 有声书：media.tracks[]，每轨 ino 定位文件。
        let audioTracks = ServerJSON.dicts(media?["tracks"])
        if !audioTracks.isEmpty {
            return audioTracks.compactMap { entry in
                guard let ino = ServerJSON.string(entry["ino"]) else { return nil }
                let index = ServerJSON.int64(entry["index"]).map(Int.init)
                return Track(
                    sourceID: id, sourceTrackID: "\(itemID)|\(ino)",
                    title: entry["title"] as? String
                        ?? "\(bookTitle) \(index.map { String($0) } ?? "")",
                    artist: author, album: bookTitle,
                    durationSeconds: ServerJSON.double(entry["duration"]).map { Int($0) },
                    coverArtID: itemID, albumID: itemID, artistID: author,
                    trackNumber: index)
            }
        }
        // 播客：media.episodes[]，单集 audioFile.ino。
        return ServerJSON.dicts(media?["episodes"]).compactMap { episode in
            let audioFile = ServerJSON.dict(episode["audioFile"])
            guard let ino = ServerJSON.string(audioFile?["ino"]) else { return nil }
            return Track(
                sourceID: id, sourceTrackID: "\(itemID)|\(ino)",
                title: episode["title"] as? String ?? bookTitle,
                artist: author, album: bookTitle,
                durationSeconds: ServerJSON.double(audioFile?["duration"]).map { Int($0) },
                coverArtID: itemID, albumID: itemID, artistID: author)
        }
    }
}
