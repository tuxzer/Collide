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

    func testShiftedIntoArea() {
        let area = Rect(x: 0, y: 25, width: 1000, height: 700)
        XCTAssertEqual(Rect(x: 800, y: 100, width: 400, height: 300).shifted(into: area), Rect(x: 600, y: 100, width: 400, height: 300))
        XCTAssertEqual(Rect(x: 100, y: 100, width: 400, height: 300).shifted(into: area), Rect(x: 100, y: 100, width: 400, height: 300))
        XCTAssertEqual(Rect(x: 500, y: 0, width: 1200, height: 300).shifted(into: area), Rect(x: 0, y: 25, width: 1200, height: 300))
    }

    func testVisibleFractionAcrossScreens() {
        let screens = [Rect(x: 0, y: 0, width: 1000, height: 800), Rect(x: 1000, y: 0, width: 1000, height: 800)]
        XCTAssertEqual(Rect(x: 900, y: 0, width: 200, height: 100).visibleFraction(on: screens), 1, accuracy: 1e-9)
        XCTAssertEqual(Rect(x: 1900, y: 700, width: 200, height: 200).visibleFraction(on: screens), 0.25, accuracy: 1e-9)
    }

    func testAeroSpaceParkedWindowIsOffscreen() {
        let screen = Rect(x: 0, y: 0, width: 1512, height: 982)
        // AeroSpace leaves a 1 pt sliver in the bottom-right corner.
        let parked = Rect(x: 1511, y: 981, width: 800, height: 600)
        XCTAssertTrue(parked.isParkedOffscreen(screens: [screen]))
        XCTAssertFalse(Rect(x: 100, y: 100, width: 800, height: 600).isParkedOffscreen(screens: [screen]))
        // Half off the edge is still a normal window you can see.
        XCTAssertFalse(Rect(x: 1100, y: 100, width: 800, height: 600).isParkedOffscreen(screens: [screen]))
    }
}
