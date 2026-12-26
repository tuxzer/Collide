import AppKit
import ApplicationServices
import CollideCore

/// Turns window drags into live collisions, and makes sure they stick.
///
/// 1. **Press.** On mouse-down, note where every window is.
/// 2. **Identify.** While the button is held, watch the windows near the
///    pointer. The one whose frame changes is the one being dragged. (Asking
///    "which window is under the pointer" isn't enough: macOS lets you grab
///    an edge from several points outside the window.)
/// 3. **Collide.** On every tick, read the dragged window's live frame from
///    the window server, ask `CollisionEngine` where the others should be, and
///    hand that to `WindowMover`.
/// 4. **Drop.** Snap, resolve once more, animate into place.
/// 5. **Settle.** Read back where windows really ended up. If an app refused
///    a size, or macOS moved something, resolve again from the real frames
///    until nothing overlaps.
///
/// Windows that have just opened go through steps 4 and 5 too.
///
/// Hold the drag modifier (Option by default, checked live so you can press
/// it mid-drag) and drop onto another window to swap the two.
///
/// Undo and focus zoom live here too, because they need the same care with
/// windows that are still on their way somewhere.
@MainActor
final class DragController {
    private let tracker: WindowTracker
    private let store: SettingsStore
    private let mover = WindowMover()
    private lazy var animator = FrameAnimator(mover: mover)
    private let overlay = SnapOverlay()
    private var monitor: Any?
    private var timer: Timer?

    /// Mouse-down that hasn't turned into a window drag (yet).
    private struct Press {
        var point: Point
        /// Front to back, as they were at mouse-down.
        var windows: [WindowServer.Info]
        /// When the mouse first moved with the button down.
        var movedAt: TimeInterval?
        var lastLook: TimeInterval = 0
    }
    private var press: Press?

    private enum Mode { case collide, swap }

    private struct Drag {
        var active: WindowServer.Info
        var element: AXUIElement
        /// Every window at mouse-down, for when the drag reaches another display.
        var windows: [WindowServer.Info]
        var screen: Screen
        var session: DragSession
        var interaction: Interaction?
        var memory = DragMemory()
        /// Where we last sent each neighbour.
        var sent: [WindowID: Rect] = [:]
        /// Frame and mode the last tick resolved, so idle ticks cost nothing.
        var lastFrame: Rect?
        var lastMode: Mode?
    }
    private var drag: Drag?

    private struct Screen: Equatable {
        /// The whole display, and the part not taken by the menu bar and Dock.
        var full: Rect
        var area: Rect
    }

    /// Checking the result of a drop. A new press makes it obsolete.
    private struct Settling {
        var session: DragSession
        var passes = 0
        var lookedAgain = false
        var startedAt: TimeInterval
        /// Where each window was sent, and where it was before that.
        var sent: [WindowID: Rect]
        var before: [WindowID: Rect]
        /// Frames when the drag started.
        var original: [WindowID: Rect]
        /// Remember squeezed windows so they can grow back later.
        var remembersSqueeze: Bool
        /// Where everything was before, for undo.
        var undo: [WindowID: Rect]
        /// This is a focus zoom, not a drop.
        var isZoom = false
    }
    private var settling: Settling?
    /// Settling cut short by a mouse-down. Picked up again if that was just a click.
    private var interrupted: Settling?
    /// Bumped to cancel anything scheduled for later.
    private var generation = 0

    /// Minimum sizes apps enforced when we tried to shrink their windows.
    /// Forgotten after a while: the app may just have been too busy to answer.
    private var learnedMinSizes: [WindowID: Size] = [:]
    private var learnedAt: [WindowID: TimeInterval] = [:]
    /// Windows a drop squeezed: what we made them, what they were, and who did it.
    private var squeezed: [WindowID: (now: Rect, before: Rect, by: WindowID)] = [:]

    private var history = MoveHistory()
    /// Zoomed windows: every frame before and after zooming.
    private struct Zoom { var before: [WindowID: Rect]; var after: [WindowID: Rect] }
    private var zooms: [WindowID: Zoom] = [:]

    /// Windows that just opened and still have to be fitted in.
    private struct NewWindow { var frame: Rect?; var looks = 0 }
    private var newWindows: [WindowID: NewWindow] = [:]
    private var newWindowsScheduled = false

