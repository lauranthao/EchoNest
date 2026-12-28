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
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        sourceID = try c.decodeIfPresent(String.self, forKey: .sourceID) ?? "local"
        sourceTrackID = try c.decodeIfPresent(String.self, forKey: .sourceTrackID) ?? id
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
