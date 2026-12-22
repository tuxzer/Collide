import AppKit
import SwiftUI
import CollideCore

/// `Collide --snapshot <dir>` renders the settings tabs and the popup to PNGs
/// and exits. Used by CI so the UI can be reviewed without a Mac.
@MainActor
enum Snapshots {
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count else { return false }
        let dir = URL(fileURLWithPath: args[i + 1])
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let store = SettingsStore()
        let ui = SettingsUIState()
        let updater = Updater(store: store)
        let actions = AppActions(applyLayout: { _ in }, captureCurrentLayout: { nil }, runningApps: {
            [(bundleID: "com.apple.Safari", name: "Safari"), (bundleID: "com.apple.dt.Xcode", name: "Xcode"),
             (bundleID: "us.zoom.xos", name: "Zoom")]
        })
        for tab in SettingsTab.allCases {
            ui.tab = tab
            let view = SettingsView(actions: actions).environmentObject(store).environmentObject(ui).environmentObject(updater)
            render(view, size: NSSize(width: 1040, height: 692), to: dir.appendingPathComponent("settings-\(tab.rawValue).png"))
        }
        let model = PopupModel(windowCount: 5, screenName: "Studio Display",
                               windows: [PopupWindow(id: 1, app: "Xcode", title: "Collide — PopupView.swift"),
                                         PopupWindow(id: 2, app: "Safari", title: "Apple Developer"),
                                         PopupWindow(id: 3, app: "Notes", title: "Ideas"),
                                         PopupWindow(id: 4, app: "Ghostty", title: "~/collide"),
                                         PopupWindow(id: 5, app: "Safari", title: "GitHub")],
                               layouts: LayoutSuggester.suggestions(for: 5, from: store.settings.allLayouts),
                               currentLayoutID: nil, slotOrders: [:],
                               isSuggestion: true, accessibilityGranted: true)
        let popup = PopupView(model: model, apply: { _, _ in true }, openLayouts: {}, openSettings: {}, grantAccess: {}, quit: {})
            .background(Color(hex: 0xD8D3C4))
        render(popup, size: nil, to: dir.appendingPathComponent("popup.png"))

        // One window: the single-window layouts are suggested.
        let single = PopupModel(windowCount: 1, screenName: "Studio Display",
                                windows: [PopupWindow(id: 1, app: "Safari", title: "Apple Developer")],
                                layouts: LayoutSuggester.suggestions(for: 1, from: store.settings.allLayouts),
                                currentLayoutID: nil, slotOrders: [:], isSuggestion: true, accessibilityGranted: true)
        let singlePopup = PopupView(model: single, apply: { _, _ in true }, openLayouts: {}, openSettings: {}, grantAccess: {}, quit: {},
                                    updateVersion: "9.9.9")
            .background(Color(hex: 0xD8D3C4))
        render(singlePopup, size: nil, to: dir.appendingPathComponent("popup-single-window.png"))

        let draft = LayoutDraft(preset: LayoutLibrary.codeDocs, isNew: false)
        let editor = LayoutEditorView(draft: draft, templates: store.settings.allLayouts, captureCurrent: { nil },
                                      save: { _ in }, delete: {}, cancel: {})
        render(editor, size: nil, to: dir.appendingPathComponent("layout-editor.png"))

        let icon = NSImage(size: NSSize(width: 72, height: 64))
        icon.lockFocus()
        MenuBarIcon.image.draw(in: NSRect(x: 0, y: 0, width: 72, height: 64))
        icon.unlockFocus()
        if let tiff = icon.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: dir.appendingPathComponent("menubar-icon.png"))
        }
        return true
    }

    private static func render<V: View>(_ view: V, size: NSSize?, to url: URL) {
        let host = NSHostingView(rootView: view)
        let s = size ?? host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: s), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: s)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) { try? png.write(to: url) }
        Log.info("snapshot \(url.lastPathComponent)")
    }
}
