import XCTest
@testable import CollideCore

final class SnappingTests: XCTestCase {
    let area = Rect(x: 0, y: 0, width: 1600, height: 1000)

    func snap(_ f: Rect, _ i: Interaction = .move, neighbours: [Rect] = [], strength: Double = 55) -> SnapResult? {
        Snapper.snap(f, interaction: i, neighbours: neighbours, area: area, gap: 10, edge: 0, snapStrength: strength)
    }

    func testNearlyLeftHalfSnapsToLeftHalf() {
        let r = snap(Rect(x: 20, y: 15, width: 770, height: 970))
        XCTAssertEqual(r?.frame, Rect(x: 0, y: 0, width: 795, height: 1000))
        XCTAssertEqual(r?.kind, .slot(layoutID: "halves", index: 0))
    }

    func testNearlyQuarterSnapsToQuarter() {
        let r = snap(Rect(x: 820, y: 520, width: 760, height: 470))
        XCTAssertEqual(r?.frame, Rect(x: 805, y: 505, width: 795, height: 495))
    }

    func testThirdOfAStack() {
        let r = snap(Rect(x: 815, y: 345, width: 780, height: 320))
        XCTAssertEqual(r?.frame, LayoutMath.frames(for: LayoutLibrary.halfThree, in: area, gap: 10, edge: 0)[2])
    }

    func testFarFromEverythingStaysPut() {
        XCTAssertNil(snap(Rect(x: 400, y: 300, width: 600, height: 400)))
    }

    func testZeroStrengthNeverSnaps() {
        XCTAssertNil(snap(Rect(x: 5, y: 5, width: 790, height: 990), strength: 0))
    }

    func testEdgeSnapsToScreenEdgeWithoutResizing() {
        let r = snap(Rect(x: 12, y: 300, width: 600, height: 400))
        XCTAssertEqual(r?.frame, Rect(x: 0, y: 300, width: 600, height: 400))
        XCTAssertEqual(r?.kind, .edges)
    }

    func testEdgeSnapsToNeighbourWithGap() {
        let n = Rect(x: 1000, y: 200, width: 500, height: 600)
        let r = snap(Rect(x: 380, y: 300, width: 600, height: 400), neighbours: [n])
        XCTAssertEqual(r?.frame.maxX, 990)
        XCTAssertEqual(r?.frame.width, 600)
    }

    func testResizeOnlySnapsTheDraggedEdge() {
        let r = snap(Rect(x: 412, y: 300, width: 1180, height: 400), .resize(.right))
        XCTAssertEqual(r?.frame, Rect(x: 412, y: 300, width: 1188, height: 400))
    }

    func testSlotsAreDeduplicated() {
        let slots = Snapper.slots(in: area, gap: 10, edge: 0)
        // halves(2) + stack(2 new) + quarters(2 new; the right ones match the stack) + 3-stack(3)
        XCTAssertEqual(slots.count, 9)
    }
}
