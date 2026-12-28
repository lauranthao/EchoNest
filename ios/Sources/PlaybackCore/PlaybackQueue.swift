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

    public var currentIndex: Int? {
        guard let id = currentTrackID else { return nil }
        return tracks.firstIndex(where: { $0.id == id })
    }

    public mutating func play(_ track: Track) {
        if let index = tracks.firstIndex(where: { $0.id == track.id }) {
            tracks[index] = track
        } else {
            tracks.insert(track, at: 0)
        }
        currentTrackID = track.id
    }

    /// Add tracks to the end without introducing duplicate identities.
    public mutating func append(contentsOf incoming: [Track]) {
        var known = Set(tracks.map(\.id))
        tracks.append(contentsOf: incoming.filter { known.insert($0.id).inserted })
    }

    /// Insert upcoming tracks immediately after the current item, preserving their order.
    public mutating func insertNext(_ incoming: [Track]) {
        var known = Set(tracks.map(\.id))
        let unique = incoming.filter { known.insert($0.id).inserted }
        let insertionIndex = currentIndex.map { $0 + 1 } ?? tracks.endIndex
        tracks.insert(contentsOf: unique, at: insertionIndex)
    }

    /// Move a queue item before another item. Moving the current item updates its index naturally.
    @discardableResult
    public mutating func move(trackID: String, before targetID: String) -> Bool {
        guard trackID != targetID,
              let sourceIndex = tracks.firstIndex(where: { $0.id == trackID }),
              let targetIndex = tracks.firstIndex(where: { $0.id == targetID }) else { return false }
        let item = tracks.remove(at: sourceIndex)
        let adjustedTarget = tracks.firstIndex(where: { $0.id == targetID }) ?? min(targetIndex, tracks.endIndex)
        tracks.insert(item, at: adjustedTarget)
        return true
    }

    /// 同 id 曲目信息更新（本地歌改名/换封面后队列同步，不动位置和当前指针）。
    public mutating func replace(_ track: Track) {
        if let index = tracks.firstIndex(where: { $0.id == track.id }) {
            tracks[index] = track
        }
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

    public func previous(before trackID: String? = nil) -> Track? {
        guard let id = trackID ?? currentTrackID,
              let index = tracks.firstIndex(where: { $0.id == id }),
              index > tracks.startIndex else { return nil }
        return tracks[index - 1]
    }

    /// Advances the current pointer. Repeat-all wraps; repeat-one is intentionally handled by the player.
    @discardableResult
    public mutating func advance(repeatAll: Bool = false) -> Track? {
        guard let id = currentTrackID,
              let index = tracks.firstIndex(where: { $0.id == id }) else {
            guard let first = tracks.first else { return nil }
            currentTrackID = first.id
            return first
        }
        let nextIndex = index + 1
        if tracks.indices.contains(nextIndex) {
            currentTrackID = tracks[nextIndex].id
            return tracks[nextIndex]
        }
        guard repeatAll, let first = tracks.first else { return nil }
        currentTrackID = first.id
        return first
    }
}
