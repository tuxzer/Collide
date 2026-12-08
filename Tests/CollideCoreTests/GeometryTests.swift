import XCTest
@testable import CollideCore

final class GeometryTests: XCTestCase {
    func testIntersection() {
        let a = Rect(x: 0, y: 0, width: 100, height: 100)
        let b = Rect(x: 50, y: 50, width: 100, height: 100)
        XCTAssertEqual(a.intersection(b), Rect(x: 50, y: 50, width: 50, height: 50))
    }

    func testTouchingEdgesDoNotIntersect() {
        let a = Rect(x: 0, y: 0, width: 100, height: 100)
        let b = Rect(x: 100, y: 0, width: 100, height: 100)
        XCTAssertNil(a.intersection(b))
        XCTAssertFalse(a.intersects(b))
    }

    func testIsCloseIgnoresSubPixelNoise() {
        let a = Rect(x: 10, y: 10, width: 500, height: 400)
        XCTAssertTrue(a.isClose(to: Rect(x: 10.3, y: 9.8, width: 500.2, height: 400)))
        XCTAssertFalse(a.isClose(to: Rect(x: 12, y: 10, width: 500, height: 400)))
    }

    func testInset() {
        XCTAssertEqual(Rect(x: 0, y: 0, width: 100, height: 50).insetBy(10),
                       Rect(x: 10, y: 10, width: 80, height: 30))
    }
}
