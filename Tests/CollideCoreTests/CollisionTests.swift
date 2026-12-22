import XCTest
@testable import CollideCore

final class CollisionTests: XCTestCase {
    // 1600x1000 screen, gap 10, edge 0 keeps the arithmetic readable.
    let area = Rect(x: 0, y: 0, width: 1600, height: 1000)
    let config = EngineConfig(gap: 10, edgePadding: 0, mode: .shrink, minSize: Size(width: 200, height: 120))

    func session(_ start: Rect, _ others: [WindowID: Rect]) -> DragSession {
        DragSession(activeID: 1, start: start, others: others, area: area)
    }

    func resolve(_ s: DragSession, _ proposed: Rect, _ i: Interaction? = nil, config c: EngineConfig? = nil,
                 final: Bool = false) -> Resolution {
        var memory = DragMemory()
        let interaction = i ?? Interaction.detect(start: s.start, current: proposed) ?? .move
        return CollisionEngine.resolve(s, proposed: proposed, interaction: interaction, config: c ?? config,
                                       memory: &memory, final: final)
    }

    func assertNoOverlap(_ r: Resolution, gap: Double = 10, file: StaticString = #filePath, line: UInt = #line) {
        let all = [r.active] + r.frames.values
        for i in all.indices { for j in all.indices where i < j {
            XCTAssertFalse(CollisionEngine.crowds(all[i], all[j], gap: gap), "\(all[i]) crowds \(all[j])", file: file, line: line)
        } }
    }

    // MARK: Interaction detection

    func testDetectMoveAndResize() {
        let a = Rect(x: 100, y: 100, width: 500, height: 400)
        XCTAssertNil(Interaction.detect(start: a, current: a))
        XCTAssertEqual(Interaction.detect(start: a, current: Rect(x: 150, y: 120, width: 500, height: 400)), .move)
        XCTAssertEqual(Interaction.detect(start: a, current: Rect(x: 100, y: 100, width: 600, height: 400)), .resize(.right))
        XCTAssertEqual(Interaction.detect(start: a, current: Rect(x: 50, y: 100, width: 550, height: 400)), .resize(.left))
        XCTAssertEqual(Interaction.detect(start: a, current: Rect(x: 100, y: 80, width: 500, height: 440)), .resize([.top, .bottom]))
    }

    // MARK: Resize: shared edges follow

    func testResizeExpandsAndShrinksTheNeighbourOnTheSharedEdge() {
        let left = Rect(x: 0, y: 0, width: 795, height: 1000)
        let right = Rect(x: 805, y: 0, width: 795, height: 1000)
        let s = session(left, [2: right])

        let wider = resolve(s, Rect(x: 0, y: 0, width: 1000, height: 1000))
        XCTAssertEqual(wider.frames[2], Rect(x: 1010, y: 0, width: 590, height: 1000))
        assertNoOverlap(wider)

        let narrower = resolve(s, Rect(x: 0, y: 0, width: 600, height: 1000))
        XCTAssertEqual(narrower.frames[2], Rect(x: 610, y: 0, width: 990, height: 1000))
    }

    func testResizeMovesTheWholeStack() {
        // Half + stack: both right-hand windows follow the divider.
        let main = Rect(x: 0, y: 0, width: 795, height: 1000)
        let s = session(main, [2: Rect(x: 805, y: 0, width: 795, height: 495),
                               3: Rect(x: 805, y: 505, width: 795, height: 495)])
        let r = resolve(s, Rect(x: 0, y: 0, width: 900, height: 1000))
        XCTAssertEqual(r.frames[2], Rect(x: 910, y: 0, width: 690, height: 495))
        XCTAssertEqual(r.frames[3], Rect(x: 910, y: 505, width: 690, height: 495))
        assertNoOverlap(r)
    }

    func testResizeStopsShrinkingAtMinimumSizeAndTrimsOnDrop() {
        let left = Rect(x: 0, y: 0, width: 795, height: 1000)
        let s = session(left, [2: Rect(x: 805, y: 0, width: 795, height: 1000)])
        let live = resolve(s, Rect(x: 0, y: 0, width: 1500, height: 1000))
        XCTAssertEqual(live.frames[2], Rect(x: 1400, y: 0, width: 200, height: 1000))

        let dropped = resolve(s, Rect(x: 0, y: 0, width: 1500, height: 1000), final: true)
        XCTAssertEqual(dropped.active, Rect(x: 0, y: 0, width: 1390, height: 1000))
        assertNoOverlap(dropped)
    }

