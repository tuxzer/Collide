import AppKit
import Combine
import CollideCore
import ServiceManagement

/// Owns the persisted `CollideSettings`. Launch at login, per-app rules and
/// the float size are applied here; the drag controller reads gap, edge
/// padding, snapping, neighbour mode and drag modifier live on every drag.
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

    /// A fresh custom layout (not saved yet) for the editor.
    func newDraft(cells: [UnitRect] = LayoutLibrary.halves.cells, name: String? = nil) -> LayoutDraft {
        var n = settings.customLayouts.count + 1
        while settings.customLayouts.contains(where: { $0.name == "Custom \(n)" }) { n += 1 }
        let preset = LayoutPreset(id: "custom-\(UUID().uuidString.prefix(8))", name: name ?? "Custom \(n)",
                                  cells: cells, isCustom: true)
        return LayoutDraft(preset: preset, isNew: true)
    }

    /// Adds a custom layout, or replaces the one with the same id.
    func saveCustomLayout(_ preset: LayoutPreset) {
        var p = preset
        p.isCustom = true
        if let i = settings.customLayouts.firstIndex(where: { $0.id == p.id }) {
            settings.customLayouts[i] = p
        } else {
            settings.customLayouts.append(p)
        }
        settings.selectedLayoutID = p.id
    }

    func renameCustomLayout(id: String, to name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, let i = settings.customLayouts.firstIndex(where: { $0.id == id }) else { return }
        settings.customLayouts[i].name = n
    }

    func deleteCustomLayout(id: String) {
        settings.customLayouts.removeAll { $0.id == id }
        settings.hiddenFromSuggestions.remove(id)
        if settings.selectedLayoutID == id { settings.selectedLayoutID = LayoutLibrary.halfStack.id }
    }
}
