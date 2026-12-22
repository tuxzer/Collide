/// Geometry primitives shared by the tracker and the (upcoming) collision engine.
///
/// Coordinates use the same space as the macOS Accessibility API: global
/// screen points, origin at the top-left of the primary display, y grows down.
/// Keeping one coordinate space everywhere avoids flip bugs between AppKit
/// (bottom-left origin) and AX (top-left origin). Convert only at the edges.

public struct Point: Equatable, Hashable, Codable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
    public static let zero = Point(x: 0, y: 0)
}

public struct Size: Equatable, Hashable, Codable, Sendable {
    public var width: Double
    public var height: Double
    public init(width: Double, height: Double) { self.width = width; self.height = height }
    public static let zero = Size(width: 0, height: 0)
    public var area: Double { max(0, width) * max(0, height) }
}

public struct Rect: Equatable, Hashable, Codable, Sendable, CustomStringConvertible {
    public var origin: Point
    public var size: Size

    public init(origin: Point, size: Size) { self.origin = origin; self.size = size }
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.init(origin: Point(x: x, y: y), size: Size(width: width, height: height))
    }

    public static let zero = Rect(x: 0, y: 0, width: 0, height: 0)

    public var minX: Double { origin.x }
    public var minY: Double { origin.y }
    public var maxX: Double { origin.x + size.width }
    public var maxY: Double { origin.y + size.height }
    public var width: Double { size.width }
    public var height: Double { size.height }
    public var midX: Double { origin.x + size.width / 2 }
    public var midY: Double { origin.y + size.height / 2 }
    public var center: Point { Point(x: midX, y: midY) }
    public var area: Double { size.area }
    public var isEmpty: Bool { size.width <= 0 || size.height <= 0 }

    /// Overlap of two rects, or nil when they only touch or are apart.
    public func intersection(_ other: Rect) -> Rect? {
        let x0 = max(minX, other.minX), x1 = min(maxX, other.maxX)
        let y0 = max(minY, other.minY), y1 = min(maxY, other.maxY)
        guard x1 > x0, y1 > y0 else { return nil }
        return Rect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    public func intersects(_ other: Rect) -> Bool { intersection(other) != nil }

    public func contains(_ p: Point) -> Bool {
        p.x >= minX && p.x < maxX && p.y >= minY && p.y < maxY
    }

    /// Share of this rect's area (0...1) that lies on `screens`. Screens never
    /// overlap, so the pieces simply add up.
    public func visibleFraction(on screens: [Rect]) -> Double {
        guard area > 0 else { return 0 }
        let shown = screens.reduce(0.0) { $0 + (intersection($1)?.area ?? 0) }
        return min(1, shown / area)
    }

    /// True for a window that has been pushed almost entirely off every
    /// display. AeroSpace hides the windows of inactive workspaces this way:
    /// it parks them in a screen corner with a sliver left showing. Such
    /// windows belong to another workspace and must never be laid out,
    /// pushed or pulled back.
    public func isParkedOffscreen(screens: [Rect], minVisibleFraction: Double = 0.25) -> Bool {
        !isEmpty && !screens.isEmpty && visibleFraction(on: screens) < minVisibleFraction
    }

    /// Grow (positive) or shrink (negative) on every side.
    public func insetBy(_ d: Double) -> Rect {
        Rect(x: minX + d, y: minY + d, width: width - 2 * d, height: height - 2 * d)
    }

    /// Moved (never resized) so it sits inside `area`, or at its top-left
    /// corner when it's too big for that.
    public func shifted(into area: Rect) -> Rect {
        Rect(x: max(area.minX, min(minX, area.maxX - width)), y: max(area.minY, min(minY, area.maxY - height)),
             width: width, height: height)
    }

    /// Approximate equality, for ignoring sub-pixel noise from AX reports.
    public func isClose(to other: Rect, tolerance: Double = 0.5) -> Bool {
        abs(minX - other.minX) <= tolerance && abs(minY - other.minY) <= tolerance
            && abs(width - other.width) <= tolerance && abs(height - other.height) <= tolerance
    }

    public var description: String {
        func f(_ v: Double) -> String { String(Int(v.rounded())) }
        return "(\(f(minX)),\(f(minY)) \(f(width))x\(f(height)))"
    }
}
