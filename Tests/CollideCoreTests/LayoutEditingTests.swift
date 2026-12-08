import XCTest
@testable import CollideCore

final class LayoutEditingTests: XCTestCase {
    let full = [UnitRect(0, 0, 1, 1)]

    func testSplitBothWays() {
        let side = LayoutEditing.split(full, at: 0, axis: .vertical)
        XCTAssertEqual(side, LayoutLibrary.halves.cells)
        let stack = LayoutEditing.split(side, at: 1, axis: .horizontal)
        XCTAssertEqual(stack, LayoutLibrary.halfStack.cells)
        XCTAssertFalse(LayoutEditing.overlaps(stack))
    }

    func testSplitRefusesTinySlots() {
        let thin = [UnitRect(0, 0, 0.1, 1)]
        XCTAssertEqual(LayoutEditing.split(thin, at: 0, axis: .vertical), thin)
    }

    func testRemoveGrowsSingleNeighbour() {
        let stack = LayoutLibrary.halfStack.cells
        let out = LayoutEditing.remove(stack, at: 2)
        XCTAssertEqual(out, LayoutLibrary.halves.cells)
    }

    func testRemoveGrowsSeveralNeighbours() {
        // Removing the left half of half+stack lets both stacked slots grow left.
        let out = LayoutEditing.remove(LayoutLibrary.halfStack.cells, at: 0)
        XCTAssertEqual(out, [UnitRect(0, 0, 1, 0.5), UnitRect(0, 0.5, 1, 0.5)])
    }

    func testRemoveNeverEmpties() {
        XCTAssertEqual(LayoutEditing.remove(full, at: 0), full)
    }

    func testMakeMain() {
        let out = LayoutEditing.makeMain(LayoutLibrary.halfStack.cells, at: 2)
        XCTAssertEqual(out.first, LayoutLibrary.halfStack.cells[2])
        XCTAssertEqual(out.count, 3)
    }

    func testEdgesOfHalfStack() {
        let e = LayoutEditing.edges(LayoutLibrary.halfStack.cells)
        XCTAssertEqual(e.count, 2)
        let v = e.first { $0.axis == .vertical }!
        XCTAssertEqual(v.position, 0.5, accuracy: 1e-9)
        XCTAssertEqual(v.spanStart, 0); XCTAssertEqual(v.spanEnd, 1)
        let h = e.first { $0.axis == .horizontal }!
        XCTAssertEqual(h.spanStart, 0.5, accuracy: 1e-9)
    }

    func testMoveEdgeResizesBothSides() {
        let cells = LayoutLibrary.halfStack.cells
        let v = LayoutEditing.edges(cells).first { $0.axis == .vertical }!
        let out = LayoutEditing.move(cells, edge: v, to: 0.62, snap: false)
        XCTAssertEqual(out[0].width, 0.62, accuracy: 1e-6)
        XCTAssertEqual(out[1].x, 0.62, accuracy: 1e-6)
        XCTAssertEqual(out[2].x, 0.62, accuracy: 1e-6)
        XCTAssertFalse(LayoutEditing.overlaps(out))
    }

    func testMoveEdgeSnapsAndClamps() {
        let cells = LayoutLibrary.halves.cells
        let v = LayoutEditing.edges(cells)[0]
        XCTAssertEqual(LayoutEditing.move(cells, edge: v, to: 0.34)[0].width, 1.0 / 3, accuracy: 1e-3)
        let clamped = LayoutEditing.move(cells, edge: v, to: 0.99)
        XCTAssertEqual(clamped[1].width, LayoutEditing.minSize, accuracy: 3e-3)
    }

    func testFreeEdgeCannotOverlapNeighbour() {
        // A floating slot next to another: its right edge stops at the neighbour.
        let cells = [UnitRect(0.1, 0.1, 0.3, 0.8), UnitRect(0.6, 0, 0.4, 1)]
        let right = LayoutEditing.edges(cells).first { $0.axis == .vertical && abs($0.position - 0.4) < 1e-6 }!
        let out = LayoutEditing.move(cells, edge: right, to: 0.9, snap: false)
        XCTAssertEqual(out[0].maxX, 0.6, accuracy: 3e-3)
        XCTAssertFalse(LayoutEditing.overlaps(out))
        XCTAssertEqual(LayoutEditing.position(of: right, before: cells, after: out), out[0].maxX)
    }
}