    func testResizeDoesNotTouchWindowsOnOtherEdges() {
        // Quarters: widening the top-left only moves the top-right.
        let tl = Rect(x: 0, y: 0, width: 795, height: 495)
        let s = session(tl, [2: Rect(x: 805, y: 0, width: 795, height: 495),
                             3: Rect(x: 0, y: 505, width: 795, height: 495),
                             4: Rect(x: 805, y: 505, width: 795, height: 495)])
        let r = resolve(s, Rect(x: 0, y: 0, width: 900, height: 495))
        XCTAssertEqual(r.frames[2]?.minX, 910)
        XCTAssertEqual(r.frames[3], s.others[3])
        XCTAssertEqual(r.frames[4], s.others[4])
    }

    func testResizeMovesTheDividerForTheWholeColumn() {
        // Two stacked windows on the left, one tall window on the right.
        // Narrowing the top-left one widens the right window, so the
        // bottom-left one has to follow the divider or it would be covered.
        let tl = Rect(x: 0, y: 0, width: 795, height: 495)
        let s = session(tl, [2: Rect(x: 805, y: 0, width: 795, height: 1000),
                             3: Rect(x: 0, y: 505, width: 795, height: 495)])
        let r = resolve(s, Rect(x: 0, y: 0, width: 600, height: 495))
        XCTAssertEqual(r.frames[2], Rect(x: 610, y: 0, width: 990, height: 1000))
        XCTAssertEqual(r.frames[3], Rect(x: 0, y: 505, width: 600, height: 495))
        assertNoOverlap(r)

        // And back the other way.
        let wider = resolve(s, Rect(x: 0, y: 0, width: 1000, height: 495))
        XCTAssertEqual(wider.frames[2], Rect(x: 1010, y: 0, width: 590, height: 1000))
        XCTAssertEqual(wider.frames[3], Rect(x: 0, y: 505, width: 1000, height: 495))
        assertNoOverlap(wider)
    }

    func testResizingTheRightWindowsLeftEdgeMovesBothLeftWindows() {
        let right = Rect(x: 805, y: 0, width: 795, height: 1000)
        let s = session(right, [2: Rect(x: 0, y: 0, width: 795, height: 495),
                                3: Rect(x: 0, y: 505, width: 795, height: 495)])
        let r = resolve(s, Rect(x: 500, y: 0, width: 1100, height: 1000))
        XCTAssertEqual(r.frames[2], Rect(x: 0, y: 0, width: 490, height: 495))
        XCTAssertEqual(r.frames[3], Rect(x: 0, y: 505, width: 490, height: 495))
        assertNoOverlap(r)
    }

    func testDividerStopsWhereASiblingReachesItsMinimum() {
        let tl = Rect(x: 0, y: 0, width: 795, height: 495)
        let s = session(tl, [2: Rect(x: 805, y: 0, width: 795, height: 1000),
                             3: Rect(x: 0, y: 505, width: 795, height: 495)])
        let r = resolve(s, Rect(x: 0, y: 0, width: 300, height: 495))
        XCTAssertEqual(r.frames[3], Rect(x: 0, y: 505, width: 300, height: 495))
        let tiny = resolve(s, Rect(x: 0, y: 0, width: 100, height: 495))
        // The bottom-left window stops at its 200 px minimum; so does the divider.
        XCTAssertEqual(tiny.frames[3], Rect(x: 0, y: 505, width: 200, height: 495))
        XCTAssertEqual(tiny.frames[2]?.minX, 210)
        assertNoOverlap(tiny)
    }

    func testAFollowingWindowNeverSlidesOverAnUnalignedOne() {
        // The bottom-left window stops short of the divider, so it isn't part
        // of it; it still gets cut back when the right window grows into it.
        let tl = Rect(x: 0, y: 0, width: 795, height: 495)
        let s = session(tl, [2: Rect(x: 805, y: 0, width: 795, height: 1000),
                             3: Rect(x: 0, y: 505, width: 700, height: 495)])
        let r = resolve(s, Rect(x: 0, y: 0, width: 500, height: 495))
        XCTAssertEqual(r.frames[2]?.minX, 510)
        XCTAssertEqual(r.frames[3]?.maxX, 500)
        assertNoOverlap(r)
    }

