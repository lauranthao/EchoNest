import Foundation

public struct PlaybackQueue: Equatable, Sendable {
    public private(set) var tracks: [Track]
    public private(set) var currentTrackID: String?

    public init(tracks: [Track] = [], currentTrackID: String? = nil) {
        var seen = Set<String>()
        self.tracks = tracks.filter { seen.insert($0.id).inserted }
        self.currentTrackID = currentTrackID
        if let id = currentTrackID, !self.tracks.contains(where: { $0.id == id }) {
            self.tracks.insert(
                Track(id: id, title: "", artist: "", sourceID: "unknown"),
                at: 0
            )
        }
    }

    public mutating func play(_ track: Track) {
        if let index = tracks.firstIndex(where: { $0.id == track.id }) {
            tracks[index] = track
        } else {
            tracks.insert(track, at: 0)
        }
        currentTrackID = track.id
    }

    public mutating func remove(trackID: String) {
        tracks.removeAll { $0.id == trackID }
        if currentTrackID == trackID { currentTrackID = nil }
    }

    public func next(after trackID: String? = nil) -> Track? {
        guard let id = trackID ?? currentTrackID,
              let index = tracks.firstIndex(where: { $0.id == id }),
              tracks.indices.contains(index + 1) else { return nil }
        return tracks[index + 1]
    }
}
