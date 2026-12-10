/// The collision engine: given the window being dragged and where everything
/// was when the drag started, work out where every neighbour should be so
/// nothing overlaps and every pair keeps the configured gap.
///
/// It is a pure function of (drag-start frames, current dragged frame), not
/// an incremental simulation. Neighbours are always recomputed from where
/// they were when the drag began, so dragging back restores them exactly and
/// small mouse jitter can never accumulate into drift.

/// Which edges of a window a resize is moving.
public struct Edges: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let left = Edges(rawValue: 1)
    public static let right = Edges(rawValue: 2)
    public static let top = Edges(rawValue: 4)
    public static let bottom = Edges(rawValue: 8)

    /// Edges that differ between two frames (sub-pixel noise ignored).
    public static func changed(from a: Rect, to b: Rect, tolerance: Double = 0.5) -> Edges {
        var e: Edges = []
        if abs(a.minX - b.minX) > tolerance { e.insert(.left) }
        if abs(a.maxX - b.maxX) > tolerance { e.insert(.right) }
        if abs(a.minY - b.minY) > tolerance { e.insert(.top) }
        if abs(a.maxY - b.maxY) > tolerance { e.insert(.bottom) }
        return e
    }
}

public enum Interaction: Equatable, Sendable {
    case move
    case resize(Edges)

    /// Classify by comparing the drag-start frame with the current one. A
    /// size change means resize; dragging a left/top edge also moves the
    /// origin, which is why this looks at size first.
    public static func detect(start: Rect, current: Rect, tolerance: Double = 0.5) -> Interaction? {
        let sized = abs(start.width - current.width) > tolerance || abs(start.height - current.height) > tolerance
        if sized { return .resize(Edges.changed(from: start, to: current, tolerance: tolerance)) }
        let moved = abs(start.minX - current.minX) > tolerance || abs(start.minY - current.minY) > tolerance
        return moved ? .move : nil
    }
}

/// A side of a neighbour that gets cut back (or that it is pushed towards).
public enum Side: Equatable, Hashable, Sendable {
    case left, right, top, bottom
}

public struct EngineConfig: Equatable, Sendable {
    public var gap: Double
    public var edgePadding: Double
    public var mode: NeighbourMode
    /// Smallest size Collide will shrink a neighbour to.
    public var minSize: Size
    /// How far apart (beyond the gap) two windows can be and still count as
    /// sharing an edge, so a resize drags the neighbour's edge along.
    public var attachTolerance: Double

    public init(gap: Double = 12, edgePadding: Double = 8, mode: NeighbourMode = .shrink,
                minSize: Size = Size(width: 220, height: 140), attachTolerance: Double = 14) {
        self.gap = gap; self.edgePadding = edgePadding; self.mode = mode
        self.minSize = minSize; self.attachTolerance = attachTolerance
    }

    /// The engine never shrinks a window short enough that the ghost
    /// classifier would start treating it as a popup.
    public init(settings s: CollideSettings) {
        let ghostHeight = s.ghostRules.minManagedSize.height
        self.init(gap: s.gap, edgePadding: s.edgePadding, mode: s.neighbourMode,
                  minSize: Size(width: 240, height: max(160, ghostHeight)))
    }
}

/// Everything fixed for the length of one drag.
public struct DragSession: Equatable, Sendable {
    public var activeID: WindowID
    /// The dragged window's frame when the drag began.
    public var start: Rect
    /// Every other managed window on the same display, as it was when the drag began.
    public var others: [WindowID: Rect]
    /// The display's usable area (menu bar and Dock excluded), AX coordinates.
    public var area: Rect
    /// Per-window minimum sizes learnt from apps that refused to shrink further.
    public var minSizes: [WindowID: Size]

    public init(activeID: WindowID, start: Rect, others: [WindowID: Rect], area: Rect,
                minSizes: [WindowID: Size] = [:]) {
        self.activeID = activeID; self.start = start; self.others = others
        self.area = area; self.minSizes = minSizes
    }
}

/// Small bit of state carried between ticks of one drag, so a neighbour
/// doesn't flicker between being cut on its left and its right while the
/// dragged window crosses its middle.
public struct DragMemory: Equatable, Sendable {
    public var sides: [WindowID: Side] = [:]
    public init() {}
}

