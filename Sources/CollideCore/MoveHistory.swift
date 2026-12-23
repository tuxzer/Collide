/// Where windows were before each drag, layout or new window, for undo.
public struct MoveHistory: Equatable, Sendable {
    /// Only the windows that step moved, where they were before it.
    private var steps: [[WindowID: Rect]] = []
    private let limit = 30
    private let tolerance = 3.0

    public init() {}

    /// Remember a step. Windows that ended up where they started are left
    /// out, and a step that moved nothing is ignored.
    public mutating func record(before: [WindowID: Rect], after: [WindowID: Rect]) {
        let moved = before.filter { id, was in after[id].map { !$0.isClose(to: was, tolerance: tolerance) } ?? false }
        guard !moved.isEmpty else { return }
        steps.append(moved)
        if steps.count > limit { steps.removeFirst() }
    }

    /// Take back the latest step, given the windows on screen now. Returns
    /// where to send them. Steps on another workspace are kept for later.
    public mutating func undo(current: [WindowID: Rect]) -> [WindowID: Rect]? {
        for i in steps.indices.reversed() {
            let here = steps[i].filter { current[$0.key] != nil }
            if here.isEmpty { continue }
            steps.remove(at: i)
            let back = here.filter { !$0.value.isClose(to: current[$0.key]!, tolerance: tolerance) }
            if !back.isEmpty { return back }
        }
        return nil
    }

    /// The window is gone.
    public mutating func forget(_ id: WindowID) {
        steps = steps.map { $0.filter { $0.key != id } }.filter { !$0.isEmpty }
    }
}
