import AppKit

@main
@MainActor
enum CollideApp {
    static func main() {
        let app = NSApplication.shared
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
    private var menuBar: MenuBarController?
    private var permissionPoll: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        menuBar = MenuBarController(tracker: tracker)
        if AccessibilityPermission.isGranted {
            tracker.start()
        } else {
            AccessibilityPermission.request()
            // Start as soon as the user flips the switch; no relaunch needed.
            permissionPoll = Timer.scheduledTimer(timeInterval: 1, target: self, selector: #selector(checkPermission),
                                                  userInfo: nil, repeats: true)
        }
        menuBar?.refresh()
    }

    @objc private func checkPermission() {
        guard AccessibilityPermission.isGranted else { return }
        permissionPoll?.invalidate(); permissionPoll = nil
        tracker.start()
        menuBar?.refresh()
    }

    func applicationWillTerminate(_ notification: Notification) {
        tracker.stop()
    }
}
