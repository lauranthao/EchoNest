import Foundation

/// 在线公开元数据候选：来自 iTunes Search、Deezer、MusicBrainz 或 LRCLIB。
///
/// 候选只是「可供选择的结果」，不代表已确认与本地歌曲是同一版本。
/// 自动采用前必须过 `OnlineMetadataService.autoMatchCandidate` 的分级
/// 判定；判定不过的候选只留在列表里供用户手动选，绝不自动套用
/// （防串版/串歌）。
public struct MetadataCandidate: Codable, Equatable, Hashable, Identifiable, Sendable {
    public enum Source: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
        case iTunes
        case deezer
        case musicBrainz
        case lrclib
        case netease
        case qq
        case kugou

        public var displayName: String {
            switch self {
            case .iTunes: return "iTunes"
            case .deezer: return "Deezer"
            case .musicBrainz: return "MusicBrainz"
            case .lrclib: return "LRCLIB"
            case .netease: return "网易云"
            case .qq: return "QQ音乐"
            case .kugou: return "酷狗"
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
        self.title = Self.cleanedText(title)
        self.artist = Self.cleanedText(artist)
        let cleanedAlbum = album.map(Self.cleanedText)
        self.album = (cleanedAlbum?.isEmpty == false) ? cleanedAlbum : nil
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

    /// 上游脏数据清洗：LRCLIB 有记录专辑名就是字面量
    /// `Optional("Bad Girl")`（上传端把 Swift Optional 写进了库），
    /// 显示/套用前剥掉 Optional(...) 包装，剥完为空按无专辑。
    public static func cleanedText(_ value: String) -> String {
        var text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasPrefix("Optional("), text.hasSuffix(")"),
              text.count > "Optional()".count {
            var inner = String(text.dropFirst("Optional(".count).dropLast())
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if inner.count >= 2, inner.hasPrefix("\""), inner.hasSuffix("\"") {
                inner = String(inner.dropFirst().dropLast())
            }
            if inner == text { break }
            text = inner.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    /// 换封面 URL 的副本（无封面候选跨源补图用），其余字段不变。
    public func withArtworkURL(_ url: URL) -> MetadataCandidate {
        MetadataCandidate(
            source: source, externalID: externalID, title: title,
            artist: artist, album: album,
            durationSeconds: durationSeconds, artworkURL: url,
            releaseYear: releaseYear, genre: genre,
            trackNumber: trackNumber, discNumber: discNumber,
            isrc: isrc, score: score,
            hasSyncedLyrics: hasSyncedLyrics,
            hasPlainLyrics: hasPlainLyrics, instrumental: instrumental)
    }
}

// 旧匹配记录里已存的脏专辑名（Optional("...")）解码时同样清洗，
// 不让它继续显示/套用。编码仍走合成实现。
extension MetadataCandidate {
    private enum CodingKeys: String, CodingKey {
        case id, source, externalID, title, artist, album
        case durationSeconds, artworkURL, releaseYear, genre
        case trackNumber, discNumber, isrc, score
        case hasSyncedLyrics, hasPlainLyrics, instrumental
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        source = try c.decode(Source.self, forKey: .source)
        externalID = try c.decode(String.self, forKey: .externalID)
        id = try c.decodeIfPresent(String.self, forKey: .id)
            ?? "\(source.rawValue):\(externalID)"
        title = Self.cleanedText(try c.decode(String.self, forKey: .title))
        artist = Self.cleanedText(try c.decode(String.self, forKey: .artist))
        let decodedAlbum = try c.decodeIfPresent(String.self, forKey: .album)
            .map(Self.cleanedText)
        album = (decodedAlbum?.isEmpty == false) ? decodedAlbum : nil
        durationSeconds = try c.decodeIfPresent(Double.self,
                                                forKey: .durationSeconds)
        artworkURL = try c.decodeIfPresent(URL.self, forKey: .artworkURL)
        releaseYear = try c.decodeIfPresent(Int.self, forKey: .releaseYear)
        genre = try c.decodeIfPresent(String.self, forKey: .genre)
        trackNumber = try c.decodeIfPresent(Int.self, forKey: .trackNumber)
        discNumber = try c.decodeIfPresent(Int.self, forKey: .discNumber)
        isrc = try c.decodeIfPresent(String.self, forKey: .isrc)
        score = try c.decodeIfPresent(Int.self, forKey: .score)
        hasSyncedLyrics = try c.decodeIfPresent(Bool.self,
                                                forKey: .hasSyncedLyrics)
        hasPlainLyrics = try c.decodeIfPresent(Bool.self,
                                               forKey: .hasPlainLyrics)
        instrumental = try c.decodeIfPresent(Bool.self, forKey: .instrumental)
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
    /// 源自带译文 LRC（网易云 tlyric / QQ trans），优先于机器翻译。
    public let translatedLyrics: String?
    public let instrumental: Bool
    public let lyrics: Lyrics?

    public init(
        candidate: MetadataCandidate,
        lrclibID: Int,
        syncedLyrics: String?,
        plainLyrics: String?,
        instrumental: Bool,
        translatedLyrics: String? = nil
    ) {
        self.candidate = candidate
        self.lrclibID = lrclibID
        self.syncedLyrics = syncedLyrics
        self.plainLyrics = plainLyrics
        self.instrumental = instrumental
        self.translatedLyrics = translatedLyrics
        let base: Lyrics?
        if let syncedLyrics, let parsed = Lyrics.parseSyncedOrPlain(syncedLyrics) {
            base = parsed
        } else if let plainLyrics {
            base = Lyrics.plainText(plainLyrics)
        } else {
            base = nil
        }
        self.lyrics = base?.withTranslatedRawText(translatedLyrics)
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

/// 公开元数据服务：iTunes Search（台区+美区，封面/专辑/时长）、
/// Deezer 公开搜索（封面/专辑/时长）、MusicBrainz recording 搜索
/// （封面走 Cover Art Archive）、LRCLIB 歌词。全部免密钥、只读。
/// 只查 iTunes 默认区会漏掉大量华语歌（默认区曲库不全），所以双区并查。
///
/// 自动采用分级判定（`autoMatchTier`，越小越可信）：
/// - 0 严格：歌手+歌名规范化完全相等（繁简/大小写/重音/全半角/标点/
///   空白差异不算），时长差 ≤3 秒或任一未知；
/// - 1：完全相等但时长差 ≤8 秒（不同压制/淡入淡出差异）；
/// - 2：歌名核心（去括号注记/feat 尾巴）相等 + 主歌手相等，
///   时长差 ≤5 秒或任一未知；
/// - 3：歌名核心相等 + 歌手互为子集（一边多写了合作歌手），
///   时长差 ≤5 秒或任一未知。
/// 版本词守卫：查询或候选带 Live/伴奏/Remix/现场等版本词时，
/// 两边版本词必须一致，否则任何一级都不成立，防串版。
/// 判定不过的候选只出现在 `searchCandidates` 列表里供手动选。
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

    /// 并行查 iTunes（台区+美区）/ Deezer / MusicBrainz / LRCLIB，
    /// 合并成候选列表供手动选。搜索词先清洗（去音轨号/括号注记/
    /// 扩展名等文件名噪音），判定仍用原始歌名歌手。
    /// 排序：自动匹配等级高的在前，其次时长差小的、有封面的、
    /// 来源优先级（iTunes > Deezer > LRCLIB > MusicBrainz）、
    /// MusicBrainz 相关度高的。
    /// 单个来源失败不影响其余来源；全部失败才抛
    /// `OnlineMetadataError.allSourcesFailed`。取消原样抛 CancellationError。
    public func searchCandidates(
        title: String,
        artist: String,
        duration: TimeInterval? = nil,
        album: String? = nil
    ) async throws -> [MetadataCandidate] {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !artist.isEmpty else {
            throw OnlineMetadataError.invalidQuery
        }
        let searchTitle = Self.cleanedSearchTitle(title)
        let searchArtist = Self.mainArtistName(artist)

        async let iTunesTW = capture {
            try await self.searchITunes(title: searchTitle, artist: searchArtist,
                                        country: self.countryCode ?? "TW")
        }
        async let iTunesUS = capture {
            try await self.searchITunes(title: searchTitle, artist: searchArtist,
                                        country: "US")
        }
        async let deezer = capture {
            try await self.searchDeezer(title: searchTitle, artist: searchArtist)
        }
        async let musicBrainz = capture {
            try await self.searchMusicBrainz(title: searchTitle, artist: searchArtist)
        }
        async let lrclib = capture {
            try await self.searchLRCLIB(title: searchTitle, artist: searchArtist)
        }
        // 全网搜封面：网易云/QQ/酷狗公开搜索带专辑图，与上面几源竞速。
        async let netease = capture {
            try await self.searchNetease(title: searchTitle, artist: searchArtist)
        }
        async let qq = capture {
            try await self.searchQQ(title: searchTitle, artist: searchArtist)
        }
        async let kugou = capture {
            try await self.searchKugou(title: searchTitle, artist: searchArtist)
        }
        let results = [await iTunesTW, await iTunesUS, await deezer,
                       await musicBrainz, await lrclib,
                       await netease, await qq, await kugou]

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

        // 无封面源（LRCLIB 等）候选跨源补图：同一批候选里按
        // 歌名+歌手+专辑+时长严判找带封面的同歌候选借图，
        // 列表显示和手动套用都不再是音符占位。判不准不借。
        let donors = candidates.filter { $0.artworkURL != nil }
        if !donors.isEmpty {
            candidates = candidates.map { candidate in
                guard candidate.artworkURL == nil,
                      let donor = Self.artworkDonor(for: candidate,
                                                    from: donors),
                      let url = donor.artworkURL else { return candidate }
                return candidate.withArtworkURL(url)
            }
        }

        return candidates.sorted { lhs, rhs in
            let lhsTier = Self.autoMatchTier(lhs, title: title, artist: artist,
                                             duration: duration, album: album) ?? 99
            let rhsTier = Self.autoMatchTier(rhs, title: title, artist: artist,
                                             duration: duration, album: album) ?? 99
            if lhsTier != rhsTier { return lhsTier < rhsTier }
            let lhsDiff = Self.durationDifference(lhs, duration)
            let rhsDiff = Self.durationDifference(rhs, duration)
            if lhsDiff != rhsDiff { return lhsDiff < rhsDiff }
            let lhsArt = lhs.artworkURL != nil
            let rhsArt = rhs.artworkURL != nil
            if lhsArt != rhsArt { return lhsArt }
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
        guard equalNormalized(candidate.title, title),
              equalNormalized(candidate.artist, artist) else {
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

    // MARK: - 分级自动匹配

    /// 专辑名是否可信（空/未知/云盘这类占位不算已知专辑）。
    public static func knownAlbum(_ album: String?) -> String? {
        guard let album = album.map(MetadataCandidate.cleanedText),
              !album.isEmpty else { return nil }
        let normalized = normalizedForMatching(album)
            .replacingOccurrences(of: " ", with: "")
        let placeholders: Set<String> = ["", "未知专辑", "未知", "云盘",
            "unknownalbum", "unknown", "single", "单曲"]
        return placeholders.contains(normalized) ? nil : album
    }

    /// 专辑名归一：清洗脏数据、剥 iTunes 的「 - Single / - EP」
    /// 后缀（单曲专辑与候选专辑同名时封面就是同一张），再规范化。
    static func normalizedAlbumName(_ album: String?) -> String {
        var text = MetadataCandidate.cleanedText(album ?? "")
        for suffix in [" - Single", " - EP", " (Single)", " (EP)",
                       "（Single）", "（EP）"] {
            if text.lowercased().hasSuffix(suffix.lowercased()) {
                text = String(text.dropLast(suffix.count))
                break
            }
        }
        return normalizedForMatching(text)
            .replacingOccurrences(of: " ", with: "")
    }

    static func albumMatches(_ candidate: MetadataCandidate,
                             album: String?) -> Bool? {
        guard let wanted = knownAlbum(album),
              let found = knownAlbum(candidate.album) else { return nil }
        let a = normalizedAlbumName(found)
        let b = normalizedAlbumName(wanted)
        return !a.isEmpty && a == b
    }

    /// 括号里的区分信息（Part 2 / Taylor's Version / 2024版…）：
    /// 核心歌名把括号全去掉，只靠版本词拦不住这类串版，单独比。
    /// 通用注记（Official Audio/MV/320K/feat…）不算区分信息。
    static func titleDescriptors(_ title: String) -> Set<String> {
        var descriptors: Set<String> = []
        for pair in [("(", ")"), ("（", "）"), ("[", "]"), ("【", "】")] {
            var rest = title[...]
            while let open = rest.range(of: pair.0),
                  let close = rest.range(of: pair.1,
                                         range: open.upperBound..<rest.endIndex) {
                let inside = String(rest[open.upperBound..<close.lowerBound])
                let normalized = normalizedForMatching(inside)
                let generic: Set<String> = ["official", "audio", "video",
                    "music", "mv", "lyrics", "lyric", "hd", "hq", "320k",
                    "flac", "mp3", "explicit", "clean", "feat", "ft",
                    "featuring", "版", "version"]
                let tokens = normalized.split(separator: " ").map(String.init)
                    .filter { !generic.contains($0) }
                // feat 后面是合作歌手名，不算版本区分。
                if let featIndex = tokens.firstIndex(where: {
                    $0 == "feat" || $0 == "featuring"
                }) {
                    descriptors.formUnion(tokens[..<featIndex])
                } else {
                    descriptors.formUnion(tokens)
                }
                rest = rest[close.upperBound...]
            }
        }
        return descriptors
    }

    static func artistTokens(_ artist: String) -> [String] {
        normalizedForMatching(artist).split(separator: " ").map(String.init)
            .filter { !["feat", "and", "with", "duet", "x"].contains($0) }
    }

    /// 候选的自动匹配等级（0 最可信，见类注释），判定不过返回 nil。
    /// 专辑两边都已知且不一致直接不套：同歌不同专辑封面不同，
    /// 宁可占位不串图。
    public static func autoMatchTier(
        _ candidate: MetadataCandidate,
        title: String,
        artist: String,
        duration: TimeInterval?,
        album: String? = nil
    ) -> Int? {
        guard versionWords(in: title) == versionWords(in: candidate.title),
              titleDescriptors(title) == titleDescriptors(candidate.title)
        else { return nil }
        if albumMatches(candidate, album: album) == false { return nil }
        let diff: Double? = if let duration, let candidateDuration = candidate.durationSeconds {
            abs(candidateDuration - duration)
        } else { nil }
        let exactTitle = equalNormalized(candidate.title, title)
        let exactArtist = equalNormalized(candidate.artist, artist)
        if exactTitle, exactArtist {
            if diff == nil || diff! <= strictDurationTolerance { return 0 }
            if diff! <= 8, albumMatches(candidate, album: album) == true {
                return 1
            }
            return nil
        }
        guard coreTitle(candidate.title) == coreTitle(title),
              !coreTitle(title).isEmpty else { return nil }
        // 核心歌名判定（去括号/feat）比全等松：时长必须对上，
        // 或专辑对上且时长差 ≤5；两样都没有不自动套。
        let albumOK = albumMatches(candidate, album: album) == true
        guard (diff != nil && diff! <= 3) || (albumOK && (diff == nil || diff! <= 5))
        else { return nil }
        let candidateMain = mainArtistNormalized(candidate.artist)
        let wantedMain = mainArtistNormalized(artist)
        guard !candidateMain.isEmpty, !wantedMain.isEmpty else { return nil }
        if candidateMain == wantedMain { return 2 }
        // 合作歌手：一边歌手词组完整包含另一边主歌手（按词比，
        // 不做子串包含，防「周杰」串「周杰伦」这类）。
        let candidateTokens = artistTokens(candidate.artist)
        let wantedTokens = artistTokens(artist)
        func containsSequence(_ haystack: [String], _ needle: [String]) -> Bool {
            guard !needle.isEmpty, needle.count <= haystack.count else {
                return false
            }
            for start in 0...(haystack.count - needle.count)
            where Array(haystack[start..<(start + needle.count)]) == needle {
                return true
            }
            return false
        }
        if containsSequence(candidateTokens, wantedTokens)
            || containsSequence(wantedTokens, candidateTokens) {
            return 3
        }
        return nil
    }

    public static func isAutoMatch(
        _ candidate: MetadataCandidate,
        title: String,
        artist: String,
        duration: TimeInterval?,
        album: String? = nil
    ) -> Bool {
        autoMatchTier(candidate, title: title, artist: artist,
                      duration: duration, album: album) != nil
    }

    /// 从候选里挑自动采用的那个：等级最高；同级优先有歌词、
    /// 有封面、时长差小的。没有过判定的返回 nil。
    public static func autoMatchCandidate(
        title: String,
        artist: String,
        duration: TimeInterval? = nil,
        album: String? = nil,
        from candidates: [MetadataCandidate]
    ) -> MetadataCandidate? {
        candidates
            .compactMap { candidate -> (MetadataCandidate, Int)? in
                guard let tier = autoMatchTier(
                    candidate, title: title, artist: artist,
                    duration: duration, album: album)
                else { return nil }
                return (candidate, tier)
            }
            .sorted { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 < rhs.1 }
                // 歌词优先于封面：以前 iTunes 候选靠封面胜出，
                // LRCLIB 有歌词的候选被挤掉，导致只补封面没歌词。
                let lhsLyrics = lhs.0.hasSyncedLyrics == true
                    || lhs.0.hasPlainLyrics == true
                let rhsLyrics = rhs.0.hasSyncedLyrics == true
                    || rhs.0.hasPlainLyrics == true
                if lhsLyrics != rhsLyrics { return lhsLyrics }
                let lhsArt = lhs.0.artworkURL != nil
                let rhsArt = rhs.0.artworkURL != nil
                if lhsArt != rhsArt { return lhsArt }
                return durationDifference(lhs.0, duration)
                    < durationDifference(rhs.0, duration)
            }
            .first?.0
    }

    /// 搜索并返回可自动采用的候选（分级判定），没有返回 nil。
    public func autoMatch(
        title: String,
        artist: String,
        duration: TimeInterval? = nil,
        album: String? = nil
    ) async throws -> MetadataCandidate? {
        let candidates = try await searchCandidates(
            title: title, artist: artist, duration: duration, album: album)
        return Self.autoMatchCandidate(
            title: title, artist: artist, duration: duration,
            album: album, from: candidates)
    }

    /// 单个候选的封面能不能自动套（比整首匹配更严）：
    /// 歌名核心+主歌手对上、版本词/括号区分信息一致；
    /// 专辑已知时必须专辑对上；时长已知时候选时长差 ≤3
    /// （专辑对上放宽到 ≤5）；时长未知时必须专辑对上，
    /// 否则同名同歌手不同专辑分不清，宁可占位。
    public static func coverUsable(
        _ candidate: MetadataCandidate,
        title: String,
        artist: String,
        duration: TimeInterval? = nil,
        album: String? = nil
    ) -> Bool {
        guard candidate.artworkURL != nil,
              versionWords(in: title) == versionWords(in: candidate.title),
              titleDescriptors(title) == titleDescriptors(candidate.title),
              coreTitle(candidate.title) == coreTitle(title),
              !coreTitle(title).isEmpty,
              mainArtistNormalized(candidate.artist)
                == mainArtistNormalized(artist),
              !mainArtistNormalized(artist).isEmpty else { return false }
        let albumState = albumMatches(candidate, album: album)
        if albumState == false { return false }
        if let duration {
            guard let candidateDuration = candidate.durationSeconds else {
                return albumState == true
            }
            let diff = abs(candidateDuration - duration)
            return diff <= (albumState == true ? 5 : 3)
        }
        return albumState == true
    }

    /// 只找封面（全网多源候选里挑）：过 coverUsable 的里面
    /// 还要无歧义——同歌名同歌手出现多个不同专辑/不同图，
    /// 又没有专辑信息分清时不套，宁可占位不串图。
    public static func coverCandidate(
        title: String,
        artist: String,
        duration: TimeInterval? = nil,
        album: String? = nil,
        from candidates: [MetadataCandidate]
    ) -> MetadataCandidate? {
        let usable = candidates.filter {
            coverUsable($0, title: title, artist: artist,
                        duration: duration, album: album)
        }
        guard !usable.isEmpty else { return nil }
        if knownAlbum(album) == nil {
            // 没专辑信息：靠时长分清。过判定的是多个不同专辑时，
            // 只认时长差最小且明显胜出（次小差 ≥3 秒）的那个。
            let albums = Set(usable.map { normalizedAlbumName($0.album) })
            if albums.count > 1 {
                let sorted = usable.sorted {
                    durationDifference($0, duration)
                        < durationDifference($1, duration)
                }
                guard duration != nil, sorted.count >= 2,
                      durationDifference(sorted[1], duration)
                        - durationDifference(sorted[0], duration) >= 3
                else { return nil }
                return sorted[0]
            }
        }
        return usable.sorted { lhs, rhs in
            let lhsPriority = sourcePriority(lhs.source)
            let rhsPriority = sourcePriority(rhs.source)
            if lhsPriority != rhsPriority { return lhsPriority < rhsPriority }
            return durationDifference(lhs, duration)
                < durationDifference(rhs, duration)
        }.first
    }

    /// 给无封面候选找借图对象（同批候选池内）：
    /// 一级走 coverCandidate 严判（专辑/时长/歧义全过）；
    /// 二级只认歌名全等+主歌手相等+时长差 ≤3+版本词/括号
    /// 区分信息一致，且这类同歌候选只来自一个专辑（多个不同
    /// 专辑分不清是哪张图时不借，宁可占位不串图）。
    public static func artworkDonor(
        for candidate: MetadataCandidate,
        from pool: [MetadataCandidate]
    ) -> MetadataCandidate? {
        let donors = pool.filter {
            $0.artworkURL != nil && $0.id != candidate.id
        }
        guard !donors.isEmpty else { return nil }
        if let strict = coverCandidate(
            title: candidate.title, artist: candidate.artist,
            duration: candidate.durationSeconds, album: candidate.album,
            from: donors) {
            return strict
        }
        guard let duration = candidate.durationSeconds else { return nil }
        let exact = donors.filter { donor in
            equalNormalized(donor.title, candidate.title)
                && mainArtistNormalized(donor.artist)
                    == mainArtistNormalized(candidate.artist)
                && !mainArtistNormalized(candidate.artist).isEmpty
                && versionWords(in: donor.title)
                    == versionWords(in: candidate.title)
                && titleDescriptors(donor.title)
                    == titleDescriptors(candidate.title)
                && donor.durationSeconds.map { abs($0 - duration) <= 3 }
                    == true
        }
        let albums = Set(exact.map { normalizedAlbumName($0.album) })
            .subtracting([""])
        guard albums.count == 1 else { return nil }
        return exact.sorted { lhs, rhs in
            let lhsPriority = sourcePriority(lhs.source)
            let rhsPriority = sourcePriority(rhs.source)
            if lhsPriority != rhsPriority { return lhsPriority < rhsPriority }
            return durationDifference(lhs, duration)
                < durationDifference(rhs, duration)
        }.first
    }

    // MARK: - 专辑封面全网补

    /// 专辑无封面时全网补图：iTunes 专辑搜索（台区+美区）/
    /// 网易云 / QQ / 酷狗 / Deezer 专辑搜索并行，
    /// 专辑名归一全等（剥 - Single/- EP 后缀）+ 歌手相等
    /// （全等或主歌手相等）才认，判不准返回 nil 占位不串图。
    public func albumArtworkURL(album: String,
                                artist: String) async -> URL? {
        guard let wantedAlbum = Self.knownAlbum(album) else { return nil }
        let wantedArtist = MetadataCandidate.cleanedText(artist)
        guard !wantedArtist.isEmpty,
              Self.normalizedForMatching(wantedArtist) != "未知艺术家",
              Self.normalizedForMatching(wantedArtist) != "unknownartist"
        else { return nil }
        async let iTunesTW = capture {
            try await self.searchITunesAlbum(
                album: wantedAlbum, artist: wantedArtist,
                country: self.countryCode ?? "TW")
        }
        async let iTunesUS = capture {
            try await self.searchITunesAlbum(
                album: wantedAlbum, artist: wantedArtist, country: "US")
        }
        async let netease = capture {
            try await self.searchNetease(title: wantedAlbum,
                                         artist: wantedArtist)
        }
        async let qq = capture {
            try await self.searchQQ(title: wantedAlbum,
                                    artist: wantedArtist)
        }
        async let kugou = capture {
            try await self.searchKugou(title: wantedAlbum,
                                       artist: wantedArtist)
        }
        async let deezer = capture {
            try await self.searchDeezerAlbum(album: wantedAlbum,
                                             artist: wantedArtist)
        }
        let results = [await iTunesTW, await iTunesUS, await netease,
                       await qq, await kugou, await deezer]
        let wantedAlbumKey = Self.normalizedAlbumName(wantedAlbum)
        var matches: [MetadataCandidate] = []
        for result in results {
            guard case .success(let found) = result else { continue }
            for candidate in found {
                guard candidate.artworkURL != nil,
                      Self.normalizedAlbumName(candidate.album)
                        == wantedAlbumKey,
                      !wantedAlbumKey.isEmpty,
                      Self.equalNormalized(candidate.artist, wantedArtist)
                        || (Self.mainArtistNormalized(candidate.artist)
                            == Self.mainArtistNormalized(wantedArtist)
                            && !Self.mainArtistNormalized(wantedArtist)
                                .isEmpty)
                else { continue }
                matches.append(candidate)
            }
        }
        return matches.sorted {
            Self.sourcePriority($0.source) < Self.sourcePriority($1.source)
        }.first?.artworkURL
    }

    /// 规范化相等（空格不敏感：中文名带不带空格视为同名）。
    static func equalNormalized(_ lhs: String, _ rhs: String) -> Bool {
        let a = normalizedForMatching(lhs)
        let b = normalizedForMatching(rhs)
        if a.isEmpty || b.isEmpty { return false }
        return a == b
            || a.replacingOccurrences(of: " ", with: "")
                == b.replacingOccurrences(of: " ", with: "")
    }

    /// 歌名核心：去括号注记、feat 尾巴后规范化。
    /// 「晴天 (Live)」核心是「晴天」，但版本词守卫会单独拦串版。
    public static func coreTitle(_ title: String) -> String {
        var text = cleanedSearchTitle(title)
        // 去 feat/ft/featuring 及其后内容
        let lowered = text.lowercased()
        for marker in [" feat.", " feat ", " ft.", " ft ", " featuring "] {
            if let range = lowered.range(of: marker) {
                text = String(text[..<range.lowerBound])
                break
            }
        }
        return normalizedForMatching(text)
            .replacingOccurrences(of: " ", with: "")
    }

    /// 主歌手名（原文）：合作歌手分隔符前第一段。
    public static func mainArtistName(_ artist: String) -> String {
        var text = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        for separator in [" feat.", " feat ", " ft.", " ft ", " featuring ",
                          " & ", "、", "，", ",", " / ", " x ", " X ",
                          " with ", " duet "] {
            if let range = text.range(of: separator, options: .caseInsensitive) {
                text = String(text[..<range.lowerBound])
            }
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? artist : trimmed
    }

    static func mainArtistNormalized(_ artist: String) -> String {
        normalizedForMatching(mainArtistName(artist))
            .replacingOccurrences(of: " ", with: "")
    }

    /// 版本词集合：两边不一致就不自动套（原版 vs Live/伴奏/Remix…）。
    static func versionWords(in title: String) -> Set<String> {
        let normalized = " " + normalizedForMatching(title) + " "
        let words = ["live", "remix", "instrumental", "acoustic", "demo",
                     "karaoke", "伴奏", "现场", "演唱会", "翻唱", "加速",
                     "慢速", "变速", "dj", "钢琴版", "吉他版", "纯音乐",
                     "remaster", "remastered", "重录", "新版", "旧版",
                     "deluxe", "edition", "sped", "slowed", "reverb",
                     "nightcore", "8d", "dolby", "atmos", "spatial",
                     "mono", "stereo", "radio", "edit", "extended",
                     "original", "cover", "tribute", "钢琴", "吉他",
                     "小提琴", "大提琴", "二胡", "古筝", "哼唱", "清唱"]
        return Set(words.filter { word in
            word.allSatisfy(\.isASCII)
                ? normalized.contains(" \(word) ")
                : normalized.contains(word)
        })
    }

    /// 搜索词清洗：去扩展名、音轨号前缀、括号注记、书名号，
    /// 保留原文大小写。判定不用这个，只用来发搜索请求。
    public static func cleanedSearchTitle(_ title: String) -> String {
        var text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        for ext in [".mp3", ".flac", ".m4a", ".wav", ".ape", ".ogg", ".opus",
                    ".wma", ".aac", ".aiff", ".alac", ".dsf", ".dff"] {
            if text.lowercased().hasSuffix(ext) {
                text = String(text.dropLast(ext.count))
                break
            }
        }
        // 音轨号前缀：「01. 」「01 - 」「01_」「【01】」
        if let range = text.range(
            of: "^[【\\[(]?\\d{1,3}[】\\])]?[\\.\\-_、 ]+",
            options: .regularExpression) {
            text = String(text[range.upperBound...])
        }
        // 去括号注记段（中英文括号）
        for pair in [("(", ")"), ("（", "）"), ("[", "]"), ("【", "】")] {
            while let open = text.range(of: pair.0),
                  let close = text.range(of: pair.1, range: open.upperBound..<text.endIndex) {
                text.removeSubrange(open.lowerBound..<close.upperBound)
            }
        }
        text = text.replacingOccurrences(of: "《", with: "")
            .replacingOccurrences(of: "》", with: "")
        let cleaned = text.trimmingCharacters(
            in: CharacterSet.whitespacesAndNewlines.union(
                CharacterSet(charactersIn: "-–—_·")))
        return cleaned.isEmpty ? title : cleaned
    }

    /// 匹配用规范化：繁体转简体，折叠大小写/重音/全半角，`&` 按 and，
    /// featuring/ft 按 feat.，其余标点符号变空格并压缩空白。
    /// 版本词（live/remix/deluxe 等）保留，不同版本规范化后仍不相等。
    public static func normalizedForMatching(_ value: String) -> String {
        let simplified = value.applyingTransform(
            StringTransform(rawValue: "Hant-Hans"), reverse: false) ?? value
        let folded = simplified.folding(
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

        var lrclibResult: OnlineLyrics?
        if let record = try await lrclibGet(candidate: candidate),
           Self.isAutoMatch(
               record.asCandidate, title: candidate.title,
               artist: candidate.artist, duration: candidate.durationSeconds) {
            lrclibResult = onlineLyrics(from: record, candidate: candidate)
        }
        if lrclibResult == nil {
            let records = try await lrclibSearchRecords(
                title: candidate.title, artist: candidate.artist)
            if let record = records.first(where: {
                Self.isAutoMatch(
                    $0.asCandidate, title: candidate.title,
                    artist: candidate.artist,
                    duration: candidate.durationSeconds)
            }) {
                lrclibResult = onlineLyrics(from: record, candidate: candidate)
            }
        }
        // 网易云/QQ/酷狗多源：外文歌优先带自带译文的源
        // （tlyric/trans），LRCLIB 无译文不能挡住译文。
        let multi = await multiSourceLyrics(candidate: candidate)
        if let multi, multi.translatedLyrics != nil { return multi }
        if let lrclibResult { return lrclibResult }
        if let multi { return multi }
        // LRCLIB 没有：退 lyrics.ovh 纯文本歌词（无时间轴，静态展示，
        // 不伪造同步）。它按歌手/歌名精确查，查不到就是没有。
        if let plain = try? await lyricsOVH(
            title: Self.cleanedSearchTitle(candidate.title),
            artist: Self.mainArtistName(candidate.artist)),
           !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return OnlineLyrics(
                candidate: candidate, lrclibID: 0,
                syncedLyrics: nil, plainLyrics: plain, instrumental: false)
        }
        return nil
    }


    // MARK: - 多源歌词（网易云 / QQ / 酷狗）

    private struct LyricHit { let title: String; let artist: String
        let album: String?; let duration: Double?; let text: String
        var translatedText: String? = nil }

    private func lyricHitMatches(_ hit: LyricHit,
                                 candidate: MetadataCandidate) -> Bool {
        guard Self.versionWords(in: candidate.title)
                == Self.versionWords(in: hit.title),
              !Self.coreTitle(candidate.title).isEmpty else { return false }
        if Self.coreTitle(hit.title) != Self.coreTitle(candidate.title) {
            // 译名歌名（如 Growl 在网易云叫「咆哮 (Growl)」）：
            // 歌手+专辑都对上且时长差 ≤3 秒才认，防串版。
            let artistExact = Self.equalNormalized(hit.artist, candidate.artist)
                || Self.mainArtistNormalized(hit.artist)
                    == Self.mainArtistNormalized(candidate.artist)
            let albumExact = hit.album != nil && candidate.album != nil
                && Self.equalNormalized(hit.album!, candidate.album!)
            guard artistExact, albumExact,
                  let d = candidate.durationSeconds, let hd = hit.duration,
                  abs(d - hd) <= 3 else { return false }
            return true
        }
        let artistOK = Self.equalNormalized(hit.artist, candidate.artist)
            || Self.mainArtistNormalized(hit.artist)
                == Self.mainArtistNormalized(candidate.artist)
        let albumOK = hit.album != nil && candidate.album != nil
            && Self.equalNormalized(hit.album!, candidate.album!)
        if let d = candidate.durationSeconds, let hd = hit.duration {
            let diff = abs(d - hd)
            // 歌手对上容差 10 秒；歌手是别名（英文/繁体）时
            // 靠歌名+时长≤5 秒，或专辑对上+时长≤10 秒。
            return artistOK ? diff <= 10 : (diff <= 5 || (albumOK && diff <= 10))
        }
        return artistOK || albumOK
    }

    /// 快速取源自带译文（播放即触发，不等整首匹配队列）：
    /// 网易云/QQ 并行，谁先带译文用谁。
    public func fastTranslatedLyrics(title: String, artist: String,
                                     album: String?,
                                     duration: Double?) async -> String? {
        let candidate = MetadataCandidate(
            source: .netease, externalID: "fast", title: title,
            artist: artist, album: album, durationSeconds: duration)
        let t = Self.cleanedSearchTitle(title)
        let a = Self.mainArtistName(artist)
        async let netease = neteaseLyrics(title: t, artist: a, candidate: candidate)
        async let qq = qqLyrics(title: t, artist: a, candidate: candidate)
        let hits = await [netease, qq].compactMap { $0 }
            .filter { lyricHitMatches($0, candidate: candidate) }
        return hits.first(where: { $0.translatedText != nil })?.translatedText
    }

    private func multiSourceLyrics(
        candidate: MetadataCandidate) async -> OnlineLyrics? {
        let title = Self.cleanedSearchTitle(candidate.title)
        let artist = Self.mainArtistName(candidate.artist)
        async let netease = neteaseLyrics(title: title, artist: artist,
                                          candidate: candidate)
        async let qq = qqLyrics(title: title, artist: artist,
                                candidate: candidate)
        async let kugou = kugouLyrics(title: title, artist: artist,
                                      candidate: candidate)
        let hits = await [netease, qq, kugou].compactMap { $0 }
            .filter { lyricHitMatches($0, candidate: candidate)
                && $0.text.contains("[") }
        // 带自带译文的优先，其次按网易云/QQ/酷狗顺序。
        guard let hit = hits.first(where: { $0.translatedText != nil })
            ?? hits.first else { return nil }
        return OnlineLyrics(candidate: candidate, lrclibID: 0,
                            syncedLyrics: hit.text, plainLyrics: nil,
                            instrumental: false,
                            translatedLyrics: hit.translatedText)
    }

    private func fetchJSON(_ url: URL, referer: String? = nil) async -> Any? {
        var req = URLRequest(url: url); req.timeoutInterval = 10
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15",
                     forHTTPHeaderField: "User-Agent")
        if let referer { req.setValue(referer, forHTTPHeaderField: "Referer") }
        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false
        else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    private func neteaseLyrics(title: String, artist: String,
                               candidate: MetadataCandidate) async -> LyricHit? {
        for keyword in ["\(artist) \(title)", title] {
            guard let url = try? makeURL(
                base: "https://music.163.com/api/cloudsearch/pc",
                queryItems: [URLQueryItem(name: "s", value: keyword),
                             URLQueryItem(name: "type", value: "1"),
                             URLQueryItem(name: "limit", value: "10"),
                             URLQueryItem(name: "offset", value: "0")]),
                  let root = await fetchJSON(url, referer: "https://music.163.com/")
                    as? [String: Any],
                  let songs = (root["result"] as? [String: Any])?["songs"]
                    as? [[String: Any]] else { continue }
            for song in songs {
                guard let id = song["id"] as? Int,
                      let name = song["name"] as? String else { continue }
                let artists = ((song["ar"] as? [[String: Any]])
                    ?? (song["artists"] as? [[String: Any]]) ?? [])
                    .compactMap { $0["name"] as? String }.joined(separator: "/")
                let album = ((song["al"] as? [String: Any])
                    ?? (song["album"] as? [String: Any]))?["name"] as? String
                let dur = ((song["dt"] as? Double)
                    ?? (song["duration"] as? Double)).map { $0 / 1000 }
                let probe = LyricHit(title: name, artist: artists, album: album,
                                     duration: dur, text: "[")
                guard lyricHitMatches(probe, candidate: candidate),
                      let lurl = try? makeURL(
                        base: "https://music.163.com/api/song/lyric",
                        queryItems: [URLQueryItem(name: "id", value: String(id)),
                                     URLQueryItem(name: "lv", value: "-1"),
                                     URLQueryItem(name: "kv", value: "-1"),
                                     URLQueryItem(name: "tv", value: "-1")]),
                      let lroot = await fetchJSON(lurl, referer: "https://music.163.com/")
                        as? [String: Any],
                      let text = (lroot["lrc"] as? [String: Any])?["lyric"] as? String,
                      !text.isEmpty else { continue }
                let translated = (lroot["tlyric"] as? [String: Any])?["lyric"]
                    as? String
                return LyricHit(title: name, artist: artists, album: album,
                                duration: dur, text: text,
                                translatedText: (translated?.isEmpty == false)
                                    ? translated : nil)
            }
        }
        return nil
    }

    private func qqLyrics(title: String, artist: String,
                          candidate: MetadataCandidate) async -> LyricHit? {
        for keyword in ["\(artist) \(title)", title] {
            guard let url = try? makeURL(
                base: "https://c.y.qq.com/soso/fcgi-bin/client_search_cp",
                queryItems: [URLQueryItem(name: "w", value: keyword),
                             URLQueryItem(name: "format", value: "json"),
                             URLQueryItem(name: "n", value: "10"),
                             URLQueryItem(name: "p", value: "1")]),
                  let root = await fetchJSON(url, referer: "https://y.qq.com/")
                    as? [String: Any],
                  let list = (((root["data"] as? [String: Any])?["song"]
                    as? [String: Any])?["list"]) as? [[String: Any]]
            else { continue }
            for song in list {
                guard let mid = song["songmid"] as? String,
                      let name = song["songname"] as? String else { continue }
                let singers = (song["singer"] as? [[String: Any]] ?? [])
                    .compactMap { $0["name"] as? String }.joined(separator: "/")
                let album = song["albumname"] as? String
                let dur = (song["interval"] as? Double)
                let probe = LyricHit(title: name, artist: singers, album: album,
                                     duration: dur, text: "[")
                guard lyricHitMatches(probe, candidate: candidate),
                      let lurl = try? makeURL(
                        base: "https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg",
                        queryItems: [URLQueryItem(name: "songmid", value: mid),
                                     URLQueryItem(name: "format", value: "json"),
                                     URLQueryItem(name: "nobase64", value: "1")]),
                      let lroot = await fetchJSON(lurl, referer: "https://y.qq.com/")
                        as? [String: Any],
                      let text = lroot["lyric"] as? String, !text.isEmpty
                else { continue }
                let translated = lroot["trans"] as? String
                return LyricHit(title: name, artist: singers, album: album,
                                duration: dur, text: text,
                                translatedText: (translated?.isEmpty == false)
                                    ? translated : nil)
            }
        }
        return nil
    }

    private func kugouLyrics(title: String, artist: String,
                             candidate: MetadataCandidate) async -> LyricHit? {
        for keyword in ["\(artist) \(title)", title] {
            guard let url = try? makeURL(
                base: "https://mobilecdn.kugou.com/api/v3/search/song",
                queryItems: [URLQueryItem(name: "format", value: "json"),
                             URLQueryItem(name: "keyword", value: keyword),
                             URLQueryItem(name: "page", value: "1"),
                             URLQueryItem(name: "pagesize", value: "10")]),
                  let root = await fetchJSON(url) as? [String: Any],
                  let info = (root["data"] as? [String: Any])?["info"]
                    as? [[String: Any]] else { continue }
            for song in info {
                guard let hash = song["hash"] as? String,
                      let name = song["songname"] as? String else { continue }
                let singer = song["singername"] as? String ?? ""
                let album = song["album_name"] as? String
                let dur = song["duration"] as? Double
                let probe = LyricHit(title: name, artist: singer, album: album,
                                     duration: dur, text: "[")
                guard lyricHitMatches(probe, candidate: candidate),
                      let surl = try? makeURL(
                        base: "https://lyrics.kugou.com/search",
                        queryItems: [URLQueryItem(name: "ver", value: "1"),
                                     URLQueryItem(name: "man", value: "yes"),
                                     URLQueryItem(name: "client", value: "mobi"),
                                     URLQueryItem(name: "keyword", value: "\(singer) \(name)"),
                                     URLQueryItem(name: "duration",
                                                  value: String(Int((dur ?? 0) * 1000))),
                                     URLQueryItem(name: "hash", value: hash)]),
                      let sroot = await fetchJSON(surl) as? [String: Any],
                      let first = (sroot["candidates"] as? [[String: Any]])?.first,
                      let lid = first["id"] as? Int,
                      let key = first["accesskey"] as? String,
                      let durl = try? makeURL(
                        base: "https://lyrics.kugou.com/download",
                        queryItems: [URLQueryItem(name: "ver", value: "1"),
                                     URLQueryItem(name: "client", value: "pc"),
                                     URLQueryItem(name: "id", value: String(lid)),
                                     URLQueryItem(name: "accesskey", value: key),
                                     URLQueryItem(name: "fmt", value: "lrc"),
                                     URLQueryItem(name: "charset", value: "utf8")]),
                      let droot = await fetchJSON(durl) as? [String: Any],
                      let b64 = droot["content"] as? String,
                      let data = Data(base64Encoded: b64),
                      let text = String(data: data, encoding: .utf8),
                      !text.isEmpty else { continue }
                return LyricHit(title: name, artist: singer, album: album,
                                duration: dur, text: text)
            }
        }
        return nil
    }

    private func lyricsOVH(title: String, artist: String) async throws -> String? {
        let path = "/v1/\(artist)/\(title)"
        guard let encoded = path.addingPercentEncoding(
                withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://api.lyrics.ovh" + encoded)
        else { return nil }
        struct Response: Decodable { let lyrics: String? }
        let response: Response? = try await getJSONOptional(url)
        return response?.lyrics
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

    private func searchITunes(
        title: String, artist: String, country: String
    ) async throws -> [MetadataCandidate] {
        let queryItems = [
            URLQueryItem(name: "term", value: "\(artist) \(title)"),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "25"),
            URLQueryItem(name: "country", value: country),
        ]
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

    /// iTunes 专辑搜索（entity=album）：候选 title/album 都是
    /// collectionName，封面同歌曲搜索的升尺寸规则。
    private func searchITunesAlbum(
        album: String, artist: String, country: String
    ) async throws -> [MetadataCandidate] {
        let url = try makeURL(
            base: "https://itunes.apple.com/search",
            queryItems: [
                URLQueryItem(name: "term", value: "\(artist) \(album)"),
                URLQueryItem(name: "media", value: "music"),
                URLQueryItem(name: "entity", value: "album"),
                URLQueryItem(name: "limit", value: "25"),
                URLQueryItem(name: "country", value: country),
            ])
        let response: ITunesSearchResponse = try await getJSON(url)
        return response.results.compactMap { item in
            guard let collectionID = item.collectionId,
                  let collectionName = item.collectionName,
                  !collectionName.isEmpty,
                  let artistName = item.artistName,
                  !artistName.isEmpty else { return nil }
            return MetadataCandidate(
                source: .iTunes,
                externalID: "album:\(collectionID)",
                title: collectionName,
                artist: artistName,
                album: collectionName,
                artworkURL: item.artworkUrl100
                    .flatMap(Self.upgradedArtworkURL),
                releaseYear: item.releaseDate.flatMap(Self.releaseYear),
                genre: item.primaryGenreName)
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

    // MARK: - Deezer 公开搜索（免密钥，封面 cover_xl 1000x1000）

    private func searchDeezer(
        title: String, artist: String
    ) async throws -> [MetadataCandidate] {
        let url = try makeURL(
            base: "https://api.deezer.com/search",
            queryItems: [
                URLQueryItem(name: "q", value: "artist:\"\(artist)\" track:\"\(title)\""),
                URLQueryItem(name: "limit", value: "25"),
            ])
        let response: DeezerSearchResponse = try await getJSON(url)
        return response.data.compactMap { item in
            guard !item.title.isEmpty, !item.artist.name.isEmpty else { return nil }
            return MetadataCandidate(
                source: .deezer,
                externalID: String(item.id),
                title: item.title,
                artist: item.artist.name,
                album: item.album?.title,
                durationSeconds: item.duration.map(Double.init),
                artworkURL: (item.album?.coverXL ?? item.album?.coverBig)
                    .flatMap { URL(string: $0) })
        }
    }

    /// Deezer 专辑搜索（免密钥，cover_xl 1000x1000）。
    private func searchDeezerAlbum(
        album: String, artist: String
    ) async throws -> [MetadataCandidate] {
        let url = try makeURL(
            base: "https://api.deezer.com/search/album",
            queryItems: [
                URLQueryItem(name: "q",
                             value: "artist:\"\(artist)\" album:\"\(album)\""),
                URLQueryItem(name: "limit", value: "25"),
            ])
        let response: DeezerAlbumSearchResponse = try await getJSON(url)
        return response.data.compactMap { item in
            guard !item.title.isEmpty, let artistName = item.artist?.name,
                  !artistName.isEmpty else { return nil }
            return MetadataCandidate(
                source: .deezer,
                externalID: "album:\(item.id)",
                title: item.title,
                artist: artistName,
                album: item.title,
                artworkURL: (item.coverXL ?? item.coverBig)
                    .flatMap { URL(string: $0) })
        }
    }

    // MARK: - 网易云 / QQ / 酷狗（全网搜封面，公开搜索带专辑图）

    private func searchNetease(
        title: String, artist: String
    ) async throws -> [MetadataCandidate] {
        let url = try makeURL(
            base: "https://music.163.com/api/cloudsearch/pc",
            queryItems: [URLQueryItem(name: "s", value: "\(artist) \(title)"),
                         URLQueryItem(name: "type", value: "1"),
                         URLQueryItem(name: "limit", value: "25"),
                         URLQueryItem(name: "offset", value: "0")])
        guard let root = await fetchJSON(url, referer: "https://music.163.com/")
                as? [String: Any],
              let songs = (root["result"] as? [String: Any])?["songs"]
                as? [[String: Any]] else {
            throw OnlineMetadataError.malformedResponse
        }
        return songs.compactMap { song in
            guard let id = song["id"] as? Int,
                  let name = song["name"] as? String, !name.isEmpty
            else { return nil }
            let artists = ((song["ar"] as? [[String: Any]])
                ?? (song["artists"] as? [[String: Any]]) ?? [])
                .compactMap { $0["name"] as? String }
                .joined(separator: "/")
            guard !artists.isEmpty else { return nil }
            let albumInfo = (song["al"] as? [String: Any])
                ?? (song["album"] as? [String: Any])
            // picUrl 是 http 的 3000x3000 原图（1MB+）：转 https
            // 并用 param 限到 1000，候选列表/套用封面都不再拉原图
            // （原图在列表里全灰半天出不来，真机 bug）。
            let pic = (albumInfo?["picUrl"] as? String)
                .flatMap { text -> URL? in
                    var upgraded = text
                    if upgraded.hasPrefix("http://") {
                        upgraded = "https://" + upgraded.dropFirst(7)
                    }
                    if !upgraded.contains("param=") {
                        upgraded += (upgraded.contains("?") ? "&" : "?")
                            + "param=1000y1000"
                    }
                    return URL(string: upgraded)
                }
            let dur = ((song["dt"] as? Double)
                ?? (song["duration"] as? Double)).map { $0 / 1000 }
            return MetadataCandidate(
                source: .netease, externalID: String(id),
                title: name, artist: artists,
                album: albumInfo?["name"] as? String,
                durationSeconds: dur, artworkURL: pic)
        }
    }

    private func searchQQ(
        title: String, artist: String
    ) async throws -> [MetadataCandidate] {
        let url = try makeURL(
            base: "https://c.y.qq.com/soso/fcgi-bin/client_search_cp",
            queryItems: [URLQueryItem(name: "w", value: "\(artist) \(title)"),
                         URLQueryItem(name: "format", value: "json"),
                         URLQueryItem(name: "n", value: "25"),
                         URLQueryItem(name: "p", value: "1")])
        guard let root = await fetchJSON(url, referer: "https://y.qq.com/")
                as? [String: Any],
              let list = (((root["data"] as? [String: Any])?["song"]
                as? [String: Any])?["list"]) as? [[String: Any]] else {
            throw OnlineMetadataError.malformedResponse
        }
        return list.compactMap { song in
            guard let mid = song["songmid"] as? String,
                  let name = song["songname"] as? String, !name.isEmpty
            else { return nil }
            let singers = (song["singer"] as? [[String: Any]] ?? [])
                .compactMap { $0["name"] as? String }
                .joined(separator: "/")
            guard !singers.isEmpty else { return nil }
            let albumMid = song["albummid"] as? String
            let pic = albumMid.flatMap { mid -> URL? in
                mid.isEmpty ? nil : URL(string:
                    "https://y.qq.com/music/photo_new/T002R500x500M000\(mid).jpg")
            }
            return MetadataCandidate(
                source: .qq, externalID: mid,
                title: name, artist: singers,
                album: song["albumname"] as? String,
                durationSeconds: song["interval"] as? Double,
                artworkURL: pic)
        }
    }

    private func searchKugou(
        title: String, artist: String
    ) async throws -> [MetadataCandidate] {
        let url = try makeURL(
            base: "https://mobilecdn.kugou.com/api/v3/search/song",
            queryItems: [URLQueryItem(name: "format", value: "json"),
                         URLQueryItem(name: "keyword",
                                      value: "\(artist) \(title)"),
                         URLQueryItem(name: "page", value: "1"),
                         URLQueryItem(name: "pagesize", value: "25")])
        guard let root = await fetchJSON(url) as? [String: Any],
              let info = (root["data"] as? [String: Any])?["info"]
                as? [[String: Any]] else {
            throw OnlineMetadataError.malformedResponse
        }
        return info.compactMap { song in
            guard let hash = song["hash"] as? String,
                  let name = song["songname"] as? String, !name.isEmpty,
                  let singer = song["singername"] as? String,
                  !singer.isEmpty else { return nil }
            let pic = (song["imgurl"] as? String).flatMap { text -> URL? in
                var sized = text.replacingOccurrences(
                    of: "{size}", with: "400")
                if sized.hasPrefix("http://") {
                    sized = "https://" + sized.dropFirst(7)
                }
                return sized.isEmpty ? nil : URL(string: sized)
            }
            return MetadataCandidate(
                source: .kugou, externalID: hash,
                title: name, artist: singer,
                album: song["album_name"] as? String,
                durationSeconds: song["duration"] as? Double,
                artworkURL: pic)
        }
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
                // 封面走 Cover Art Archive（按发行 MBID 取正面图；
                // 该发行没封面时下载 404，套用层会再找别的源补）。
                artworkURL: release?.id.flatMap {
                    URL(string: "https://coverartarchive.org/release/\($0)/front-500")
                },
                releaseYear: release?.date.flatMap(Self.releaseYear),
                isrc: recording.isrcs?.first,
                score: recording.score)
        }
    }

    // MARK: - LRCLIB

    private func searchLRCLIB(title: String, artist: String) async throws -> [MetadataCandidate] {
        let records = try await lrclibSearchRecords(title: title, artist: artist)
        if !records.isEmpty { return records.map(\.asCandidate) }
        // 精确字段查不到时退自由文本 q（歌手写法不同也能捞回来，
        // 判定层照样把关，不会因此串歌）。
        let url = try makeURL(
            base: "https://lrclib.net/api/search",
            queryItems: [URLQueryItem(name: "q", value: "\(artist) \(title)")])
        let fallback: [LRCLIBRecord] = try await getJSON(url)
        return fallback.map(\.asCandidate)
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
        case .netease: return 1
        case .qq: return 2
        case .kugou: return 3
        case .deezer: return 4
        case .lrclib: return 5
        case .musicBrainz: return 6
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
        let collectionId: Int?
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

private struct DeezerSearchResponse: Decodable {
    struct Artist: Decodable { let name: String }
    struct Album: Decodable {
        let title: String?
        let coverXL: String?
        let coverBig: String?
        private enum CodingKeys: String, CodingKey {
            case title
            case coverXL = "cover_xl"
            case coverBig = "cover_big"
        }
    }
    struct Item: Decodable {
        let id: Int
        let title: String
        /// 秒。
        let duration: Int?
        let artist: Artist
        let album: Album?
    }
    let data: [Item]
}

private struct DeezerAlbumSearchResponse: Decodable {
    struct Artist: Decodable { let name: String }
    struct Item: Decodable {
        let id: Int
        let title: String
        let coverXL: String?
        let coverBig: String?
        let artist: Artist?
        private enum CodingKeys: String, CodingKey {
            case id, title, artist
            case coverXL = "cover_xl"
            case coverBig = "cover_big"
        }
    }
    let data: [Item]
}

private struct MusicBrainzSearchResponse: Decodable {
    struct ArtistCredit: Decodable {
        let name: String?
        let joinphrase: String?
    }
    struct Release: Decodable {
        let id: String?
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
