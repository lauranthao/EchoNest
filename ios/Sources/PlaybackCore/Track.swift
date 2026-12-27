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
