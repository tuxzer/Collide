import AppKit
import CollideCore

/// What's on one display right now, from the popup's point of view.
struct ScreenContext {
    var screen: NSScreen
    /// Visible frame (minus menu bar and Dock) in AX coordinates.
    var area: Rect
    /// Managed windows on this display, in the order they'd fill layout slots:
    /// most recently focused first, so the window you're using gets slot 0.
    var windows: [WindowSnapshot]

    var name: String { screen.localizedName }
}

/// Moves real windows into a layout. A minimal first version: the collision
/// engine (step 2) will take over animation and soft snapping.
@MainActor
enum LayoutApplier {
    /// AX coordinates have a top-left origin on the primary display.
    static func axRect(_ r: NSRect) -> Rect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? r.maxY
        return Rect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    /// Every display's full frame, in AX coordinates.
    static var screenRects: [Rect] { NSScreen.screens.map { axRect($0.frame) } }

    /// A window AeroSpace (or anything else) has parked off screen, e.g.
    /// because it belongs to an inactive workspace. Never touch those.
    static func isParked(_ frame: Rect, screens: [Rect]) -> Bool {
        frame.isParkedOffscreen(screens: screens)
    }

    /// The display to arrange: the one holding the focused window, else the
    /// one under the mouse, else the main one.
    static func context(tracker: WindowTracker) -> ScreenContext? {
        let store = tracker.store
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return nil }

        func screen(containing p: Point) -> NSScreen? {
            screens.first { axRect($0.frame).contains(p) }
        }
        var target: NSScreen?
        if let f = store.focusedID, let w = store[f], w.participatesInLayout { target = screen(containing: w.frame.center) }
        if target == nil {
            let m = NSEvent.mouseLocation
            target = screens.first { NSMouseInRect(m, $0.frame, false) }
        }
        let s = target ?? NSScreen.main ?? screens[0]
        let full = axRect(s.frame)

        let rank = Dictionary(store.focusOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        // Only windows really showing right now, at the frame the window
        // server reports: windows on another macOS Space or parked in a
        // corner by AeroSpace (inactive workspace) stay out of layouts, so
        // applying one never drags them onto the current workspace.
        let live = Dictionary(WindowServer.onScreen().map { ($0.id, $0.frame) }, uniquingKeysWith: { a, _ in a })
        let screenRects = screens.map { axRect($0.frame) }
        let windows = store.managed
            .compactMap { w -> WindowSnapshot? in
                guard let f = live[w.id], !isParked(f, screens: screenRects) else { return nil }
                var w = w
                w.frame = f
                return w
            }
            .filter { $0.participatesInLayout && full.contains($0.frame.center) }
            .sorted { a, b in
                let ra = rank[a.id] ?? Int.max, rb = rank[b.id] ?? Int.max
                if ra != rb { return ra < rb }
                return (a.frame.minX, a.frame.minY) < (b.frame.minX, b.frame.minY)
            }
        return ScreenContext(screen: s, area: axRect(s.visibleFrame), windows: windows)
    }

    /// Window order for a layout: if the windows already sit in its slots,
    /// keep them there (so nothing jumps around); otherwise most recently
    /// focused first, so the window you're using gets the main slot.
    static func slotOrder(for preset: LayoutPreset, in ctx: ScreenContext, settings: CollideSettings) -> [WindowSnapshot] {
        let slots = LayoutMath.frames(for: preset, in: ctx.area, gap: settings.gap, edge: settings.edgePadding)
        guard let order = SlotMatching.currentOrder(windows: ctx.windows.map(\.frame), slots: slots) else { return ctx.windows }
        return order.map { ctx.windows[$0] }
    }

    /// Places windows into the layout's slots. `order` (window ids, slot 0
    /// first) comes from the popup when you rearranged windows there;
    /// otherwise `slotOrder` decides. Windows beyond the slot count stay put.
    /// `record` gets the frames before and after, for undo.
    @discardableResult
    static func apply(_ preset: LayoutPreset, order: [WindowID]? = nil, tracker: WindowTracker,
                      settings: CollideSettings,
                      record: (_ before: [WindowID: Rect], _ after: [WindowID: Rect]) -> Void = { _, _ in }) -> Int {
        guard let ctx = context(tracker: tracker) else { return 0 }
        var windows = slotOrder(for: preset, in: ctx, settings: settings)
        if let order {
            let byID = Dictionary(uniqueKeysWithValues: ctx.windows.map { ($0.id, $0) })
            let chosen = order.compactMap { byID[$0] }
            windows = chosen + windows.filter { w in !chosen.contains { $0.id == w.id } }
        }
        let frames = LayoutMath.frames(for: preset, in: ctx.area, gap: settings.gap, edge: settings.edgePadding)
        let targets = zip(windows, frames).compactMap { w, f in tracker.element(for: w.id).map { ($0, f) } }
        let placed = Array(zip(windows, frames))
        record(Dictionary(uniqueKeysWithValues: placed.map { ($0.0.id, $0.0.frame) }),
               Dictionary(uniqueKeysWithValues: placed.map { ($0.0.id, $0.1) }))
        let moved = EnhancedUI.around(targets.map(\.0)) {
            targets.filter { $0.0.setFrame($0.1) }.count
        }
        Log.info("applied \(preset.name) to \(moved) window(s) on \(ctx.name)")
        return moved
    }

    /// The current arrangement on the focused display as a unit-space layout,
    /// for "New from current windows".
    static func captureCurrent(tracker: WindowTracker) -> [UnitRect]? {
        guard let ctx = context(tracker: tracker), ctx.windows.count >= 1 else { return nil }
        let a = ctx.area
        func clamp(_ v: Double) -> Double { min(1, max(0, v)) }
        return ctx.windows.prefix(9).map { w in
            let x = clamp((w.frame.minX - a.minX) / a.width), y = clamp((w.frame.minY - a.minY) / a.height)
            let r = clamp((w.frame.maxX - a.minX) / a.width), b = clamp((w.frame.maxY - a.minY) / a.height)
            return UnitRect(x, y, max(0.05, r - x), max(0.05, b - y))
        }
    }
}
