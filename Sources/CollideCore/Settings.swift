/// Everything the settings window edits. Codable so the app can persist it as
/// one JSON blob; every field has a default so old saves keep loading.

public enum NeighbourMode: String, Codable, CaseIterable, Sendable {
    case shrink, push, stop
}

public enum DragModifier: String, Codable, CaseIterable, Sendable {
    case option, control, command
    public var symbol: String {
        switch self { case .option: "⌥"; case .control: "⌃"; case .command: "⌘" }
    }
    public var name: String {
        switch self { case .option: "Option"; case .control: "Control"; case .command: "Command" }
    }
}

/// Per-app rule from Settings › Windows & exclusions.
public enum AppRule: String, Codable, CaseIterable, Sendable {
    /// Windows take part in collisions and layouts.
    case collide
    /// Windows float above and are never moved.
    case float
    /// Collide leaves the app alone entirely.
    case ignore
}

public struct AppRuleEntry: Equatable, Codable, Sendable, Identifiable {
    public var bundleID: String
    public var name: String
    public var rule: AppRule
    public var id: String { bundleID }
    public init(bundleID: String, name: String, rule: AppRule) {
        self.bundleID = bundleID; self.name = name; self.rule = rule
    }
}

public struct CollideSettings: Equatable, Codable, Sendable {
    // General
    public var gap: Double = 12
    public var edgePadding: Double = 8
    /// 0 = loose, 100 = near tiling.
    public var snapStrength: Double = 55
    public var neighbourMode: NeighbourMode = .shrink
    public var collisionsEnabled = true
    /// Fit newly opened windows in among the others.
    public var makeRoomForNewWindows = true
    public var launchAtLogin = false
    public var suggestLayouts = true
    public var smoothAnimations = true
    public var updateAutomatically = true

    // Layouts
    public var customLayouts: [LayoutPreset] = LayoutLibrary.starterCustom
    public var selectedLayoutID = LayoutLibrary.halfStack.id
    /// Layouts the user turned off for menu bar suggestions.
    public var hiddenFromSuggestions: Set<String> = []

    // Windows & exclusions
    public var floatPopups = true
    /// Windows smaller than this (width; height scales with it) float.
    public var floatBelowSize: Double = 360
    public var appRules: [AppRuleEntry] = CollideSettings.defaultAppRules

    // Shortcuts
    public var dragModifier: DragModifier = .option

    public init() {}

    public static let defaultAppRules: [AppRuleEntry] = [
        AppRuleEntry(bundleID: "com.apple.systempreferences", name: "System Settings", rule: .float),
        AppRuleEntry(bundleID: "com.apple.calculator", name: "Calculator", rule: .float),
    ]

    public var allLayouts: [LayoutPreset] { LayoutLibrary.builtIn + customLayouts }

    public func layout(id: String) -> LayoutPreset? { allLayouts.first { $0.id == id } }

    public var snapLabel: String {
        snapStrength < 30 ? "Loose" : snapStrength < 70 ? "Balanced" : "Firm"
    }

    public func rule(for bundleID: String) -> AppRule? {
        appRules.first { $0.bundleID == bundleID }?.rule
    }

    public mutating func setRule(_ rule: AppRule, bundleID: String, name: String) {
        if let i = appRules.firstIndex(where: { $0.bundleID == bundleID }) {
            appRules[i].rule = rule
        } else {
            appRules.append(AppRuleEntry(bundleID: bundleID, name: name, rule: rule))
        }
    }

    /// The ghost classifier rules these settings imply.
    public var ghostRules: GhostRules {
        var ghost: Set<String> = []
        var manage: Set<String> = []
        for e in appRules {
            switch e.rule {
            case .collide: manage.insert(e.bundleID)
            case .float, .ignore: ghost.insert(e.bundleID)
            }
        }
        // Keep the 360×220 proportions of the original threshold.
        let size = Size(width: floatBelowSize, height: (floatBelowSize * 220 / 360).rounded())
        return GhostRules(minManagedSize: size, alwaysGhostBundleIDs: ghost, alwaysManageBundleIDs: manage)
    }

    // Decode field by field so a missing key falls back to its default.
    private enum CodingKeys: String, CodingKey {
        case gap, edgePadding, snapStrength, neighbourMode, collisionsEnabled, makeRoomForNewWindows, launchAtLogin, suggestLayouts,
             smoothAnimations, customLayouts, selectedLayoutID, hiddenFromSuggestions, floatPopups,
             floatBelowSize, appRules, dragModifier, updateAutomatically
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CollideSettings()
        gap = (try? c.decode(Double.self, forKey: .gap)) ?? d.gap
        edgePadding = (try? c.decode(Double.self, forKey: .edgePadding)) ?? d.edgePadding
        snapStrength = (try? c.decode(Double.self, forKey: .snapStrength)) ?? d.snapStrength
        neighbourMode = (try? c.decode(NeighbourMode.self, forKey: .neighbourMode)) ?? d.neighbourMode
        collisionsEnabled = (try? c.decode(Bool.self, forKey: .collisionsEnabled)) ?? d.collisionsEnabled
        makeRoomForNewWindows = (try? c.decode(Bool.self, forKey: .makeRoomForNewWindows)) ?? d.makeRoomForNewWindows
        launchAtLogin = (try? c.decode(Bool.self, forKey: .launchAtLogin)) ?? d.launchAtLogin
        suggestLayouts = (try? c.decode(Bool.self, forKey: .suggestLayouts)) ?? d.suggestLayouts
        smoothAnimations = (try? c.decode(Bool.self, forKey: .smoothAnimations)) ?? d.smoothAnimations
        updateAutomatically = (try? c.decode(Bool.self, forKey: .updateAutomatically)) ?? d.updateAutomatically
        customLayouts = (try? c.decode([LayoutPreset].self, forKey: .customLayouts)) ?? d.customLayouts
        selectedLayoutID = (try? c.decode(String.self, forKey: .selectedLayoutID)) ?? d.selectedLayoutID
        hiddenFromSuggestions = (try? c.decode(Set<String>.self, forKey: .hiddenFromSuggestions)) ?? d.hiddenFromSuggestions
        floatPopups = (try? c.decode(Bool.self, forKey: .floatPopups)) ?? d.floatPopups
        floatBelowSize = (try? c.decode(Double.self, forKey: .floatBelowSize)) ?? d.floatBelowSize
        appRules = (try? c.decode([AppRuleEntry].self, forKey: .appRules)) ?? d.appRules
        dragModifier = (try? c.decode(DragModifier.self, forKey: .dragModifier)) ?? d.dragModifier
    }
}
