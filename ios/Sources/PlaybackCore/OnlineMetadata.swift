import Foundation

/// 在线公开元数据候选：来自 iTunes Search、MusicBrainz 或 LRCLIB。
///
/// 候选只是「可供选择的结果」，不代表已确认与本地歌曲是同一版本。
/// 自动采用前必须过 `OnlineMetadataService.strictMatch`；不严格匹配的
/// 候选只留在列表里供用户手动选，绝不自动套用（防串版/串歌）。
public struct MetadataCandidate: Codable, Equatable, Hashable, Identifiable, Sendable {
    public enum Source: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
        case iTunes
        case musicBrainz
        case lrclib

        public var displayName: String {
            switch self {
            case .iTunes: return "iTunes"
            case .musicBrainz: return "MusicBrainz"
            case .lrclib: return "LRCLIB"
            }
        }
    }

    /// 全局唯一 id，形如 `itunes:123456` / `musicbrainz:<mbid>` / `lrclib:789`。
    public let id: String
    public let source: Source
    /// 来源站内的原始 id（iTunes trackId / MusicBrainz recording MBID / LRCLIB id）。
    public let externalID: String
    public let title: String
    public let artist: String
    public let album: String?
    /// 秒。来源没给时长时为 nil（此时严格匹配不成立，见 strictMatch 说明）。
    public let durationSeconds: Double?
    /// 封面图 URL。iTunes 已把 artworkUrl100 升到 600x600；其余来源为 nil。
    public let artworkURL: URL?
    public let releaseYear: Int?
    public let genre: String?
    public let trackNumber: Int?
    public let discNumber: Int?
    public let isrc: String?
    /// MusicBrainz 相关度 0–100，其余来源为 nil。
    public let score: Int?
    /// LRCLIB 候选才知道有没有歌词；其余来源为 nil（未知，不猜）。
    public let hasSyncedLyrics: Bool?
    public let hasPlainLyrics: Bool?
    public let instrumental: Bool?

    public init(
        source: Source,
        externalID: String,
        title: String,
        artist: String,
        album: String? = nil,
        durationSeconds: Double? = nil,
        artworkURL: URL? = nil,
        releaseYear: Int? = nil,
        genre: String? = nil,
        trackNumber: Int? = nil,
        discNumber: Int? = nil,
        isrc: String? = nil,
        score: Int? = nil,
        hasSyncedLyrics: Bool? = nil,
        hasPlainLyrics: Bool? = nil,
        instrumental: Bool? = nil
    ) {
        self.id = "\(source.rawValue):\(externalID)"
        self.source = source
        self.externalID = externalID
        self.title = title
        self.artist = artist
        self.album = album
        self.durationSeconds = durationSeconds
        self.artworkURL = artworkURL
        self.releaseYear = releaseYear
        self.genre = genre
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.isrc = isrc
        self.score = score
        self.hasSyncedLyrics = hasSyncedLyrics
        self.hasPlainLyrics = hasPlainLyrics
        self.instrumental = instrumental
    }
}

/// LRCLIB 取回的歌词。`lyrics` 是已解析结果：有同步歌词按 LRC 解析，
/// 只有纯文本时 `isSynced == false` 静态展示，不伪造时间轴。
public struct OnlineLyrics: Equatable, Sendable {
    /// 歌词对应的候选（手动选的或严格匹配到的那个）。
    public let candidate: MetadataCandidate
    /// LRCLIB 记录 id。
    public let lrclibID: Int
    public let syncedLyrics: String?
    public let plainLyrics: String?
    public let instrumental: Bool
    public let lyrics: Lyrics?

    public init(
        candidate: MetadataCandidate,
        lrclibID: Int,
        syncedLyrics: String?,
        plainLyrics: String?,
        instrumental: Bool
    ) {
        self.candidate = candidate
        self.lrclibID = lrclibID
        self.syncedLyrics = syncedLyrics
        self.plainLyrics = plainLyrics
        self.instrumental = instrumental
        if let syncedLyrics, let parsed = Lyrics.parseSyncedOrPlain(syncedLyrics) {
            self.lyrics = parsed
        } else if let plainLyrics {
            self.lyrics = Lyrics.plainText(plainLyrics)
        } else {
            self.lyrics = nil
        }
    }
}

public enum OnlineMetadataError: Error, Equatable, Sendable {
    /// 歌名或歌手为空，无法搜索。
    case invalidQuery
    case httpStatus(Int)
    case malformedResponse
    /// 三个来源全部失败（单来源失败只丢弃该来源，不抛错）。
    case allSourcesFailed
}

