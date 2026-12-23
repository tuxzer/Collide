import XCTest
@testable import CollideCore

final class FocusZoomTests: XCTestCase {
    let area = Rect(x: 0, y: 25, width: 1440, height: 875)
    let config = EngineConfig(gap: 12, edgePadding: 8, minSize: Size(width: 240, height: 160))

    /// Zoom every window of every layout in turn.
    func testEveryWindowOfEveryLayoutGrowsWithoutOverlap() {
        for layout in LayoutLibrary.builtIn + LayoutLibrary.starterCustom where layout.windowCount > 1 {
            let frames = LayoutMath.frames(for: layout, in: area, gap: 12, edge: 8)
            for i in frames.indices {
                var others: [WindowID: Rect] = [:]
                for (j, f) in frames.enumerated() where j != i { others[WindowID(j)] = f }
                let s = DragSession(activeID: WindowID(i), start: frames[i], others: others, area: area)
                guard let r = FocusZoom.zoom(s, config: config) else { XCTFail("\(layout.name) \(i) didn't zoom"); continue }
                let what = "\(layout.name) window \(i): \(r.active) \(r.frames.values.map(\.description))"
                XCTAssertTrue(r.isClear, what)
                XCTAssertGreaterThan(r.active.area, frames[i].area * 1.05, what)
                let inner = area.insetBy(7.5)
                for f in [r.active] + r.frames.values {
                    XCTAssertTrue(f.shifted(into: inner).isClose(to: f, tolerance: 1), "off screen, \(what)")
                    XCTAssertGreaterThanOrEqual(f.width, 239, what)
                    XCTAssertGreaterThanOrEqual(f.height, 159, what)
                }
            }
        }
    }

    func testHalfGrowsAndNeighbourTakesTheRest() throws {
        let f = LayoutMath.frames(for: LayoutLibrary.halves, in: area, gap: 12, edge: 8)
        for mode in NeighbourMode.allCases {
            var c = config
            c.mode = mode
            let r = try XCTUnwrap(FocusZoom.zoom(DragSession(activeID: 1, start: f[1], others: [0: f[0]], area: area), config: c))
            XCTAssertEqual(r.active.width, 1424 * 0.7, accuracy: 1)
            XCTAssertEqual(r.active.maxX, f[1].maxX, accuracy: 0.5)
            XCTAssertEqual(r.active.minX - r.frames[0]!.maxX, 12, accuracy: 0.5)
            XCTAssertEqual(r.frames[0]!.minX, f[0].minX, accuracy: 0.5)
        }
    }

    func testAloneFillsTheScreen() throws {
        let s = DragSession(activeID: 1, start: Rect(x: 300, y: 200, width: 600, height: 400), others: [:], area: area)
        let r = try XCTUnwrap(FocusZoom.zoom(s, config: config))
        XCTAssertTrue(r.active.isClose(to: area.insetBy(8)))
        XCTAssertNil(FocusZoom.zoom(DragSession(activeID: 1, start: area.insetBy(8), others: [:], area: area), config: config))
    }
}
