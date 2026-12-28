import XCTest
@testable import EchoNestUI

final class UpdateCheckerTests: XCTestCase {
    func testVersionNumbers() {
        XCTAssertEqual(UpdateChecker.versionNumbers(in: "v0.1.0-build14"), [0, 1, 0, 14])
        XCTAssertEqual(UpdateChecker.versionNumbers(in: "0.1.0"), [0, 1, 0])
        XCTAssertEqual(UpdateChecker.versionNumbers(in: "latest"), [])
    }

    func testEvaluate() {
        XCTAssertEqual(
            UpdateChecker.evaluate(tag: "v0.1.0-build15", pageURL: nil,
                                   currentVersion: "0.1.0", currentBuild: "14"),
            .updateAvailable(tag: "v0.1.0-build15", pageURL: nil))
        XCTAssertEqual(
            UpdateChecker.evaluate(tag: "v0.1.0-build14", pageURL: nil,
                                   currentVersion: "0.1.0", currentBuild: "14"),
            .upToDate(latestTag: "v0.1.0-build14"))
        XCTAssertEqual(
            UpdateChecker.evaluate(tag: "v0.1.0-build9", pageURL: nil,
                                   currentVersion: "0.1.0", currentBuild: "14"),
            .upToDate(latestTag: "v0.1.0-build9"))
        if case .unavailable = UpdateChecker.evaluate(
            tag: "latest", pageURL: nil, currentVersion: "0.1.0", currentBuild: "14") {
        } else {
            XCTFail("无版本号标签应为 unavailable")
        }
    }
}