    func testRandomResizesNeverOverlap() {
        // Half + stack and stack + half, resized from every edge at random.
        var rng = SystemRandomNumberGenerator()
        let layouts: [[WindowID: Rect]] = [
            [1: Rect(x: 0, y: 0, width: 795, height: 495), 2: Rect(x: 805, y: 0, width: 795, height: 1000),
             3: Rect(x: 0, y: 505, width: 795, height: 495)],
            [1: Rect(x: 0, y: 0, width: 795, height: 1000), 2: Rect(x: 805, y: 0, width: 795, height: 495),
             3: Rect(x: 805, y: 505, width: 795, height: 495)],
        ]
        for _ in 0..<400 {
            var all = layouts.randomElement(using: &rng)!
            let id = WindowID(Int.random(in: 1...3, using: &rng))
            let start = all.removeValue(forKey: id)!
            let s = DragSession(activeID: id, start: start, others: all, area: area)
            var p = start
            switch Int.random(in: 0..<4, using: &rng) {
            case 0: p.size.width = Double.random(in: 250...1300, using: &rng)
            case 1:
                let x = Double.random(in: 0...(start.maxX - 250), using: &rng)
                p = Rect(x: x, y: start.minY, width: start.maxX - x, height: start.height)
            case 2: p.size.height = Double.random(in: 150...(1000 - start.minY), using: &rng)
            default:
                let y = Double.random(in: 0...(start.maxY - 150), using: &rng)
                p = Rect(x: start.minX, y: y, width: start.width, height: start.maxY - y)
            }
            var memory = DragMemory()
            let i = Interaction.detect(start: start, current: p) ?? .move
            let r = CollisionEngine.resolve(s, proposed: p, interaction: i, config: config, memory: &memory, final: true)
            assertNoOverlap(r)
        }
    }

    // MARK: Move

    func testMovingIntoANeighbourCutsTheFacingSide() {
        let a = Rect(x: 0, y: 0, width: 600, height: 1000)
        let b = Rect(x: 800, y: 0, width: 800, height: 1000)
        let s = session(a, [2: b])
        let r = resolve(s, Rect(x: 300, y: 0, width: 600, height: 1000))
        XCTAssertEqual(r.frames[2], Rect(x: 910, y: 0, width: 690, height: 1000))
        assertNoOverlap(r)
    }

    func testMovingBackRestoresTheNeighbour() {
        let a = Rect(x: 0, y: 0, width: 600, height: 1000)
        let b = Rect(x: 800, y: 0, width: 800, height: 1000)
        let s = session(a, [2: b])
        var memory = DragMemory()
        _ = CollisionEngine.resolve(s, proposed: Rect(x: 400, y: 0, width: 600, height: 1000), interaction: .move,
                                    config: config, memory: &memory)
        let back = CollisionEngine.resolve(s, proposed: Rect(x: 50, y: 0, width: 600, height: 1000), interaction: .move,
                                           config: config, memory: &memory)
        XCTAssertEqual(back.frames[2], b)
        XCTAssertTrue(back.changes(from: s.others).isEmpty)
    }

    func testGapIsEnforcedEvenWithoutOverlap() {
        let a = Rect(x: 0, y: 0, width: 600, height: 1000)
        let b = Rect(x: 800, y: 0, width: 800, height: 1000)
        let r = resolve(session(a, [2: b]), Rect(x: 195, y: 0, width: 600, height: 1000)) // 5px from b
        XCTAssertEqual(r.frames[2]?.minX, 805)
    }

