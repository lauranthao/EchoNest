import XCTest
@testable import EchoNestUI
import PlaybackCore

final class AppModelTests: XCTestCase {
    @MainActor
    func testValidatedServerURL() {
        XCTAssertNotNil(AppModel.validatedServerURL("https://music.example.com"))
        XCTAssertNotNil(AppModel.validatedServerURL("http://localhost:4533"))
        XCTAssertNil(AppModel.validatedServerURL("http://music.example.com"))
        XCTAssertNotNil(AppModel.validatedServerURL("http://192.168.1.10:4533"))
        XCTAssertNotNil(AppModel.validatedServerURL("http://10.0.0.5:4040"))
        XCTAssertNotNil(AppModel.validatedServerURL("http://nas.local:4533"))
        XCTAssertNil(AppModel.validatedServerURL("http://8.8.8.8:4533"))
        XCTAssertNil(AppModel.validatedServerURL("music.example.com"))
        XCTAssertNil(AppModel.validatedServerURL(""))
    }

    func testLocalRelativePathKeepsFolderStructure() {
        let base = URL(fileURLWithPath: "/tmp/ImportedMusic")
        let file = base.appendingPathComponent("Artist/Album/Song.mp3")
        XCTAssertEqual(LocalMusicSource.relativePath(of: file, in: base),
                       "Artist/Album/Song.mp3")
    }

    func testLocalSourceSearchAndStream() async throws {
        let source = LocalMusicSource()
        let empty = try await source.search("anything")
        XCTAssertTrue(empty.isEmpty)
        let track = Track(sourceID: "local", sourceTrackID: "missing.mp3",
                          title: "Missing", artist: "Nobody")
        do {
            _ = try await source.streamURL(for: track)
            XCTFail("missing file should throw")
        } catch MusicSourceError.unsupportedTrack {
            // expected
        }
    }
}
