import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// Jellyfin / Emby 原生协议源：AuthenticateByName 登录（允许空密码，
/// demo/无密码账号），token 只在内存不落盘，401 清 token 重登重试。
/// 与 Subsonic 一样作为 ServerMusicSource 进多服务器体系。
public actor JellyfinMusicSource: ServerMusicSource {
    public nonisolated let id: String
    private let baseURL: URL
    private let username: String
    private let password: String
    private let session: URLSession
    private var accessToken: String?
    private var userID: String?
    private var loginTask: Task<(token: String, userID: String), Error>?

    public init(id: String, baseURL: URL, username: String, password: String,
                isEmby: Bool = false,
                session: URLSession = SecureURLSession.shared) throws {
        guard SubsonicMusicSource.isAllowed(baseURL), !username.isEmpty else {
            throw MusicSourceError.invalidServerURL
        }
        self.id = id
        // Emby 接口在 /emby 前缀下；用户填根地址自动补，填了不重复补。
        if isEmby, baseURL.lastPathComponent.lowercased() != "emby" {
            self.baseURL = baseURL.appendingPathComponent("emby")
        } else {
            self.baseURL = baseURL
        }
        self.username = username
        self.password = password
        self.session = session
    }

    private var deviceID: String {
        let raw = baseURL.absoluteString + "|" + username
        #if canImport(CryptoKit)
        let digest = SHA256.hash(data: Data(raw.utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        #else
        return "echonest-device"
        #endif
    }

    private var clientHeader: String {
        "MediaBrowser Client=\"EchoNest\", Device=\"iPhone\", "
            + "DeviceId=\"\(deviceID)\", Version=\"0.1.1\""
    }

    // MARK: - 登录

    public func ping() async throws {
        _ = try await authenticate(force: true)
    }

    private func authenticate(force: Bool = false) async throws -> (token: String, userID: String) {
        if !force, let accessToken, let userID {
            return (accessToken, userID)
        }
        if let loginTask {
            return try await loginTask.value
        }
        let task = Task { [self] in
            try await self.performLogin()
        }
        loginTask = task
        defer { loginTask = nil }
        return try await task.value
    }

    private func performLogin() async throws -> (token: String, userID: String) {
        var request = URLRequest(url: endpoint("Users/AuthenticateByName"))
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(clientHeader, forHTTPHeaderField: "Authorization")
        request.setValue(clientHeader, forHTTPHeaderField: "X-Emby-Authorization")
        // 空密码也要发 Pw:""，Jellyfin 无密码账号/demo 场景靠这个登录。
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "Username": username,
            "Pw": password
        ])
        let data = try await send(request, authenticated: false)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["AccessToken"] as? String, !token.isEmpty,
              let user = json["User"] as? [String: Any],
              let uid = user["Id"] as? String, !uid.isEmpty else {
            throw MusicSourceError.malformedResponse
        }
        accessToken = token
        userID = uid
        return (token, uid)
    }

    private func endpoint(_ path: String, query: [URLQueryItem] = []) -> URL {
        var url = baseURL
        for part in path.split(separator: "/") {
            url.appendPathComponent(String(part))
        }
        guard !query.isEmpty,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return url }
        components.queryItems = query
        return components.url ?? url
    }

    /// 发请求：非 2xx 先抛分类错误，取消透传，解析失败由调用方抛 malformed。
    private func send(_ request: URLRequest, authenticated: Bool = true) async throws -> Data {
        var req = request
        if authenticated {
            let (token, _) = try await authenticate()
            req.setValue("\(clientHeader), Token=\"\(token)\"",
                         forHTTPHeaderField: "Authorization")
            req.setValue(token, forHTTPHeaderField: "X-Emby-Token")
        }
        do {
            let (data, response) = try await session.echoData(for: req)
            guard let http = response as? HTTPURLResponse else {
                throw MusicSourceError.malformedResponse
            }
            guard (200..<300).contains(http.statusCode) else {
                throw MusicSourceError.forHTTPStatus(http.statusCode)
            }
            return data
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as MusicSourceError {
            throw error
        } catch {
            throw MusicSourceError.serverUnavailable
        }
    }

    /// 401 清 token 重登后重试一次。
    private func authorizedData(_ makeRequest: (String) -> URLRequest) async throws -> Data {
        let (_, uid) = try await authenticate()
        do {
            return try await send(makeRequest(uid))
        } catch MusicSourceError.unauthorized {
            accessToken = nil
            userID = nil
            let (_, freshUID) = try await authenticate(force: true)
            return try await send(makeRequest(freshUID))
        }
    }

    private func items(query: [URLQueryItem]) async throws -> [[String: Any]] {
        let data = try await authorizedData { uid in
            var req = URLRequest(url: endpoint("Users/\(uid)/Items", query: query))
            req.timeoutInterval = 20
            return req
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["Items"] as? [[String: Any]] else {
            throw MusicSourceError.malformedResponse
        }
        return items
    }

    private static let itemFields = "Genres,ProductionYear,ChildCount"

    // MARK: - 曲库

    public func recentAlbums(limit: Int) async throws -> [Album] {
        let items = try await items(query: [
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "IncludeItemTypes", value: "MusicAlbum"),
            URLQueryItem(name: "SortBy", value: "DateCreated"),
            URLQueryItem(name: "SortOrder", value: "Descending"),
            URLQueryItem(name: "Limit", value: String(min(100, max(1, limit)))),
            URLQueryItem(name: "Fields", value: Self.itemFields)
        ])
        return items.compactMap { album(from: $0) }
    }

    public func albumTracks(_ album: Album) async throws -> [Track] {
        let items = try await items(query: [
            URLQueryItem(name: "ParentId", value: album.sourceAlbumID),
            URLQueryItem(name: "IncludeItemTypes", value: "Audio"),
            URLQueryItem(name: "SortBy", value: "ParentIndexNumber,IndexNumber,SortName"),
            URLQueryItem(name: "Fields", value: Self.itemFields)
        ])
        return items.compactMap { track(from: $0) }
    }

    public func playlists() async throws -> [Playlist] {
        let items = try await items(query: [
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "IncludeItemTypes", value: "Playlist"),
            URLQueryItem(name: "SortBy", value: "SortName"),
            URLQueryItem(name: "Fields", value: Self.itemFields)
        ])
        return items.compactMap { playlist(from: $0) }
    }

    public func playlistTracks(_ playlist: Playlist) async throws -> [Track] {
        let items = try await items(query: [
            URLQueryItem(name: "ParentId", value: playlist.sourcePlaylistID),
            URLQueryItem(name: "IncludeItemTypes", value: "Audio"),
            URLQueryItem(name: "Fields", value: Self.itemFields)
        ])
        return items.compactMap { track(from: $0) }
    }

    public func artists() async throws -> [Artist] {
        let data = try await authorizedData { _ in
            var req = URLRequest(url: endpoint("Artists", query: [
                URLQueryItem(name: "Limit", value: "500"),
                URLQueryItem(name: "SortBy", value: "SortName"),
                URLQueryItem(name: "Fields", value: Self.itemFields)
            ]))
            req.timeoutInterval = 20
            return req
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["Items"] as? [[String: Any]] else {
            throw MusicSourceError.malformedResponse
        }
        return items.compactMap { artist(from: $0) }
    }

    public func artistAlbums(_ artist: Artist) async throws -> [Album] {
        let items = try await items(query: [
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "IncludeItemTypes", value: "MusicAlbum"),
            URLQueryItem(name: "AlbumArtistIds", value: artist.sourceArtistID),
            URLQueryItem(name: "SortBy", value: "ProductionYear,SortName"),
            URLQueryItem(name: "Fields", value: Self.itemFields)
        ])
        return items.compactMap { album(from: $0) }
    }

    public func randomSongs(limit: Int) async throws -> [Track] {
        let items = try await items(query: [
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "IncludeItemTypes", value: "Audio"),
            URLQueryItem(name: "SortBy", value: "Random"),
            URLQueryItem(name: "Limit", value: String(min(100, max(1, limit)))),
            URLQueryItem(name: "Fields", value: Self.itemFields)
        ])
        return items.compactMap { track(from: $0) }
    }

    public func starredTracks() async throws -> [Track] {
        let items = try await items(query: [
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "IncludeItemTypes", value: "Audio"),
            URLQueryItem(name: "Filters", value: "IsFavorite"),
            URLQueryItem(name: "Fields", value: Self.itemFields)
        ])
        return items.compactMap { track(from: $0) }
    }

    public func setStarred(_ track: Track, starred: Bool) async throws {
        _ = try await authorizedData { uid in
            var req = URLRequest(
                url: endpoint("Users/\(uid)/FavoriteItems/\(track.sourceTrackID)"))
            req.httpMethod = starred ? "POST" : "DELETE"
            req.timeoutInterval = 20
            return req
        }
    }

    public func scrobble(_ track: Track, submission: Bool) async {
        let path = submission ? "Sessions/Playing/Stopped" : "Sessions/Playing"
        _ = try? await authorizedData { _ in
            var req = URLRequest(url: endpoint(path))
            req.httpMethod = "POST"
            req.timeoutInterval = 10
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: [
                "ItemId": track.sourceTrackID,
                "CanSeek": true
            ])
            return req
        }
    }

    // MARK: - 搜索

    public func cacheVersion(for track: Track) async -> String? {
        "endpoint:\(baseURL.absoluteString)"
    }

    public func search(_ query: String) async throws -> [Track] {
        try await searchCatalog(query).tracks
    }

    public func searchCatalog(_ query: String) async throws -> SearchCatalog {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return SearchCatalog() }
        async let trackItems = items(query: [
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "IncludeItemTypes", value: "Audio"),
            URLQueryItem(name: "SearchTerm", value: normalized),
            URLQueryItem(name: "Limit", value: "50"),
            URLQueryItem(name: "Fields", value: Self.itemFields)
        ])
        async let albumItems = items(query: [
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "IncludeItemTypes", value: "MusicAlbum"),
            URLQueryItem(name: "SearchTerm", value: normalized),
            URLQueryItem(name: "Limit", value: "20"),
            URLQueryItem(name: "Fields", value: Self.itemFields)
        ])
        async let artistItems = items(query: [
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "IncludeItemTypes", value: "MusicArtist"),
            URLQueryItem(name: "SearchTerm", value: normalized),
            URLQueryItem(name: "Limit", value: "20"),
            URLQueryItem(name: "Fields", value: Self.itemFields)
        ])
        return SearchCatalog(
            tracks: try await trackItems.compactMap { track(from: $0) },
            albums: try await albumItems.compactMap { album(from: $0) },
            artists: try await artistItems.compactMap { artist(from: $0) })
    }

    // MARK: - 播放 / 封面 / 歌词

    /// 清 token 重新登录，下一遍取流用新 token。
    public func refreshCredentials() async {
        accessToken = nil
        userID = nil
        _ = try? await authenticate(force: true)
    }

    public func streamURL(for track: Track) async throws -> URL {
        guard track.sourceID == id else { throw MusicSourceError.unsupportedTrack }
        let (token, _) = try await authenticate()
        // static=true 直链原文件，token 带 api_key（AVPlayer 不带自定义头）。
        return endpoint("Audio/\(track.sourceTrackID)/stream", query: [
            URLQueryItem(name: "static", value: "true"),
            URLQueryItem(name: "api_key", value: token)
        ])
    }

    public func coverURL(coverArtID: String, size: Int) async -> URL? {
        guard let (token, _) = try? await authenticate() else { return nil }
        return endpoint("Items/\(coverArtID)/Images/Primary", query: [
            URLQueryItem(name: "maxWidth", value: String(max(64, size))),
            URLQueryItem(name: "quality", value: "90"),
            URLQueryItem(name: "api_key", value: token)
        ])
    }

    public func lyrics(for track: Track) async -> Lyrics? {
        guard let data = try? await authorizedData({ _ in
            var req = URLRequest(url: endpoint("Audio/\(track.sourceTrackID)/Lyrics"))
            req.timeoutInterval = 15
            return req
        }),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawLines = json["Lyrics"] as? [[String: Any]],
              !rawLines.isEmpty else { return nil }
        // Start 是 ticks（100ns）。全部有 Start 才同步，否则静态展示。
        if rawLines.allSatisfy({ Self.int64($0["Start"]) != nil }) {
            let lines = rawLines.map {
                LyricLine(time: Double(Self.int64($0["Start"]) ?? 0) / 10_000_000.0,
                          text: $0["Text"] as? String ?? "")
            }
            return Lyrics(lines: lines, isSynced: true)
        }
        let plain = rawLines.map {
            LyricLine(time: 0, text: $0["Text"] as? String ?? "")
        }.filter { !$0.text.isEmpty }
        return plain.isEmpty ? nil : Lyrics(lines: plain, isSynced: false)
    }

    // MARK: - 映射

    private func track(from item: [String: Any]) -> Track? {
        guard let itemID = item["Id"] as? String,
              let name = item["Name"] as? String else { return nil }
        let artists = item["Artists"] as? [String] ?? []
        let albumArtist = item["AlbumArtist"] as? String
        let artistItems = item["ArtistItems"] as? [[String: Any]] ?? []
        let albumID = item["AlbumId"] as? String
        let ticks = Self.int64(item["RunTimeTicks"])
        return Track(
            sourceID: id, sourceTrackID: itemID, title: name,
            artist: artists.first ?? albumArtist ?? "未知艺术家",
            album: item["Album"] as? String,
            durationSeconds: ticks.map { Int($0 / 10_000_000) },
            coverArtID: albumID ?? itemID,
            albumID: albumID,
            artistID: artistItems.first?["Id"] as? String,
            trackNumber: Self.int64(item["IndexNumber"]).map(Int.init),
            year: Self.int64(item["ProductionYear"]).map(Int.init),
            genre: (item["Genres"] as? [String])?.first)
    }

    private func album(from item: [String: Any]) -> Album? {
        guard let itemID = item["Id"] as? String,
              let name = item["Name"] as? String else { return nil }
        let artists = item["Artists"] as? [String] ?? []
        return Album(
            sourceID: id, sourceAlbumID: itemID, title: name,
            artist: item["AlbumArtist"] as? String ?? artists.first ?? "未知艺术家",
            year: Self.int64(item["ProductionYear"]).map(Int.init),
            coverArtID: itemID,
            songCount: Self.int64(item["ChildCount"]).map(Int.init))
    }

    private func playlist(from item: [String: Any]) -> Playlist? {
        guard let itemID = item["Id"] as? String,
              let name = item["Name"] as? String else { return nil }
        return Playlist(
            sourceID: id, sourcePlaylistID: itemID, name: name,
            songCount: Self.int64(item["ChildCount"]).map(Int.init),
            coverArtID: itemID)
    }

    private func artist(from item: [String: Any]) -> Artist? {
        guard let itemID = item["Id"] as? String,
              let name = item["Name"] as? String else { return nil }
        return Artist(sourceID: id, sourceArtistID: itemID, name: name,
                      coverArtID: itemID)
    }

    static func int64(_ value: Any?) -> Int64? {
        if let number = value as? NSNumber { return number.int64Value }
        if let text = value as? String { return Int64(text) }
        return nil
    }
}
