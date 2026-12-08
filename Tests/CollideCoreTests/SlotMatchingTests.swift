import XCTest
@testable import CollideCore

final class SlotMatchingTests: XCTestCase {
    let screen = Rect(x: 0, y: 0, width: 1000, height: 600)

    func testRecognisesExistingArrangement() {
        let slots = LayoutMath.frames(for: LayoutLibrary.halves, in: screen, gap: 10, edge: 8)
        // Window 0 sits on the right half, window 1 on the left.
        let windows = [slots[1], slots[0].insetBy(4)]
        XCTAssertEqual(SlotMatching.currentOrder(windows: windows, slots: slots), [1, 0])
    }

    func testExtraWindowsComeLast() {
        let slots = LayoutMath.frames(for: LayoutLibrary.halves, in: screen, gap: 10, edge: 8)
        let small = Rect(x: 600, y: 100, width: 100, height: 100) // centre inside right slot too
        let windows = [slots[0], small, slots[1]]
        XCTAssertNil(SlotMatching.currentOrder(windows: windows, slots: slots)) // two centres in one slot
        let off = Rect(x: 2000, y: 0, width: 100, height: 100)
        XCTAssertEqual(SlotMatching.currentOrder(windows: [off, slots[1], slots[0]], slots: slots), [2, 1, 0])
    }

    func testNotArrangedReturnsNil() {
        let slots = LayoutMath.frames(for: LayoutLibrary.halfStack, in: screen, gap: 10, edge: 8)
        let windows = [Rect(x: 100, y: 100, width: 300, height: 200), Rect(x: 600, y: 50, width: 300, height: 200),
                       Rect(x: 600, y: 350, width: 300, height: 200)]
        XCTAssertNil(SlotMatching.currentOrder(windows: windows, slots: slots))
    }

    func testSwap() {
        XCTAssertEqual(SlotMatching.swapped([0, 1, 2], 0, 2), [2, 1, 0])
        XCTAssertEqual(SlotMatching.swapped([0, 1], 0, 5), [0, 1])
    }
}
