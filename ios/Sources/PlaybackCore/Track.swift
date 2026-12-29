import Foundation

public struct Track: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let sourceID: String
    public let sourceTrackID: String
    public let title: String
    public let artist: String
    public let album: String?
    public let durationSeconds: Int?
    public let coverArtID: String?
    public let albumID: String?
    public let artistID: String?
    public let trackNumber: Int?
    public let year: Int?
    public let genre: String?

    public init(
        id: String,
        title: String,
        artist: String,
        sourceID: String = "local",
        sourceTrackID: String? = nil,
        album: String? = nil,
        durationSeconds: Int? = nil,
        coverArtID: String? = nil,
        albumID: String? = nil,
        artistID: String? = nil,
        trackNumber: Int? = nil,
        year: Int? = nil,
        genre: String? = nil
    ) {
        self.id = id
        self.sourceID = sourceID
        self.sourceTrackID = sourceTrackID ?? id
        self.title = title
        self.artist = artist
        self.album = album
        self.durationSeconds = durationSeconds
        self.coverArtID = coverArtID
        self.albumID = albumID
        self.artistID = artistID
        self.trackNumber = trackNumber
        self.year = year
        self.genre = genre
    }

    private enum CodingKeys: String, CodingKey {
        case id, sourceID, sourceTrackID, title, artist, album, durationSeconds
        case coverArtID, albumID, artistID, trackNumber, year, genre
    }

    /// 新字段/可选字段一律 decodeIfPresent 容错：旧版本存的数据缺字段
    /// 也能读出来，不整批收藏/队列一起丢。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedID = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        sourceID = try c.decodeIfPresent(String.self, forKey: .sourceID) ?? "local"
        let decodedSourceTrackID = try c.decodeIfPresent(
            String.self, forKey: .sourceTrackID) ?? ""
        // 旧/损坏存档缺 id 时不能留空串：空 id 会让所有这类歌在列表里
        // 撞成同一个 Identifiable 身份、收藏/队列互相串。按来源键重建，
        // 两边都缺才退随机 id。
        if !decodedID.isEmpty {
            id = decodedID
            sourceTrackID = decodedSourceTrackID.isEmpty ? decodedID : decodedSourceTrackID
        } else if !decodedSourceTrackID.isEmpty {
            id = "\(sourceID):\(decodedSourceTrackID)"
            sourceTrackID = decodedSourceTrackID
        } else {
            let generated = UUID().uuidString
            id = generated
            sourceTrackID = generated
        }
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "未知歌曲"
        artist = try c.decodeIfPresent(String.self, forKey: .artist) ?? "未知艺术家"
        album = try c.decodeIfPresent(String.self, forKey: .album)
        durationSeconds = try c.decodeIfPresent(Int.self, forKey: .durationSeconds)
        coverArtID = try c.decodeIfPresent(String.self, forKey: .coverArtID)
        albumID = try c.decodeIfPresent(String.self, forKey: .albumID)
        artistID = try c.decodeIfPresent(String.self, forKey: .artistID)
        trackNumber = try c.decodeIfPresent(Int.self, forKey: .trackNumber)
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        genre = try c.decodeIfPresent(String.self, forKey: .genre)
    }

    public init(
        sourceID: String,
        sourceTrackID: String,
        title: String,
        artist: String,
        album: String? = nil,
        durationSeconds: Int? = nil,
        coverArtID: String? = nil,
        albumID: String? = nil,
        artistID: String? = nil,
        trackNumber: Int? = nil,
        year: Int? = nil,
        genre: String? = nil
    ) {
        self.init(
            id: "\(sourceID):\(sourceTrackID)",
            title: title,
            artist: artist,
            sourceID: sourceID,
            sourceTrackID: sourceTrackID,
            album: album,
            durationSeconds: durationSeconds,
            coverArtID: coverArtID,
            albumID: albumID,
            artistID: artistID,
            trackNumber: trackNumber,
            year: year,
            genre: genre
        )
    }
}

/// 文件名拆歌手/歌名（本地导入、云盘、WebDAV、共享共用一份）。
/// 常见两种顺序都有：「歌手 - 歌名」和「歌名 - 歌手」（如
/// 「16月6日晴 - 陈奕迅」）。默认按歌手在前；左边明显是歌名
/// （带日期、括号版本词、feat）且右边像人名时才反过来。
/// 拆不准的由在线严格匹配反查纠正，不在这里猜。
public enum FilenameTrackParser {
    public static func parse(_ base: String,
                             fallbackArtist: String) -> (title: String, artist: String) {
        var name = base.trimmingCharacters(in: .whitespacesAndNewlines)
        // 去掉曲目号前缀：01. / 01、 / 01_ / 01 - / 01- / 01 –
        // 之前漏了横线形态，「01 - 歌名」会把曲目号当成歌手。
        if let range = name.range(
            of: #"^\d{1,3}\s*[.、_\-–—]\s*"#, options: .regularExpression) {
            let stripped = String(name[range.upperBound...])
            if !stripped.isEmpty { name = stripped }
        }
        for separator in [" - ", " – ", " — ", "-", "–", "—"] {
            let parts = name.components(separatedBy: separator)
            guard parts.count >= 2 else { continue }
            let left = parts[0].trimmingCharacters(in: .whitespaces)
            let right = parts.dropFirst().joined(separator: separator)
                .trimmingCharacters(in: .whitespaces)
            guard !left.isEmpty, !right.isEmpty, left.count <= 60 else {
                continue
            }
            // 纯数字的左边（年份、曲目号）不是歌手名，宁可不拆。
            if left.allSatisfy({ $0.isNumber || $0.isWhitespace }) { continue }
            if looksLikeTitle(left), !looksLikeTitle(right),
               right.count <= 30 {
                return (title: left, artist: right)
            }
            return (title: right, artist: left)
        }
        return (title: name, artist: fallbackArtist)
    }

    /// 明显是歌名不是人名的特征：日期、括号、版本/合作词。
    static func looksLikeTitle(_ text: String) -> Bool {
        if text.contains("月"), text.contains("日") { return true }
        if text.contains("(") || text.contains("（")
            || text.contains("[") || text.contains("【") { return true }
        let lowered = text.lowercased()
        for word in ["feat", "ft.", "live", "remix", "伴奏", "现场",
                     "版)", "版）", "cover", "demo"] {
            if lowered.contains(word) { return true }
        }
        return false
    }
}
