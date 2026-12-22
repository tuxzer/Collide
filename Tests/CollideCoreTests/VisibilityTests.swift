import XCTest
@testable import CollideCore

final class VisibilityTests: XCTestCase {
    let left = Rect(x: 0, y: 0, width: 795, height: 1000)
    let right = Rect(x: 805, y: 0, width: 795, height: 1000)

    func testCoveredBySeveralWindowsTogether() {
        XCTAssertTrue(Visibility.isCovered(Rect(x: 100, y: 100, width: 600, height: 600), by: [left]))
        XCTAssertTrue(Visibility.isCovered(Rect(x: 0, y: 0, width: 1600, height: 1000), by: [left, right]))
        XCTAssertFalse(Visibility.isCovered(Rect(x: 0, y: 0, width: 1600, height: 1000), by: [left]))
        XCTAssertFalse(Visibility.isCovered(left, by: []))
    }

    func testBuriedWindowsStayOutOfTheDrag() {
        let buried = Rect(x: 900, y: 100, width: 500, height: 500)
        let out = Visibility.participants([(1, left), (2, right), (3, buried)], active: 1)
        XCTAssertEqual(Set(out.keys), [2])
    }

    func testAWindowHiddenOnlyByTheDraggedOneTakesPart() {
        let under = Rect(x: 100, y: 100, width: 500, height: 500)
        let out = Visibility.participants([(1, left), (2, right), (3, under)], active: 1)
        XCTAssertEqual(Set(out.keys), [2, 3])
    }
}