    init(tracker: WindowTracker, store: SettingsStore) {
        self.tracker = tracker
        self.store = store
        mover.onReport = { [weak self] in self?.learn(from: $0) }
        tracker.onWindowCreated = { [weak self] in self?.windowOpened($0) }
        tracker.onWindowClosed = { [weak self] in self?.windowClosed($0) }
    }

    func start() {
        guard monitor == nil else { return }
        // One busy app must never stall Collide for long: cap every AX call.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.3)
        monitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .flagsChanged]
        ) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        abandon()
        animator.cancel()
        mover.finish()
        tracker.isPaused = false
    }

    private var settings: CollideSettings { store.settings }
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func handle(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            begin(at: Self.axPoint(event))
        case .leftMouseDragged:
            guard press != nil else { return }
            if press?.movedAt == nil { press?.movedAt = now }
            if timer == nil { startTimer(); tick() }
        case .flagsChanged:
            if drag != nil { tick() }
        case .leftMouseUp:
            end(at: Self.axPoint(event))
        default:
            break
        }
    }

    /// Drop everything in progress without touching any window.
    private func abandon() {
        generation += 1
        press = nil
        drag = nil
        settling = nil
        interrupted = nil
        stopTimer()
        overlay.hide()
    }

    // MARK: Press

    private func begin(at p: Point) {
        // Pressed again before the last drop was dealt with: do that now.
        if let d = drag { drag = nil; drop(d, at: p) }
        animator.cancel()
        let unfinished = settling ?? interrupted
        abandon()
        interrupted = unfinished
        guard settings.collisionsEnabled, tracker.isRunning else { return }
        for (id, t) in learnedAt where now - t > 120 { learnedAt[id] = nil; learnedMinSizes[id] = nil }
        press = Press(point: p, windows: visibleWindows().map { startFrame($0, pressedAt: p) })
    }

    /// On a busy Mac the press can reach us late, with the window already a
    /// few points along. The tracker still knows where it was before that.
    private func startFrame(_ w: WindowServer.Info, pressedAt p: Point) -> WindowServer.Info {
        let mouse = Self.axPoint(nil)
        let late = max(abs(mouse.x - p.x), abs(mouse.y - p.y))
        guard late > 0.5, w.frame.insetBy(-14 - late).contains(p),
              let known = tracker.restingFrame(of: w.id), known.isClose(to: w.frame, tolerance: late + 1) else { return w }
        return WindowServer.Info(id: w.id, pid: w.pid, frame: known)
    }

    /// Windows really on screen right now, front to back. The tracker's store
    /// can be a beat behind and also remembers windows on other Spaces, which
    /// must not act as invisible obstacles. Windows AeroSpace parked in a
    /// corner (inactive workspaces) are left out too.
    private func visibleWindows() -> [WindowServer.Info] {
        let screens = LayoutApplier.screenRects
        return WindowServer.onScreen(excludingPID: ProcessInfo.processInfo.processIdentifier)
            .filter { !LayoutApplier.isParked($0.frame, screens: screens) }
    }

    private static func screen(at p: Point) -> Screen? {
        NSScreen.screens.first { LayoutApplier.axRect($0.frame).contains(p) }
            .map { Screen(full: LayoutApplier.axRect($0.frame), area: LayoutApplier.axRect($0.visibleFrame)) }
    }

    /// The display with most of the window on it. Its centre isn't enough: a
    /// window can hang so far off the bottom that its centre is on no display.
    private static func screen(showing frame: Rect) -> Screen? {
        func shown(_ s: NSScreen) -> Double { frame.intersection(LayoutApplier.axRect(s.frame))?.area ?? 0 }
        guard let best = NSScreen.screens.max(by: { shown($0) < shown($1) }), shown(best) > 0 else { return nil }
        return Screen(full: LayoutApplier.axRect(best.frame), area: LayoutApplier.axRect(best.visibleFrame))
    }

    // MARK: Identify

    /// See if one of the windows near where the mouse went down has started moving.
    private func identify(force: Bool = false) {
        guard var p = press, let movedAt = p.movedAt else { return }
        // Most drags aren't window drags (selecting text, scrolling a map...),
        // so look less and less often.
        let held = now - movedAt
        let interval = held < 1 ? 0 : held < 3 ? 0.05 : 0.2
        guard force || now - p.lastLook >= interval else { return }
        p.lastLook = now
        press = p

        // Edges can be grabbed from a little outside the window.
        let near = p.windows.filter { $0.frame.insetBy(-14).contains(p.point) }.prefix(8)
        let moved = near.filter { w in
            WindowServer.frame(of: w.id).map { !$0.isClose(to: w.frame) } ?? false
        }
        for w in moved {
            // Collide may have missed the window or mistaken it for a popup.
            if tracker.store[w.id] == nil { tracker.refresh(pid: w.pid) } else { tracker.recheckGhost(w.id) }
            guard isManaged(w.id), let el = tracker.element(for: w.id),
                  let screen = Self.screen(at: w.frame.center) ?? Self.screen(at: p.point) else { continue }
            tracker.isPaused = true
            if let s = interrupted { conclude(s, frames: s.sent) }
            interrupted = nil
            drag = Drag(active: w, element: el, windows: p.windows, screen: screen,
                        session: session(active: w.id, start: w.frame, windows: p.windows, on: screen))
            Log.info("drag  #\(w.id) \(w.frame), \(drag!.session.others.count) neighbour(s)")
            return
        }
        // A popup or dialog is being dragged: nothing to collide.
        if !moved.isEmpty { press = nil; stopTimer() }
    }

    private func isManaged(_ id: WindowID) -> Bool { tracker.store[id]?.participatesInLayout ?? false }

    /// Everything `CollisionEngine` needs to know about one display.
    private func session(active: WindowID, start: Rect, windows: [WindowServer.Info], on screen: Screen) -> DragSession {
        let here = windows.filter { $0.id != active && Self.screen(showing: $0.frame) == screen }
        // Pick up windows the tracker hasn't heard of yet (new apps, missed
        // notifications) so they collide too.
        for pid in Set(here.filter { tracker.store[$0.id] == nil }.map(\.pid)) { tracker.refresh(pid: pid) }
        for w in here { tracker.recheckGhost(w.id) }
        let managed = here.filter { isManaged($0.id) }.map { (id: $0.id, frame: $0.frame) }
        let others = Visibility.participants(managed, active: active)
        let rest = squeezed.filter { id, s in
            s.by == active && (others[id]?.isClose(to: s.now, tolerance: 3) ?? false)
        }.mapValues(\.before)
        return DragSession(activeID: active, start: start, others: others, area: screen.area,
                           minSizes: learnedMinSizes, restFrames: rest)
    }

    // MARK: Collide

    private func startTimer() {
        let t = Timer(timeInterval: 1.0 / 90, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func currentMode() -> Mode {
        NSEvent.modifierFlags.contains(settings.dragModifier.flag) ? .swap : .collide
    }

    /// The dragged window's live frame. During title-bar drags Accessibility
    /// lags or freezes, so this asks the window server.
    private func liveFrame(_ d: Drag) -> Rect? {
        WindowServer.frame(of: d.active.id) ?? d.element.frame
    }

    private func tick() {
        // The mouse-up went missing (it can, when an app grabs it).
        if NSEvent.pressedMouseButtons & 1 == 0, press != nil {
            end(at: Self.axPoint(nil))
            return
        }
        if drag == nil { identify() }
        guard var d = drag else { return }
        defer { drag = d }

        guard settings.collisionsEnabled, let current = liveFrame(d) else { return }
        let mode = currentMode()
        if current == d.lastFrame, mode == d.lastMode { return }
        d.lastFrame = current
        d.lastMode = mode
        guard let interaction = lockedInteraction(&d, current: current) else { return }
        follow(&d, to: current)

        switch mode {
        case .swap:
            restore(&d)
            if let t = Swapper.target(at: Self.axPoint(nil), in: d.session.others), let f = d.session.others[t] {
                overlay.show(f, style: .swap)
            } else {
                overlay.hide()
            }
        case .collide:
            let res = CollisionEngine.resolve(d.session, proposed: current, interaction: interaction,
                                              config: EngineConfig(settings: settings), memory: &d.memory)
            send(res.frames, for: &d)
            if interaction == .move,
               let snap = Snapper.snap(current, interaction: .move, neighbours: Array(res.frames.values),
                                       area: d.session.area, gap: settings.gap, edge: settings.edgePadding,
                                       snapStrength: settings.snapStrength),
               case .slot = snap.kind {
                overlay.show(snap.frame, style: .snap)
            } else {
                overlay.hide()
            }
        }
    }

    /// Dragged onto another display: put this one back and collide over there.
    private func follow(_ d: inout Drag, to current: Rect) {
        guard !d.screen.full.contains(current.center), let next = Self.screen(at: current.center) else { return }
        restore(&d)
        d.screen = next
        d.session = session(active: d.active.id, start: d.active.frame, windows: d.windows, on: next)
    }

    /// A drag is a move or a resize for its whole length; only the set of
    /// dragged edges may grow (corner drags can start on one edge).
    private func lockedInteraction(_ d: inout Drag, current: Rect) -> Interaction? {
        guard let now = Interaction.detect(start: d.active.frame, current: current) else { return d.interaction }
        switch (d.interaction, now) {
        case (nil, _): d.interaction = now
        case (.resize(let a)?, .resize(let b)): d.interaction = .resize(a.union(b))
        default: break
        }
        return d.interaction
    }

    /// Send neighbours to `frames`, skipping ones already on their way there.
    private func send(_ frames: [WindowID: Rect], for d: inout Drag) {
        for (id, f) in frames {
            guard let origin = d.session.others[id], !(d.sent[id] ?? origin).isClose(to: f),
                  let el = tracker.element(for: id) else { continue }
            mover.move(id, element: el, to: f, origin: origin)
            d.sent[id] = f
        }
    }

    /// Put every neighbour back where it was when the drag started.
    private func restore(_ d: inout Drag) {
        send(d.session.others.filter { d.sent[$0.key] != nil }, for: &d)
        d.memory = DragMemory()
    }

    /// An app settled on a size we didn't ask for. If it's bigger, that's as
    /// small as it goes: remember it, and resolve again around it.
    private func learn(from r: WindowMover.Report) {
        let tooWide = r.actual.width > r.requested.width + 1, tooTall = r.actual.height > r.requested.height + 1
        var m = learnedMinSizes[r.id] ?? .zero
        if tooWide { m.width = r.actual.width } else { m.width = min(m.width, r.actual.width) }
        if tooTall { m.height = r.actual.height } else { m.height = min(m.height, r.actual.height) }
        guard m != learnedMinSizes[r.id] ?? .zero else { return }
        learnedMinSizes[r.id] = m
        learnedAt[r.id] = now
        if tooWide || tooTall { Log.info("#\(r.id) won't shrink below \(Int(m.width))x\(Int(m.height))") }
        drag?.session.minSizes = learnedMinSizes
        drag?.lastFrame = nil
        settling?.session.minSizes = learnedMinSizes
    }

    // MARK: Drop

    private func end(at p: Point) {
        stopTimer()
        overlay.hide()
        // A plain click, or a popup being dragged.
        guard let released = press, released.movedAt != nil, settings.collisionsEnabled else {
            press = nil
            nothingDragged()
            return
        }
        // Let the window server finish its own move before we adjust anything.
        let g = generation
        after(0.03) { [weak self] in
            guard let self, self.generation == g else { return }
            // A quick flick can be over before any tick saw the window move.
            if self.drag == nil { self.identify(force: true) }
            self.press = nil
            if let d = self.drag { self.drag = nil; self.drop(d, at: p) } else { self.nothingDragged() }
        }
    }

    private func nothingDragged() {
        guard var s = interrupted else { return resume() }
        interrupted = nil
        s.startedAt = now
        settling = s
        waitForArrival()
    }

    private func drop(_ dropped: Drag, at p: Point) {
        var d = dropped
        guard let current = liveFrame(d), let interaction = lockedInteraction(&d, current: current) else {
            restore(&d)
            settle(d.session, sent: d.sent, remembersSqueeze: false)
            return
        }
        follow(&d, to: current)
        let id = d.active.id
        var targets: [WindowID: Rect] = [:]

        switch currentMode() {
        case .swap:
            restore(&d)
            if let t = Swapper.target(at: p, in: d.session.others), let swapped = Swapper.swap(d.session, target: t) {
                targets = [id: swapped.active, t: swapped.target]
                Log.info("swap  #\(id) <-> #\(t)")
            }
        case .collide:
            var place = current
            let neighbours = d.session.others.values.filter { !CollisionEngine.crowds(current, $0, gap: settings.gap) }
            if let snap = Snapper.snap(current, interaction: interaction, neighbours: Array(neighbours),
                                       area: d.session.area, gap: settings.gap, edge: settings.edgePadding,
                                       snapStrength: settings.snapStrength) {
                place = snap.frame
            }
            let res = CollisionEngine.resolve(d.session, proposed: place, interaction: interaction,
                                              config: EngineConfig(settings: settings), memory: &d.memory, final: true)
            targets = res.frames
            targets[id] = res.active
            Log.info("drop  #\(id) \(current) -> \(res.active)\(res.isClear ? "" : ", no room for everything")")
        }
        glide(targets, from: d.session.others.merging(d.sent) { _, s in s }.merging([id: current]) { _, c in c })
        settle(d.session, sent: d.sent.merging(targets) { _, t in t }, remembersSqueeze: interaction == .move)
    }

    /// Animate windows to `targets`, leaving out the ones already there.
    private func glide(_ targets: [WindowID: Rect], from: [WindowID: Rect]) {
        let items = targets.compactMap { id, to -> FrameAnimator.Item? in
            guard let f = from[id], !f.isClose(to: to), let el = tracker.element(for: id) else { return nil }
            return FrameAnimator.Item(id: id, element: el, from: f, to: to)
        }
        animator.animate(items, smooth: settings.smoothAnimations)
    }

    // MARK: Settle

    private func settle(_ session: DragSession, sent: [WindowID: Rect], remembersSqueeze: Bool, isZoom: Bool = false) {
        settling = Settling(session: session, startedAt: now, sent: sent, before: session.others, original: session.others,
                            remembersSqueeze: remembersSqueeze,
                            undo: session.others.merging([session.activeID: session.start]) { _, a in a }, isZoom: isZoom)
        tracker.isPaused = true
        waitForArrival()
    }

    /// Once every window has stopped moving, check the result.
    private func waitForArrival() {
        let g = generation
        after(0.04) { [weak self] in
            guard let self, self.generation == g, let s = self.settling else { return }
            let isMoving = self.animator.isRunning || !self.mover.isIdle
            if isMoving && self.now - s.startedAt < 2 { self.waitForArrival() } else { self.checkResult() }
        }
    }

    private func checkResult() {
        guard var s = settling else { return }
        let id = s.session.activeID
        var live: [WindowID: Rect] = [:]
        for w in visibleWindows() where w.id == id || s.session.others[w.id] != nil { live[w.id] = w.frame }
        guard let active = live.removeValue(forKey: id) else { return finishSettling(live: live) }

        // An app that refused a size may also stick out of the screen now.
        let inner = s.session.area.insetBy(settings.edgePadding)
        let home = live.mapValues { $0.shifted(into: inner) }
        let pushedOut = live.keys.contains { wid in
            guard let was = s.original[wid], let f = live[wid] else { return false }
            return was.shifted(into: inner).isClose(to: was, tolerance: 2) && !f.isClose(to: home[wid]!, tolerance: 3)
        }
        if pushedOut || CollisionEngine.anyOverlap([active] + live.values, tolerance: 1.5), s.passes < 5 {
            s.passes += 1
            // A window that ignores us twice isn't going to listen: work around it.
            if s.passes > 1 {
                for (wid, f) in live {
                    if let to = s.sent[wid], let was = s.before[wid], !f.isClose(to: to, tolerance: 3),
                       f.isClose(to: was, tolerance: 2) { s.session.fixed.insert(wid) }
                }
            }
            s.session.start = active
            s.session.others = home
            s.session.restFrames = [:]
            s.session.minSizes = learnedMinSizes
            var memory = DragMemory()
            let res = CollisionEngine.resolve(s.session, proposed: active, interaction: .move,
                                              config: EngineConfig(settings: settings), memory: &memory, final: true)
            Log.info("settle pass \(s.passes): not clear yet, adjusting")
            // The screen is too small for all of them; more passes won't help.
            if !res.isClear { s.passes = 5 }
            var targets = res.frames
            targets[id] = res.active
            s.before = live
            s.sent = targets
            s.startedAt = now
            settling = s
            glide(targets, from: live.merging([id: active]) { _, a in a })
            waitForArrival()
            return
        }
        // macOS's own edge tiling moves the window a moment after the drop.
        // One more look once that's over.
        if !s.lookedAgain {
            s.lookedAgain = true
            settling = s
            let g = generation
            after(0.4) { [weak self] in
                guard let self, self.generation == g else { return }
                self.checkResult()
            }
            return
        }
        finishSettling(live: live)
    }

    private func finishSettling(live: [WindowID: Rect]) {
        if let s = settling {
            if !s.isZoom { rememberSqueezed(s, live: live) }
            conclude(s, frames: managedFrames())
        }
        settling = nil
        resume()
    }

    /// The windows' final frames are known: remember them for undo or unzoom.
    private func conclude(_ s: Settling, frames: [WindowID: Rect]) {
        if s.isZoom {
            let id = s.session.activeID
            guard let before = zooms[id]?.before else { return }
            zooms[id] = Zoom(before: before, after: frames.filter { before[$0.key] != nil })
        } else {
            history.record(before: s.undo, after: frames)
        }
    }

    /// Nothing is moving any more: catch up on what we put off.
    private func resume() {
        mover.finish()
        tracker.isPaused = false
    }

    private func rememberSqueezed(_ s: Settling, live: [WindowID: Rect]) {
        let by = s.session.activeID
        for (id, f) in live {
            guard let start = s.original[id] else { continue }
            var before = start
            if let old = squeezed[id], old.by == by, start.isClose(to: old.now, tolerance: 3) { before = old.before }
            let isSmaller = f.width < before.width - 2 || f.height < before.height - 2
            // Making room can also nudge it a little past where it was.
            let isInside = (before.intersection(f)?.area ?? 0) >= 0.9 * f.area
            squeezed[id] = s.remembersSqueeze && isSmaller && isInside ? (now: f, before: before, by: by) : nil
        }
    }

    // MARK: Windows opening and closing

    private func windowOpened(_ id: WindowID) {
        guard settings.collisionsEnabled, settings.makeRoomForNewWindows else { return }
        newWindows[id] = NewWindow()
        scheduleNewWindows()
    }

    private func scheduleNewWindows() {
        guard !newWindowsScheduled, !newWindows.isEmpty else { return }
        newWindowsScheduled = true
        after(0.2) { [weak self] in
            self?.newWindowsScheduled = false
            self?.placeNewWindow()
            self?.scheduleNewWindows()
        }
    }

    /// Fit one newly opened window in among the others.
    private func placeNewWindow() {
        // One thing at a time, and never while the mouse is busy.
        guard press == nil, drag == nil, settling == nil, NSEvent.pressedMouseButtons == 0,
              let id = newWindows.keys.min(), var new = newWindows[id] else { return }
        guard settings.collisionsEnabled, settings.makeRoomForNewWindows else { return newWindows.removeAll() }
        new.looks += 1
        // Give up on windows that never show, turn out to be popups, or
        // were sent to another workspace.
        newWindows[id] = new.looks < 10 ? new : nil

        let visible = visibleWindows()
        guard let w = visible.first(where: { $0.id == id }) else { return }
        tracker.recheckGhost(id)
        guard isManaged(id) else { return }
        // Wait until it has finished opening.
        guard new.frame?.isClose(to: w.frame) == true else { newWindows[id]?.frame = w.frame; return }
        newWindows[id] = nil

        guard let screen = Self.screen(at: w.frame.center) else { return }
        let s = session(active: id, start: w.frame, windows: visible, on: screen)
        guard CollisionEngine.anyOverlap([w.frame] + s.others.filter { $0.value.intersects(w.frame) }.values) else { return }
        let res = CollisionEngine.makeRoom(for: id, at: w.frame, session: s, config: EngineConfig(settings: settings))
        guard res.isClear else {
            Log.info("open  #\(id): no room for it, left as it is")
            return
        }
        Log.info("open  #\(id) \(w.frame) -> \(res.active)")
        var targets = res.frames
        targets[id] = res.active
        glide(targets, from: s.others.merging([id: w.frame]) { _, f in f })
        settle(s, sent: targets, remembersSqueeze: true)
    }

    /// Give the windows it squeezed their size back, where nothing else has moved in.
    private func windowClosed(_ id: WindowID) {
        newWindows[id] = nil
        learnedMinSizes[id] = nil
        history.forget(id)
        zooms[id] = nil
        let mine = squeezed.filter { $0.value.by == id }
        squeezed = squeezed.filter { $0.value.by != id && $0.key != id }
        guard settings.collisionsEnabled, !mine.isEmpty, press == nil, drag == nil, settling == nil else { return }
        var frames = managedFrames()
        frames[id] = nil
        let from = frames
        var targets: [WindowID: Rect] = [:]
        for (wid, s) in mine.sorted(by: { $0.key < $1.key }) {
            guard frames[wid]?.isClose(to: s.now, tolerance: 3) == true,
                  !frames.contains(where: { $0.key != wid && $0.value.intersects(s.before) }) else { continue }
            targets[wid] = s.before
            frames[wid] = s.before
        }
        glide(targets, from: from)
        history.record(before: from, after: from.merging(targets) { _, t in t })
    }

    // MARK: Undo and focus zoom

    /// Move windows into a layout, as one step that can be undone.
    func applyLayout(_ apply: (_ record: (_ before: [WindowID: Rect], _ after: [WindowID: Rect]) -> Void) -> Int) -> Int {
        if let (frames, unfinished) = pauseForShortcut() {
            if let unfinished { conclude(unfinished, frames: frames) }
            resume()
        }
        return apply { history.record(before: $0, after: $1) }
    }

    /// Put windows back where they were before the last drag, layout, zoom or new window.
    func undo() {
        guard let (frames, unfinished) = pauseForShortcut() else { return }
        if let unfinished { conclude(unfinished, frames: frames) }
        if let id = zoomed(in: frames) { return unzoom(id, from: frames) }
        let screens = LayoutApplier.screenRects
        guard let back = history.undo(current: frames)?.filter({ !LayoutApplier.isParked($0.value, screens: screens) }),
              !back.isEmpty else { return carryOn(unfinished) }
        Log.info("undo  \(back.count) window(s)")
        putBack(back, from: frames)
    }

    /// Grow the focused window and shrink its neighbours around it, or put
    /// them back if it's already zoomed.
    func toggleZoom() {
        guard let id = tracker.focusedWindow(), let (frames, unfinished) = pauseForShortcut() else { return }
        if let unfinished { conclude(unfinished, frames: frames) }
        let zoomedNow = zoomed(in: frames)
        if zoomedNow == id { return unzoom(id, from: frames) }

        // From one zoomed window straight to another: start from how things
        // were before the first, so that is also where zooming out returns to.
        var base = frames
        if let zoomedNow, let zoom = zooms[zoomedNow] {
            for (wid, f) in zoom.before where frames[wid] != nil { base[wid] = f }
        }
        tracker.recheckGhost(id)
        guard let start = base[id], let screen = Self.screen(showing: start) else { return carryOn(unfinished) }
        let windows = visibleWindows().map { WindowServer.Info(id: $0.id, pid: $0.pid, frame: base[$0.id] ?? $0.frame) }
        let s = session(active: id, start: start, windows: windows, on: screen)
        guard let res = FocusZoom.zoom(s, config: EngineConfig(settings: settings)) else {
            Log.info("zoom  #\(id): no room to grow")
            return carryOn(unfinished)
        }
        Log.info("zoom  #\(id) \(start) -> \(res.active)")
        // Windows only the first zoom had moved go back too.
        var targets = base.filter { frames[$0.key]?.isClose(to: $0.value, tolerance: 3) == false }
        targets.merge(res.frames) { _, new in new }
        targets[id] = res.active
        if let zoomedNow { zooms[zoomedNow] = nil }
        zooms[id] = Zoom(before: base.filter { targets[$0.key] != nil }, after: targets)
        glide(targets, from: frames)
        settle(s, sent: targets, remembersSqueeze: false, isZoom: true)
    }

    /// The zoomed window, if everything is still the way zooming left it.
    private func zoomed(in frames: [WindowID: Rect]) -> WindowID? {
        zooms.first { id, z in
            frames[id] != nil && z.after.allSatisfy { wid, f in frames[wid]?.isClose(to: f, tolerance: 4) ?? true }
        }?.key
    }

    private func unzoom(_ id: WindowID, from frames: [WindowID: Rect]) {
        Log.info("zoom  #\(id) back")
        let before = zooms.removeValue(forKey: id)?.before ?? [:]
        putBack(before.filter { frames[$0.key] != nil }, from: frames)
    }

    /// Stop whatever is still moving, unless a drag is going on. Returns where
    /// windows are, or are about to arrive, and the drop that was being checked.
    private func pauseForShortcut() -> (frames: [WindowID: Rect], unfinished: Settling?)? {
        guard tracker.isRunning, press == nil, drag == nil, NSEvent.pressedMouseButtons & 1 == 0 else { return nil }
        animator.cancel()
        let unfinished = settling ?? interrupted
        abandon()
        let arriving = unfinished?.sent ?? [:]
        let frames = managedFrames()
        return (frames.merging(arriving.filter { frames[$0.key] != nil }) { _, a in a }, unfinished)
    }

    /// The shortcut had nothing to do: go back to checking the last drop.
    private func carryOn(_ unfinished: Settling?) {
        interrupted = unfinished
        nothingDragged()
    }

    /// Exactly these frames, without resolving overlaps: that's how it was.
    private func putBack(_ targets: [WindowID: Rect], from frames: [WindowID: Rect]) {
        tracker.isPaused = true
        glide(targets, from: frames)
        resumeOnArrival(startedAt: now)
    }

    private func resumeOnArrival(startedAt: TimeInterval) {
        let g = generation
        after(0.04) { [weak self] in
            guard let self, self.generation == g else { return }
            let isMoving = self.animator.isRunning || !self.mover.isIdle
            if isMoving && self.now - startedAt < 2 { self.resumeOnArrival(startedAt: startedAt) } else { self.resume() }
        }
    }

    private func managedFrames() -> [WindowID: Rect] {
        Dictionary(visibleWindows().filter { isManaged($0.id) }.map { ($0.id, $0.frame) }, uniquingKeysWith: { a, _ in a })
    }

    // MARK: Helpers

    private func after(_ seconds: Double, _ body: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated { body() } }
    }

    /// Mouse position in AX coordinates (top-left origin of the primary display).
    static func axPoint(_ event: NSEvent?) -> Point {
        if let cg = event?.cgEvent?.location { return Point(x: cg.x, y: cg.y) }
        let m = NSEvent.mouseLocation
        let h = NSScreen.screens.first?.frame.height ?? 0
        return Point(x: m.x, y: h - m.y)
    }
}

