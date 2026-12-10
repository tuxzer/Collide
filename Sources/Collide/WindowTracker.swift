import AppKit
import ApplicationServices
import CollideCore

/// Turns macOS window activity into `WindowEvent`s for the platform-free
/// `WindowStore`, and publishes the resulting `WindowChange`s.
///
/// Sources, from fastest to slowest:
///  1. AXObserver notifications per app (create / destroy / move / resize / ...).
///  2. NSWorkspace notifications (app launch / quit / activate / Space change).
///  3. A slow safety resync that catches anything AX forgot to tell us.
@MainActor
final class WindowTracker: NSObject {
    private(set) var store = WindowStore()
    var classifier = GhostClassifier()
    /// Called on the main thread with every real change. The collision engine hooks in here.
    var onChange: (@MainActor ([WindowChange]) -> Void)?

    private var observers: [pid_t: AppObserver] = [:]
    private var resyncTimer: Timer?
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    var isRunning: Bool { resyncTimer != nil }

    func start() {
        guard !isRunning else { return }
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(self, selector: #selector(appLaunched(_:)), name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(appTerminated(_:)), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(appActivated(_:)), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(spaceChanged(_:)), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)

        resyncTimer = Timer.scheduledTimer(timeInterval: 3, target: self, selector: #selector(resyncTick),
                                           userInfo: nil, repeats: true)
        resync()
        Log.info("tracking started: \(store.managed.count) managed, \(store.ghosts.count) ghosts")
    }

    func stop() {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        resyncTimer?.invalidate(); resyncTimer = nil
        observers.values.forEach { $0.invalidate() }
        observers.removeAll()
        store = WindowStore()
    }

    /// Live AX element for a window, so later steps can move/resize it.
    func element(for id: WindowID) -> AXUIElement? {
        guard let pid = store[id]?.pid else { return nil }
        return observers[pid]?.windows[id]
    }

    // MARK: Discovery

    /// Full rescan of every app's windows. Idempotent: the store ignores no-ops.
    func resync() {
        for app in NSWorkspace.shared.runningApplications { track(app) }
        for obs in observers.values { scan(obs) }
        pruneDeadWindows()
    }

    /// Rescan one app right now, e.g. when a drag starts on a window we
    /// haven't been told about yet. Cheap compared with a full resync.
    func refresh(pid: pid_t) {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return }
        track(app)
        if let obs = observers[pid] { scan(obs) }
    }

    private func track(_ running: NSRunningApplication) {
        let pid = running.processIdentifier
        // .regular = apps with a Dock icon. Menu bar utilities' popovers are ghosts anyway.
        guard pid != ownPID, running.activationPolicy == .regular, !running.isTerminated else { return }
        if let obs = observers[pid] { obs.subscribeToApp(); return }
        guard let obs = AppObserver(app: running, tracker: self) else { return }
        observers[pid] = obs
        scan(obs)
    }

    private func scan(_ obs: AppObserver) {
        for el in obs.currentWindows() {
            // Windows we already know are kept current by AX notifications, so
            // a rescan only re-reads their frame (one AX call instead of the
            // dozen a full snapshot and classification takes).
            if let id = el.windowID, store[id] != nil, obs.windows[id] != nil {
                if let frame = el.frame { emit(.frameChanged(id, frame)) }
                continue
            }
            discover(el, in: obs)
        }
    }

    private func discover(_ el: AXUIElement, in obs: AppObserver) {
        guard let id = el.windowID, let snap = snapshot(of: el, id: id, in: obs) else { return }
        obs.observe(window: el, id: id)
        emit(.appeared(snap))
    }

    private func snapshot(of el: AXUIElement, id: WindowID, in obs: AppObserver) -> WindowSnapshot? {
        guard let frame = el.frame else { return nil }
        let hidden = NSRunningApplication(processIdentifier: obs.pid)?.isHidden ?? false
        return WindowSnapshot(id: id, pid: obs.pid, bundleID: obs.bundleID, appName: obs.name,
                              title: el.title, frame: frame,
                              kind: classifier.classify(el.traits(bundleID: obs.bundleID)),
                              isMinimized: el.isMinimized || hidden, isFullscreen: el.isFullscreen)
    }

    /// Windows that no longer exist anywhere (not even on another Space)
    /// but whose destroy notification we missed.
    private func pruneDeadWindows() {
        guard let info = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else { return }
        let alive = Set(info.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value })
        for id in store.windows.keys where !alive.contains(id) {
            if let pid = store[id]?.pid { observers[pid]?.forget(id) }
            emit(.disappeared(id))
        }
    }

    // MARK: AX notifications

    func handle(_ notification: String, element: AXUIElement, from obs: AppObserver) {
        switch notification {
        case kAXWindowCreatedNotification:
            discover(element, in: obs)

        case kAXFocusedWindowChangedNotification:
            guard let id = element.windowID else { return }
            if store[id] == nil { discover(element, in: obs) }
            emit(.focused(id))

        case kAXUIElementDestroyedNotification:
            guard let id = obs.id(of: element) else { return }
            obs.forget(id)
            emit(.disappeared(id))

        case kAXWindowMovedNotification, kAXWindowResizedNotification:
            guard let id = obs.id(of: element), let frame = element.frame else { return }
            emit(.frameChanged(id, frame))
            // Size affects classification (tiny windows are ghosts); position doesn't.
            if notification == kAXWindowResizedNotification {
                emit(.kindChanged(id, classifier.classify(element.traits(bundleID: obs.bundleID))))
                emit(.fullscreenChanged(id, element.isFullscreen))
            }

        case kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification:
            guard let id = obs.id(of: element) else { return }
            emit(.minimizedChanged(id, notification == kAXWindowMiniaturizedNotification))

        case kAXTitleChangedNotification:
            guard let id = obs.id(of: element) else { return }
            emit(.titleChanged(id, element.title))

        case kAXApplicationHiddenNotification, kAXApplicationShownNotification:
            // Hidden apps' windows leave the layout just like minimised ones.
            let hidden = notification == kAXApplicationHiddenNotification
            for (id, el) in obs.windows { emit(.minimizedChanged(id, hidden || el.isMinimized)) }

        default:
            break
        }
    }

    // MARK: NSWorkspace

    @objc private func appLaunched(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        track(app)
        // Many apps open their first window a beat after launch, before AX is ready.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            MainActor.assumeIsolated { self?.track(app); if let o = self?.observers[app.processIdentifier] { self?.scan(o) } }
        }
    }

    @objc private func appTerminated(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        let pid = app.processIdentifier
        observers.removeValue(forKey: pid)?.invalidate()
        emit(.appTerminated(pid: pid))
    }

    @objc private func appActivated(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        track(app)
        if let obs = observers[app.processIdentifier] { scan(obs) }
    }

    @objc private func spaceChanged(_ note: Notification) { resync() }
    @objc private func resyncTick() { resync() }

    // MARK: Output

    private func emit(_ event: WindowEvent) {
        let changes = store.apply(event)
        guard !changes.isEmpty else { return }
        for c in changes { Log.info(describe(c)) }
        onChange?(changes)
    }

    private func describe(_ c: WindowChange) -> String {
        switch c {
        case .opened(let w): return "open    \(w)"
        case .closed(let w): return "close   \(w)"
        case let .moved(id, old, new):
            return "\(c.isResize ? "resize" : "move  ")  #\(id) \(old) -> \(new)"
        case .updated(let w): return "update  \(w)"
        case .focused(let id): return "focus   #\(id)"
        }
    }
}
