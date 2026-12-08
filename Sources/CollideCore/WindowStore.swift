/// The authoritative, platform-free list of tracked windows.
///
/// The macOS tracker turns Accessibility notifications into `WindowEvent`s and
/// feeds them here. The store de-duplicates noise (AX often reports the same
/// frame several times) and returns a `WindowChange` only when something real
/// happened. The collision engine (step 2) will subscribe to those changes.

public enum WindowEvent: Equatable, Sendable {
    case appeared(WindowSnapshot)
    case disappeared(WindowID)
    case frameChanged(WindowID, Rect)
    case titleChanged(WindowID, String)
    case minimizedChanged(WindowID, Bool)
    case fullscreenChanged(WindowID, Bool)
    case kindChanged(WindowID, WindowKind)
    case appTerminated(pid: Int32)
    case focused(WindowID)
}

public enum WindowChange: Equatable, Sendable {
    case opened(WindowSnapshot)
    case closed(WindowSnapshot)
    /// `old` and `new` let the engine tell a move from a resize, and which edge moved.
    case moved(id: WindowID, old: Rect, new: Rect)
    case updated(WindowSnapshot)
    case focused(WindowID)

    public var isResize: Bool {
        if case let .moved(_, old, new) = self {
            return abs(old.width - new.width) > 0.5 || abs(old.height - new.height) > 0.5
        }
        return false
    }
}

public struct WindowStore: Sendable {
    public private(set) var windows: [WindowID: WindowSnapshot] = [:]
    /// Most recently focused first.
    public private(set) var focusOrder: [WindowID] = []

    public init() {}

    public subscript(id: WindowID) -> WindowSnapshot? { windows[id] }

    public var managed: [WindowSnapshot] {
        windows.values.filter(\.participatesInLayout).sorted { $0.id < $1.id }
    }
    public var ghosts: [WindowSnapshot] {
        windows.values.filter { $0.kind.isGhost }.sorted { $0.id < $1.id }
    }
    public var focusedID: WindowID? { focusOrder.first }

    /// Apply one event. Returns the resulting changes (empty if it was noise).
    @discardableResult
    public mutating func apply(_ event: WindowEvent) -> [WindowChange] {
        switch event {
        case .appeared(let snap):
            if let existing = windows[snap.id] {
                // Re-discovery of a known window (resync): report what actually differs.
                var changes: [WindowChange] = []
                var merged = snap
                if existing.frame.isClose(to: snap.frame) {
                    merged.frame = existing.frame
                } else {
                    changes.append(.moved(id: snap.id, old: existing.frame, new: snap.frame))
                }
                windows[snap.id] = merged
                var withOldFrame = merged
                withOldFrame.frame = existing.frame
                if withOldFrame != existing { changes.append(.updated(merged)) }
                return changes
            }
            windows[snap.id] = snap
            return [.opened(snap)]

        case .disappeared(let id):
            guard let snap = windows.removeValue(forKey: id) else { return [] }
            focusOrder.removeAll { $0 == id }
            return [.closed(snap)]

        case let .frameChanged(id, frame):
            guard var snap = windows[id], !snap.frame.isClose(to: frame) else { return [] }
            let old = snap.frame
            snap.frame = frame
            windows[id] = snap
            return [.moved(id: id, old: old, new: frame)]

        case let .titleChanged(id, title):
            return update(id) { $0.title = title }
        case let .minimizedChanged(id, v):
            return update(id) { $0.isMinimized = v }
        case let .fullscreenChanged(id, v):
            return update(id) { $0.isFullscreen = v }
        case let .kindChanged(id, kind):
            return update(id) { $0.kind = kind }

        case .appTerminated(let pid):
            let gone = windows.values.filter { $0.pid == pid }.sorted { $0.id < $1.id }
            for w in gone { windows[w.id] = nil }
            focusOrder.removeAll { id in gone.contains { $0.id == id } }
            return gone.map { .closed($0) }

        case .focused(let id):
            guard windows[id] != nil, focusOrder.first != id else { return [] }
            focusOrder.removeAll { $0 == id }
            focusOrder.insert(id, at: 0)
            return [.focused(id)]
        }
    }

    private mutating func update(_ id: WindowID, _ body: (inout WindowSnapshot) -> Void) -> [WindowChange] {
        guard var snap = windows[id] else { return [] }
        let before = snap
        body(&snap)
        guard snap != before else { return [] }
        windows[id] = snap
        return [.updated(snap)]
    }
}

extension WindowStore {
    /// Pairs of managed windows whose frames overlap. A quick health check now;
    /// the collision engine's job is to keep this empty.
    public func overlappingPairs() -> [(WindowID, WindowID)] {
        let m = managed
        var out: [(WindowID, WindowID)] = []
        for i in m.indices {
            for j in m.indices where j > i && m[i].frame.intersects(m[j].frame) {
                out.append((m[i].id, m[j].id))
            }
        }
        return out
    }
}
