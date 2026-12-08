import XCTest
@testable import CollideCore

final class WindowStoreTests: XCTestCase {
    func snap(_ id: WindowID, pid: Int32 = 1, frame: Rect = Rect(x: 0, y: 0, width: 800, height: 600),
              kind: WindowKind = .managed) -> WindowSnapshot {
        WindowSnapshot(id: id, pid: pid, bundleID: nil, appName: "App", title: "W\(id)", frame: frame, kind: kind)
    }

    func testOpenMoveClose() {
        var s = WindowStore()
        XCTAssertEqual(s.apply(.appeared(snap(1))), [.opened(snap(1))])
        let f = Rect(x: 100, y: 0, width: 800, height: 600)
        XCTAssertEqual(s.apply(.frameChanged(1, f)), [.moved(id: 1, old: snap(1).frame, new: f)])
        XCTAssertEqual(s[1]?.frame, f)
        XCTAssertEqual(s.apply(.disappeared(1)).count, 1)
        XCTAssertNil(s[1])
    }

    func testDuplicateFrameReportsAreIgnored() {
        var s = WindowStore()
        s.apply(.appeared(snap(1)))
        XCTAssertEqual(s.apply(.frameChanged(1, Rect(x: 0.2, y: 0, width: 800, height: 600))), [])
    }

    func testResizeDetection() {
        var s = WindowStore()
        s.apply(.appeared(snap(1)))
        let moved = s.apply(.frameChanged(1, Rect(x: 50, y: 0, width: 800, height: 600)))
        XCTAssertFalse(moved[0].isResize)
        let resized = s.apply(.frameChanged(1, Rect(x: 50, y: 0, width: 700, height: 600)))
        XCTAssertTrue(resized[0].isResize)
    }

    func testEventsForUnknownWindowsAreIgnored() {
        var s = WindowStore()
        XCTAssertEqual(s.apply(.frameChanged(9, .zero)), [])
        XCTAssertEqual(s.apply(.disappeared(9)), [])
        XCTAssertEqual(s.apply(.focused(9)), [])
    }

    func testAppTerminationClosesAllItsWindows() {
        var s = WindowStore()
        s.apply(.appeared(snap(1, pid: 10)))
        s.apply(.appeared(snap(2, pid: 10)))
        s.apply(.appeared(snap(3, pid: 11)))
        s.apply(.focused(2))
        XCTAssertEqual(s.apply(.appTerminated(pid: 10)).count, 2)
        XCTAssertEqual(Array(s.windows.keys), [3])
        XCTAssertNil(s.focusedID)
    }

    func testManagedExcludesGhostsMinimizedAndFullscreen() {
        var s = WindowStore()
        s.apply(.appeared(snap(1)))
        s.apply(.appeared(snap(2, kind: .ghost(.nonStandardSubrole))))
        s.apply(.appeared(snap(3)))
        s.apply(.appeared(snap(4)))
        s.apply(.minimizedChanged(3, true))
        s.apply(.fullscreenChanged(4, true))
        XCTAssertEqual(s.managed.map(\.id), [1])
        XCTAssertEqual(s.ghosts.map(\.id), [2])
    }

    func testFocusOrder() {
        var s = WindowStore()
        s.apply(.appeared(snap(1))); s.apply(.appeared(snap(2)))
        s.apply(.focused(1)); s.apply(.focused(2)); s.apply(.focused(1))
        XCTAssertEqual(s.focusOrder, [1, 2])
        XCTAssertEqual(s.apply(.focused(1)), [])
    }

    func testOverlappingPairsIgnoresGhosts() {
        var s = WindowStore()
        s.apply(.appeared(snap(1, frame: Rect(x: 0, y: 0, width: 500, height: 500))))
        s.apply(.appeared(snap(2, frame: Rect(x: 400, y: 0, width: 500, height: 500))))
        s.apply(.appeared(snap(3, frame: Rect(x: 0, y: 0, width: 500, height: 500), kind: .ghost(.modal))))
        s.apply(.appeared(snap(4, frame: Rect(x: 1000, y: 0, width: 500, height: 500))))
        let pairs = s.overlappingPairs()
        XCTAssertEqual(pairs.count, 1)
        XCTAssertEqual(pairs.first?.0, 1); XCTAssertEqual(pairs.first?.1, 2)
    }
}

final class WindowStoreResyncTests: XCTestCase {
    func snap(_ id: WindowID, frame: Rect, title: String = "W") -> WindowSnapshot {
        WindowSnapshot(id: id, pid: 1, bundleID: nil, appName: "App", title: title, frame: frame, kind: .managed)
    }

    func testRediscoveryReportsOnlyRealDifferences() {
        var s = WindowStore()
        let f = Rect(x: 0, y: 0, width: 800, height: 600)
        s.apply(.appeared(snap(1, frame: f)))
        XCTAssertEqual(s.apply(.appeared(snap(1, frame: f))), [])
        let g = Rect(x: 10, y: 0, width: 800, height: 600)
        XCTAssertEqual(s.apply(.appeared(snap(1, frame: g))), [.moved(id: 1, old: f, new: g)])
        XCTAssertEqual(s.apply(.appeared(snap(1, frame: g, title: "New"))), [.updated(snap(1, frame: g, title: "New"))])
    }
}