public struct Resolution: Equatable, Sendable {
    /// Where the dragged window should end up. Equal to the input during a
    /// live drag except in `.stop` mode at drop time.
    public var active: Rect
    /// New frames for every neighbour (drag-start frame if unaffected).
    public var frames: [WindowID: Rect]

    /// Only the neighbours whose frame differs from `baseline`.
    public func changes(from baseline: [WindowID: Rect], tolerance: Double = 0.5) -> [WindowID: Rect] {
        frames.filter { id, r in baseline[id].map { !$0.isClose(to: r, tolerance: tolerance) } ?? true }
    }
}

public enum CollisionEngine {
    /// Resolve one tick of a drag.
    ///
    /// - Parameters:
    ///   - proposed: where the dragged window is now.
    ///   - interaction: move or resize (with the edges being dragged).
    ///   - final: true on mouse-up. In `.stop` mode the dragged window is fitted
    ///     into the free space only then, so we never fight the user's hand.
    public static func resolve(_ session: DragSession, proposed: Rect, interaction: Interaction,
                               config: EngineConfig, memory: inout DragMemory, final: Bool = false) -> Resolution {
        var frames = session.others
        var active = proposed

        if config.mode == .stop {
            if final { active = fitIntoFreeSpace(active, avoiding: Array(frames.values), session: session, config: config) }
            return Resolution(active: active, frames: frames)
        }

        // 1. Resizing: neighbours that shared the dragged edge follow it, so
        //    shrinking a window expands its neighbour and vice versa.
        var attached: Set<WindowID> = []
        if case .resize(let edges) = interaction {
            for (id, r) in followEdges(session, proposed: proposed, edges: edges, config: config) {
                frames[id] = r
                attached.insert(id)
            }
        }

        // 2. Anything the dragged window now covers (or crowds inside the gap)
        //    gets cut back, or pushed away.
        var pushed: [WindowID] = []
        for id in frames.keys.sorted() where !attached.contains(id) {
            let r = frames[id]!
            guard crowds(active, r, gap: config.gap) else {
                memory.sides[id] = nil
                continue
            }
            let minSize = session.minSize(for: id, config: config)
            let preferred = memory.sides[id] ?? preferredSide(for: r, against: active, interaction: interaction)
            // A push must not shove this window onto one that can't get out of its way.
            let current = frames
            let acceptable: (Rect) -> Bool = { moved in
                current.allSatisfy { oid, o in
                    oid == id || !crowds(moved, o, gap: config.gap)
                        || (!attached.contains(oid)
                            && bestCut(of: o, by: moved, gap: config.gap,
                                       minSize: session.minSize(for: oid, config: config)) != nil)
                }
            }
            if let room = makeRoom(for: r, from: active, preferred: preferred, minSize: minSize,
                                   area: session.area, config: config, acceptable: acceptable) {
                memory.sides[id] = room.0
                frames[id] = room.1
                if room.1.size == r.size { pushed.append(id) }
            }
        }

        // 2b. A window that followed the dragged edge must not slide over one
        //     that didn't (it wasn't lined up with the divider): cut that one back.
        for a in attached.sorted() {
            let mover = frames[a]!
            for id in frames.keys.sorted() where !attached.contains(id) {
                let r = frames[id]!
                guard crowds(mover, r, gap: config.gap) else { continue }
                let minSize = session.minSize(for: id, config: config)
                if let c = bestCut(of: r, by: mover, gap: config.gap, minSize: minSize,
                                   preferred: preferredSide(for: r, against: mover, interaction: interaction)) {
                    frames[id] = c.1
                }
            }
        }

        // 3. A pushed window may now crowd another one: that one gets cut back
        //    (only shrinking, so this can't cascade forever).
        for p in pushed {
            let obstacle = frames[p]!
            for id in frames.keys.sorted() where id != p && !attached.contains(id) {
                let r = frames[id]!
                guard crowds(obstacle, r, gap: config.gap) else { continue }
                let minSize = session.minSize(for: id, config: config)
                if let cut = bestCut(of: r, by: obstacle, gap: config.gap, minSize: minSize) { frames[id] = cut.1 }
            }
        }

        // 4. On drop, if a neighbour couldn't get out of the way (screen edge,
        //    minimum size), trim the dropped window instead so nothing overlaps.
        if final {
            var startTaken = false
            for id in frames.keys.sorted() where crowds(active, frames[id]!, gap: config.gap) {
                if let c = bestCut(of: active, by: frames[id]!, gap: config.gap, minSize: config.minSize) {
                    active = c.1
                } else if interaction == .move, !startTaken {
                    // Dropped squarely on a window that has nowhere to go:
                    // it takes the spot the dragged window came from.
                    let spot = session.start
                    let minSize = session.minSize(for: id, config: config)
                    frames[id] = crowds(active, spot, gap: config.gap)
                        ? (bestCut(of: spot, by: active, gap: config.gap, minSize: minSize)?.1 ?? spot) : spot
                    startTaken = true
                }
            }
        }

        return Resolution(active: active, frames: frames)
    }

