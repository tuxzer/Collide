import AppKit
import ApplicationServices
import CollideCore

/// Watches the mouse and turns window drags into live collisions.
///
/// On mouse-down it notes which managed window is under the pointer and where
/// every window on that display is. While the button is held it reads that
/// window's frame (at most ~90 times a second), asks the pure
/// `CollisionEngine` where the neighbours should be, and moves only the ones
/// that changed. On mouse-up it snaps the dropped window, resolves once more,
/// and animates everything into place.
///
/// Modifiers (checked live, so you can press them mid-drag):
///  - drag modifier (Option by default): place freely, neighbours stay put.
///  - drag modifier + Shift: drop onto another window to swap the two.
@MainActor
final class DragController {
    private let tracker: WindowTracker
    private let store: SettingsStore
    private var monitor: Any?
    private let overlay = SnapOverlay()
    private let animator = FrameAnimator()

    /// Minimum sizes apps enforced when we tried to shrink their windows.
    private var learnedMinSizes: [WindowID: Size] = [:]

    private struct Drag {
        var session: DragSession
        var element: AXUIElement
        /// Full frame of the display the drag started on.
        var screen: Rect
        var interaction: Interaction?
        var memory = DragMemory()
        /// What we last asked each neighbour to be.
        var applied: [WindowID: Rect] = [:]
        var lastTick: TimeInterval = 0
        var tickScheduled = false
    }
    private var drag: Drag?

    init(tracker: WindowTracker, store: SettingsStore) {
        self.tracker = tracker
        self.store = store
    }

    func start() {
        guard monitor == nil else { return }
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
        overlay.hide()
    }

    private var settings: CollideSettings { store.settings }

    private func handle(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown: begin(at: Self.axPoint(event))
        case .leftMouseDragged, .flagsChanged: scheduleTick()
        case .leftMouseUp: end(at: Self.axPoint(event))
        default: break
        }
    }

    // MARK: Begin

    private func begin(at p: Point) {
        finishDrop()
        drag = nil
        overlay.hide()
        guard settings.collisionsEnabled, tracker.isRunning,
              let id = Self.windowUnder(p, ownPID: ProcessInfo.processInfo.processIdentifier),
              let w = tracker.store[id], w.participatesInLayout,
              let element = tracker.element(for: id) else { return }
        animator.cancel()

        let screens = NSScreen.screens
        guard let screen = screens.first(where: { LayoutApplier.axRect($0.frame).contains(w.frame.center) })
                ?? screens.first else { return }
        let full = LayoutApplier.axRect(screen.frame)
        let area = LayoutApplier.axRect(screen.visibleFrame)

        var others: [WindowID: Rect] = [:]
        for o in tracker.store.managed where o.id != id && full.contains(o.frame.center) {
            others[o.id] = o.frame
        }
        let start = element.frame ?? w.frame
        let session = DragSession(activeID: id, start: start, others: others, area: area,
                                  minSizes: learnedMinSizes.filter { others[$0.key] != nil })
        drag = Drag(session: session, element: element, screen: full)
    }

    // MARK: Tick

    private func scheduleTick() {
        guard var d = drag, !d.tickScheduled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let wait = max(0, 1.0 / 90 - (now - d.lastTick))
        d.tickScheduled = true
        drag = d
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private enum Mode { case collide, free, swap }

    private func currentMode() -> Mode {
        let flags = NSEvent.modifierFlags
        guard flags.contains(settings.dragModifier.flag) else { return .collide }
        return flags.contains(.shift) ? .swap : .free
    }

    private func tick() {
        guard var d = drag else { return }
        d.tickScheduled = false
        d.lastTick = ProcessInfo.processInfo.systemUptime
        defer { drag = d }

        guard settings.collisionsEnabled, let current = d.element.frame else { return }
        guard let interaction = lockedInteraction(&d, current: current) else { return }

        // Dragged onto another display: leave this one as it was.
        guard d.screen.contains(current.center) else {
            restore(&d)
            overlay.hide()
            return
        }

        switch currentMode() {
        case .free:
            restore(&d)
            overlay.hide()
        case .swap:
            restore(&d)
            let p = Self.axPoint(nil)
            if let t = Swapper.target(at: p, in: d.session.others), let f = d.session.others[t] {
                overlay.show(f, style: .swap)
            } else {
                overlay.hide()
            }
        case .collide:
            let config = engineConfig(for: d.session)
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

    private func engineConfig(for session: DragSession) -> EngineConfig {
        EngineConfig(settings: settings)
    }

    // MARK: End

    private func end(at p: Point) {
        guard let d = drag else { return }
        drag = nil
        overlay.hide()
        guard settings.collisionsEnabled, let interaction = d.interaction else { return }

        // Let the window server finish its own move before we adjust anything.
        dropping = (d, interaction, p)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            MainActor.assumeIsolated { self?.finishDrop() }
        }
    }

    private var dropping: (Drag, Interaction, Point)?

    private func finishDrop() {
        guard let drop = dropping else { return }
        dropping = nil
        var d = drop.0
        finish(&d, interaction: drop.1, at: drop.2)
    }

    private func finish(_ d: inout Drag, interaction: Interaction, at p: Point) {
        guard let current = d.element.frame, d.screen.contains(current.center) else {
            restore(&d)
            return
        }
        let id = d.session.activeID
        var targets: [WindowID: Rect] = [:]

        switch currentMode() {
        case .free:
            restore(&d)
            Log.info("free drop #\(id) at \(current)")
            return
        case .swap:
            restore(&d)
            guard let t = Swapper.target(at: p, in: d.session.others),
                  let swapped = Swapper.swap(d.session, target: t) else { return }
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
                                              config: engineConfig(for: d.session), memory: &d.memory, final: true)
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
            animations.append((el, from, to))
        }
        animator.animate(animations, smooth: settings.smoothAnimations)
    }

    // MARK: Applying frames

    /// Move neighbours to `frames`, skipping ones already there.
    private func apply(_ frames: [WindowID: Rect], to d: inout Drag, readBack: Bool) {
        for (id, f) in frames {
            let last = d.applied[id] ?? d.session.others[id]!
            guard !last.isClose(to: f) else { continue }
            guard let el = tracker.element(for: id) else { continue }
            el.setFrame(f)
            d.applied[id] = f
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

    /// Frontmost normal-level window under `p`, by CoreGraphics window number.
    static func windowUnder(_ p: Point, ownPID: Int32) -> WindowID? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowOwnerPID as String] as? Int32) != ownPID,
                  let b = info[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b as CFDictionary),
                  r.contains(CGPoint(x: p.x, y: p.y)),
                  let n = info[kCGWindowNumber as String] as? NSNumber else { continue }
            return n.uint32Value
        }
        return nil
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
    private let duration: TimeInterval = 0.16

    func animate(_ items: [(AXUIElement, Rect, Rect)], smooth: Bool) {
        cancel()
        guard !items.isEmpty else { return }
        guard smooth else {
            for (el, _, to) in items { el.setFrame(to) }
            return
        }
        self.items = items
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
    }

    private func step() {
        let t = min(1, (ProcessInfo.processInfo.systemUptime - startTime) / duration)
        let e = 1 - pow(1 - t, 3) // ease-out cubic
        for (el, from, to) in items {
            el.setFrame(Rect(x: from.minX + (to.minX - from.minX) * e,
                             y: from.minY + (to.minY - from.minY) * e,
                             width: from.width + (to.width - from.width) * e,
                             height: from.height + (to.height - from.height) * e))
        }
        if t >= 1 {
            timer?.invalidate()
            timer = nil
            items = []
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