extension DragModifier {
    var flag: NSEvent.ModifierFlags {
        switch self {
        case .option: .option
        case .control: .control
        case .command: .command
        }
    }
}

// MARK: - Animation

/// Eases windows to their final frames after a drop.
@MainActor
final class FrameAnimator {
    struct Item { let id: WindowID; let element: AXUIElement; let from: Rect; let to: Rect }

    private let mover: WindowMover
    private var timer: Timer?
    private var items: [Item] = []
    private var startTime: TimeInterval = 0
    private let duration: TimeInterval = 0.16

    init(mover: WindowMover) { self.mover = mover }

    var isRunning: Bool { timer != nil }

    func animate(_ items: [Item], smooth: Bool) {
        cancel()
        guard smooth, !items.isEmpty else {
            for i in items { mover.move(i.id, element: i.element, to: i.to, origin: i.from) }
            return
        }
        self.items = items
        startTime = ProcessInfo.processInfo.systemUptime
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.step() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        step()
    }

    /// Jump anything mid-flight to its destination so nothing is left half-way.
    func cancel() {
        guard timer != nil else { return }
        timer?.invalidate()
        timer = nil
        for i in items { mover.move(i.id, element: i.element, to: i.to, origin: i.from) }
        items = []
    }

    private func step() {
        let t = min(1, (ProcessInfo.processInfo.systemUptime - startTime) / duration)
        if t >= 1 { cancel(); return }
        let e = 1 - pow(1 - t, 3) // ease-out cubic
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * e }
        for i in items {
            let f = i.from, g = i.to
            let r = Rect(x: mix(f.minX, g.minX), y: mix(f.minY, g.minY),
                         width: mix(f.width, g.width), height: mix(f.height, g.height))
            mover.move(i.id, element: i.element, to: r, origin: f)
        }
    }
}

