import AppKit
import ApplicationServices
import CollideCore

/// Watches the mouse and turns window drags into live collisions.
///
/// On mouse-down it asks the window server which window is under the pointer
/// and where every visible window on that display is. While the button is
/// held a 90 Hz timer reads the dragged window's frame from the window server
/// (Accessibility lags during title-bar drags), asks the pure
/// `CollisionEngine` where the neighbours should be, and moves only the ones
/// that changed. On mouse-up it snaps the dropped window, resolves once more,
/// and animates everything into place.
///
/// Hold the drag modifier (Option by default, checked live so you can press
/// it mid-drag) and drop onto another window to swap the two.
@MainActor
final class DragController {
    private let tracker: WindowTracker
    private let store: SettingsStore
    private var monitor: Any?
    private let overlay = SnapOverlay()
    private let animator = FrameAnimator()
    private let enhancedUI = EnhancedUISuspender()

    /// Minimum sizes apps enforced when we tried to shrink their windows.
    private var learnedMinSizes: [WindowID: Size] = [:]

    private enum Mode { case collide, swap }

    private struct Drag {
        var session: DragSession
        var element: AXUIElement
        /// Full frame of the display the drag started on.
        var screen: Rect
        var interaction: Interaction?
        var memory = DragMemory()
        /// What we last asked each neighbour to be.
        var applied: [WindowID: Rect] = [:]
        /// Frame and mode the last tick resolved, so idle ticks cost nothing.
        var lastFrame: Rect?
        var lastMode: Mode?
    }
    private var drag: Drag?
    private var timer: Timer?
    private var dropping: (Drag, Point)?

    init(tracker: WindowTracker, store: SettingsStore) {
        self.tracker = tracker
        self.store = store
    }

    func start() {
        guard monitor == nil else { return }
        // One busy app must never stall a drag: cap every AX call.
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
        drag = nil
        stopTimer()
        overlay.hide()
        enhancedUI.resumeAll()
    }

    private var settings: CollideSettings { store.settings }

