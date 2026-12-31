import Foundation

/// Plex Media Server 原生协议源：X-Plex-Token 鉴权（token 由用户从
/// Plex 网页端/账号里取得后填入，App 层存 Keychain，本类只在内存持有，
/// 不落盘、不打日志）。与 Subsonic / Jellyfin 一样作为 ServerMusicSource
/// 进多服务器体系；ServerKind / sourceID 前缀的接入不在本文件内。
///
/// 接口面（均为 Plex 官方 HTTP API，Accept: application/json）：
/// - 音乐库：GET /library/sections，取 type == "artist" 的 section；
///   库内列表 GET /library/sections/{id}/all?type=8|9|10（歌手/专辑/歌曲），
///   X-Plex-Container-Start/Size 分页。
/// - 搜索：GET /library/sections/{id}/search?query=，按 Metadata.type 分流。
/// - 专辑/歌手子项：GET /library/metadata/{ratingKey}/children。
/// - 歌单：GET /playlists?playlistType=audio、/playlists/{id}/items。
/// - 播放：先 GET /library/metadata/{ratingKey} 取 Media.Part.id，
///   再拼 /library/parts/{partId}/file?X-Plex-Token= 直链原文件
///   （AVPlayer 不带自定义头，token 只能进 query；URL 含 token，
///   调用方不得记录或持久化）。
/// - 封面：/library/metadata/{ratingKey}/thumb?X-Plex-Token=。
/// - 收藏：Plex 没有 favorite 概念，用用户评分代替——
///   PUT /:/rate?key=&identifier=com.plexapp.plugins.library&rating=10
///   为收藏、rating=-1 清除评分；starredTracks 取 userRating >= 8。
/// - 歌词：尽力而为，读 metadata 里 streamType == 4 的歌词流
///   （/library/streams/{id}），没有就返回 nil（见 lyrics 注释）。
public actor PlexMusicSource: ServerMusicSource {
    public nonisolated let id: String
    private let baseURL: URL
    private let token: String
    private let session: URLSession
    /// 音乐 section id 缓存（ping/首次曲库请求时填充）。
    private var musicSectionIDs: [String]?
    /// ratingKey -> Part id，播放直链用，避免每首歌多一次 metadata 请求。
    private var partIDByTrackID: [String: String] = [:]

    /// - Parameter token: X-Plex-Token。为空或 baseURL 不合规
    ///   （https，或局域网 http，与其他服务器源同一策略）直接抛
    ///   invalidServerURL，不等到请求时才失败。
    public init(id: String, baseURL: URL, token: String,
                session: URLSession = SecureURLSession.shared) throws {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SubsonicMusicSource.isAllowed(baseURL), !trimmed.isEmpty else {
            throw MusicSourceError.invalidServerURL
        }
        self.id = id
        self.baseURL = baseURL
        self.token = trimmed
        self.session = session
    }

    // MARK: - 基础请求

    /// 拼 endpoint。手动拼 path 而不用 appendPathComponent，
    /// 因为 /:/rate 这类路径里的冒号不能被百分号编码。
    /// baseURL 带路径前缀（反向代理子路径）时保留前缀。
    private func endpoint(_ path: String, query: [URLQueryItem] = []) -> URL {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        var prefix = components?.path ?? ""
        while prefix.hasSuffix("/") { prefix.removeLast() }
        components?.path = prefix + "/" + path
        components?.queryItems = query.isEmpty ? nil : query
        return components?.url ?? baseURL
    }

    private func makeRequest(_ path: String, query: [URLQueryItem] = [],
                             method: String = "GET") -> URLRequest {
        var request = URLRequest(url: endpoint(path, query: query))
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue(token, forHTTPHeaderField: "X-Plex-Token")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("EchoNest-iOS", forHTTPHeaderField: "X-Plex-Client-Identifier")
        request.setValue("EchoNest", forHTTPHeaderField: "X-Plex-Product")
        request.setValue("0.1.1", forHTTPHeaderField: "X-Plex-Version")
        request.setValue("iOS", forHTTPHeaderField: "X-Plex-Platform")
        return request
    }

    /// 发请求：非 2xx 抛分类错误，取消透传，其余网络错归 serverUnavailable。
    private func send(_ request: URLRequest) async throws -> Data {
        do {
            let (data, response) = try await session.echoData(for: request)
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

    /// 取 MediaContainer 字典；结构不对抛 malformedResponse。
    private func container(_ path: String,
                           query: [URLQueryItem] = []) async throws -> [String: Any] {
        let data = try await send(makeRequest(path, query: query))
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let container = json["MediaContainer"] as? [String: Any] else {
            throw MusicSourceError.malformedResponse
        }
        return container
    }

    private func metadataItems(_ path: String,
                               query: [URLQueryItem] = []) async throws -> [[String: Any]] {
        let page = try await container(path, query: query)
        return page["Metadata"] as? [[String: Any]] ?? []
    }

    // MARK: - 音乐库 section

    public func ping() async throws {
        let sections = try await musicSections(forceRefresh: true)
        // 连得上但没有音乐库，对本 App 等于不可用，如实报不存在，
        // 不让用户对着空曲库猜。
        guard !sections.isEmpty else { throw MusicSourceError.notFound }
    }

    private func musicSections(forceRefresh: Bool = false) async throws -> [String] {
        if !forceRefresh, let musicSectionIDs { return musicSectionIDs }
        let page = try await container("library/sections")
        let directories = page["Directory"] as? [[String: Any]] ?? []
        // 音乐库的 section type 是 "artist"（Plex 历史命名）。
        let ids = directories.compactMap { directory -> String? in
            guard directory["type"] as? String == "artist" else { return nil }
            return Self.string(directory["key"])
        }
        musicSectionIDs = ids
        return ids
    }

    /// 某 section 内按 type 分页拉列表。limit 为上限（跨 section 合并后再截）。
    /// type：8 歌手、9 专辑、10 歌曲。
    private func sectionItems(sectionID: String, type: Int, sort: String?,
                              limit: Int) async throws -> [[String: Any]] {
        var collected: [[String: Any]] = []
        var start = 0
        while collected.count < limit {
            let pageSize = min(500, limit - collected.count)
            var query = [
                URLQueryItem(name: "type", value: String(type)),
                URLQueryItem(name: "X-Plex-Container-Start", value: String(start)),
                URLQueryItem(name: "X-Plex-Container-Size", value: String(pageSize))
            ]
            if let sort { query.append(URLQueryItem(name: "sort", value: sort)) }
            let page = try await container(
                "library/sections/\(sectionID)/all", query: query)
            let items = page["Metadata"] as? [[String: Any]] ?? []
            collected.append(contentsOf: items)
            let total = Self.int(page["totalSize"]) ?? collected.count
            if items.count < pageSize || collected.count >= total { break }
            start += items.count
        }
        return collected
    }

    /// 所有音乐 section 合并拉取，按 ratingKey 去重。
    private func allSectionItems(type: Int, sort: String?,
                                 limit: Int) async throws -> [[String: Any]] {
        var seen = Set<String>()
        var merged: [[String: Any]] = []
        for sectionID in try await musicSections() {
            let items = try await sectionItems(
                sectionID: sectionID, type: type, sort: sort, limit: limit)
            for item in items {
                guard let key = Self.string(item["ratingKey"]),
                      seen.insert(key).inserted else { continue }
                merged.append(item)
            }
        }
        return merged
    }

    // MARK: - 曲库

    public func recentAlbums(limit: Int) async throws -> [Album] {
        let capped = min(100, max(1, limit))
        let items = try await allSectionItems(
            type: 9, sort: "addedAt:desc", limit: capped)
        // 跨 section 时按 addedAt 重新排，保证整体是最近优先。
        let sorted = items.sorted {
            (Self.int($0["addedAt"]) ?? 0) > (Self.int($1["addedAt"]) ?? 0)
        }
        return Array(sorted.prefix(capped)).compactMap { album(from: $0) }
    }

    public func albumTracks(_ album: Album) async throws -> [Track] {
        let items = try await metadataItems(
            "library/metadata/\(album.sourceAlbumID)/children")
        let tracks = items.filter { $0["type"] as? String == "track" }
            .compactMap { track(from: $0) }
        // children 一般已按碟号/曲号排好，这里再稳一遍顺序。
        return tracks.sorted {
            ($0.trackNumber ?? Int.max) < ($1.trackNumber ?? Int.max)
        }
    }

    public func playlists() async throws -> [Playlist] {
        let items = try await metadataItems("playlists", query: [
            URLQueryItem(name: "playlistType", value: "audio")
        ])
        return items.compactMap { playlist(from: $0) }
    }

    public func playlistTracks(_ playlist: Playlist) async throws -> [Track] {
        let items = try await metadataItems(
            "playlists/\(playlist.sourcePlaylistID)/items")
        // 歌单顺序就是用户排的顺序，不重排；非歌曲条目（视频歌单混入）跳过。
        return items.filter { $0["type"] as? String == "track" }
            .compactMap { track(from: $0) }
    }

    public func artists() async throws -> [Artist] {
        // 上限 2000 防超大库一次拉爆；超过的歌手靠搜索找。
        let items = try await allSectionItems(
            type: 8, sort: "titleSort:asc", limit: 2000)
        // allSectionItems 是按 section 各自限额合并的，多音乐库时会超过 2000；
        // 排序后再统一截断，保证任何库都只回 2000 个。
        return Array(items.compactMap { artist(from: $0) }
            .sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
            .prefix(2000))
    }

    public func artistAlbums(_ artist: Artist) async throws -> [Album] {
        let items = try await metadataItems(
            "library/metadata/\(artist.sourceArtistID)/children")
        return items.filter { $0["type"] as? String == "album" }
            .compactMap { album(from: $0) }
            .sorted { ($0.year ?? 0, $0.title) < ($1.year ?? 0, $1.title) }
    }

    public func randomSongs(limit: Int) async throws -> [Track] {
        let capped = min(100, max(1, limit))
        let items = try await allSectionItems(
            type: 10, sort: "random", limit: capped)
        return Array(items.shuffled().prefix(capped)).compactMap { track(from: $0) }
    }

    // MARK: - 收藏（用户评分代替）

    /// userRating >= 8（四星以上）算收藏。按评分降序分页，
    /// 一旦整页都低于门槛就停，不用把全库拉完。
    public func starredTracks() async throws -> [Track] {
        var result: [Track] = []
        var seen = Set<String>()
        for sectionID in try await musicSections() {
            var start = 0
            let pageSize = 500
            while start < 10_000 {
                let page = try await container(
                    "library/sections/\(sectionID)/all", query: [
                        URLQueryItem(name: "type", value: "10"),
                        URLQueryItem(name: "sort", value: "userRating:desc"),
                        URLQueryItem(name: "X-Plex-Container-Start",
                                     value: String(start)),
                        URLQueryItem(name: "X-Plex-Container-Size",
                                     value: String(pageSize))
                    ])
                let items = page["Metadata"] as? [[String: Any]] ?? []
                var reachedBelowThreshold = false
                for item in items {
                    guard let rating = Self.double(item["userRating"]),
                          rating >= 8 else {
                        reachedBelowThreshold = true
                        continue
                    }
                    guard let key = Self.string(item["ratingKey"]),
                          seen.insert(key).inserted,
                          let track = track(from: item) else { continue }
                    result.append(track)
                }
                let total = Self.int(page["totalSize"]) ?? 0
                start += items.count
                if items.isEmpty || reachedBelowThreshold || start >= total {
                    break
                }
            }
        }
        return result
    }

    public func setStarred(_ track: Track, starred: Bool) async throws {
        guard track.sourceID == id else { throw MusicSourceError.unsupportedTrack }
        // rating 是 0–10 分制：收藏打满 10，取消用 -1 清除用户评分
        // （会一并清掉用户在 Plex 里手动打的分，这是 rating 方案的代价）。
        _ = try await send(makeRequest(":/rate", query: [
            URLQueryItem(name: "key", value: track.sourceTrackID),
            URLQueryItem(name: "identifier",
                         value: "com.plexapp.plugins.library"),
            URLQueryItem(name: "rating", value: starred ? "10" : "-1")
        ], method: "PUT"))
    }

    public func scrobble(_ track: Track, submission: Bool) async {
        guard track.sourceID == id else { return }
        // submission=true 记一次完整播放（/:/scrobble）；
        // false 只报正在播放（/:/timeline），失败静默不打扰播放。
        if submission {
            _ = try? await send(makeRequest(":/scrobble", query: [
                URLQueryItem(name: "key", value: track.sourceTrackID),
                URLQueryItem(name: "identifier",
                             value: "com.plexapp.plugins.library")
            ]))
        } else {
            _ = try? await send(makeRequest(":/timeline", query: [
                URLQueryItem(name: "ratingKey", value: track.sourceTrackID),
                URLQueryItem(name: "key",
                             value: "/library/metadata/\(track.sourceTrackID)"),
                URLQueryItem(name: "state", value: "playing"),
                URLQueryItem(name: "time", value: "0")
            ]))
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
        var tracks: [Track] = []
        var albums: [Album] = []
        var artists: [Artist] = []
        var seen = Set<String>()
        for sectionID in try await musicSections() {
            let items = try await metadataItems(
                "library/sections/\(sectionID)/search", query: [
                    URLQueryItem(name: "query", value: normalized)
                ])
            for item in items {
                guard let key = Self.string(item["ratingKey"]),
                      let type = item["type"] as? String,
                      seen.insert("\(type):\(key)").inserted else { continue }
                switch type {
                case "track":
                    if tracks.count < 50, let track = track(from: item) {
                        tracks.append(track)
                    }
                case "album":
                    if albums.count < 20, let album = album(from: item) {
                        albums.append(album)
                    }
                case "artist":
                    if artists.count < 20, let artist = artist(from: item) {
                        artists.append(artist)
                    }
                default:
                    break
                }
            }
        }
        return SearchCatalog(tracks: tracks, albums: albums, artists: artists)
    }

    // MARK: - 播放 / 封面 / 歌词

    public func streamURL(for track: Track) async throws -> URL {
        guard track.sourceID == id else { throw MusicSourceError.unsupportedTrack }
        let partID: String
        if let cached = partIDByTrackID[track.sourceTrackID] {
            partID = cached
        } else {
            let items = try await metadataItems(
                "library/metadata/\(track.sourceTrackID)")
            guard let item = items.first,
                  let found = Self.firstPartID(in: item) else {
                throw MusicSourceError.notFound
            }
            partIDByTrackID[track.sourceTrackID] = found
            partID = found
        }
        // 直链原文件不转码；token 进 query 供 AVPlayer 直接拉流。
        return endpoint("library/parts/\(partID)/file", query: [
            URLQueryItem(name: "X-Plex-Token", value: token)
        ])
    }

    public func streamHeaders(for track: Track) async -> [String: String] {
        // URL 里已带 token，这里再给一份头，下载/缓存路径带头更稳。
        ["X-Plex-Token": token]
    }

    public func coverURL(coverArtID: String, size: Int) async -> URL? {
        // coverArtID 存的是 ratingKey。size 暂不生效：thumb 接口返回
        // 原图，缩放靠客户端；要服务端缩图得走 /photo/:/transcode。
        endpoint("library/metadata/\(coverArtID)/thumb", query: [
            URLQueryItem(name: "X-Plex-Token", value: token)
        ])
    }

    /// 尽力而为：Plex 歌词挂在 Media.Part.Stream 里（streamType == 4，
    /// 多为 Plex Pass 自动匹配或内嵌歌词）。取到纯文本/LRC 就解析，
    /// 取不到、格式是 Plex 私有 timed JSON、或无权限，一律返回 nil，
    /// 不伪造歌词。
    public func lyrics(for track: Track) async -> Lyrics? {
        guard track.sourceID == id,
              let items = try? await metadataItems(
                "library/metadata/\(track.sourceTrackID)", query: [
                    URLQueryItem(name: "includeStreams", value: "1")
                ]),
              let item = items.first,
              let streamID = Self.lyricStreamID(in: item),
              let data = try? await send(
                makeRequest("library/streams/\(streamID)")),
              let text = String(data: data, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        // timed JSON 不是 LRC/纯文本，parseSyncedOrPlain 会把它当纯文本
        // 整段展示成乱码，先挡掉。
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // LRC 也以 "[" 开头（`[00:12.00]`），不能只看首字符；
        // 只有真能解析成 JSON 对象/数组的才是 timed JSON，挡掉。
        if Self.looksLikeJSON(trimmed) { return nil }
        return Lyrics.parseSyncedOrPlain(text)
    }

    /// 形如 `{...}` 或 `[...]` 且能被 JSON 解析的才算结构化数据。
    static func looksLikeJSON(_ text: String) -> Bool {
        guard let first = text.first, first == "{" || first == "[" else { return false }
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(
                with: data, options: [.fragmentsAllowed]) else { return false }
        return object is [String: Any] || object is [Any]
    }

    // MARK: - 映射

    private func track(from item: [String: Any]) -> Track? {
        guard let key = Self.string(item["ratingKey"]),
              let title = item["title"] as? String else { return nil }
        if let partID = Self.firstPartID(in: item) {
            partIDByTrackID[key] = partID
        }
        let albumID = Self.string(item["parentRatingKey"])
        let durationMs = Self.int(item["duration"])
        let genres = item["Genre"] as? [[String: Any]] ?? []
        return Track(
            sourceID: id, sourceTrackID: key, title: title,
            // grandparentTitle 是歌手、parentTitle 是专辑（Plex 层级命名）。
            artist: item["grandparentTitle"] as? String
                ?? item["originalTitle"] as? String ?? "未知艺术家",
            album: item["parentTitle"] as? String,
            durationSeconds: durationMs.map { $0 / 1000 },
            // 封面优先专辑图（parentRatingKey），没有退回歌曲自身。
            coverArtID: albumID ?? key,
            albumID: albumID,
            artistID: Self.string(item["grandparentRatingKey"]),
            trackNumber: Self.int(item["index"]),
            year: Self.int(item["parentYear"]) ?? Self.int(item["year"]),
            genre: genres.first?["tag"] as? String)
    }

    private func album(from item: [String: Any]) -> Album? {
        guard let key = Self.string(item["ratingKey"]),
              let title = item["title"] as? String else { return nil }
        return Album(
            sourceID: id, sourceAlbumID: key, title: title,
            artist: item["parentTitle"] as? String ?? "未知艺术家",
            year: Self.int(item["year"]),
            coverArtID: key,
            songCount: Self.int(item["leafCount"]))
    }

    private func playlist(from item: [String: Any]) -> Playlist? {
        guard let key = Self.string(item["ratingKey"]),
              let name = item["title"] as? String else { return nil }
        return Playlist(
            sourceID: id, sourcePlaylistID: key, name: name,
            songCount: Self.int(item["leafCount"]),
            coverArtID: key)
    }

    private func artist(from item: [String: Any]) -> Artist? {
        guard let key = Self.string(item["ratingKey"]),
              let name = item["title"] as? String else { return nil }
        return Artist(
            sourceID: id, sourceArtistID: key, name: name,
            // childCount 是专辑数（部分版本不返回，拿不到就 nil 不编）。
            albumCount: Self.int(item["childCount"]),
            coverArtID: key)
    }

    /// Metadata.Media[0].Part[0].id —— 直链要的 part id。
    private static func firstPartID(in item: [String: Any]) -> String? {
        guard let media = item["Media"] as? [[String: Any]],
              let parts = media.first?["Part"] as? [[String: Any]],
              let part = parts.first else { return nil }
        return string(part["id"])
    }

    /// Metadata.Media[].Part[].Stream[] 里 streamType == 4 的歌词流 id。
    private static func lyricStreamID(in item: [String: Any]) -> String? {
        guard let media = item["Media"] as? [[String: Any]] else { return nil }
        for medium in media {
            guard let parts = medium["Part"] as? [[String: Any]] else { continue }
            for part in parts {
                guard let streams = part["Stream"] as? [[String: Any]]
                else { continue }
                for stream in streams where int(stream["streamType"]) == 4 {
                    if let streamID = string(stream["id"]) { return streamID }
                }
            }
        }
        return nil
    }

    // MARK: - JSON 取值（Plex 数字字段有时是 Int 有时是 String）

    static func string(_ value: Any?) -> String? {
        if let text = value as? String { return text.isEmpty ? nil : text }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    static func int(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let text = value as? String { return Int(text) }
        return nil
    }

    static func double(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let text = value as? String { return Double(text) }
        return nil
    }
}
