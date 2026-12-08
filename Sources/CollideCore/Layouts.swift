/// Layout presets: named arrangements of windows as fractions of a screen.
///
/// Pure data + maths so the settings previews, the menu bar suggestions and
/// the code that moves real windows all agree on the same shapes.

/// A rectangle in unit space: (0,0) is the top-left of the usable screen
/// area, (1,1) the bottom-right.
public struct UnitRect: Equatable, Hashable, Codable, Sendable {
    public var x: Double, y: Double, width: Double, height: Double
    public init(_ x: Double, _ y: Double, _ width: Double, _ height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
}

public struct LayoutPreset: Identifiable, Equatable, Hashable, Codable, Sendable {
    public var id: String
    public var name: String
    /// Slot 0 is the "main" slot: the focused window goes there.
    public var cells: [UnitRect]
    public var isCustom: Bool

    public init(id: String, name: String, cells: [UnitRect], isCustom: Bool = false) {
        self.id = id; self.name = name; self.cells = cells; self.isCustom = isCustom
    }

    public var windowCount: Int { cells.count }

    /// "Preset · 3 windows" / "Custom · 2 windows"
    public var kindLabel: String {
        "\(isCustom ? "Custom" : "Preset") · \(windowCount) window\(windowCount == 1 ? "" : "s")"
    }
}

public enum LayoutLibrary {
    public static let halves = LayoutPreset(id: "halves", name: "Halves",
        cells: [UnitRect(0, 0, 0.5, 1), UnitRect(0.5, 0, 0.5, 1)])
    public static let halfStack = LayoutPreset(id: "halfstack", name: "Half + stack",
        cells: [UnitRect(0, 0, 0.5, 1), UnitRect(0.5, 0, 0.5, 0.5), UnitRect(0.5, 0.5, 0.5, 0.5)])
    public static let quarters = LayoutPreset(id: "quarters", name: "Quarters",
        cells: [UnitRect(0, 0, 0.5, 0.5), UnitRect(0.5, 0, 0.5, 0.5), UnitRect(0, 0.5, 0.5, 0.5), UnitRect(0.5, 0.5, 0.5, 0.5)])
    public static let halfThree = LayoutPreset(id: "half3", name: "Half + three",
        cells: [UnitRect(0, 0, 0.5, 1), UnitRect(0.5, 0, 0.5, 1.0 / 3),
                UnitRect(0.5, 1.0 / 3, 0.5, 1.0 / 3), UnitRect(0.5, 2.0 / 3, 0.5, 1.0 / 3)])
    public static let wideRow = LayoutPreset(id: "wide", name: "Wide + row",
        cells: [UnitRect(0, 0, 1, 0.62), UnitRect(0, 0.62, 1.0 / 3, 0.38),
                UnitRect(1.0 / 3, 0.62, 1.0 / 3, 0.38), UnitRect(2.0 / 3, 0.62, 1.0 / 3, 0.38)])

    // Starter custom layouts (from the settings mockup); the user can delete them.
    public static let focusSide = LayoutPreset(id: "focus", name: "Focus + side",
        cells: [UnitRect(0, 0, 0.66, 1), UnitRect(0.66, 0, 0.34, 1)], isCustom: true)
    public static let centreStage = LayoutPreset(id: "stage", name: "Centre stage",
        cells: [UnitRect(0.22, 0, 0.56, 1), UnitRect(0, 0, 0.22, 1), UnitRect(0.78, 0, 0.22, 1)], isCustom: true)
    public static let codeDocs = LayoutPreset(id: "code", name: "Code + docs",
        cells: [UnitRect(0, 0, 0.6, 1), UnitRect(0.6, 0, 0.4, 0.6), UnitRect(0.6, 0.6, 0.4, 0.4)], isCustom: true)

    public static let builtIn: [LayoutPreset] = [halves, halfStack, quarters, halfThree, wideRow]
    public static let starterCustom: [LayoutPreset] = [focusSide, centreStage, codeDocs]
}

public enum LayoutMath {
    /// Real frames for a preset inside `area` (the screen's visible frame, AX
    /// coordinates). `edge` pads the screen edges, `gap` separates windows.
    /// Neighbouring cells end up exactly `gap` apart; outer cells sit `edge`
    /// from the screen edge.
    public static func frames(for preset: LayoutPreset, in area: Rect, gap: Double, edge: Double) -> [Rect] {
        frames(for: preset.cells, in: area, gap: gap, edge: edge)
    }

    public static func frames(for cells: [UnitRect], in area: Rect, gap: Double, edge: Double) -> [Rect] {
        let inner = area.insetBy(edge)
        let eps = 0.001
        return cells.map { c in
            var l = inner.minX + c.x * inner.width
            var t = inner.minY + c.y * inner.height
            var r = inner.minX + c.maxX * inner.width
            var b = inner.minY + c.maxY * inner.height
            if c.x > eps { l += gap / 2 }
            if c.y > eps { t += gap / 2 }
            if c.maxX < 1 - eps { r -= gap / 2 }
            if c.maxY < 1 - eps { b -= gap / 2 }
            return Rect(x: l, y: t, width: max(0, r - l), height: max(0, b - t))
        }
    }
}

public enum LayoutSuggester {
    /// Which layouts to offer for `windowCount` windows, best first.
    ///
    /// Exact fits come first (with a preferred favourite per count), then the
    /// largest layouts that still fit (extra windows are left where they are).
    public static func suggestions(for windowCount: Int, from layouts: [LayoutPreset],
                                   excluding hidden: Set<String> = []) -> [LayoutPreset] {
        let pool = layouts.filter { !hidden.contains($0.id) && $0.windowCount >= 2 }
        guard windowCount >= 2, !pool.isEmpty else { return [] }

        let favourite: [Int: String] = [2: "halves", 3: "halfstack", 4: "half3"]
        var exact = pool.filter { $0.windowCount == windowCount }
        if let fav = favourite[windowCount], let i = exact.firstIndex(where: { $0.id == fav }) {
            exact.insert(exact.remove(at: i), at: 0)
        }
        if !exact.isEmpty { return exact }

        let best = pool.filter { $0.windowCount < windowCount }.map(\.windowCount).max()
        guard let n = best else { return [] }
        return pool.filter { $0.windowCount == n }
    }
}

/// Which window sits in which layout slot.
public enum SlotMatching {
    /// If the windows already sit in a layout's slots (each slot holds the
    /// centre of exactly one window), returns window indices in slot order,
    /// followed by the windows that aren't in any slot. Returns nil when the
    /// windows aren't arranged in this layout yet.
    ///
    /// Lets the popup show the arrangement you have, so swapping two windows
    /// only moves those two.
    public static func currentOrder(windows: [Rect], slots: [Rect]) -> [Int]? {
        guard !slots.isEmpty, windows.count >= slots.count else { return nil }
        var used = Set<Int>()
        var order: [Int] = []
        for slot in slots {
            let inside = windows.indices.filter { !used.contains($0) && slot.contains(windows[$0].center) }
            guard inside.count == 1, let w = inside.first else { return nil }
            // Must roughly fill the slot, not just be a small window inside it.
            guard let overlap = windows[w].intersection(slot), overlap.area >= 0.6 * slot.area else { return nil }
            used.insert(w)
            order.append(w)
        }
        return order + windows.indices.filter { !used.contains($0) }
    }

    /// Swaps two positions in an order (slot or "not placed" positions alike).
    public static func swapped(_ order: [Int], _ a: Int, _ b: Int) -> [Int] {
        guard order.indices.contains(a), order.indices.contains(b), a != b else { return order }
        var o = order
        o.swapAt(a, b)
        return o
    }
}
