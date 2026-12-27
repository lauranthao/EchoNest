import XCTest
@testable import PlaybackCore

final class SubsonicCredentialStoreTests: XCTestCase {
    func testCredentialsCanBeSavedLoadedUpdatedAndDeleted() async throws {
        let service = "SodaCommercialTests.\(UUID().uuidString)"
        let store = SubsonicCredentialStore(service: service)
        let serverID = "https://music.example.test"

        let original = try SubsonicCredentials(username: "listener", password: "first-secret")
        try await store.save(original, for: serverID)
        XCTAssertEqual(try await store.load(for: serverID), original)

        let updated = try SubsonicCredentials(username: "listener-2", password: "second-secret")
        try await store.save(updated, for: serverID)
        XCTAssertEqual(try await store.load(for: serverID), updated)

        try await store.delete(for: serverID)
        XCTAssertNil(try await store.load(for: serverID))
    }

    func testEmptyCredentialsAreRejected() {
        XCTAssertThrowsError(try SubsonicCredentials(username: "", password: "secret"))
        XCTAssertThrowsError(try SubsonicCredentials(username: "user", password: ""))
    }
}
