/// Pure editing operations behind the layout editor: split a slot, remove a
/// slot (its neighbours grow into the space), drag an edge, make a slot the
/// main one. Everything stays in unit space and never produces overlaps.

public enum LayoutAxis: Sendable, Equatable {
    /// A vertical edge, moved left and right (an x position).
    case vertical
    /// A horizontal edge, moved up and down (a y position).
    case horizontal
}

/// An edge you can drag in the editor: every cell edge at `position` on
/// `axis` moves together. `span` is where to draw the handle.
public struct LayoutEdge: Equatable, Hashable, Sendable {
    public var axis: LayoutAxis
    public var position: Double
    public var spanStart: Double
    public var spanEnd: Double
}

public enum LayoutEditing {
    static let eps = 0.002
    /// Smallest slot, as a fraction of the screen.
    public static let minSize = 0.08
    /// Fractions an edge snaps to while dragging.
    public static let snapPoints: [Double] = [0.25, 1.0 / 3, 0.5, 2.0 / 3, 0.75]

    static func same(_ a: Double, _ b: Double) -> Bool { abs(a - b) < eps }
    static func round(_ v: Double) -> Double { (v * 10_000).rounded() / 10_000 }

    // MARK: Split

    /// Splits slot `index` into two equal slots. `.vertical` puts them side
    /// by side, `.horizontal` stacks them. The new slot comes right after.
    public static func split(_ cells: [UnitRect], at index: Int, axis: LayoutAxis) -> [UnitRect] {
        guard cells.indices.contains(index) else { return cells }
        let c = cells[index]
        var a = c, b = c
        switch axis {
        case .vertical:
            guard c.width / 2 >= minSize - eps else { return cells }
            a.width = round(c.width / 2); b.x = round(c.x + a.width); b.width = round(c.maxX - b.x)
        case .horizontal:
            guard c.height / 2 >= minSize - eps else { return cells }
            a.height = round(c.height / 2); b.y = round(c.y + a.height); b.height = round(c.maxY - b.y)
        }
        var out = cells
        out[index] = a
        out.insert(b, at: index + 1)
        return out
    }

    // MARK: Remove

    /// Removes slot `index`; the neighbours on one side grow to fill its
    /// space. A slot with no neighbours that line up exactly just goes away,
    /// leaving empty space (fine for floating layouts). Never removes the
    /// last slot.
    public static func remove(_ cells: [UnitRect], at index: Int) -> [UnitRect] {
        guard cells.count > 1, cells.indices.contains(index) else { return cells }
        let gone = cells[index]
        var rest = cells
        rest.remove(at: index)

        // Try each side: neighbours touching that side, within its span, that cover it exactly.
        typealias Side = (touches: (UnitRect) -> Bool, start: (UnitRect) -> Double, end: (UnitRect) -> Double,
                          lo: Double, hi: Double, grow: (inout UnitRect) -> Void)
        let sides: [Side] = [
            // Neighbours on the right grow left.
            ({ same($0.x, gone.maxX) }, { $0.y }, { $0.maxY }, gone.y, gone.maxY,
             { $0.width = round($0.maxX - gone.x); $0.x = gone.x }),
            // On the left grow right.
            ({ same($0.maxX, gone.x) }, { $0.y }, { $0.maxY }, gone.y, gone.maxY,
             { $0.width = round(gone.maxX - $0.x) }),
            // Below grow up.
            ({ same($0.y, gone.maxY) }, { $0.x }, { $0.maxX }, gone.x, gone.maxX,
             { $0.height = round($0.maxY - gone.y); $0.y = gone.y }),
            // Above grow down.
            ({ same($0.maxY, gone.y) }, { $0.x }, { $0.maxX }, gone.x, gone.maxX,
             { $0.height = round(gone.maxY - $0.y) }),
        ]
        for side in sides {
            let touching = rest.indices.filter { side.touches(rest[$0]) &&
                side.end(rest[$0]) > side.lo + eps && side.start(rest[$0]) < side.hi - eps }
            guard !touching.isEmpty,
                  touching.allSatisfy({ side.start(rest[$0]) >= side.lo - eps && side.end(rest[$0]) <= side.hi + eps })
            else { continue }
            // Must cover the whole side with no holes.
            let spans = touching.map { (side.start(rest[$0]), side.end(rest[$0])) }.sorted { $0.0 < $1.0 }
            var reach = side.lo
            var covered = true
            for (s, e) in spans {
                if s > reach + eps { covered = false; break }
                reach = max(reach, e)
            }
            guard covered, reach >= side.hi - eps else { continue }
            for i in touching { side.grow(&rest[i]) }
            return rest
        }
        return rest
    }