    // MARK: Edge following (resize)

    /// New frames for windows that share the dragged edge, like a divider in
    /// a tiling layout. Two groups move with it:
    ///  - opposite windows: on the far side of the edge, touching it. Their
    ///    near edge stays exactly `gap` away, so shrinking a window expands
    ///    its neighbour and vice versa.
    ///  - sibling windows: on the dragged window's own side, lined up with the
    ///    edge and touching one of the opposite windows (the other half of a
    ///    stack). Their edge moves with the dragged one, so an opposite window
    ///    that grows never slides over them.
    /// Both groups are found by chaining from the dragged window, so only the
    /// windows along that divider take part. The divider stops where any of
    /// them would go below its minimum size.
    static func followEdges(_ s: DragSession, proposed: Rect, edges: Edges, config: EngineConfig) -> [WindowID: Rect] {
        var out: [WindowID: Rect] = [:]
        // Each dragged edge on its own; later edges start from earlier results.
        let dividers: [(Axis, Bool)] = [(.x, true), (.x, false), (.y, true), (.y, false)]
        for (axis, high) in dividers {
            let edge: Edges = axis == .x ? (high ? .right : .left) : (high ? .bottom : .top)
            guard edges.contains(edge) else { continue }
            let current = s.others.merging(out) { _, new in new }
            for (id, r) in divider(s, frames: current, proposed: proposed, axis: axis, high: high, config: config) {
                out[id] = r
            }
        }
        return out
    }

    enum Axis { case x, y }

    /// One divider: the dragged window's `high` (right/bottom) or low
    /// (left/top) edge on `axis`.
    static func divider(_ s: DragSession, frames: [WindowID: Rect], proposed: Rect, axis: Axis, high: Bool,
                        config: EngineConfig) -> [WindowID: Rect] {
        let g = config.gap, tol = config.attachTolerance
        func lo(_ r: Rect) -> Double { axis == .x ? r.minX : r.minY }
        func hi(_ r: Rect) -> Double { axis == .x ? r.maxX : r.maxY }
        func len(_ r: Rect) -> Double { axis == .x ? r.width : r.height }
        func minLen(_ id: WindowID) -> Double {
            let m = s.minSize(for: id, config: config)
            return axis == .x ? m.width : m.height
        }
        /// Overlap across the divider (vertical overlap for a vertical divider).
        func across(_ a: Rect, _ b: Rect) -> Bool {
            axis == .x ? min(a.maxY, b.maxY) - max(a.minY, b.minY) > 1
                       : min(a.maxX, b.maxX) - max(a.minX, b.minX) > 1
        }
        /// `far` sits just past `near` on the dragged side of the divider.
        func touches(_ near: Rect, _ far: Rect) -> Bool {
            let d = high ? lo(far) - hi(near) : lo(near) - hi(far)
            return d >= -tol && d <= g + tol && across(near, far)
        }

        // Chain out from the dragged window.
        var same: [WindowID: Rect] = [:], opposite: [WindowID: Rect] = [:]
        var sameRects = [s.start]
        var grew = true
        while grew {
            grew = false
            for (id, b) in frames where opposite[id] == nil && same[id] == nil {
                if sameRects.contains(where: { touches($0, b) }) {
                    opposite[id] = b; grew = true
                } else if opposite.values.contains(where: { touches(b, $0) }) {
                    same[id] = b; sameRects.append(b); grew = true
                }
            }
        }
        guard !opposite.isEmpty else { return [:] }

        // Where the divider can go: every window keeps its minimum size.
        var line = high ? hi(proposed) : lo(proposed)
        for (id, b) in same {
            line = high ? max(line, lo(b) + minLen(id)) : min(line, hi(b) - minLen(id))
        }
        for (id, b) in opposite {
            line = high ? min(line, hi(b) - g - minLen(id)) : max(line, lo(b) + g + minLen(id))
        }

        func with(_ r: Rect, lo newLo: Double, hi newHi: Double) -> Rect {
            axis == .x ? Rect(x: newLo, y: r.minY, width: newHi - newLo, height: r.height)
                       : Rect(x: r.minX, y: newLo, width: r.width, height: newHi - newLo)
        }
        var out: [WindowID: Rect] = [:]
        for (id, b) in same {
            out[id] = high ? with(b, lo: lo(b), hi: line) : with(b, lo: line, hi: hi(b))
        }
        for (id, b) in opposite {
            var r = high ? with(b, lo: line + g, hi: hi(b)) : with(b, lo: lo(b), hi: line - g)
            // Already below its minimum at the start: keep its far edge, stay at the minimum.
            if len(r) < minLen(id) {
                r = high ? with(b, lo: hi(b) - minLen(id), hi: hi(b)) : with(b, lo: lo(b), hi: lo(b) + minLen(id))
            }
            out[id] = r
        }
        return out
    }

