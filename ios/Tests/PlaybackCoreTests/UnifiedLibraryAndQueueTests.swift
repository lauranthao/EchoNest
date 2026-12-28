import XCTest
@testable import PlaybackCore

private actor StubMusicSource: MusicSource {
    nonisolated let id: String
    private let tracks: [Track]
    private let shouldFail: Bool

    init(id: String, tracks: [Track], shouldFail: Bool = false) {
        self.id = id
        self.tracks = tracks
        self.shouldFail = shouldFail
    }

    func search(_ query: String) async throws -> [Track] {
        if shouldFail { throw MusicSourceError.serverUnavailable }
        return tracks
    }

    func streamURL(for track: Track) async throws -> URL {
        URL(string: "https://example.invalid/\(id)/\(track.sourceTrackID)")!
    }
}

final class UnifiedLibraryAndQueueTests: XCTestCase {
    func testUnifiedSearchMergesSameRecordingAndKeepsPlayableVariants() async throws {
        let a = Track(sourceID: "server-a", sourceTrackID: "1", title: "Song", artist: "Artist", album: "Album", durationSeconds: 200)
        let b = Track(sourceID: "server-b", sourceTrackID: "99", title: "song", artist: "artist", album: "album", durationSeconds: 200)
        let library = UnifiedMusicLibrary(sources: [
            StubMusicSource(id: "server-a", tracks: [a]),
            StubMusicSource(id: "server-b", tracks: [b])
        ])

        let results = try await library.search("  Song  ")
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0].variants.map(\.id), [a.id, b.id])
        XCTAssertEqual(results[0].preferredTrack.id, a.id)
    }

    func testUnifiedSearchDoesNotMergeDifferentVersionsOrUnknownDuration() async throws {
        let studio = Track(sourceID: "a", sourceTrackID: "1", title: "Song", artist: "Artist", album: "Album", durationSeconds: 200)
        let live = Track(sourceID: "b", sourceTrackID: "2", title: "Song (Live)", artist: "Artist", album: "Album", durationSeconds: 260)
        let noDuration = Track(sourceID: "b", sourceTrackID: "3", title: "Song", artist: "Artist", album: "Album")
        let noAlbum = Track(sourceID: "b", sourceTrackID: "4", title: "Song", artist: "Artist", durationSeconds: 200)
        let library = UnifiedMusicLibrary(sources: [
            StubMusicSource(id: "a", tracks: [studio]),
            StubMusicSource(id: "b", tracks: [live, noDuration, noAlbum])
        ])
        let results = try await library.search("Song")
        XCTAssertEqual(results.count, 4)
        XCTAssertEqual(Set(results.map(\.id)).count, 4)
    }

    func testUnifiedSearchReturnsAvailableSourcesWhenOneFails() async throws {
        let track = Track(sourceID: "working", sourceTrackID: "1", title: "Song", artist: "Artist")
        let library = UnifiedMusicLibrary(sources: [
            StubMusicSource(id: "broken", tracks: [], shouldFail: true),
            StubMusicSource(id: "working", tracks: [track])
        ])
        let response = try await library.searchDetailed("Song")
        XCTAssertEqual(response.tracks.map(\.preferredTrack.id), [track.id])
        XCTAssertEqual(response.searchedSourceIDs, ["broken", "working"])
        XCTAssertEqual(response.failedSourceIDs, ["broken"])
        XCTAssertTrue(response.isPartial)
    }

    func testUnifiedSearchRejectsWhenEverySourceFails() async {
        let library = UnifiedMusicLibrary(sources: [
            StubMusicSource(id: "broken-a", tracks: [], shouldFail: true),
            StubMusicSource(id: "broken-b", tracks: [], shouldFail: true)
        ])
        do {
            _ = try await library.search("Song")
            XCTFail("Expected allSourcesFailed")
        } catch {
            XCTAssertEqual(error as? LibrarySearchError, .allSourcesFailed)
        }
    }

    func testQueueInsertNextAppendMoveAndAdvance() {
        let a = Track(id: "a", title: "A", artist: "Artist")
        let b = Track(id: "b", title: "B", artist: "Artist")
        let c = Track(id: "c", title: "C", artist: "Artist")
        let d = Track(id: "d", title: "D", artist: "Artist")
        var queue = PlaybackQueue(tracks: [a, b], currentTrackID: "a")

        queue.insertNext([c, c])
        queue.append(contentsOf: [d, b])
        XCTAssertEqual(queue.tracks.map(\.id), ["a", "c", "b", "d"])
        XCTAssertTrue(queue.move(trackID: "d", before: "b"))
        XCTAssertEqual(queue.tracks.map(\.id), ["a", "c", "d", "b"])
        XCTAssertEqual(queue.advance()?.id, "c")
        XCTAssertEqual(queue.previous()?.id, "a")
    }

    func testQueueRepeatAllWrapsAndNormalEndDoesNot() {
        let a = Track(id: "a", title: "A", artist: "Artist")
        let b = Track(id: "b", title: "B", artist: "Artist")
        var queue = PlaybackQueue(tracks: [a, b], currentTrackID: "b")
        XCTAssertNil(queue.advance())
        XCTAssertEqual(queue.currentTrackID, "b")
        XCTAssertEqual(queue.advance(repeatAll: true)?.id, "a")
    }

    func testRemovingCurrentTrackClearsCurrentPointer() {
        let a = Track(id: "a", title: "A", artist: "Artist")
        var queue = PlaybackQueue(tracks: [a], currentTrackID: "a")
        queue.remove(trackID: "a")
        XCTAssertNil(queue.currentTrackID)
        XCTAssertTrue(queue.tracks.isEmpty)
    }
}
