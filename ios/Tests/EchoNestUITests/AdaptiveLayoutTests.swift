import XCTest
@testable import EchoNestUI

final class AdaptiveLayoutTests: XCTestCase {
    func testBreakpoints() {
        XCTAssertEqual(EchoAdaptiveLayout(width: 393, height: 852).tier, .compact)
        XCTAssertEqual(EchoAdaptiveLayout(width: 600, height: 900).tier, .medium)
        XCTAssertEqual(EchoAdaptiveLayout(width: 820, height: 1180).tier, .medium)
        XCTAssertEqual(EchoAdaptiveLayout(width: 900, height: 700).tier, .wide)
        XCTAssertEqual(EchoAdaptiveLayout(width: 1180, height: 820).tier, .wide)
    }

    func testPlayerTwoColumn() {
        XCTAssertFalse(EchoAdaptiveLayout(width: 393, height: 852).playerTwoColumn)
        XCTAssertTrue(EchoAdaptiveLayout(width: 820, height: 1180).playerTwoColumn)
        XCTAssertTrue(EchoAdaptiveLayout(width: 852, height: 393).playerTwoColumn)
        XCTAssertFalse(EchoAdaptiveLayout(width: 700, height: 900).playerTwoColumn)
    }

    func testColumnsGrowWithWidth() {
        let compact = EchoAdaptiveLayout(width: 393, height: 852)
        let wide = EchoAdaptiveLayout(width: 1180, height: 820)
        XCTAssertLessThan(compact.trackRowColumns, wide.trackRowColumns)
        XCTAssertLessThan(compact.pinnedColumns, wide.pinnedColumns)
        XCTAssertTrue(wide.libraryTwoColumn)
        XCTAssertFalse(compact.libraryTwoColumn)
    }
}
