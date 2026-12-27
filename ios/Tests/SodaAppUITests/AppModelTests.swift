import XCTest
@testable import SodaAppUI
import PlaybackCore

final class AppModelTests: XCTestCase {
    @MainActor
    func testValidatedServerURL() {
        XCTAssertNotNil(AppModel.validatedServerURL("https://music.example.com"))
        XCTAssertNotNil(AppModel.validatedServerURL("http://localhost:4533"))
        XCTAssertNil(AppModel.validatedServerURL("http://music.example.com"))
        XCTAssertNil(AppModel.validatedServerURL("music.example.com"))
        XCTAssertNil(AppModel.validatedServerURL(""))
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
