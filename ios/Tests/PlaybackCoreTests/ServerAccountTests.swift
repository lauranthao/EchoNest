import XCTest
@testable import PlaybackCore

final class ServerAccountTests: XCTestCase {
    func testPrimaryKeepsLegacyIdentity() {
        let account = ServerAccount(
            id: "primary", name: "家里", baseURLString: "https://music.example.com",
            username: "chen")
        XCTAssertEqual(account.sourceID, "subsonic")
        XCTAssertEqual(account.credentialKey, "primary-subsonic")
        XCTAssertEqual(account.host, "music.example.com")
    }

    func testSecondServerHasDistinctIdentity() {
        let a = ServerAccount(id: "primary", name: "家里",
                              baseURLString: "https://a.example.com", username: "chen")
        let b = ServerAccount(id: "UUID-2", name: "公司",
                              baseURLString: "https://b.example.com", username: "chen")
        XCTAssertNotEqual(a.sourceID, b.sourceID)
        XCTAssertNotEqual(a.credentialKey, b.credentialKey)
        XCTAssertEqual(b.sourceID, "subsonic:UUID-2")
        // 同一首歌在两个服务器上 id 不同，收藏/最近不串。
        let trackA = Track(sourceID: a.sourceID, sourceTrackID: "42",
                           title: "Song", artist: "Artist")
        let trackB = Track(sourceID: b.sourceID, sourceTrackID: "42",
                           title: "Song", artist: "Artist")
        XCTAssertNotEqual(trackA.id, trackB.id)
    }

    func testIsServerSourceID() {
        XCTAssertTrue(ServerAccount.isServerSourceID("subsonic"))
        XCTAssertTrue(ServerAccount.isServerSourceID("subsonic:UUID-2"))
        XCTAssertFalse(ServerAccount.isServerSourceID("local"))
        XCTAssertFalse(ServerAccount.isServerSourceID("webdav"))
        XCTAssertFalse(ServerAccount.isServerSourceID("cloud:UUID-3"))
    }

    func testCodableRoundTrip() throws {
        let accounts = [
            ServerAccount(id: "primary", name: "家里",
                          baseURLString: "https://a.example.com", username: "chen"),
            ServerAccount(id: "UUID-2", name: "公司",
                          baseURLString: "http://192.168.1.10:4533", username: "hao"),
        ]
        let data = try JSONEncoder().encode(accounts)
        XCTAssertEqual(try JSONDecoder().decode([ServerAccount].self, from: data), accounts)
    }
}