/// 公开元数据服务：iTunes Search API（封面/专辑/时长）、
/// MusicBrainz recording 搜索、LRCLIB 歌词。全部免密钥、只读。
///
/// 严格匹配规则（自动采用的唯一标准）：
/// - 歌手与歌名规范化后完全相等（大小写/重音/全半角/标点/空白差异不算，
///   但 Live/Remix/feat. 等版本信息保留在比较里，不同版本不相等）；
/// - 查询带时长时，候选也必须有时长且差 ≤ 3 秒；候选没时长无法核实，
///   不算严格匹配。查询没时长时只比歌手+歌名。
/// 不满足的候选只出现在 `searchCandidates` 列表里供手动选。
public struct OnlineMetadataService {
    private let session: URLSession
    /// iTunes 商店地区码（如 "TW"/"HK"/"US"），nil 用接口默认地区。
    private let countryCode: String?
    private let userAgent: String

    /// 严格匹配允许的最大时长差（秒）。
    public static let strictDurationTolerance: Double = 3

    public init(
        session: URLSession = SecureURLSession.shared,
        countryCode: String? = nil,
        userAgent: String = "EchoNest/1.0 (iOS; +https://github.com/lauranthao/Soda-Commercial)"
    ) {
        self.session = session
        self.countryCode = countryCode
        self.userAgent = userAgent
    }

    // MARK: - 搜索候选

    /// 并行查 iTunes / MusicBrainz / LRCLIB，合并成候选列表供手动选。
    /// 排序：严格匹配的在前，其次时长差小的、来源优先级
    /// （iTunes > LRCLIB > MusicBrainz）、MusicBrainz 相关度高的。
    /// 单个来源失败不影响其余来源；三个全失败才抛
    /// `OnlineMetadataError.allSourcesFailed`。取消原样抛 CancellationError。
    public func searchCandidates(
        title: String,
        artist: String,
        duration: TimeInterval? = nil
    ) async throws -> [MetadataCandidate] {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !artist.isEmpty else {
            throw OnlineMetadataError.invalidQuery
        }

        async let iTunes = capture { try await self.searchITunes(title: title, artist: artist) }
        async let musicBrainz = capture {
            try await self.searchMusicBrainz(title: title, artist: artist)
        }
        async let lrclib = capture { try await self.searchLRCLIB(title: title, artist: artist) }
        let results = [await iTunes, await musicBrainz, await lrclib]

        if Task.isCancelled { throw CancellationError() }

        var candidates: [MetadataCandidate] = []
        var seen = Set<String>()
        var failureCount = 0
        for result in results {
            switch result {
            case .success(let found):
                for candidate in found where seen.insert(candidate.id).inserted {
                    candidates.append(candidate)
                }
            case .failure:
                failureCount += 1
            }
        }
        if failureCount == results.count {
            throw OnlineMetadataError.allSourcesFailed
        }

        return candidates.sorted { lhs, rhs in
            let lhsStrict = Self.isStrictMatch(lhs, title: title, artist: artist, duration: duration)
            let rhsStrict = Self.isStrictMatch(rhs, title: title, artist: artist, duration: duration)
            if lhsStrict != rhsStrict { return lhsStrict }
            let lhsDiff = Self.durationDifference(lhs, duration)
            let rhsDiff = Self.durationDifference(rhs, duration)
            if lhsDiff != rhsDiff { return lhsDiff < rhsDiff }
            let lhsPriority = Self.sourcePriority(lhs.source)
            let rhsPriority = Self.sourcePriority(rhs.source)
            if lhsPriority != rhsPriority { return lhsPriority < rhsPriority }
            return (lhs.score ?? 0) > (rhs.score ?? 0)
        }
    }

    // MARK: - 严格匹配

    /// 候选是否与查询严格同歌：歌手+歌名规范化相等，且（查询有时长时）
    /// 候选时长存在并差 ≤ 3 秒。
    public static func isStrictMatch(
        _ candidate: MetadataCandidate,
        title: String,
        artist: String,
        duration: TimeInterval?
    ) -> Bool {
        let wantedTitle = normalizedForMatching(title)
        let wantedArtist = normalizedForMatching(artist)
        guard !wantedTitle.isEmpty, !wantedArtist.isEmpty else { return false }
        guard normalizedForMatching(candidate.title) == wantedTitle,
              normalizedForMatching(candidate.artist) == wantedArtist else {
            return false
        }
        if let duration {
            guard let candidateDuration = candidate.durationSeconds,
                  abs(candidateDuration - duration) <= strictDurationTolerance else {
                return false
            }
        }
        return true
    }