// MARK: - Overlay

/// Translucent rectangle that previews where a drop will land.
@MainActor
final class SnapOverlay {
    enum Style { case snap, swap }
    private var panel: NSPanel?
    private var shown: (Rect, Style)?

    func show(_ r: Rect, style: Style) {
        if let s = shown, s.0.isClose(to: r), s.1 == style, panel?.isVisible == true { return }
        let p = panel ?? makePanel()
        panel = p
        let h = NSScreen.screens.first?.frame.height ?? 0
        let frame = NSRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
        if let v = p.contentView {
            v.layer?.backgroundColor = (style == .snap
                ? NSColor(red: 0.55, green: 0.75, blue: 0.60, alpha: 0.28)
                : NSColor(red: 0.43, green: 0.66, blue: 0.51, alpha: 0.32)).cgColor
            v.layer?.borderColor = NSColor(red: 0.24, green: 0.48, blue: 0.35, alpha: 0.75).cgColor
        }
        if p.isVisible {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.08
                p.animator().setFrame(frame, display: true)
            }
        } else {
            p.setFrame(frame, display: true)
            p.alphaValue = 1
            p.orderFrontRegardless()
        }
        shown = (r, style)
    }

    func hide() {
        guard shown != nil else { return }
        panel?.orderOut(nil)
        shown = nil
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        p.isReleasedWhenClosed = false
        let v = NSView()
        v.wantsLayer = true
        v.layer?.cornerRadius = 12
        v.layer?.borderWidth = 2
        p.contentView = v
        return p
    }
}