    private func handle(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            begin(at: Self.axPoint(event))
        case .leftMouseDragged:
            guard drag != nil else { return }
            if timer == nil { startTimer() }
            tick()
        case .flagsChanged:
            if drag != nil { tick() }
        case .leftMouseUp:
            end(at: Self.axPoint(event))
        default:
            break
        }
    }

    // MARK: Begin

    private func begin(at p: Point) {
        finishDrop()
        drag = nil
        stopTimer()
        overlay.hide()
        guard settings.collisionsEnabled, tracker.isRunning else { return }

        // The window server knows what's really on screen right now; the
        // tracker's store can be a beat behind and also remembers windows
        // on other Spaces, which must not act as invisible obstacles.
        // Windows AeroSpace parked in a corner (inactive workspaces) still
        // count as on screen for the window server: leave them out entirely.
        let screenRects = LayoutApplier.screenRects
        let visible = WindowServer.onScreen(excludingPID: ProcessInfo.processInfo.processIdentifier)
            .filter { !LayoutApplier.isParked($0.frame, screens: screenRects) }
        guard let hit = visible.first(where: { $0.frame.contains(p) }) else { return }
        if tracker.store[hit.id] == nil { tracker.refresh(pid: hit.pid) }
        guard let w = tracker.store[hit.id], w.participatesInLayout,
              let element = tracker.element(for: hit.id) else { return }
        animator.cancel()

        let start = hit.frame
        let screens = NSScreen.screens
        guard let screen = screens.first(where: { LayoutApplier.axRect($0.frame).contains(start.center) })
                ?? screens.first else { return }
        let full = LayoutApplier.axRect(screen.frame)
        let area = LayoutApplier.axRect(screen.visibleFrame)

        // Pick up windows the tracker hasn't heard of yet (new apps, missed
        // notifications) so they collide too.
        let unknown = Set(visible.filter { tracker.store[$0.id] == nil && full.contains($0.frame.center) }.map(\.pid))
        for pid in unknown { tracker.refresh(pid: pid) }

        var others: [WindowID: Rect] = [:]
        for v in visible where v.id != hit.id && full.contains(v.frame.center) {
            guard let o = tracker.store[v.id], o.participatesInLayout else { continue }
            others[v.id] = v.frame
        }
        let session = DragSession(activeID: hit.id, start: start, others: others, area: area,
                                  minSizes: learnedMinSizes.filter { others[$0.key] != nil })
        drag = Drag(session: session, element: element, screen: full)
    }

    // MARK: Tick

    /// Polls while the button is held: the window server keeps moving the
    /// window between mouse events, and neighbours should keep up with it.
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

    /// The dragged window's live frame.
    private func liveFrame(_ d: Drag) -> Rect? {
        WindowServer.frame(of: d.session.activeID) ?? d.element.frame
    }

    private func tick() {
        guard var d = drag else { return }
        defer { drag = d }

        guard settings.collisionsEnabled, let current = liveFrame(d) else { return }
        let mode = currentMode()
        if current == d.lastFrame, mode == d.lastMode { return }
        d.lastFrame = current
        d.lastMode = mode
        guard let interaction = lockedInteraction(&d, current: current) else { return }

        // Dragged onto another display: leave this one as it was.
        guard d.screen.contains(current.center) else {
            restore(&d)
            overlay.hide()
            return
        }

        switch mode {
        case .swap:
            restore(&d)
            let p = Self.axPoint(nil)
            if let t = Swapper.target(at: p, in: d.session.others), let f = d.session.others[t] {
                overlay.show(f, style: .swap)
            } else {
                overlay.hide()
            }
        case .collide:
            let config = EngineConfig(settings: settings)
            let res = CollisionEngine.resolve(d.session, proposed: current, interaction: interaction,
                                              config: config, memory: &d.memory)
            apply(res.frames, to: &d, readBack: true)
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

    /// A drag is a move or a resize for its whole length; only the set of
    /// dragged edges may grow (corner drags can start on one edge).
    private func lockedInteraction(_ d: inout Drag, current: Rect) -> Interaction? {
        guard let now = Interaction.detect(start: d.session.start, current: current) else { return d.interaction }
        switch (d.interaction, now) {
        case (nil, _): d.interaction = now
        case (.resize(let a)?, .resize(let b)): d.interaction = .resize(a.union(b))
        default: break
        }
        return d.interaction
    }

    // MARK: End

    private func end(at p: Point) {
        guard let d = drag else { return }
        drag = nil
        stopTimer()
        overlay.hide()
        guard settings.collisionsEnabled else { return }

        // Let the window server finish its own move before we adjust anything.
        dropping = (d, p)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            MainActor.assumeIsolated { self?.finishDrop() }
        }
    }

    private func finishDrop() {
        guard let drop = dropping else { return }
        dropping = nil
        var d = drop.0
        let p = drop.1
        // Quick flicks can end before any tick saw the window move, so the
        // interaction is worked out again from the final frame.
        guard let current = liveFrame(d), let interaction = lockedInteraction(&d, current: current) else {
            restore(&d)
            enhancedUI.resumeAll()
            return
        }
        finish(&d, interaction: interaction, current: current, at: p)
    }

    private func finish(_ d: inout Drag, interaction: Interaction, current: Rect, at p: Point) {
        guard d.screen.contains(current.center) else {
            restore(&d)
            enhancedUI.resumeAll()
            return
        }
        let id = d.session.activeID
        var targets: [WindowID: Rect] = [:]

        switch currentMode() {
        case .swap:
            restore(&d)
            guard let t = Swapper.target(at: p, in: d.session.others),
                  let swapped = Swapper.swap(d.session, target: t) else {
                enhancedUI.resumeAll()
                return
            }
            targets[id] = swapped.active
            targets[t] = swapped.target
            Log.info("swap #\(id) <-> #\(t)")
        case .collide:
            var dropped = current
            let neighbours = d.session.others.values.filter { !CollisionEngine.crowds(current, $0, gap: settings.gap) }
            if let snap = Snapper.snap(current, interaction: interaction, neighbours: Array(neighbours),
                                       area: d.session.area, gap: settings.gap, edge: settings.edgePadding,
                                       snapStrength: settings.snapStrength) {
                dropped = snap.frame
            }
            let res = CollisionEngine.resolve(d.session, proposed: dropped, interaction: interaction,
                                              config: EngineConfig(settings: settings), memory: &d.memory, final: true)
            if !res.active.isClose(to: current) { targets[id] = res.active }
            for (nid, f) in res.frames where !(d.applied[nid] ?? d.session.others[nid]!).isClose(to: f) {
                targets[nid] = f
            }
            Log.info("drop #\(id) \(current) -> \(res.active), \(targets.count) window(s) adjusted")
        }

        var animations: [(AXUIElement, Rect, Rect)] = []
        for (wid, to) in targets {
            guard let el = wid == id ? d.element : tracker.element(for: wid) else { continue }
            let from = wid == id ? current : (d.applied[wid] ?? d.session.others[wid]!)
            enhancedUI.suspend(windowOf: el)
            animations.append((el, from, to))
        }
        animator.animate(animations, smooth: settings.smoothAnimations) { [weak self] in
            self?.enhancedUI.resumeAll()
        }
    }

    // MARK: Applying frames

    /// Move neighbours to `frames`, skipping ones already there.
    private func apply(_ frames: [WindowID: Rect], to d: inout Drag, readBack: Bool) {
        for (id, f) in frames {
            let last = d.applied[id] ?? d.session.others[id]!
            guard !last.isClose(to: f) else { continue }
            guard let el = tracker.element(for: id) else { continue }
            enhancedUI.suspend(windowOf: el)
            // Apps that size in steps get the rounding on their far edge.
            let placed = el.setFrame(f, from: last)
            d.applied[id] = placed
            // Shrinking: check the app agreed. If it has a minimum size,
            // remember it so the engine pushes instead next time.
            if readBack, f.width < last.width - 0.5 || f.height < last.height - 0.5, let actual = el.frame {
                let tooWide = actual.width > f.width + 2, tooTall = actual.height > f.height + 2
                if tooWide || tooTall {
                    var m = learnedMinSizes[id] ?? .zero
                    if tooWide { m.width = max(m.width, actual.width) }
                    if tooTall { m.height = max(m.height, actual.height) }
                    learnedMinSizes[id] = m
                    d.session.minSizes[id] = m
                    d.applied[id] = actual
                    Log.info("#\(id) won't shrink below \(Int(m.width))x\(Int(m.height))")
                }
            }
        }
    }

    /// Put every neighbour back where it was when the drag started.
    private func restore(_ d: inout Drag) {
        let touched = d.session.others.filter { d.applied[$0.key] != nil }
        apply(touched, to: &d, readBack: false)
        d.applied = [:]
        d.memory = DragMemory()
    }

    // MARK: Helpers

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
    private var timer: Timer?
    private var items: [(AXUIElement, Rect, Rect)] = []
    private var startTime: TimeInterval = 0
    private var completion: (@MainActor () -> Void)?
    private let duration: TimeInterval = 0.16

    /// `completion` runs once every window has arrived (or the animation is cancelled).
    func animate(_ items: [(AXUIElement, Rect, Rect)], smooth: Bool,
                 completion: (@MainActor () -> Void)? = nil) {
        cancel()
        guard smooth, !items.isEmpty else {
            for (el, from, to) in items { el.setFrame(to, from: from) }
            completion?()
            return
        }
        self.items = items
        self.completion = completion
        startTime = ProcessInfo.processInfo.systemUptime
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.step() }
        }
        step()
    }

    func cancel() {
        // Jump anything mid-flight to its destination so nothing is left half-way.
        if timer != nil { for (el, _, to) in items { el.setFrame(to) } }
        timer?.invalidate()
        timer = nil
        items = []
        finished()
    }

    private func finished() {
        let c = completion
        completion = nil
        c?()
    }

    private func step() {
        let t = min(1, (ProcessInfo.processInfo.systemUptime - startTime) / duration)
        let e = 1 - pow(1 - t, 3) // ease-out cubic
        if t >= 1 {
            for (el, from, to) in items { el.setFrame(to, from: from) }
            timer?.invalidate()
            timer = nil
            items = []
            finished()
            return
        }
        for (el, from, to) in items {
            el.setFrame(Rect(x: from.minX + (to.minX - from.minX) * e,
                             y: from.minY + (to.minY - from.minY) * e,
                             width: from.width + (to.width - from.width) * e,
                             height: from.height + (to.height - from.height) * e))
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