    /// 从已有候选里挑严格匹配的第一个（保持列表顺序），没有返回 nil。
    /// 自动套用元数据/歌词只能用这个结果；nil 就不自动套，留给手动选。
    public static func strictMatch(
        title: String,
        artist: String,
        duration: TimeInterval? = nil,
        from candidates: [MetadataCandidate]
    ) -> MetadataCandidate? {
        candidates.first {
            isStrictMatch($0, title: title, artist: artist, duration: duration)
        }
    }

    /// 搜索并只返回严格匹配的候选；查不到严格同歌返回 nil，不拿近似结果凑数。
    public func strictMatch(
        title: String,
        artist: String,
        duration: TimeInterval? = nil
    ) async throws -> MetadataCandidate? {
        let candidates = try await searchCandidates(
            title: title, artist: artist, duration: duration)
        return Self.strictMatch(
            title: title, artist: artist, duration: duration, from: candidates)
    }

    /// 匹配用规范化：折叠大小写/重音/全半角，`&` 按 and，
    /// featuring/ft 按 feat.，其余标点符号变空格并压缩空白。
    /// 版本词（live/remix/deluxe 等）保留，不同版本规范化后仍不相等。
    public static func normalizedForMatching(_ value: String) -> String {
        let folded = value.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: nil)
        var scalars: [UnicodeScalar] = []
        scalars.reserveCapacity(folded.unicodeScalars.count)
        for scalar in folded.unicodeScalars {
            switch scalar {
            case "&":
                scalars.append(contentsOf: " and ".unicodeScalars)
            case "'", "’", "‘", "`", "´":
                continue // don't 与 dont 视为同词
            default:
                if CharacterSet.alphanumerics.contains(scalar) {
                    scalars.append(scalar)
                } else {
                    scalars.append(" ")
                }
            }
        }
        let tokens = String(String.UnicodeScalarView(scalars))
            .split(separator: " ")
            .map { rawToken -> String in
                let token = String(rawToken)
                switch token {
                case "featuring", "ft": return "feat"
                default: return token
                }
            }
        return tokens.joined(separator: " ")
    }

    // MARK: - LRCLIB 歌词

    /// 取候选的歌词。候选本身来自 LRCLIB 时按 id 精确取（手动选的就取哪条）；
    /// 来自其他来源时用候选自己的歌手/歌名/专辑/时长调 `/api/get`，
    /// 取回记录还要与候选严格同歌才用；`/api/get` 没有再退 `/api/search`，
    /// 只取与候选严格匹配的那条。都没有返回 nil，不拿别的版本歌词凑数。
    /// 纯音乐返回 `instrumental == true` 且 `lyrics == nil`。
    public func lyrics(for candidate: MetadataCandidate) async throws -> OnlineLyrics? {
        if candidate.source == .lrclib, let id = Int(candidate.externalID),
           let record = try await lrclibGet(id: id) {
            // 手动选的就是这条记录：没歌词就如实返回 nil，不换别的记录。
            return onlineLyrics(from: record, candidate: candidate)
        }
        // LRCLIB 记录已不存在（404）时落到下面的 get/search 严格查找。

        if let record = try await lrclibGet(candidate: candidate),
           Self.isStrictMatch(
               record.asCandidate, title: candidate.title,
               artist: candidate.artist, duration: candidate.durationSeconds),
           let result = onlineLyrics(from: record, candidate: candidate) {
            return result
        }

        let records = try await lrclibSearchRecords(
            title: candidate.title, artist: candidate.artist)
        guard let record = records.first(where: {
            Self.isStrictMatch(
                $0.asCandidate, title: candidate.title,
                artist: candidate.artist, duration: candidate.durationSeconds)
        }) else {
            return nil
        }
        return onlineLyrics(from: record, candidate: candidate)
    }

    private func onlineLyrics(
        from record: LRCLIBRecord, candidate: MetadataCandidate
    ) -> OnlineLyrics? {
        let synced = record.syncedLyrics?.trimmingCharacters(in: .whitespacesAndNewlines)
        let plain = record.plainLyrics?.trimmingCharacters(in: .whitespacesAndNewlines)
        let instrumental = record.instrumental ?? false
        guard instrumental || (synced?.isEmpty == false) || (plain?.isEmpty == false) else {
            return nil
        }
        return OnlineLyrics(
            candidate: candidate,
            lrclibID: record.id,
            syncedLyrics: (synced?.isEmpty == false) ? synced : nil,
            plainLyrics: (plain?.isEmpty == false) ? plain : nil,
            instrumental: instrumental)
    }

    // MARK: - iTunes Search API

    private func searchITunes(title: String, artist: String) async throws -> [MetadataCandidate] {
        var queryItems = [
            URLQueryItem(name: "term", value: "\(artist) \(title)"),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "25"),
        ]
        if let countryCode, !countryCode.isEmpty {
            queryItems.append(URLQueryItem(name: "country", value: countryCode))
        }
        let url = try makeURL(
            base: "https://itunes.apple.com/search", queryItems: queryItems)
        let response: ITunesSearchResponse = try await getJSON(url)
        return response.results.compactMap { item in
            guard let trackID = item.trackId,
                  let trackName = item.trackName, !trackName.isEmpty,
                  let artistName = item.artistName, !artistName.isEmpty else {
                return nil
            }
            return MetadataCandidate(
                source: .iTunes,
                externalID: String(trackID),
                title: trackName,
                artist: artistName,
                album: item.collectionName,
                durationSeconds: item.trackTimeMillis.map { Double($0) / 1000 },
                artworkURL: item.artworkUrl100.flatMap(Self.upgradedArtworkURL),
                releaseYear: item.releaseDate.flatMap(Self.releaseYear),
                genre: item.primaryGenreName,
                trackNumber: item.trackNumber,
                discNumber: item.discNumber)
        }
    }

    /// artworkUrl100 是 100x100 小图，同一路径把尺寸段升到 600x600 即高清封面。
    static func upgradedArtworkURL(_ artworkURL100: String) -> URL? {
        var upgraded = artworkURL100
        if let range = upgraded.range(
            of: "[0-9]+x[0-9]+bb", options: .regularExpression) {
            upgraded.replaceSubrange(range, with: "600x600bb")
        }
        return URL(string: upgraded)
    }

    // MARK: - MusicBrainz

    private func searchMusicBrainz(
        title: String, artist: String
    ) async throws -> [MetadataCandidate] {
        // Lucene 短语查询：引号内转义反斜杠与引号，其余交给 URL 编码。
        func phrase(_ value: String) -> String {
            "\"" + value
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        let query = "recording:\(phrase(title)) AND artist:\(phrase(artist))"
        let url = try makeURL(
            base: "https://musicbrainz.org/ws/2/recording/",
            queryItems: [
                URLQueryItem(name: "query", value: query),
                URLQueryItem(name: "fmt", value: "json"),
                URLQueryItem(name: "limit", value: "25"),
            ])
        let response: MusicBrainzSearchResponse = try await getJSON(url)
        return response.recordings.compactMap { recording in
            let artistName = (recording.artistCredit ?? [])
                .map { ($0.name ?? "") + ($0.joinphrase ?? "") }
                .joined()
                .trimmingCharacters(in: .whitespaces)
            guard !recording.title.isEmpty, !artistName.isEmpty else { return nil }
            let release = recording.releases?.first { !($0.title ?? "").isEmpty }
            return MetadataCandidate(
                source: .musicBrainz,
                externalID: recording.id,
                title: recording.title,
                artist: artistName,
                album: release?.title,
                durationSeconds: recording.length.map { Double($0) / 1000 },
                releaseYear: release?.date.flatMap(Self.releaseYear),
                isrc: recording.isrcs?.first,
                score: recording.score)
        }
    }

    // MARK: - LRCLIB

    private func searchLRCLIB(title: String, artist: String) async throws -> [MetadataCandidate] {
        try await lrclibSearchRecords(title: title, artist: artist).map(\.asCandidate)
    }

    private func lrclibSearchRecords(
        title: String, artist: String
    ) async throws -> [LRCLIBRecord] {
        let url = try makeURL(
            base: "https://lrclib.net/api/search",
            queryItems: [
                URLQueryItem(name: "track_name", value: title),
                URLQueryItem(name: "artist_name", value: artist),
            ])
        return try await getJSON(url)
    }

    /// `/api/get?artist_name=&track_name=&album_name=&duration=`，404 返回 nil。
    private func lrclibGet(candidate: MetadataCandidate) async throws -> LRCLIBRecord? {
        var queryItems = [
            URLQueryItem(name: "artist_name", value: candidate.artist),
            URLQueryItem(name: "track_name", value: candidate.title),
        ]
        if let album = candidate.album, !album.isEmpty {
            queryItems.append(URLQueryItem(name: "album_name", value: album))
        }
        if let duration = candidate.durationSeconds, duration > 0 {
            queryItems.append(
                URLQueryItem(name: "duration", value: String(Int(duration.rounded()))))
        }
        let url = try makeURL(base: "https://lrclib.net/api/get", queryItems: queryItems)
        return try await getJSONOptional(url)
    }

    /// `/api/get/{id}`，404 返回 nil。
    private func lrclibGet(id: Int) async throws -> LRCLIBRecord? {
        guard let url = URL(string: "https://lrclib.net/api/get/\(id)") else {
            throw OnlineMetadataError.malformedResponse
        }
        return try await getJSONOptional(url)
    }

    // MARK: - HTTP

    private func capture(
        _ operation: @escaping () async throws -> [MetadataCandidate]
    ) async -> Result<[MetadataCandidate], Error> {
        do {
            return .success(try await operation())
        } catch {
            return .failure(error)
        }
    }

    private func makeURL(base: String, queryItems: [URLQueryItem]) throws -> URL {
        guard var components = URLComponents(string: base) else {
            throw OnlineMetadataError.malformedResponse
        }
        components.queryItems = queryItems
        guard let url = components.url else {
            throw OnlineMetadataError.malformedResponse
        }
        return url
    }

    private func getJSON<T: Decodable>(_ url: URL) async throws -> T {
        guard let value: T = try await getJSONOptional(url) else {
            throw OnlineMetadataError.httpStatus(404)
        }
        return value
    }

    /// 404 返回 nil，其余非 2xx 抛 httpStatus，解码失败抛 malformedResponse。
    private func getJSONOptional<T: Decodable>(_ url: URL) async throws -> T? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // MusicBrainz / LRCLIB 都要求可识别的 User-Agent。
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw OnlineMetadataError.malformedResponse
        }
        if http.statusCode == 404 { return nil }
        guard (200..<300).contains(http.statusCode) else {
            throw OnlineMetadataError.httpStatus(http.statusCode)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw OnlineMetadataError.malformedResponse
        }
    }

    private static func durationDifference(
        _ candidate: MetadataCandidate, _ duration: TimeInterval?
    ) -> Double {
        guard let duration, let candidateDuration = candidate.durationSeconds else {
            return .greatestFiniteMagnitude
        }
        return abs(candidateDuration - duration)
    }

    private static func sourcePriority(_ source: MetadataCandidate.Source) -> Int {
        switch source {
        case .iTunes: return 0
        case .lrclib: return 1
        case .musicBrainz: return 2
        }
    }

    /// "2024-01-31T08:00:00Z" / "2024-01-31" / "2024" → 2024。
    static func releaseYear(_ date: String) -> Int? {
        let year = date.prefix(4)
        guard year.count == 4, year.allSatisfy(\.isNumber) else { return nil }
        return Int(year)
    }
}

