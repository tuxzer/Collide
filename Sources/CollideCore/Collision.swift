/// The collision engine: given the window being dragged and where everything
/// was when the drag started, work out where every window should be so nothing
/// overlaps and neighbours keep the configured gap.
///
/// It is a function of (drag-start frames, current dragged frame), not an
/// incremental simulation: neighbours are always worked out from where they
/// were when the drag began, so dragging back restores them exactly and small
/// jitter can't add up to drift. `DragMemory` only breaks ties, so neighbours
/// don't flicker between two equally good places.
///
/// This file decides what each window would like (stay put, follow the
/// dragged edge, take the spot the dragged window left); `Separator` finds the
/// closest arrangement where nothing overlaps.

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

public struct EngineConfig: Equatable, Sendable {
    public var gap: Double
    public var edgePadding: Double
    public var mode: NeighbourMode
    /// Smallest size Collide will shrink a window to.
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
    /// Windows an earlier drag squeezed, and the frame they had before that.
    /// They grow back towards it when the dragged window makes room.
    public var restFrames: [WindowID: Rect]
    /// Windows that ignore being moved or resized.
    public var fixed: Set<WindowID>

    public init(activeID: WindowID, start: Rect, others: [WindowID: Rect], area: Rect,
                minSizes: [WindowID: Size] = [:], restFrames: [WindowID: Rect] = [:],
                fixed: Set<WindowID> = []) {
        self.activeID = activeID; self.start = start; self.others = others
        self.area = area; self.minSizes = minSizes; self.restFrames = restFrames; self.fixed = fixed
    }
}

/// The arrangement chosen on the previous tick. It wins ties, so a neighbour
/// doesn't flicker between two sides while the dragged window crosses it.
public struct DragMemory: Equatable, Sendable {
    var ids: [WindowID] = []
    var relations: [Relation] = []
    /// Windows that were sent to the spot the dragged window came from.
    var relocated: Set<WindowID> = []
    public init() {}
}

public struct Resolution: Equatable, Sendable {
    /// Where the dragged window should end up. During a live drag this is
    /// only advice (the hand wins); on drop it is applied.
    public var active: Rect
    /// New frames for every neighbour (drag-start frame if unaffected).
    public var frames: [WindowID: Rect]

    /// Only the neighbours whose frame differs from `baseline`.
    public func changes(from baseline: [WindowID: Rect], tolerance: Double = 0.5) -> [WindowID: Rect] {
        frames.filter { id, r in baseline[id].map { !$0.isClose(to: r, tolerance: tolerance) } ?? true }
    }

    /// True when no two windows overlap.
    public var isClear: Bool { !CollisionEngine.anyOverlap([active] + frames.values) }
}

