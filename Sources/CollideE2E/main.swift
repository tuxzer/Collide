import AppKit
import Carbon.HIToolbox
import CollideCore

// End-to-end check: real windows, a simulated mouse, and a running Collide.
//
//     CollideE2E host ...   one test window in its own process
//     CollideE2E            run every scenario (Collide must be running)

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.first == "host" {
    MainActor.assumeIsolated { Host.run(Array(arguments.dropFirst())) }
} else {
    exit(MainActor.assumeIsolated { Driver().run() } ? 0 : 1)
}

/// One test app and its window.
final class TestApp {
    let name: String
    private let process = Process()
    private let input = Pipe()
    private let screenHeight: Double

    init(_ name: String, _ options: [String] = []) {
        self.name = name
        screenHeight = NSScreen.screens[0].frame.height
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = ["host", "--name", name] + options
        process.standardInput = input
        try! process.run()
    }

    func send(_ s: String) { input.fileHandleForWriting.write(Data((s + "\n").utf8)) }

    /// Place the window (top-left origin, like everything else here).
    func place(_ r: Rect) { send("frame \(r.minX) \(screenHeight - r.maxY) \(r.width) \(r.height)") }

    func quit() { process.terminate(); process.waitUntilExit() }

    var frame: Rect? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for w in list where (w[kCGWindowOwnerPID as String] as? Int32) == process.processIdentifier
            && (w[kCGWindowLayer as String] as? Int) == 0 {
            if let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b) {
                return Rect(x: r.minX, y: r.minY, width: r.width, height: r.height)
            }
        }
        return nil
    }
}

@MainActor
final class Driver {
    private let area: Rect
    private var failures = 0
    private var checks = 0

    init() {
        let s = NSScreen.screens[0], v = s.visibleFrame
        area = Rect(x: v.minX, y: s.frame.height - v.maxY, width: v.width, height: v.height)
    }

    // MARK: Mouse

