import AppKit
import Carbon.HIToolbox
import CollideCore

@main
@MainActor
enum CollideApp {
    static func main() {
        let app = NSApplication.shared
        if Snapshots.runIfRequested() || UpdateCommand.runIfRequested() { return }
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory) // menu bar only, no Dock icon
        app.run()
        _ = delegate
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let tracker = WindowTracker()
    let store = SettingsStore()
    private lazy var updater = Updater(store: store)
    private lazy var drags = DragController(tracker: tracker, store: store)
    private var menuBar: MenuBarController?
    private var settingsWindow: SettingsWindowController?
    private var permissionPoll: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        tracker.classifier = GhostClassifier(rules: store.settings.ghostRules)
        store.onChange = { [weak self] new, old in
            guard let self else { return }
            if new.ghostRules != old.ghostRules {
                self.tracker.classifier = GhostClassifier(rules: new.ghostRules)
                if self.tracker.isRunning { self.tracker.resync() }
            }
            self.menuBar?.refresh()
        }

        let menuBar = MenuBarController(tracker: tracker, store: store, updater: updater, drags: drags)
        self.menuBar = menuBar
        let settingsWindow = SettingsWindowController(store: store, updater: updater, actions: AppActions(
            applyLayout: { [weak self] l in self?.menuBar?.apply(l) },
            captureCurrentLayout: { [weak self] in
                guard let self else { return nil }
                return LayoutApplier.captureCurrent(tracker: self.tracker)
            },
            runningApps: {
                NSWorkspace.shared.runningApplications
                    .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
                    .compactMap { a in a.bundleIdentifier.map { (bundleID: $0, name: a.localizedName ?? $0) } }
            }))
        self.settingsWindow = settingsWindow
        menuBar.openSettings = { [weak settingsWindow] tab in settingsWindow?.show(tab: tab) }
        registerHotKeys()
        updater.canRestart = { [weak self] in
            self?.settingsWindow?.isVisible != true && self?.menuBar?.isPopupOpen != true
        }
        updater.start()

        Log.info("Collide \(updater.currentVersion), accessibility \(AccessibilityPermission.isGranted ? "granted" : "not granted")")
        if AccessibilityPermission.isGranted {
            tracker.start()
            drags.start()
        } else {
            AccessibilityPermission.request()
            // Start as soon as the user flips the switch; no relaunch needed.
            permissionPoll = Timer.scheduledTimer(timeInterval: 1, target: self, selector: #selector(checkPermission),
                                                  userInfo: nil, repeats: true)
        }
        menuBar.refresh()
    }

    private func registerHotKeys() {
        let keys = HotKeys.shared
        keys.register(keyCode: kVK_Space) { [weak self] in self?.menuBar?.togglePopup() }
        keys.register(keyCode: kVK_Return) { [weak self] in self?.menuBar?.applySuggested() }
        keys.register(keyCode: kVK_ANSI_C) { [weak self] in self?.store.settings.collisionsEnabled.toggle() }
        keys.register(keyCode: kVK_ANSI_Z) { [weak self] in self?.drags.undo() }
        keys.register(keyCode: kVK_ANSI_F) { [weak self] in self?.drags.toggleZoom() }
        for (i, code) in HotKeys.digitKeyCodes.enumerated() {
            keys.register(keyCode: code) { [weak self] in
                guard let self, i < self.store.settings.allLayouts.count else { return }
                self.menuBar?.apply(self.store.settings.allLayouts[i])
            }
        }
    }

    // Opening the app again from Finder/Spotlight shows Settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settingsWindow?.show()
        return false
    }

    @objc private func checkPermission() {
        guard AccessibilityPermission.isGranted else { return }
        permissionPoll?.invalidate(); permissionPoll = nil
        tracker.start()
        drags.start()
        menuBar?.refresh()
    }

    func applicationWillTerminate(_ notification: Notification) {
        drags.stop()
        tracker.stop()
        HotKeys.shared.unregisterAll()
    }
}