public enum CollisionEngine {
    /// Resolve one tick of a drag.
    ///
    /// - Parameters:
    ///   - proposed: where the dragged window is now.
    ///   - interaction: move or resize (with the edges being dragged).
    ///   - final: true on mouse-up. Windows that already overlapped each other
    ///     before the drag are only separated then.
    ///   - keepAtLeast: share of its width and height every window keeps if
    ///     at all possible (0...1), on top of its minimum size.
    public static func resolve(_ session: DragSession, proposed: Rect, interaction: Interaction,
                               config: EngineConfig, memory: inout DragMemory, final: Bool = false,
                               keepAtLeast: Double = 0) -> Resolution {
        if config.mode == .stop && !final { return Resolution(active: proposed, frames: session.others) }
        let ids = session.others.keys.sorted()
        guard !ids.isEmpty else { return Resolution(active: proposed, frames: [:]) }

        // What each window would like: stay, or follow the dragged edge.
        var wants = session.others
        if config.mode != .stop, case .resize(let edges) = interaction {
            wants.merge(followEdges(session, proposed: proposed, edges: edges, config: config)) { _, new in new }
        }

        func attempt(relocating moved: Set<WindowID>) -> Separator.Outcome {
            let s = separator(session, ids: ids, wants: wants, relocated: moved, proposed: proposed,
                              interaction: interaction, config: config, final: final, keepAtLeast: keepAtLeast)
            let seed = memory.ids == ids && memory.relocated == moved ? [memory.relations] : []
            return s.solve(seeds: seed)
        }

        // Either neighbours make room where they are, or the ones the dragged
        // window landed on trade places with it. Whichever disturbs them less.
        var bestSet: Set<WindowID> = []
        var best = attempt(relocating: [])
        func bonus(_ set: Set<WindowID>) -> Double { memory.ids == ids && memory.relocated == set ? 0.05 : 0 }
        if best.cost > 0.001 {
            for set in relocations(session, proposed: proposed, interaction: interaction, config: config, memory: memory) {
                let o = attempt(relocating: set)
                if o.cost - bonus(set) < best.cost - bonus(bestSet) - 1e-6 { best = o; bestSet = set }
            }
        }
        memory.ids = ids
        memory.relations = best.relations
        memory.relocated = bestSet

        var frames: [WindowID: Rect] = [:]
        for (i, id) in ids.enumerated() { frames[id] = best.frames[i + 1] }
        // "Stop at edge" with no free space anywhere near: go back.
        if config.mode == .stop, frames.values.contains(where: { $0.intersects(best.frames[0]) }) {
            return Resolution(active: session.start, frames: session.others)
        }
        return Resolution(active: best.frames[0], frames: frames)
    }

    /// Make room for a window that has just opened: it and the windows it
    /// landed on share the space, each keeping about half its size if that's possible.
    public static func makeRoom(for id: WindowID, at frame: Rect, session: DragSession,
                                config: EngineConfig) -> Resolution {
        var last = Resolution(active: frame, frames: session.others)
        for share in [0.48, 0.3, 0] {
            var memory = DragMemory()
            last = resolve(session, proposed: frame, interaction: .move, config: config, memory: &memory,
                           final: true, keepAtLeast: share)
            if last.isClear { break }
        }
        return last
    }

    // MARK: Setting up the solver

    private static func separator(_ s: DragSession, ids: [WindowID], wants: [WindowID: Rect],
                                  relocated: Set<WindowID>, proposed: Rect, interaction: Interaction,
                                  config: EngineConfig, final: Bool, keepAtLeast: Double) -> Separator {
        let inner = s.area.insetBy(config.edgePadding)
        /// The usable area, stretched for a window that already sticks out of it.
        func bounds(_ r: Rect) -> Rect {
            let x0 = min(inner.minX, r.minX), x1 = max(inner.maxX, r.maxX)
            let y0 = min(inner.minY, r.minY), y1 = max(inner.maxY, r.maxY)
            return Rect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        }
        /// Minimum size, never more than what the window has now.
        func floor(_ id: WindowID, _ now: Rect) -> Size {
            let m = s.minSize(for: id, config: config)
            return Size(width: min(now.width, max(m.width, now.width * keepAtLeast)),
                        height: min(now.height, max(m.height, now.height * keepAtLeast)))
        }

        var isMove = false
        if case .move = interaction { isMove = true }
        var bodies = [Body(current: proposed, want: proposed, minSize: floor(s.activeID, proposed),
                           bounds: bounds(proposed), keepsSize: isMove)]
        let spots = relocatedFrames(s, relocated)
        for id in ids {
            let now = s.others[id]!
            let want = spots[id] ?? wants[id]!
            let pinned = config.mode == .stop || s.fixed.contains(id)
            bodies.append(Body(current: now, want: pinned ? now : want, minSize: floor(id, now),
                               bounds: bounds(spots[id] == nil ? now : want), isFixed: pinned,
                               keepsSize: config.mode == .push,
                               growTo: spots[id] == nil && isMove ? s.restFrames[id] : nil))
        }

        let n = bodies.count
        var rules = [PairRule](repeating: PairRule(natural: .free, naturalGap: 0, mayOverlap: true, freeCost: 0), count: n * n)
        for i in 0..<n { for j in (i + 1)..<max(n, i + 1) {
            if i == 0 {
                rules[j] = PairRule(natural: Relation.natural(proposed, bodies[j].want).relation,
                                    naturalGap: config.gap, mayOverlap: false, freeCost: 4 * Separator.givenUp)
                continue
            }
            let a = ids[i - 1], b = ids[j - 1]
            let moved = relocated.contains(a) || relocated.contains(b)
            let (rel, sep) = moved ? Relation.natural(bodies[i].want, bodies[j].want)
                                   : Relation.natural(bodies[i].current, bodies[j].current)
            let overlapped = !moved && sep < -0.5
            let stuck = bodies[i].isFixed && bodies[j].isFixed
            rules[i * n + j] = PairRule(natural: rel,
                                        naturalGap: moved || overlapped ? config.gap : min(config.gap, max(0, sep)),
                                        mayOverlap: stuck || (overlapped && !final), freeCost: Separator.givenUp)
        } }
        return Separator(bodies: bodies, gap: config.gap, rules: rules)
    }

