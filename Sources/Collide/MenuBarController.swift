import AppKit
import CollideCore

/// The status bar item. For now it's a live view of what Collide sees; the
/// layout presets and suggestions (step 3) will be added to this menu.
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let item: NSStatusItem
    private let tracker: WindowTracker

    init(tracker: WindowTracker) {
        self.tracker = tracker
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        if let button = item.button {
            let image = NSImage(systemSymbolName: "rectangle.on.rectangle", accessibilityDescription: "Collide")
            image?.isTemplate = true
            button.image = image
        }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        tracker.onChange = { [weak self] _ in self?.refresh() }
    }

    func refresh() {
        item.button?.appearsDisabled = !AccessibilityPermission.isGranted
    }

    // Rebuilt every time it opens, so it's always current and costs nothing while closed.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        guard AccessibilityPermission.isGranted else {
            menu.addItem(disabled("Collide needs Accessibility access"))
            menu.addItem(action("Grant Accessibility Access…", #selector(openPermissionSettings)))
            menu.addItem(.separator())
            menu.addItem(action("Quit Collide", #selector(quit), key: "q"))
            return
        }

        let store = tracker.store
        let managed = store.managed
        let ghosts = store.ghosts
        let others = store.windows.values.filter { $0.kind.isManaged && !$0.participatesInLayout }
        let overlaps = store.overlappingPairs()

        menu.addItem(disabled("\(managed.count) managed · \(ghosts.count) ghost · \(others.count) hidden/fullscreen"))
        menu.addItem(disabled(overlaps.isEmpty ? "No overlapping windows" : "\(overlaps.count) overlapping pair\(overlaps.count == 1 ? "" : "s")"))
        menu.addItem(.separator())

        menu.addItem(submenu("Managed Windows", managed.map { "\($0.appName) — \(short($0.title))   \($0.frame)" }))
        menu.addItem(submenu("Ghost Windows", ghosts.map { w -> String in
            if case .ghost(let r) = w.kind { return "\(w.appName) — \(short(w.title))   (\(r.rawValue))" }
            return w.appName
        }))
        menu.addItem(.separator())

        let verbose = action("Log Window Events to Console", #selector(toggleVerbose))
        verbose.state = Log.verbose ? .on : .off
        menu.addItem(verbose)
        menu.addItem(action("Resync Windows", #selector(resync), key: "r"))
        menu.addItem(.separator())
        menu.addItem(action("Quit Collide", #selector(quit), key: "q"))
    }

    // MARK: Actions

    @objc private func openPermissionSettings() {
        AccessibilityPermission.request()
        AccessibilityPermission.openSettings()
    }
    @objc private func toggleVerbose() { Log.verbose.toggle() }
    @objc private func resync() { tracker.resync() }
    @objc private func quit() { NSApp.terminate(nil) }

    // MARK: Helpers

    private func disabled(_ title: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    private func action(_ title: String, _ selector: Selector, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        i.target = self
        return i
    }

    private func submenu(_ title: String, _ rows: [String]) -> NSMenuItem {
        let parent = NSMenuItem(title: "\(title) (\(rows.count))", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        if rows.isEmpty { sub.addItem(disabled("None")) }
        for r in rows { sub.addItem(disabled(r)) }
        parent.submenu = sub
        return parent
    }

    private func short(_ s: String) -> String {
        if s.isEmpty { return "Untitled" }
        return s.count > 40 ? String(s.prefix(39)) + "…" : s
    }
}