    // MARK: Main slot

    /// Moves slot `index` to slot 0, where the focused window goes.
    public static func makeMain(_ cells: [UnitRect], at index: Int) -> [UnitRect] {
        guard cells.indices.contains(index), index != 0 else { return cells }
        var out = cells
        out.insert(out.remove(at: index), at: 0)
        return out
    }

    // MARK: Edges

    /// Every edge you can drag: cell edges that aren't on the screen border,
    /// grouped by position (cells sharing an edge move together).
    public static func edges(_ cells: [UnitRect]) -> [LayoutEdge] {
        var out: [LayoutEdge] = []
        func add(_ axis: LayoutAxis, _ pos: Double, _ s: Double, _ e: Double) {
            guard pos > eps, pos < 1 - eps else { return }
            if let i = out.firstIndex(where: { $0.axis == axis && same($0.position, pos)
                && $0.spanStart <= e + eps && s <= $0.spanEnd + eps }) {
                out[i].spanStart = min(out[i].spanStart, s); out[i].spanEnd = max(out[i].spanEnd, e)
            } else {
                out.append(LayoutEdge(axis: axis, position: pos, spanStart: s, spanEnd: e))
            }
        }
        for c in cells {
            add(.vertical, c.x, c.y, c.maxY); add(.vertical, c.maxX, c.y, c.maxY)
            add(.horizontal, c.y, c.x, c.maxX); add(.horizontal, c.maxY, c.x, c.maxX)
        }
        // Spans can join up after the first pass (A–B, then C bridges them).
        var merged: [LayoutEdge] = []
        for e in out.sorted(by: { ($0.position, $0.spanStart) < ($1.position, $1.spanStart) }) {
            if let i = merged.firstIndex(where: { $0.axis == e.axis && same($0.position, e.position)
                && $0.spanStart <= e.spanEnd + eps && e.spanStart <= $0.spanEnd + eps }) {
                merged[i].spanStart = min(merged[i].spanStart, e.spanStart)
                merged[i].spanEnd = max(merged[i].spanEnd, e.spanEnd)
            } else {
                merged.append(e)
            }
        }
        return merged
    }

    /// Moves `edge` towards `target` as far as it can go without a slot
    /// getting too small, leaving the screen, or overlapping another slot.
    /// Snaps to halves, thirds and quarters when close.
    public static func move(_ cells: [UnitRect], edge: LayoutEdge, to target: Double, snap: Bool = true) -> [UnitRect] {
        var t = min(max(target, 0), 1)
        if snap, let p = snapPoints.first(where: { abs($0 - t) < 0.015 }) { t = p }
        if let moved = moved(cells, edge: edge, to: t) { return moved }
        // Find the furthest valid position between where it is and where you asked.
        var lo = edge.position, hi = t
        for _ in 0..<24 {
            let mid = (lo + hi) / 2
            if moved(cells, edge: edge, to: mid) != nil { lo = mid } else { hi = mid }
        }
        return moved(cells, edge: edge, to: round(lo)) ?? cells
    }