    // MARK: Making room (move, and non-attached windows during resize)

    /// True when `b` overlaps `a`, or sits closer to it than `gap`.
    public static func crowds(_ a: Rect, _ b: Rect, gap: Double) -> Bool {
        let e = max(0, gap - 0.5)
        return a.minX - e < b.maxX && b.minX < a.maxX + e && a.minY - e < b.maxY && b.minY < a.maxY + e
    }

    /// The side of `b` facing the dragged window: where it enters from.
    static func preferredSide(for b: Rect, against a: Rect, interaction: Interaction) -> Side? {
        // Penetration depth from each side; the shallowest is where it came in.
        let fromLeft = a.maxX - b.minX, fromRight = b.maxX - a.minX
        let fromTop = a.maxY - b.minY, fromBottom = b.maxY - a.minY
        let options: [(Side, Double)] = [(.left, fromLeft), (.right, fromRight), (.top, fromTop), (.bottom, fromBottom)]
        return options.min { $0.1 < $1.1 }?.0
    }

    /// `b` with one side cut back so it stays `gap` clear of `a`.
    static func cut(_ b: Rect, side: Side, by a: Rect, gap: Double) -> Rect {
        switch side {
        case .left:
            let x = a.maxX + gap
            return Rect(x: x, y: b.minY, width: b.maxX - x, height: b.height)
        case .right:
            return Rect(x: b.minX, y: b.minY, width: (a.minX - gap) - b.minX, height: b.height)
        case .top:
            let y = a.maxY + gap
            return Rect(x: b.minX, y: y, width: b.width, height: b.maxY - y)
        case .bottom:
            return Rect(x: b.minX, y: b.minY, width: b.width, height: (a.minY - gap) - b.minY)
        }
    }

    /// The cut that keeps the most of `b` while respecting its minimum size.
    static func bestCut(of b: Rect, by a: Rect, gap: Double, minSize: Size,
                        preferred: Side? = nil) -> (Side, Rect)? {
        let all: [Side] = [.left, .right, .top, .bottom]
        let valid = all.map { ($0, cut(b, side: $0, by: a, gap: gap)) }
            .filter { $0.1.width >= minSize.width - 0.01 && $0.1.height >= minSize.height - 0.01 }
        if let p = preferred, let hit = valid.first(where: { $0.0 == p }) {
            // Stick with the previous side unless another keeps far more of the window.
            let best = valid.max { $0.1.area < $1.1.area }!
            if hit.1.area >= best.1.area * 0.6 { return hit }
            return best
        }
        return valid.max { $0.1.area < $1.1.area }
    }

