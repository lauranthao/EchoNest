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
        // 当前版本读不到（未知）时不许误报有更新。
        if case .unavailable = UpdateChecker.evaluate(
            tag: "v9.9.9-build999", pageURL: nil, currentVersion: "未知", currentBuild: "未知") {
        } else {
            XCTFail("当前版本未知应为 unavailable")
        }
    }
}