    private static func moved(_ cells: [UnitRect], edge: LayoutEdge, to p: Double) -> [UnitRect]? {
        let p = round(p)
        let inSpan: (Double, Double) -> Bool = { s, e in s < edge.spanEnd - eps && e > edge.spanStart + eps }
        var out = cells
        var touched = Set<Int>()
        for i in out.indices {
            var c = out[i]
            switch edge.axis {
            case .vertical:
                guard inSpan(c.y, c.maxY) else { continue }
                if same(c.x, edge.position) { c.width = round(c.maxX - p); c.x = p; touched.insert(i) }
                else if same(c.maxX, edge.position) { c.width = round(p - c.x); touched.insert(i) }
            case .horizontal:
                guard inSpan(c.x, c.maxX) else { continue }
                if same(c.y, edge.position) { c.height = round(c.maxY - p); c.y = p; touched.insert(i) }
                else if same(c.maxY, edge.position) { c.height = round(p - c.y); touched.insert(i) }
            }
            out[i] = c
        }
        guard !touched.isEmpty else { return nil }
        for i in touched {
            let c = out[i]
            if c.width < minSize - eps || c.height < minSize - eps { return nil }
            if c.x < -eps || c.y < -eps || c.maxX > 1 + eps || c.maxY > 1 + eps { return nil }
        }
        return overlaps(out) ? nil : out
    }

    /// The layout's cells moved to where real windows sit, so a layout you
    /// resized by dragging windows shows (and keeps) those sizes. `frames`
    /// holds the window in each slot, in slot order. Every inner edge goes to
    /// the average of the window edges along it; edges that would break the
    /// layout (overlaps, tiny slots) stay where the layout has them.
    public static func measured(_ cells: [UnitRect], frames: [Rect], in area: Rect,
                                gap: Double, edge pad: Double) -> [UnitRect] {
        let inner = area.insetBy(pad)
        guard inner.width > 0, inner.height > 0, frames.count >= cells.count else { return cells }
        var out = cells
        for e in edges(cells) {
            var samples: [Double] = []
            for (i, c) in cells.enumerated() {
                let f = frames[i]
                switch e.axis {
                case .vertical:
                    guard c.y < e.spanEnd - eps, c.maxY > e.spanStart + eps else { continue }
                    if same(c.x, e.position) { samples.append((f.minX - gap / 2 - inner.minX) / inner.width) }
                    if same(c.maxX, e.position) { samples.append((f.maxX + gap / 2 - inner.minX) / inner.width) }
                case .horizontal:
                    guard c.x < e.spanEnd - eps, c.maxX > e.spanStart + eps else { continue }
                    if same(c.y, e.position) { samples.append((f.minY - gap / 2 - inner.minY) / inner.height) }
                    if same(c.maxY, e.position) { samples.append((f.maxY + gap / 2 - inner.minY) / inner.height) }
                }
            }
            guard !samples.isEmpty else { continue }
            let p = round(samples.reduce(0, +) / Double(samples.count))
            if let m = moved(out, edge: e, to: p) { out = m }
        }
        return out
    }

    /// Where `edge` (found in `before`) ended up in `after`.
    public static func position(of edge: LayoutEdge, before: [UnitRect], after: [UnitRect]) -> Double {
        for i in before.indices where after.indices.contains(i) {
            let b = before[i], a = after[i]
            switch edge.axis {
            case .vertical:
                guard b.y < edge.spanEnd - eps, b.maxY > edge.spanStart + eps else { continue }
                if same(b.x, edge.position) { return a.x }
                if same(b.maxX, edge.position) { return a.maxX }
            case .horizontal:
                guard b.x < edge.spanEnd - eps, b.maxX > edge.spanStart + eps else { continue }
                if same(b.y, edge.position) { return a.y }
                if same(b.maxY, edge.position) { return a.maxY }
            }
        }
        return edge.position
    }

    /// True if any two slots overlap (touching edges is fine).
    public static func overlaps(_ cells: [UnitRect]) -> Bool {
        for i in cells.indices {
            for j in cells.indices where j > i {
                let a = cells[i], b = cells[j]
                if min(a.maxX, b.maxX) - max(a.x, b.x) > eps && min(a.maxY, b.maxY) - max(a.y, b.y) > eps { return true }
            }
        }
        return false
    }
}