// MARK: - 来源响应解码（只取用到的字段，缺字段容错）

private struct ITunesSearchResponse: Decodable {
    struct Item: Decodable {
        let trackId: Int?
        let trackName: String?
        let artistName: String?
        let collectionName: String?
        let trackTimeMillis: Int?
        let artworkUrl100: String?
        let releaseDate: String?
        let primaryGenreName: String?
        let trackNumber: Int?
        let discNumber: Int?
    }
    let results: [Item]
}

private struct MusicBrainzSearchResponse: Decodable {
    struct ArtistCredit: Decodable {
        let name: String?
        let joinphrase: String?
    }
    struct Release: Decodable {
        let title: String?
        let date: String?
    }
    struct Recording: Decodable {
        let id: String
        let title: String
        /// 毫秒。
        let length: Int?
        let score: Int?
        let isrcs: [String]?
        let artistCredit: [ArtistCredit]?
        let releases: [Release]?

        private enum CodingKeys: String, CodingKey {
            case id, title, length, score, isrcs, releases
            case artistCredit = "artist-credit"
        }
    }
    let recordings: [Recording]
}

private struct LRCLIBRecord: Decodable {
    let id: Int
    let trackName: String
    let artistName: String
    let albumName: String?
    /// 秒。
    let duration: Double?
    let instrumental: Bool?
    let plainLyrics: String?
    let syncedLyrics: String?

    var asCandidate: MetadataCandidate {
        MetadataCandidate(
            source: .lrclib,
            externalID: String(id),
            title: trackName,
            artist: artistName,
            album: (albumName?.isEmpty == false) ? albumName : nil,
            durationSeconds: duration,
            hasSyncedLyrics: !((syncedLyrics ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty),
            hasPlainLyrics: !((plainLyrics ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty),
            instrumental: instrumental)
    }
}
