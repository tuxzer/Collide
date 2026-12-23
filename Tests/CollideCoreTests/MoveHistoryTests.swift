import XCTest
@testable import CollideCore

final class MoveHistoryTests: XCTestCase {
    let a = Rect(x: 0, y: 0, width: 500, height: 500)
    let b = Rect(x: 510, y: 0, width: 500, height: 500)
    let c = Rect(x: 0, y: 510, width: 500, height: 300)

    func testUndoesStepsNewestFirst() {
        var h = MoveHistory()
        h.record(before: [1: a, 2: b], after: [1: b, 2: a])
        h.record(before: [1: b, 2: a], after: [1: c, 2: a])
        XCTAssertEqual(h.undo(current: [1: c, 2: a]), [1: b])
        XCTAssertEqual(h.undo(current: [1: b, 2: a]), [1: a, 2: b])
        XCTAssertNil(h.undo(current: [1: a, 2: b]))
    }

    func testIgnoresStepsThatMovedNothing() {
        var h = MoveHistory()
        h.record(before: [1: a], after: [1: b])
        h.record(before: [1: b, 2: c], after: [1: b])
        XCTAssertEqual(h.undo(current: [1: b]), [1: a])
    }

    func testKeepsStepsFromAnotherWorkspace() {
        var h = MoveHistory()
        h.record(before: [1: a], after: [1: b])
        h.record(before: [2: a], after: [2: c])
        XCTAssertEqual(h.undo(current: [1: b]), [1: a])
        XCTAssertNil(h.undo(current: [1: a]))
        XCTAssertEqual(h.undo(current: [2: c]), [2: a])
    }

    func testForgetsClosedWindows() {
        var h = MoveHistory()
        h.record(before: [1: a, 2: b], after: [1: b, 2: a])
        h.forget(1)
        XCTAssertEqual(h.undo(current: [1: b, 2: a]), [2: b])
    }
}
