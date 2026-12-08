/// Soft snapping: when a window is dropped close to a layout slot (a half, a
/// quarter, a third of a stack...) it settles into it; when one of its edges
/// is dropped close to a screen edge or a neighbour, that edge lines up with
/// the right gap. Far from anything, the window stays exactly where dropped.
/// The "Layout snapping" slider scales how close "close" is.

public struct SnapResult: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Settled into a layout slot.
        case slot(layoutID: String, index: Int)
        /// One or more edges aligned with a screen edge or a neighbour.
        case edges
    }
    public var frame: Rect
    public var kind: Kind
}

public enum Snapper {
    /// Layouts whose cells act as snap targets: halves, half + stack,
    /// quarters, half + three-stack.
    public static let snapLayouts: [LayoutPreset] = [
        LayoutLibrary.halves, LayoutLibrary.halfStack, LayoutLibrary.quarters, LayoutLibrary.halfThree,
    ]

    /// 0...1 from the 0...100 setting. Zero turns snapping off.
    static func strength(_ snapStrength: Double) -> Double { min(1, max(0, snapStrength / 100)) }

    /// How far (mean edge distance, points) a window can be from a slot and still snap into it.
    public static func slotThreshold(area: Rect, snapStrength: Double) -> Double {
        let s = strength(snapStrength)
        guard s > 0.02 else { return 0 }
        return min(area.width, area.height) * (0.02 + 0.10 * s)
    }

    /// How far a single edge can be from a target and still be pulled onto it.
    public static func edgeThreshold(snapStrength: Double) -> Double {
        let s = strength(snapStrength)
        guard s > 0.02 else { return 0 }
        return 6 + 26 * s
    }

    /// Every slot rect, deduplicated (the left half appears in several layouts).
    public static func slots(in area: Rect, gap: Double, edge: Double) -> [(layoutID: String, index: Int, frame: Rect)] {
        var out: [(String, Int, Rect)] = []
        for l in snapLayouts {
            for (i, f) in LayoutMath.frames(for: l, in: area, gap: gap, edge: edge).enumerated()
            where !out.contains(where: { $0.2.isClose(to: f, tolerance: 1) }) {
                out.append((l.id, i, f))
            }
        }
        return out.map { (layoutID: $0.0, index: $0.1, frame: $0.2) }
    }

    /// Mean distance between the four edges of two rects.
    static func edgeDistance(_ a: Rect, _ b: Rect) -> Double {
        (abs(a.minX - b.minX) + abs(a.maxX - b.maxX) + abs(a.minY - b.minY) + abs(a.maxY - b.maxY)) / 4
    }

    /// The best snap for a window dropped at `frame`, or nil to leave it.
    ///
    /// - Parameters:
    ///   - neighbours: frames of the other windows on this display.
    ///   - interaction: on resize only the dragged edges snap, so the edge the
    ///     user isn't holding never jumps.
    public static func snap(_ frame: Rect, interaction: Interaction, neighbours: [Rect], area: Rect,
                            gap: Double, edge: Double, snapStrength: Double) -> SnapResult? {
        let slotT = slotThreshold(area: area, snapStrength: snapStrength)
        guard slotT > 0 else { return nil }

        if interaction == .move {
            let best = slots(in: area, gap: gap, edge: edge)
                .map { ($0, edgeDistance(frame, $0.frame)) }
                .filter { $0.1 <= slotT }
                .min { $0.1 < $1.1 }
            if let slot = best?.0 {
                return SnapResult(frame: slot.frame, kind: .slot(layoutID: slot.layoutID, index: slot.index))
            }
        }

        let snapped = snapEdges(frame, interaction: interaction, neighbours: neighbours, area: area,
                                gap: gap, edge: edge, threshold: edgeThreshold(snapStrength: snapStrength))
        guard !snapped.isClose(to: frame, tolerance: 0.5) else { return nil }
        return SnapResult(frame: snapped, kind: .edges)
    }

    /// Pull individual edges onto nearby screen edges and neighbour edges.
    static func snapEdges(_ f: Rect, interaction: Interaction, neighbours: [Rect], area: Rect,
                          gap: Double, edge: Double, threshold: Double) -> Rect {
        let inner = area.insetBy(edge)
        // Neighbours that are beside the window (overlap on the other axis)
        // give gap targets; any neighbour gives alignment targets.
        func vOverlap(_ b: Rect) -> Bool { min(f.maxY, b.maxY) - max(f.minY, b.minY) > 0 }
        func hOverlap(_ b: Rect) -> Bool { min(f.maxX, b.maxX) - max(f.minX, b.minX) > 0 }

        var leftT = [inner.minX], rightT = [inner.maxX], topT = [inner.minY], bottomT = [inner.maxY]
        for b in neighbours {
            if vOverlap(b) { leftT.append(b.maxX + gap); rightT.append(b.minX - gap) }
            if hOverlap(b) { topT.append(b.maxY + gap); bottomT.append(b.minY - gap) }
            leftT.append(b.minX); rightT.append(b.maxX); topT.append(b.minY); bottomT.append(b.maxY)
        }

        func nearest(_ v: Double, _ targets: [Double]) -> Double? {
            let hit = targets.map { ($0, abs($0 - v)) }.filter { $0.1 <= threshold }.min { $0.1 < $1.1 }
            return hit?.0
        }

        var r = f
        switch interaction {
        case .move:
            // Translate only: whichever edge is closer to a target wins.
            let dx = [nearest(f.minX, leftT).map { $0 - f.minX }, nearest(f.maxX, rightT).map { $0 - f.maxX }]
                .compactMap { $0 }.min { abs($0) < abs($1) } ?? 0
            let dy = [nearest(f.minY, topT).map { $0 - f.minY }, nearest(f.maxY, bottomT).map { $0 - f.maxY }]
                .compactMap { $0 }.min { abs($0) < abs($1) } ?? 0
            r.origin.x += dx; r.origin.y += dy
        case .resize(let edges):
            var l = f.minX, t = f.minY, rr = f.maxX, b = f.maxY
            if edges.contains(.left), let v = nearest(l, leftT) { l = v }
            if edges.contains(.right), let v = nearest(rr, rightT) { rr = v }
            if edges.contains(.top), let v = nearest(t, topT) { t = v }
            if edges.contains(.bottom), let v = nearest(b, bottomT) { b = v }
            if rr - l > 50 && b - t > 50 { r = Rect(x: l, y: t, width: rr - l, height: b - t) }
        }
        return r
    }
}