    // MARK: Trading places

    /// Groups of windows worth sending to the spot the dragged window came
    /// from: each one it covers, and all of them together (a whole stack).
    private static func relocations(_ s: DragSession, proposed: Rect, interaction: Interaction,
                                    config: EngineConfig, memory: DragMemory) -> [Set<WindowID>] {
        // Coming from another display, there is no spot here to trade.
        guard case .move = interaction, config.mode != .stop, s.area.contains(s.start.center) else { return [] }
        let covered = s.others.filter { id, r in
            !s.fixed.contains(id) && (proposed.intersection(r)?.area ?? 0) >= 0.25 * min(r.area, proposed.area)
                // Windows already under the dragged one have no spot to trade.
                && (s.start.intersection(r)?.area ?? 0) < 0.25 * min(r.area, s.start.area)
        }.keys.sorted()
        var sets = covered.map { Set([$0]) }
        if covered.count > 1 { sets.append(Set(covered)) }
        let previous = memory.relocated
        if !previous.isEmpty, !sets.contains(previous), previous.allSatisfy({ s.others[$0] != nil }) { sets.append(previous) }
        return sets
    }

    /// Fit the group into the drag-start frame, keeping its internal arrangement.
    private static func relocatedFrames(_ s: DragSession, _ ids: Set<WindowID>) -> [WindowID: Rect] {
        let rects = ids.compactMap { s.others[$0] }
        guard let x0 = rects.map(\.minX).min(), let x1 = rects.map(\.maxX).max(),
              let y0 = rects.map(\.minY).min(), let y1 = rects.map(\.maxY).max(), x1 > x0, y1 > y0 else { return [:] }
        let sx = s.start.width / (x1 - x0), sy = s.start.height / (y1 - y0)
        var out: [WindowID: Rect] = [:]
        for id in ids {
            guard let r = s.others[id] else { continue }
            out[id] = Rect(x: s.start.minX + (r.minX - x0) * sx, y: s.start.minY + (r.minY - y0) * sy,
                           width: r.width * sx, height: r.height * sy)
        }
        return out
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

    // MARK: Checks

    /// True when `b` overlaps `a`, or sits closer to it than `gap`.
    public static func crowds(_ a: Rect, _ b: Rect, gap: Double) -> Bool {
        let e = max(0, gap - 0.5)
        return a.minX - e < b.maxX && b.minX < a.maxX + e && a.minY - e < b.maxY && b.minY < a.maxY + e
    }

    /// True when any two of these overlap by more than `tolerance` points both ways.
    public static func anyOverlap(_ rects: [Rect], tolerance: Double = 0.5) -> Bool {
        for i in rects.indices { for j in rects.indices where i < j {
            if let o = rects[i].intersection(rects[j]), o.width > tolerance, o.height > tolerance { return true }
        } }
        return false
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