    func testNeighbourDoesNotFlickerAtTheTippingPoint() {
        // Drag slowly across a neighbour with a jittery hand: it may change
        // sides once on the way over, never back and forth.
        let a = Rect(x: 0, y: 0, width: 795, height: 1000)
        let b = Rect(x: 805, y: 0, width: 795, height: 1000)
        let s = session(a, [2: b])
        var memory = DragMemory()
        var switches = 0
        var last: Rect?
        for step in 0...400 {
            let jitter = step % 2 == 0 ? 3.0 : -3.0
            let x = max(0, min(805, Double(step) * 2 + jitter))
            let r = CollisionEngine.resolve(s, proposed: Rect(x: x, y: 0, width: 795, height: 1000), interaction: .move,
                                            config: config, memory: &memory)
            assertNoOverlap(r)
            if let l = last, abs(l.minX - r.frames[2]!.minX) > 200 { switches += 1 }
            last = r.frames[2]
        }
        XCTAssertEqual(switches, 1)
    }

    func testTooSmallToCutGetsPushed() {
        let a = Rect(x: 0, y: 0, width: 600, height: 600)
        let b = Rect(x: 700, y: 100, width: 250, height: 250)
        let r = resolve(session(a, [2: b]), Rect(x: 200, y: 0, width: 600, height: 600))
        // Shrinks to its 200 px minimum, then moves the rest of the way.
        XCTAssertEqual(r.frames[2], Rect(x: 810, y: 100, width: 200, height: 250))
        assertNoOverlap(r)
    }

    func testPushModeMovesInsteadOfShrinking() {
        var c = config; c.mode = .push
        let a = Rect(x: 0, y: 0, width: 600, height: 600)
        let b = Rect(x: 700, y: 0, width: 500, height: 600)
        let r = resolve(session(a, [2: b]), Rect(x: 200, y: 0, width: 600, height: 600), config: c)
        XCTAssertEqual(r.frames[2], Rect(x: 810, y: 0, width: 500, height: 600))
    }

    func testPushModeShrinksAtTheScreenEdge() {
        var c = config; c.mode = .push
        let a = Rect(x: 0, y: 0, width: 795, height: 1000)
        let b = Rect(x: 805, y: 0, width: 795, height: 1000)
        let r = resolve(session(a, [2: b]), Rect(x: 200, y: 0, width: 795, height: 1000), config: c)
        XCTAssertEqual(r.frames[2]?.maxX, 1600)
        assertNoOverlap(r)
    }

    func testPushedWindowCutsTheNextOne() {
        var c = config; c.mode = .push
        let a = Rect(x: 0, y: 0, width: 400, height: 1000)
        let b = Rect(x: 410, y: 0, width: 400, height: 1000)
        let d = Rect(x: 820, y: 0, width: 780, height: 1000)
        let r = resolve(session(a, [2: b, 3: d]), Rect(x: 100, y: 0, width: 400, height: 1000), config: c)
        assertNoOverlap(r)
    }

    func testStopModeLeavesNeighboursAndFitsOnDrop() {
        var c = config; c.mode = .stop
        let a = Rect(x: 0, y: 0, width: 600, height: 1000)
        let b = Rect(x: 800, y: 0, width: 800, height: 1000)
        let s = session(a, [2: b])
        let live = resolve(s, Rect(x: 300, y: 0, width: 600, height: 1000), config: c)
        XCTAssertEqual(live.frames[2], b)
        let drop = resolve(s, Rect(x: 300, y: 0, width: 600, height: 1000), config: c, final: true)
        XCTAssertEqual(drop.active, Rect(x: 190, y: 0, width: 600, height: 1000)) // stopped at b's edge, same size
        assertNoOverlap(drop)
    }

    func testRandomDragsNeverOverlapOnDrop() {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<300 {
            // Two-column arrangement, random drag of the left one.
            let a = Rect(x: 0, y: 0, width: 795, height: 1000)
            let s = session(a, [2: Rect(x: 805, y: 0, width: 795, height: 495),
                                3: Rect(x: 805, y: 505, width: 795, height: 495)])
            let p = Rect(x: Double.random(in: 0...800, using: &rng), y: Double.random(in: 0...500, using: &rng),
                         width: Double.random(in: 300...795, using: &rng), height: Double.random(in: 300...500, using: &rng))
            let r = resolve(s, p, .move, final: true)
            let all = [r.active] + r.frames.values
            for i in all.indices { for j in all.indices where i < j {
                XCTAssertFalse(CollisionEngine.crowds(all[i], all[j], gap: 10), "\(p): \(all[i]) vs \(all[j])")
            } }
        }
    }

    // MARK: Whole-screen guarantees