    /// `b` translated away from `a` on `side`, kept inside the screen.
    static func push(_ b: Rect, side: Side, from a: Rect, area: Rect, config: EngineConfig) -> Rect {
        let inner = area.insetBy(config.edgePadding)
        var r = b
        switch side {
        case .left: r.origin.x = max(b.minX, a.maxX + config.gap)
        case .right: r.origin.x = min(b.minX, a.minX - config.gap - b.width)
        case .top: r.origin.y = max(b.minY, a.maxY + config.gap)
        case .bottom: r.origin.y = min(b.minY, a.minY - config.gap - b.height)
        }
        // Don't push past the screen edge (but don't pull in a window that already was past it).
        r.origin.x = min(max(r.minX, min(inner.minX, b.minX)), max(inner.maxX, b.maxX) - r.width)
        r.origin.y = min(max(r.minY, min(inner.minY, b.minY)), max(inner.maxY, b.maxY) - r.height)
        return r
    }

    /// Clear `b` out of `a`'s way according to the neighbour mode.
    static func makeRoom(for b: Rect, from a: Rect, preferred: Side?, minSize: Size, area: Rect,
                         config: EngineConfig, acceptable: (Rect) -> Bool = { _ in true }) -> (Side, Rect)? {
        let sides: [Side] = [.left, .right, .top, .bottom]
        func pushOptions() -> [(Side, Rect)] {
            sides.map { ($0, push(b, side: $0, from: a, area: area, config: config)) }
                .filter { !crowds(a, $0.1, gap: config.gap) && acceptable($0.1) }
        }
        func bestPush() -> (Side, Rect)? {
            let opts = pushOptions()
            if let p = preferred, let hit = opts.first(where: { $0.0 == p }) { return hit }
            // Smallest move wins.
            return opts.min { distance($0.1, b) < distance($1.1, b) }
        }
        func pushThenCut() -> (Side, Rect)? {
            // Push as far as the screen allows, then cut the rest.
            let side = preferred ?? .left
            let moved = push(b, side: side, from: a, area: area, config: config)
            guard crowds(a, moved, gap: config.gap) else { return acceptable(moved) ? (side, moved) : nil }
            let c = cut(moved, side: side, by: a, gap: config.gap)
            if c.width >= minSize.width - 0.01 && c.height >= minSize.height - 0.01 && acceptable(c) { return (side, c) }
            return nil
        }

        switch config.mode {
        case .shrink:
            if let c = bestCut(of: b, by: a, gap: config.gap, minSize: minSize, preferred: preferred) { return c }
            return bestPush() ?? pushThenCut()
        case .push:
            if let p = bestPush() { return p }
            if let pc = pushThenCut() { return pc }
            return bestCut(of: b, by: a, gap: config.gap, minSize: minSize, preferred: preferred)
        case .stop:
            return nil
        }
    }

    static func distance(_ a: Rect, _ b: Rect) -> Double {
        abs(a.minX - b.minX) + abs(a.minY - b.minY)
    }

    // MARK: Stop mode

    /// Shrink `a` so it clears every window in `others`, or return it
    /// unchanged when it can't fit without going below the minimum size.
    static func fitIntoFreeSpace(_ a: Rect, avoiding others: [Rect], session: DragSession, config: EngineConfig) -> Rect {
        var r = a
        for b in others.sorted(by: { ($0.minX, $0.minY) < ($1.minX, $1.minY) }) where crowds(b, r, gap: config.gap) {
            guard let c = bestCut(of: r, by: b, gap: config.gap, minSize: config.minSize) else { return a }
            r = c.1
        }
        return r
    }
}

extension Size {
    /// Component-wise maximum.
    static func largest(_ a: Size, _ b: Size) -> Size {
        Size(width: Swift.max(a.width, b.width), height: Swift.max(a.height, b.height))
    }
}

extension DragSession {
    func minSize(for id: WindowID, config: EngineConfig) -> Size {
        minSizes[id].map { Size.largest($0, config.minSize) } ?? config.minSize
    }
}

public enum Swapper {
    /// The window a swap-drag is aimed at: the one under the pointer. When
    /// windows overlap, the smallest one wins (it's the one you can see).
    public static func target(at p: Point, in others: [WindowID: Rect]) -> WindowID? {
        others.filter { $0.value.contains(p) }.min { ($0.value.area, $0.key) < ($1.value.area, $1.key) }?.key
    }

    /// Frames after swapping: the dragged window takes the target's place and
    /// the target takes the place the dragged window started from.
    public static func swap(_ session: DragSession, target: WindowID) -> (active: Rect, target: Rect)? {
        guard let t = session.others[target] else { return nil }
        return (t, session.start)
    }
}
