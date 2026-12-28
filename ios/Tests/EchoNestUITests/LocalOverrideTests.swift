import XCTest
@testable import EchoNestUI
import PlaybackCore

final class LocalOverrideTests: XCTestCase {
    func testOverrideAppliedKeepsIdentity() {
        let track = Track(sourceID: "local", sourceTrackID: "a/b.mp3",
                          title: "原名", artist: "未知艺术家",
                          album: nil, durationSeconds: 200)
        let override = LocalTrackOverride(title: "新名", artist: "新歌手",
                                          album: "新专辑", coverFile: "x.img")
        let applied = override.applied(to: track)
        XCTAssertEqual(applied.id, track.id)
        XCTAssertEqual(applied.title, "新名")
        XCTAssertEqual(applied.artist, "新歌手")
        XCTAssertEqual(applied.album, "新专辑")
        XCTAssertEqual(applied.durationSeconds, 200)
    }

    func testOverrideEmptyFieldsFallBack() {
        let track = Track(sourceID: "local", sourceTrackID: "a.mp3",
                          title: "原名", artist: "原歌手", album: "原专辑")
        let applied = LocalTrackOverride().applied(to: track)
        XCTAssertEqual(applied.title, "原名")
        XCTAssertEqual(applied.artist, "原歌手")
        XCTAssertEqual(applied.album, "原专辑")
        XCTAssertTrue(LocalTrackOverride().isEmpty)
        XCTAssertNil(LocalTrackOverride.cleaned("  "))
        XCTAssertEqual(LocalTrackOverride.cleaned(" 歌手 "), "歌手")
    }

    func testOverrideCodableRoundTrip() throws {
        let map = ["a/b.mp3": LocalTrackOverride(artist: "歌手", coverFile: "c.img")]
        let data = try JSONEncoder().encode(map)
        let decoded = try JSONDecoder().decode(
            [String: LocalTrackOverride].self, from: data)
        XCTAssertEqual(decoded, map)
    }

    func testQueueReplaceKeepsPosition() {
        let a = Track(sourceID: "local", sourceTrackID: "a.mp3",
                      title: "A", artist: "x")
        let b = Track(sourceID: "local", sourceTrackID: "b.mp3",
                      title: "B", artist: "y")
        var queue = PlaybackQueue(tracks: [a, b], currentTrackID: b.id)
        queue.replace(Track(sourceID: "local", sourceTrackID: "a.mp3",
                            title: "A2", artist: "z"))
        XCTAssertEqual(queue.tracks.map(\.title), ["A2", "B"])
        XCTAssertEqual(queue.currentIndex, 1)
    }
}