    /// A repeatable generator, so a failure can be reproduced.
    struct SeededRandom: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    func testDroppingAnywhereAmongLooseWindowsLeavesNoOverlap() {
        // Windows scattered at random, already overlapping each other: the
        // normal state of a desktop that isn't tiled.
        var rng = SeededRandom(state: 42)
        let laptop = Rect(x: 0, y: 25, width: 1512, height: 920)
        let modes: [NeighbourMode] = [.shrink, .push]
        for round in 0..<600 {
            let c = EngineConfig(gap: 12, edgePadding: 8, mode: modes[round % 2], minSize: Size(width: 240, height: 220))
            func random() -> Rect {
                let w = Double.random(in: 300...1100, using: &rng), h = Double.random(in: 250...850, using: &rng)
                return Rect(x: .random(in: 0...(1512 - w), using: &rng), y: .random(in: 25...(945 - h), using: &rng), width: w, height: h)
            }
            let start = random()
            var others: [WindowID: Rect] = [:]
            for i in 0..<(1 + round % 5) { others[WindowID(i + 2)] = random() }
            var p = random(); p.size = start.size
            let s = DragSession(activeID: 1, start: start, others: others, area: laptop)
            let r = resolve(s, p, .move, config: c, final: true)
            XCTAssertTrue(r.isClear, "round \(round): \(p) among \(others) -> \(r)")
            for f in r.frames.values {
                XCTAssertGreaterThanOrEqual(f.width, 239.9)
                XCTAssertGreaterThanOrEqual(f.height, 219.9)
                XCTAssertTrue(f.minX >= -0.1 && f.maxX <= 1512.1 && f.minY >= 24.9 && f.maxY <= 945.1, "\(f) left the screen")
            }
        }
    }

    func testDroppingAHalfOnTheOtherHalfTradesPlaces() {
        let left = Rect(x: 0, y: 0, width: 795, height: 1000), right = Rect(x: 805, y: 0, width: 795, height: 1000)
        let r = resolve(session(left, [2: right]), right, .move, final: true)
        XCTAssertEqual(r.active, right)
        XCTAssertEqual(r.frames[2], left)
    }

    func testDroppingAHalfOnAStackMovesTheWholeStackOver() {
        let left = Rect(x: 0, y: 0, width: 795, height: 1000)
        let s = session(left, [2: Rect(x: 805, y: 0, width: 795, height: 495), 3: Rect(x: 805, y: 505, width: 795, height: 495)])
        let r = resolve(s, Rect(x: 805, y: 0, width: 795, height: 1000), .move, final: true)
        XCTAssertEqual(r.frames[2], Rect(x: 0, y: 0, width: 795, height: 495))
        XCTAssertEqual(r.frames[3], Rect(x: 0, y: 505, width: 795, height: 495))
    }

    func testPushesTravelThroughAWholeRow() {
        // Four in a row, all near their minimum: the push has to pass along.
        var c = config; c.mode = .push
        let s = session(Rect(x: 0, y: 0, width: 300, height: 1000),
                        [2: Rect(x: 310, y: 0, width: 300, height: 1000), 3: Rect(x: 620, y: 0, width: 300, height: 1000),
                         4: Rect(x: 930, y: 0, width: 300, height: 1000)])
        let r = resolve(s, Rect(x: 200, y: 0, width: 300, height: 1000), .move, config: c)
        XCTAssertEqual(r.frames[2], Rect(x: 510, y: 0, width: 300, height: 1000))
        XCTAssertEqual(r.frames[3], Rect(x: 820, y: 0, width: 300, height: 1000))
        XCTAssertEqual(r.frames[4], Rect(x: 1130, y: 0, width: 300, height: 1000))
    }

    func testUntouchedWindowsStayExactlyWhereTheyAre() {
        // 3 and 4 sit closer than the gap. Dragging 1 near 2 is no reason to move them.
        let s = session(Rect(x: 0, y: 0, width: 400, height: 480),
                        [2: Rect(x: 500, y: 0, width: 500, height: 480), 3: Rect(x: 0, y: 520, width: 700, height: 480),
                         4: Rect(x: 704, y: 520, width: 800, height: 480)])
        let r = resolve(s, Rect(x: 200, y: 0, width: 400, height: 480), .move, final: true)
        XCTAssertEqual(r.frames[3], s.others[3])
        XCTAssertEqual(r.frames[4], s.others[4])
        XCTAssertEqual(r.frames[2]?.minX, 610)
    }

