import AppKit
import Combine
import CollideCore
import ServiceManagement

/// Owns the persisted `CollideSettings` and applies the parts that already
/// have an effect (launch at login, per-app rules, float size). Values the
/// collision engine will use (gap, snapping, neighbour mode, drag modifier)
/// are stored now and read by the engine when it lands.
@MainActor
final class SettingsStore: ObservableObject {
    private static let key = "CollideSettings.v1"

    @Published var settings: CollideSettings {
        didSet {
            guard settings != oldValue else { return }
            save()
            apply(old: oldValue)
        }
    }

    /// Called after every change, e.g. to re-run window classification.
    var onChange: ((CollideSettings, CollideSettings) -> Void)?

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let s = try? JSONDecoder().decode(CollideSettings.self, from: data) {
            settings = s
        } else {
            settings = CollideSettings()
        }
        // Reflect the real login item state (the user may change it in System Settings).
        let enabled = SMAppService.mainApp.status == .enabled
        if settings.launchAtLogin != enabled { settings.launchAtLogin = enabled }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }

    private func apply(old: CollideSettings) {
        if settings.launchAtLogin != old.launchAtLogin { setLaunchAtLogin(settings.launchAtLogin) }
        onChange?(settings, old)
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            Log.info("launch at login: \(error.localizedDescription)")
        }
    }

    // MARK: Layout helpers

    var selectedLayout: LayoutPreset {
        settings.layout(id: settings.selectedLayoutID) ?? LayoutLibrary.halfStack
    }

    func addCustomLayout(cells: [UnitRect]) {
        var n = settings.customLayouts.count + 1
        while settings.customLayouts.contains(where: { $0.name == "Custom \(n)" }) { n += 1 }
        let preset = LayoutPreset(id: "custom-\(UUID().uuidString.prefix(8))", name: "Custom \(n)",
                                  cells: cells, isCustom: true)
        settings.customLayouts.append(preset)
        settings.selectedLayoutID = preset.id
    }

    func deleteCustomLayout(id: String) {
        settings.customLayouts.removeAll { $0.id == id }
        settings.hiddenFromSuggestions.remove(id)
        if settings.selectedLayoutID == id { settings.selectedLayoutID = LayoutLibrary.halfStack.id }
    }
}
