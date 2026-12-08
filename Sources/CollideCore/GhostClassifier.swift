/// Decides which windows are "ghosts": popups, dialogs and small settings
/// windows that float above everything and never collide.
///
/// Pure logic: the app layer reads the raw Accessibility attributes into
/// `WindowTraits` and asks the classifier. That keeps the rules unit-testable.

public struct WindowTraits: Equatable, Sendable {
    public var role: String?          // kAXRoleAttribute, e.g. "AXWindow"
    public var subrole: String?       // kAXSubroleAttribute, e.g. "AXStandardWindow", "AXDialog"
    public var size: Size
    public var isResizable: Bool      // kAXSizeAttribute is settable
    public var isModal: Bool          // kAXModalAttribute
    public var hasFullScreenButton: Bool
    public var hasMinimizeButton: Bool
    public var bundleID: String?

    public init(role: String?, subrole: String?, size: Size, isResizable: Bool, isModal: Bool = false,
                hasFullScreenButton: Bool = true, hasMinimizeButton: Bool = true, bundleID: String? = nil) {
        self.role = role; self.subrole = subrole; self.size = size; self.isResizable = isResizable
        self.isModal = isModal; self.hasFullScreenButton = hasFullScreenButton
        self.hasMinimizeButton = hasMinimizeButton; self.bundleID = bundleID
    }
}

public struct GhostRules: Equatable, Codable, Sendable {
    /// Windows smaller than this in both dimensions are ghosts. Catches tiny
    /// utility windows that still report as standard + resizable.
    public var minManagedSize: Size
    /// Apps whose windows are always ghosts (e.g. "com.apple.systempreferences").
    public var alwaysGhostBundleIDs: Set<String>
    /// Apps whose standard windows are always managed, even if fixed-size or small.
    public var alwaysManageBundleIDs: Set<String>

    public init(minManagedSize: Size = Size(width: 360, height: 220),
                alwaysGhostBundleIDs: Set<String> = GhostRules.defaultGhostApps,
                alwaysManageBundleIDs: Set<String> = []) {
        self.minManagedSize = minManagedSize
        self.alwaysGhostBundleIDs = alwaysGhostBundleIDs
        self.alwaysManageBundleIDs = alwaysManageBundleIDs
    }

    public static let defaultGhostApps: Set<String> = [
        "com.apple.systempreferences",   // System Settings
        "com.apple.calculator",
        "com.apple.ActivityMonitor.dialog",
        "com.apple.Stickies",
        "com.apple.ScreenSharing.picker",
    ]
}

public struct GhostClassifier: Sendable {
    public var rules: GhostRules
    public init(rules: GhostRules = GhostRules()) { self.rules = rules }

    public func classify(_ t: WindowTraits) -> WindowKind {
        guard t.role == "AXWindow" else { return .ghost(.notAWindow) }
        // Dialogs, sheets, floating panels, system dialogs, unknown subroles.
        guard t.subrole == "AXStandardWindow" else { return .ghost(.nonStandardSubrole) }
        if t.isModal { return .ghost(.modal) }

        if let b = t.bundleID {
            if rules.alwaysGhostBundleIDs.contains(b) { return .ghost(.userRule) }
            if rules.alwaysManageBundleIDs.contains(b) { return .managed }
        }

        // Fixed-size standard windows are almost always About / settings /
        // pickers. A real document window lets you resize it.
        if !t.isResizable { return .ghost(.fixedSize) }
        // A standard window with neither fullscreen nor minimise buttons is a
        // utility panel in disguise.
        if !t.hasFullScreenButton && !t.hasMinimizeButton { return .ghost(.fixedSize) }

        if t.size.width < rules.minManagedSize.width && t.size.height < rules.minManagedSize.height {
            return .ghost(.tooSmall)
        }
        return .managed
    }
}
