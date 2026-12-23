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
    /// Called on the main thread with every real change.
    var onChange: (@MainActor ([WindowChange]) -> Void)?

    /// Called when an app opens a new window (not when Collide first notices
    /// an old one, e.g. on a Space you hadn't visited yet).
    var onWindowCreated: (@MainActor (WindowID) -> Void)?
    var onWindowClosed: (@MainActor (WindowID) -> Void)?

    /// Set while windows are being dragged. Each move we make comes back as
    /// an Accessibility notification, and answering it costs a dozen calls
    /// into that app; doing so mid-drag used to starve the drag itself.
    /// Notifications are noted down and caught up on afterwards.
    var isPaused = false {
        didSet { if oldValue && !isPaused { catchUp() } }
    }
    private var missed: [WindowID: Bool] = [:] // id -> was it resized?

    /// Where a window was before it started its latest run of moves.
    private var runs: [WindowID: (from: Rect, last: TimeInterval)] = [:]

    private var observers: [pid_t: AppObserver] = [:]
    private var launchTimes: [pid_t: TimeInterval] = [:]
    /// How often each window was classified as a ghost again after a second look.
    private var ghostRechecks: [WindowID: Int] = [:]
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

    /// Where a window last stood still. News of a drag can get here before
    /// the mouse press that started it, so the latest frame isn't enough.
    func restingFrame(of id: WindowID) -> Rect? {
        if let r = runs[id], ProcessInfo.processInfo.systemUptime - r.last < 0.4 { return r.from }
        return store[id]?.frame
    }

    /// The window you're typing in. Asks the frontmost app, because switching
    /// back to an app doesn't always announce which of its windows has focus.
    func focusedWindow() -> WindowID? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ownPID else { return nil }
        let pid = app.processIdentifier
        guard let id = AXUIElementCreateApplication(pid).element(kAXFocusedWindowAttribute)?.windowID else {
            return store.focusedID.flatMap { store[$0]?.pid == pid ? $0 : nil }
        }
        if store[id] == nil { refresh(pid: pid) }
        return id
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
            if let id = el.windowID, let known = store[id], obs.windows[id] != nil {
                if let frame = el.frame { emit(.frameChanged(id, frame)) }
                if known.kind.isGhost, ghostRechecks[id, default: 0] < 5 { recheckGhost(id) }
                continue
            }
            discover(el, in: obs)
        }
    }

    /// Windows are often half-built when they're announced (no title bar
    /// buttons, no subrole yet) and look like popups. Look again.
    func recheckGhost(_ id: WindowID) {
        guard let w = store[id], case .ghost(let reason) = w.kind, reason != .userRule,
              let el = observers[w.pid]?.windows[id] else { return }
        ghostRechecks[id, default: 0] += 1
        if let t = el.traits(bundleID: w.bundleID) { emit(.kindChanged(id, classifier.classify(t))) }
    }

    private func discover(_ el: AXUIElement, in obs: AppObserver, created: Bool = false) {
        guard let id = el.windowID else { return }
        let isNew = store[id] == nil
        guard let snap = snapshot(of: el, id: id, in: obs) else {
            // The app is busy or the window isn't ready. Try again shortly.
            if created {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self, weak obs] in
                    MainActor.assumeIsolated {
                        guard let self, let obs, self.store[id] == nil else { return }
                        self.discover(el, in: obs)
                        if self.store[id] != nil { self.onWindowCreated?(id) }
                    }
                }
            }
            return
        }
        obs.observe(window: el, id: id)
        emit(.appeared(snap))
        let justLaunched = launchTimes[obs.pid].map { ProcessInfo.processInfo.systemUptime - $0 < 10 } ?? false
        if isNew && (created || justLaunched) { onWindowCreated?(id) }
    }

    private func catchUp() {
        let ids = missed
        missed.removeAll()
        for (id, resized) in ids {
            guard let el = element(for: id) else { continue }
            frameChanged(id, el, resized: resized)
        }
    }

    private func frameChanged(_ id: WindowID, _ el: AXUIElement, resized: Bool) {
        guard let frame = el.frame else { return }
        emit(.frameChanged(id, frame))
        // Size affects classification (tiny windows are ghosts); position doesn't.
        guard resized else { return }
        if let t = el.traits(bundleID: store[id]?.bundleID) { emit(.kindChanged(id, classifier.classify(t))) }
        emit(.fullscreenChanged(id, el.isFullscreen))
    }

    private func snapshot(of el: AXUIElement, id: WindowID, in obs: AppObserver) -> WindowSnapshot? {
        guard let frame = el.frame, let traits = el.traits(bundleID: obs.bundleID) else { return nil }
        let hidden = NSRunningApplication(processIdentifier: obs.pid)?.isHidden ?? false
        return WindowSnapshot(id: id, pid: obs.pid, bundleID: obs.bundleID, appName: obs.name,
                              title: el.title, frame: frame,
                              kind: classifier.classify(traits),
                              isMinimized: el.isMinimized || hidden, isFullscreen: el.isFullscreen)
    }

    /// Windows that no longer exist anywhere (not even on another Space)
    /// but whose destroy notification we missed.
    private func pruneDeadWindows() {
        guard let info = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else { return }
        let alive = Set(info.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value })
        for id in store.windows.keys where !alive.contains(id) {
            if let pid = store[id]?.pid { observers[pid]?.forget(id) }
            ghostRechecks[id] = nil
            emit(.disappeared(id))
        }
    }

    // MARK: AX notifications

    func handle(_ notification: String, element: AXUIElement, from obs: AppObserver) {
        switch notification {
        case kAXWindowCreatedNotification:
            discover(element, in: obs, created: true)

        case kAXFocusedWindowChangedNotification:
            guard let id = element.windowID else { return }
            if store[id] == nil { discover(element, in: obs) }
            emit(.focused(id))

        case kAXUIElementDestroyedNotification:
            guard let id = obs.id(of: element) else { return }
            obs.forget(id)
            emit(.disappeared(id))

        case kAXWindowMovedNotification, kAXWindowResizedNotification:
            guard let id = obs.id(of: element) else { return }
            let resized = notification == kAXWindowResizedNotification
            if isPaused {
                missed[id] = resized || (missed[id] ?? false)
            } else {
                frameChanged(id, element, resized: resized)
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
        launchTimes[app.processIdentifier] = ProcessInfo.processInfo.systemUptime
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
        launchTimes[pid] = nil
        emit(.appTerminated(pid: pid))
    }

    @objc private func appActivated(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        track(app)
        if let obs = observers[app.processIdentifier] { scan(obs) }
    }

    @objc private func spaceChanged(_ note: Notification) { resync() }
    @objc private func resyncTick() {
        // It talks to every app, so never while the mouse is doing something.
        guard !isPaused, NSEvent.pressedMouseButtons == 0 else { return }
        resync()
    }

    // MARK: Output

    private func emit(_ event: WindowEvent) {
        let changes = store.apply(event)
        guard !changes.isEmpty else { return }
        for c in changes {
            Log.info(describe(c))
            if case let .moved(id, old, _) = c {
                let now = ProcessInfo.processInfo.systemUptime
                let isSameRun = runs[id].map { now - $0.last < 0.4 } ?? false
                runs[id] = (from: isSameRun ? runs[id]!.from : old, last: now)
            } else if case .closed(let w) = c {
                runs[w.id] = nil
            }
        }
        onChange?(changes)
        for case .closed(let w) in changes { onWindowClosed?(w.id) }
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
