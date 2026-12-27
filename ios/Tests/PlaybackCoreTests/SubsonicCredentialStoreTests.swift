import XCTest
@testable import PlaybackCore

final class SubsonicCredentialStoreTests: XCTestCase {
    func testCredentialsCanBeSavedLoadedUpdatedAndDeleted() async throws {
        let service = "SodaCommercialTests.\(UUID().uuidString)"
        let store = SubsonicCredentialStore(service: service)
        let serverID = "https://music.example.test"

        let original = try SubsonicCredentials(username: "listener", password: "first-secret")
        try await store.save(original, for: serverID)
        let firstLoad = try await store.load(for: serverID)
        XCTAssertEqual(firstLoad, original)

        let updated = try SubsonicCredentials(username: "listener-2", password: "second-secret")
        try await store.save(updated, for: serverID)
        let secondLoad = try await store.load(for: serverID)
        XCTAssertEqual(secondLoad, updated)

        try await store.delete(for: serverID)
        let afterDelete = try await store.load(for: serverID)
        XCTAssertNil(afterDelete)
    }

    func testEmptyCredentialsAreRejected() {
        XCTAssertThrowsError(try SubsonicCredentials(username: "", password: "secret"))
        XCTAssertThrowsError(try SubsonicCredentials(username: "user", password: ""))
    }

    func testSubsonicFactoryRejectsMissingStoredCredentials() async {
        let store = SubsonicCredentialStore(service: "SodaCommercialMissing.\(UUID().uuidString)")
        do {
            _ = try await SubsonicMusicSource.usingStoredCredentials(
                baseURL: URL(string: "https://music.example.test")!,
                serverID: "missing-server",
                credentialStore: store
            )
            XCTFail("Missing credentials must not create a source.")
        } catch {
            XCTAssertEqual(error as? MusicSourceError, .unauthorized)
        }
    }
}