    private func post(_ type: CGEventType, _ p: Point) {
        let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: p.x, y: p.y),
                        mouseButton: .left)
        e?.flags = [] // or a shortcut's ⌃ sticks and turns this into a right click
        e?.post(tap: .cghidEventTap)
    }

    /// `watching`: report how long these windows overlapped on the way.
    private func drag(from a: Point, to b: Point, seconds: Double = 0.7, watching: [TestApp] = [], whileHeld: () -> Void = {}) {
        var looks = 0, overlapping = 0
        post(.mouseMoved, a); wait(0.15)
        post(.leftMouseDown, a); wait(0.05)
        let steps = max(2, Int(seconds * 100))
        for i in 1...steps {
            let t = Double(i) / Double(steps)
            post(.leftMouseDragged, Point(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            wait(seconds / Double(steps))
            if !watching.isEmpty && i % 4 == 0 {
                looks += 1
                if CollisionEngine.anyOverlap(watching.compactMap(\.frame), tolerance: 2) { overlapping += 1 }
            }
        }
        if looks > 0 { print("  info overlapping in \(overlapping) of \(looks) looks during the drag") }
        whileHeld()
        post(.leftMouseUp, b)
    }

    /// Press ⌃⌥ and a key.
    private func shortcut(_ key: Int) {
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: down)
            e?.flags = [.maskControl, .maskAlternate]
            e?.post(tap: .cghidEventTap)
            wait(0.05)
        }
    }

    /// Where Collide's menu bar popup is, if it's open.
    private func popupFrame() -> Rect? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in windows where w[kCGWindowOwnerName as String] as? String == "Collide"
            && w[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.popUpMenuWindow)) {
            guard let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b) else { continue }
            return Rect(x: r.minX, y: r.minY, width: r.width, height: r.height)
        }
        return nil
    }

    private func wait(_ s: Double) { usleep(useconds_t(s * 1_000_000)) }
    private func titleBar(_ r: Rect) -> Point { Point(x: r.minX + r.width * 0.6, y: r.minY + 10) }

    // MARK: Checks

    private func expect(_ ok: Bool, _ what: String) {
        checks += 1
        if !ok { failures += 1 }
        print("  \(ok ? "ok  " : "FAIL") \(what)")
    }

    private func expectClear(_ apps: [TestApp], _ when: String) {
        let frames = apps.map(\.frame)
        let text = zip(apps, frames).map { "\($0.name) \($1.map { "\($0)" } ?? "gone")" }.joined(separator: "  ")
        expect(!frames.contains { $0 == nil } && !CollisionEngine.anyOverlap(frames.compactMap { $0 }, tolerance: 2),
               "nothing overlaps \(when): \(text)")
    }

    /// Neighbours have to stay on screen too, or "no overlap" is too easy.
    private func expectOnScreen(_ apps: [TestApp]) {
        let out = apps.filter { a in a.frame.map { !$0.shifted(into: area).isClose(to: $0, tolerance: 4) } ?? true }
        expect(out.isEmpty, "neighbours are fully on screen\(out.map { " (not \($0.name))" }.joined())")
    }

    private func scenario(_ name: String, _ specs: [(String, [String], Rect)], _ body: ([TestApp]) -> Void) {
        print("\n\(name)")
        let apps = specs.map { TestApp($0.0, $0.1) }
        wait(1.0)
        // Placed twice: Collide makes room for windows as they open, and each
        // scenario starts from exactly the frames it asks for.
        for (a, s) in zip(apps, specs) { a.place(s.2); wait(0.25) }
        wait(3.0)
        for (a, s) in zip(apps, specs) { a.place(s.2) }
        wait(0.6)
        body(apps)
        apps.forEach { $0.quit() }
        wait(0.4)
    }

    // MARK: Scenarios

    func run() -> Bool {
        setvbuf(stdout, nil, _IOLBF, 0)
        print("screen area \(area), can post events: \(CGPreflightPostEventAccess())")
        let halves = LayoutMath.frames(for: LayoutLibrary.halves, in: area, gap: 12, edge: 8)
        let stack = LayoutMath.frames(for: LayoutLibrary.halfStack, in: area, gap: 12, edge: 8)
        let w = area.width, h = area.height
        func rect(_ x: Double, _ y: Double, _ ww: Double, _ hh: Double) -> Rect {
            Rect(x: area.minX + x * w, y: area.minY + y * h, width: ww * w, height: hh * h)
        }

        scenario("Move a half into its neighbour", [("A", [], halves[0]), ("B", [], halves[1])]) { apps in
            let a = titleBar(apps[0].frame!)
            drag(from: a, to: Point(x: a.x + w * 0.15, y: a.y), watching: apps) {
                wait(0.3)
                expectClear(apps, "while held")
            }
            wait(1.5)
            expectClear(apps, "after the drop")
            expect(apps[0].frame!.minX > halves[0].minX + w * 0.05, "the window really moved")
        }

        for outside in [-2.0, 3.0] {
            scenario("Resize, grabbing the edge \(outside > 0 ? "just outside" : "just inside") the window",
                     [("A", [], stack[0]), ("B", [], stack[1]), ("C", [], stack[2])]) { apps in
                apps[0].send("front"); wait(0.4)
                let f = apps[0].frame!
                let p = Point(x: f.maxX + outside, y: f.midY)
                drag(from: p, to: Point(x: p.x + w * 0.12, y: p.y)) {
                    wait(0.4)
                    expectClear(apps, "while held")
                }
                wait(1.5)
                expectClear(apps, "after the drop")
                expect(apps[0].frame!.width > f.width + w * 0.05, "the window really grew")
            }
        }

        scenario("Drop among loose, overlapping windows",
                 [("A", [], rect(0.05, 0.1, 0.4, 0.5)), ("B", [], rect(0.45, 0.05, 0.45, 0.6)),
                  ("C", [], rect(0.35, 0.45, 0.5, 0.5))]) { apps in
            apps[0].send("front"); wait(0.4)
            let a = titleBar(apps[0].frame!)
            drag(from: a, to: Point(x: a.x + w * 0.22, y: a.y + h * 0.12))
            wait(1.8)
            expectClear(apps, "after the drop")
        }

        scenario("A neighbour that refuses to shrink",
                 [("A", [], halves[0]), ("B", ["--min", "\(Int(w * 0.4))x300"], halves[1])]) { apps in
            let a = titleBar(apps[0].frame!)
            drag(from: a, to: Point(x: a.x + w * 0.2, y: a.y))
            wait(2)
            expectClear(apps, "after the drop")
            expectOnScreen(apps)
        }

        scenario("A neighbour that is slow to resize",
                 [("A", [], stack[0]), ("B", ["--slow", "120"], stack[1]), ("C", [], stack[2])]) { apps in
            let a = titleBar(apps[0].frame!)
            drag(from: a, to: Point(x: a.x + w * 0.15, y: a.y), watching: apps)
            wait(2.5)
            expectClear(apps, "after the drop")
            expectOnScreen(apps)
        }

        scenario("Terminals that size in steps",
                 [("A", ["--step", "24"], stack[0]), ("B", ["--step", "24"], stack[1]), ("C", ["--step", "24"], stack[2])]) { apps in
            let a = titleBar(apps[0].frame!)
            drag(from: a, to: Point(x: a.x + w * 0.13, y: a.y))
            wait(2.5)
            expectClear(apps, "after the drop")
            expectOnScreen(apps)
        }

        scenario("A quick flick", [("A", [], halves[0]), ("B", [], halves[1])]) { apps in
            let a = titleBar(apps[0].frame!)
            drag(from: a, to: Point(x: a.x + w * 0.2, y: a.y + 20), seconds: 0.05)
            wait(1.5)
            expectClear(apps, "after the drop")
        }

        scenario("Click right after a drop", [("A", [], halves[0]), ("B", ["--min", "\(Int(w * 0.4))x300"], halves[1])]) { apps in
            let a = titleBar(apps[0].frame!)
            let b = Point(x: a.x + w * 0.2, y: a.y)
            drag(from: a, to: b)
            wait(0.1)
            post(.leftMouseDown, b); wait(0.03); post(.leftMouseUp, b)
            wait(2)
            expectClear(apps, "in the end")
            expectOnScreen(apps)
        }

        scenario("Ten drags in a row",
                 [("A", [], stack[0]), ("B", [], stack[1]), ("C", ["--step", "24"], stack[2])]) { apps in
            for i in 0..<10 {
                let app = apps[i % 3]
                app.send("front"); wait(0.3)
                let a = titleBar(app.frame!)
                let to = Point(x: area.minX + w * [0.3, 0.75, 0.5, 0.2, 0.6][i % 5], y: area.minY + h * [0.1, 0.5, 0.3, 0.6][i % 4])
                drag(from: a, to: to, seconds: 0.4)
                wait(1.6)
                expectClear(apps, "after drag \(i + 1)")
            }
        }

        func expectFrames(_ apps: [TestApp], _ frames: [Rect], _ what: String) {
            let now = apps.map(\.frame)
            let ok = zip(now, frames).allSatisfy { $0?.isClose(to: $1, tolerance: 4) ?? false }
            expect(ok, "\(what): \(now.map { $0.map { "\($0)" } ?? "gone" }.joined(separator: " "))")
        }

        scenario("Undo a drag and a layout",
                 [("A", [], stack[0]), ("B", [], stack[1]), ("C", [], stack[2])]) { apps in
            apps[0].send("front"); wait(0.4)
            let start = apps.map { $0.frame! }
            let a = titleBar(start[0])
            drag(from: a, to: Point(x: a.x + w * 0.15, y: a.y))
            wait(1.5)
            let dragged = apps.map { $0.frame! }
            expect(!dragged[0].isClose(to: start[0], tolerance: 20), "the drag moved something")
            shortcut(kVK_ANSI_5); wait(1) // Wide + row
            expect(!apps[0].frame!.isClose(to: dragged[0], tolerance: 20), "the layout moved something")
            shortcut(kVK_ANSI_Z); wait(1)
            expectFrames(apps, dragged, "undo takes back the layout")
            shortcut(kVK_ANSI_Z); wait(1)
            expectFrames(apps, start, "undo takes back the drag")
        }

        scenario("Undo right after a drop", [("A", [], halves[0]), ("B", [], halves[1])]) { apps in
            let start = apps.map { $0.frame! }
            let a = titleBar(start[0])
            drag(from: a, to: Point(x: a.x + w * 0.15, y: a.y))
            wait(0.15)
            expect(!apps[0].frame!.isClose(to: start[0], tolerance: 20), "the drag moved something")
            shortcut(kVK_ANSI_Z); wait(1.5)
            expectFrames(apps, start, "everything is back")
        }

        scenario("Focus zoom", [("A", [], stack[0]), ("B", [], stack[1]), ("C", ["--step", "24"], stack[2])]) { apps in
            let start = apps.map { $0.frame! }
            apps[0].send("front"); wait(0.6)
            shortcut(kVK_ANSI_F); wait(1.5)
            expect(apps[0].frame!.width > w * 0.6, "the focused window grew")
            expectClear(apps, "while zoomed")
            expectOnScreen(apps)
            apps[1].send("front"); wait(0.6)
            shortcut(kVK_ANSI_F); wait(1.5)
            expect(apps[1].frame!.width > w * 0.6 && apps[1].frame!.height > h * 0.6, "the zoom moved to another window")
            expectClear(apps, "with the other one zoomed")
            shortcut(kVK_ANSI_F); wait(1.5)
            expectFrames(apps, start, "the same key puts everything back")
            shortcut(kVK_ANSI_F); wait(0.1)
            shortcut(kVK_ANSI_Z); wait(1.5)
            expectFrames(apps, start, "undo puts it back too, even halfway")
        }

        print("\nThe popup opens in the middle of the screen")
        shortcut(kVK_Space); wait(1)
        let popup = popupFrame()
        expect(popup.map { abs($0.midX - NSScreen.screens[0].frame.midX) <= 1 && abs($0.minY - area.minY) < 12 } ?? false,
               "centred, right under the menu bar: \(popup.map { "\($0)" } ?? "not open")")
        shortcut(kVK_Space); wait(0.5)
        expect(popupFrame() == nil, "the shortcut closes it again")

        print("\nA new window opens over a big one")
        let big = TestApp("Big"), new = TestApp("New")
        wait(1)
        big.place(rect(0.01, 0.01, 0.98, 0.97)); wait(2.5)
        let before = big.frame!
        new.place(rect(0.2, 0.2, 0.6, 0.6)); wait(2.5)
        expectClear([big, new], "once it has opened")
        new.send("close"); wait(1.5)
        expect(big.frame!.isClose(to: before, tolerance: 4), "the big window gets its size back when it closes: \(big.frame!)")
        big.quit(); new.quit()

        print("\n\(checks - failures) of \(checks) checks passed")
        return failures == 0
    }
}
