/// Window identity and the snapshot the rest of Collide works with.

/// The CoreGraphics window number. Stable for a window's lifetime and unique
/// across apps, unlike AXUIElement references which can't be hashed reliably.
public typealias WindowID = UInt32

/// How Collide treats a window.
public enum WindowKind: Equatable, Hashable, Codable, Sendable {
    /// Takes part in collisions and layouts.
    case managed
    /// Popups, dialogs, small settings panels, etc. Never collides, never moved.
    case ghost(GhostReason)

    public var isManaged: Bool { self == .managed }
    public var isGhost: Bool { !isManaged }
}

public enum GhostReason: String, Equatable, Hashable, Codable, Sendable {
    case notAWindow          // role isn't AXWindow
    case nonStandardSubrole  // dialog, floating panel, system dialog, sheet...
    case modal               // AXModal == true
    case fixedSize           // can't be resized (most settings / about windows)
    case tooSmall            // under the size threshold
    case userRule            // forced by a per-app rule
}

/// Everything Collide knows about one tracked window at a point in time.
public struct WindowSnapshot: Equatable, Hashable, Sendable, CustomStringConvertible {
    public var id: WindowID
    public var pid: Int32
    public var bundleID: String?
    public var appName: String
    public var title: String
    public var frame: Rect
    public var kind: WindowKind
    public var isMinimized: Bool
    public var isFullscreen: Bool

    public init(id: WindowID, pid: Int32, bundleID: String?, appName: String, title: String,
                frame: Rect, kind: WindowKind, isMinimized: Bool = false, isFullscreen: Bool = false) {
        self.id = id; self.pid = pid; self.bundleID = bundleID; self.appName = appName
        self.title = title; self.frame = frame; self.kind = kind
        self.isMinimized = isMinimized; self.isFullscreen = isFullscreen
    }

    /// True when the window should take part in collisions right now.
    public var participatesInLayout: Bool { kind.isManaged && !isMinimized && !isFullscreen }

    public var description: String {
        let k: String
        switch kind {
        case .managed: k = "managed"
        case .ghost(let r): k = "ghost:\(r.rawValue)"
        }
        return "#\(id) \(appName) \"\(title)\" \(frame) [\(k)\(isMinimized ? ",min" : "")\(isFullscreen ? ",fs" : "")]"
    }
}
