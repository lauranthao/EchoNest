import XCTest
@testable import PlaybackCore

final class Features21Tests: XCTestCase {
    func testM3URoundTrip() {
        let entries = [M3UEntry(title: "晴天", artist: "周杰伦", durationSeconds: 269, path: "a/b.mp3")]
        let parsed = M3UPlaylist.parse(M3UPlaylist.generate(entries: entries))
        XCTAssertEqual(parsed.first?.title, "晴天")
        XCTAssertEqual(parsed.first?.path, "a/b.mp3")
    }
    func testStats() {
        let store = PlayStatsStore()
        let track = Track(id: "1", title: "歌", artist: "歌手")
        store.record(track: track, listenedSeconds: 60)
        XCTAssertEqual(store.totalPlayCount, 1)
        XCTAssertEqual(store.topArtists().first?.artist, "歌手")
    }
    func testFormat() {
        XCTAssertTrue(AudioFormatInfo(fileExtension: "flac").isLossless)
        XCTAssertFalse(AudioFormatInfo(fileExtension: "mp3").isLossless)
    }
    func testEQPreset() {
        XCTAssertEqual(EQSettings.pop.gains.count, 10)
    }
    func testStrictMatch() {
        let candidate = MetadataCandidate(
            source: .itunes, externalID: "1", title: "晴天",
            artist: "周杰伦", durationSeconds: 270)
        XCTAssertTrue(OnlineMetadataService.isStrictMatch(
            candidate, title: "晴天", artist: "周杰伦", duration: 269))
        XCTAssertFalse(OnlineMetadataService.isStrictMatch(
            candidate, title: "晴天", artist: "别人", duration: 269))
    }
}
