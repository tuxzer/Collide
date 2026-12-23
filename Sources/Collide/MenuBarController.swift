import AppKit
import SwiftUI
import CollideCore

/// The status bar item. Left click opens the suggestions popup; right click
/// (or Control-click) opens the diagnostics menu from step 1.
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let item: NSStatusItem
    private let tracker: WindowTracker
    private let store: SettingsStore
    private let updater: Updater
    private let drags: DragController
    private let diagnostics = NSMenu()
    private let panel = PopupPanel()
    private var monitors: [Any] = []
    private let popupKeys = PopupKeys()

    var openSettings: ((SettingsTab?) -> Void)?

    init(tracker: WindowTracker, store: SettingsStore, updater: Updater, drags: DragController) {
        self.tracker = tracker
        self.store = store
        self.updater = updater
        self.drags = drags
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        if let button = item.button {
            button.image = MenuBarIcon.image
            button.toolTip = "Collide"
            button.target = self
            button.action = #selector(clicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        diagnostics.delegate = self
        tracker.onChange = { [weak self] _ in self?.refresh() }
        NotificationCenter.default.addObserver(self, selector: #selector(panelResigned),
                                               name: NSWindow.didResignKeyNotification, object: panel)
    }

    /// Runs on every window change (many per second while dragging), so it
    /// only touches the button when the state actually flips.
    func refresh() {
        let disabled = !store.settings.collisionsEnabled || !AccessibilityPermission.isGranted
        if item.button?.appearsDisabled != disabled { item.button?.appearsDisabled = disabled }
    }

    @objc private func clicked(_ sender: NSStatusBarButton) {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true {
            closePopup()
            item.menu = diagnostics
            sender.performClick(nil)
            item.menu = nil
        } else {
            togglePopup()
        }
    }

    // MARK: Popup

    var isPopupOpen: Bool { panel.isVisible }

    func togglePopup() { isPopupOpen ? closePopup() : showPopup() }

    func showPopup() {
        guard let button = item.button, let buttonWindow = button.window else { return }
        let model = makeModel()
        let view = PopupView(
            model: model,
            keys: popupKeys,
            apply: { [weak self] l, order in (self?.apply(l, order: order) ?? 0) > 0 },
            openLayouts: { [weak self] in self?.closePopup(); self?.openSettings?(.layouts) },
            openSettings: { [weak self] in self?.closePopup(); self?.openSettings?(nil) },
            grantAccess: { [weak self] in self?.closePopup(); AccessibilityPermission.request(); PrivacyPane.accessibility.open() },
            quit: { NSApp.terminate(nil) },
            updateVersion: updater.available.map { "\($0.version)" },
            installUpdate: { [weak self] in self?.installUpdate() })
        let host = NSHostingView(rootView: view)
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        panel.contentView = host

        // Card's top-right sits under the status item (the view pads 30 px sideways for the shadow).
        let anchor = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = buttonWindow.screen ?? NSScreen.main
        var x = anchor.maxX + 30 - size.width + 20
        if let vf = screen?.visibleFrame { x = min(max(x, vf.minX), vf.maxX - size.width + 30) }
        let y = anchor.minY - 2 - size.height
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
        panel.makeKey()
        installMonitors()
    }

    /// Collide restarts when this works; if it doesn't, Settings says why.
    private func installUpdate() {
        closePopup()
        Task {
            await updater.install()
            openSettings?(.general)
        }
    }

    func closePopup() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
    }

    @objc private func panelResigned() { closePopup() }

    private func installMonitors() {
        guard monitors.isEmpty else { return }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.closePopup() }
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.keyDown], handler: { [weak self] e in
            MainActor.assumeIsolated {
                guard let self, self.panel.isKeyWindow else { return e }
                if e.keyCode == 53 { self.closePopup(); return nil } // Escape
                if e.keyCode == 48 { // Tab: next layout, Shift-Tab: previous
                    self.popupKeys.cycle.send(e.modifierFlags.contains(.shift) ? -1 : 1)
                    return nil
                }
                if e.modifierFlags.contains(.command) {
                    switch e.charactersIgnoringModifiers {
                    case ",": self.closePopup(); self.openSettings?(nil); return nil
                    case "q": NSApp.terminate(nil); return nil
                    default: break
                    }
                }
                return e
            }
        }) { monitors.append(m) }
    }

    private func makeModel() -> PopupModel {
        let s = store.settings
        let ctx = AccessibilityPermission.isGranted ? LayoutApplier.context(tracker: tracker) : nil
        let count = ctx?.windows.count ?? 0
        var layouts = s.suggestLayouts
            ? LayoutSuggester.suggestions(for: count, from: s.allLayouts, excluding: s.hiddenFromSuggestions) : []
        let isSuggestion = !layouts.isEmpty
        if layouts.isEmpty && count >= 1 {
            // Suggestions off: lead with the layout picked in Settings, then the built-ins.
            let fits = LayoutLibrary.builtIn.filter { $0.id != s.selectedLayoutID && (count == 1) == ($0.windowCount == 1) }
            layouts = [store.selectedLayout] + fits
        }

        // Slot order per layout: the arrangement you already have, if any.
        var orders: [String: [Int]] = [:]
        var current: LayoutPreset?
        if let ctx {
            (current, orders) = SlotMatching.current(windows: ctx.windows.map(\.frame), layouts: s.allLayouts,
                                                     area: ctx.area, gap: s.gap, edge: s.edgePadding)
        }
        // Already arranged? Lead with that layout so you can swap windows in it.
        if let current {
            layouts = [current] + layouts.filter { $0.id != current.id }
        }

        // The layout the windows sit in, at the sizes they really have. Only
        // that one: other layouts can loosely match too (Centred around a
        // maximised window), and measuring them would turn them into copies
        // of what's already on screen, so Apply would seem to pick the wrong one.
        var cells: [String: [UnitRect]] = [:]
        if let ctx, let current, let o = orders[current.id] {
            let frames = o.prefix(current.windowCount).map { ctx.windows[$0].frame }
            cells[current.id] = LayoutEditing.measured(current.cells, frames: frames, in: ctx.area,
                                                       gap: s.gap, edge: s.edgePadding)
        }

        return PopupModel(windowCount: count, screenName: ctx?.name ?? NSScreen.main?.localizedName ?? "this display",
                          windows: ctx?.windows.map { PopupWindow(id: $0.id, app: $0.appName, title: $0.title) } ?? [],
                          layouts: layouts, currentLayoutID: current?.id, slotOrders: orders,
                          isSuggestion: isSuggestion, accessibilityGranted: AccessibilityPermission.isGranted,
                          cells: cells)
    }

    @discardableResult
    func apply(_ layout: LayoutPreset, order: [WindowID]? = nil) -> Int {
        drags.applyLayout { record in
            LayoutApplier.apply(layout, order: order, tracker: tracker, settings: store.settings, record: record)
        }
    }

    /// For ⌃⌥Return: with the popup open, apply what it shows (the layout you
    /// picked, at the sizes you set); otherwise the top suggestion.
    func applySuggested() {
        if isPopupOpen { popupKeys.apply.send(); return }
        guard AccessibilityPermission.isGranted, let ctx = LayoutApplier.context(tracker: tracker) else { return }
        let s = store.settings
        let best = LayoutSuggester.suggestions(for: ctx.windows.count, from: s.allLayouts,
                                               excluding: s.hiddenFromSuggestions).first
        if let best { apply(best) }
    }

    // MARK: Diagnostics menu (right click)

    // Rebuilt every time it opens, so it's always current and costs nothing while closed.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(action("Settings…", #selector(showSettings), key: ","))
        menu.addItem(.separator())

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

        let screens = LayoutApplier.screenRects
        let parked = managed.filter { LayoutApplier.isParked($0.frame, screens: screens) }.count
        menu.addItem(disabled("\(managed.count) managed · \(ghosts.count) ghost · \(others.count) hidden/fullscreen"))
        if parked > 0 { menu.addItem(disabled("\(parked) parked off screen (other AeroSpace workspaces), left alone")) }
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

    @objc private func showSettings() { openSettings?(nil) }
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
