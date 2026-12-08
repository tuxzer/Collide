import AppKit
import ApplicationServices
import CollideCore

/// Watches one running app through an AXObserver and forwards its window
/// notifications to the tracker. One per app, because AXObserver is per-pid.
@MainActor
final class AppObserver {
    let pid: pid_t
    let bundleID: String?
    let name: String
    let app: AXUIElement
    /// Elements we're subscribed to, by window id. Needed because a destroyed
    /// element can no longer tell us its id.
    var windows: [WindowID: AXUIElement] = [:]

    private var observer: AXObserver?
    private(set) var isObservingApp = false
    unowned let tracker: WindowTracker

    static let appNotifications = [
        kAXWindowCreatedNotification,
        kAXFocusedWindowChangedNotification,
        kAXApplicationHiddenNotification,
        kAXApplicationShownNotification,
    ]
    static let windowNotifications = [
        kAXUIElementDestroyedNotification,
        kAXWindowMovedNotification,
        kAXWindowResizedNotification,
        kAXWindowMiniaturizedNotification,
        kAXWindowDeminiaturizedNotification,
        kAXTitleChangedNotification,
    ]

    init?(app running: NSRunningApplication, tracker: WindowTracker) {
        pid = running.processIdentifier
        bundleID = running.bundleIdentifier
        name = running.localizedName ?? running.bundleIdentifier ?? "pid \(running.processIdentifier)"
        app = AXUIElementCreateApplication(pid)
        self.tracker = tracker
        // Never let one hung app freeze the whole window manager.
        AXUIElementSetMessagingTimeout(app, 0.5)

        var obs: AXObserver?
        guard AXObserverCreate(pid, axCallback, &obs) == .success, let obs else { return nil }
        observer = obs
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        subscribeToApp()
    }

    /// Apps that are still launching refuse notifications; retried on resync.
    func subscribeToApp() {
        guard !isObservingApp else { return }
        isObservingApp = Self.appNotifications.allSatisfy { add($0, to: app) }
    }

    func observe(window: AXUIElement, id: WindowID) {
        guard windows[id] == nil else { return }
        windows[id] = window
        for n in Self.windowNotifications { add(n, to: window) }
    }

    func forget(_ id: WindowID) {
        guard let el = windows.removeValue(forKey: id), let observer else { return }
        for n in Self.windowNotifications { AXObserverRemoveNotification(observer, el, n as CFString) }
    }

    /// Id of a window element, falling back to our table when the element is already dead.
    func id(of element: AXUIElement) -> WindowID? {
        if let id = element.windowID { return id }
        return windows.first { CFEqual($0.value, element) }?.key
    }

    func currentWindows() -> [AXUIElement] { app.elements(kAXWindowsAttribute) }

    func invalidate() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        observer = nil
        windows.removeAll()
    }

    @discardableResult
    private func add(_ notification: String, to element: AXUIElement) -> Bool {
        guard let observer else { return false }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let err = AXObserverAddNotification(observer, element, notification as CFString, refcon)
        return err == .success || err == .notificationAlreadyRegistered
    }

    fileprivate func handle(_ element: AXUIElement, _ notification: String) {
        tracker.handle(notification, element: element, from: self)
    }
}

/// AX delivers callbacks on the run loop we registered with: the main one.
private func axCallback(_ observer: AXObserver, _ element: AXUIElement,
                        _ notification: CFString, _ refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    let name = notification as String
    MainActor.assumeIsolated {
        let me = Unmanaged<AppObserver>.fromOpaque(refcon).takeUnretainedValue()
        me.handle(element, name)
    }
}