    func testWindowsThatWontShrinkArePushedAndTheDroppedOneGivesWay() {
        // 2 refuses to go under 700 wide.
        var s = session(Rect(x: 0, y: 0, width: 795, height: 1000), [2: Rect(x: 805, y: 0, width: 795, height: 1000)])
        s.minSizes[2] = Size(width: 700, height: 300)
        let r = resolve(s, Rect(x: 300, y: 0, width: 795, height: 1000), .move, final: true)
        assertNoOverlap(r)
        XCTAssertGreaterThanOrEqual(r.frames[2]!.width, 700)
    }

    func testFixedWindowsNeverMove() {
        let b = Rect(x: 805, y: 0, width: 795, height: 1000)
        var s = session(Rect(x: 0, y: 0, width: 795, height: 1000), [2: b])
        s.fixed = [2]
        let r = resolve(s, Rect(x: 300, y: 0, width: 795, height: 1000), .move, final: true)
        XCTAssertEqual(r.frames[2], b)
        assertNoOverlap(r)
    }

    func testSqueezedWindowGrowsBackWhenGivenRoom() {
        let squeezed = Rect(x: 1010, y: 0, width: 590, height: 1000), before = Rect(x: 805, y: 0, width: 795, height: 1000)
        var s = session(Rect(x: 205, y: 0, width: 795, height: 1000), [2: squeezed])
        s.restFrames[2] = before
        // Half-way back: it follows the dragged window's edge.
        XCTAssertEqual(resolve(s, Rect(x: 105, y: 0, width: 795, height: 1000)).frames[2],
                       Rect(x: 910, y: 0, width: 690, height: 1000))
        // Out of the way: its old frame, and no bigger.
        XCTAssertEqual(resolve(s, Rect(x: 0, y: 0, width: 700, height: 1000), .move).frames[2], before)
    }

    func testGrowingBackNeverCoversAThirdWindow() {
        var s = session(Rect(x: 205, y: 0, width: 795, height: 1000),
                        [2: Rect(x: 1010, y: 0, width: 590, height: 400), 3: Rect(x: 1010, y: 410, width: 590, height: 590)])
        s.restFrames[2] = Rect(x: 805, y: 0, width: 795, height: 1000)
        let r = resolve(s, Rect(x: 0, y: 0, width: 795, height: 1000), .move)
        XCTAssertEqual(r.frames[3], s.others[3])
        assertNoOverlap(r)
    }

    // MARK: New windows

    func testANewWindowSharesTheScreenWithAMaximisedOne() {
        let full = Rect(x: 0, y: 0, width: 1600, height: 1000)
        let s = DragSession(activeID: 9, start: full, others: [2: full], area: area)
        let r = CollisionEngine.makeRoom(for: 9, at: full, session: s, config: config)
        assertNoOverlap(r)
        XCTAssertGreaterThanOrEqual(r.active.width, 760)
        XCTAssertGreaterThanOrEqual(r.frames[2]!.width, 760)
    }

    func testANewWindowInFreeSpaceDisturbsNothing() {
        let f = Rect(x: 900, y: 100, width: 500, height: 500)
        let s = DragSession(activeID: 9, start: f, others: [2: Rect(x: 0, y: 0, width: 800, height: 1000)], area: area)
        let r = CollisionEngine.makeRoom(for: 9, at: f, session: s, config: config)
        XCTAssertEqual(r.active, f)
        XCTAssertTrue(r.changes(from: s.others).isEmpty)
    }

    // MARK: Swap

    func testSwapTargetsTheWindowUnderThePointer() {
        let s = session(Rect(x: 0, y: 0, width: 795, height: 1000), [2: Rect(x: 805, y: 0, width: 795, height: 1000)])
        XCTAssertEqual(Swapper.target(at: Point(x: 1200, y: 500), in: s.others), 2)
        XCTAssertNil(Swapper.target(at: Point(x: 400, y: 500), in: s.others))
        let swapped = Swapper.swap(s, target: 2)
        XCTAssertEqual(swapped?.active, s.others[2])
        XCTAssertEqual(swapped?.target, s.start)
    }
}
