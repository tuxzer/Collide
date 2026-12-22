/// Which windows the user can actually see.
public enum Visibility {
    /// True when `frame` is (almost) completely hidden behind `front`.
    /// Checks a grid of points, which is plenty for window-sized rectangles.
    public static func isCovered(_ frame: Rect, by front: [Rect], threshold: Double = 0.95) -> Bool {
        guard !frame.isEmpty, !front.isEmpty else { return false }
        let n = 14
        var hidden = 0
        for i in 0..<n { for j in 0..<n {
            let p = Point(x: frame.minX + frame.width * (Double(i) + 0.5) / Double(n),
                          y: frame.minY + frame.height * (Double(j) + 0.5) / Double(n))
            if front.contains(where: { $0.contains(p) }) { hidden += 1 }
        } }
        return Double(hidden) >= threshold * Double(n * n)
    }

    /// The windows a drag should care about. `windows` is front to back.
    ///
    /// Windows buried behind windows other than the active one are left where
    /// they are: pulling every forgotten background window to the front of
    /// the layout would be chaos. One hidden only by the active window counts,
    /// because it shows as soon as the active one moves.
    public static func participants(_ windows: [(id: WindowID, frame: Rect)], active: WindowID) -> [WindowID: Rect] {
        var out: [WindowID: Rect] = [:]
        var front: [Rect] = []
        for w in windows where w.id != active {
            if !isCovered(w.frame, by: front) { out[w.id] = w.frame }
            front.append(w.frame)
        }
        return out
    }
}
