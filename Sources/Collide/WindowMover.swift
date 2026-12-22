import ApplicationServices
import CollideCore
import Foundation

/// Moves other apps' windows without ever making Collide wait for them.
///
/// Accessibility calls block until the target app answers. Doing that on the
/// main thread meant one slow app froze the whole drag, and every other
/// window fell behind with it. Here each app gets its own queue, and only the
/// newest target per window counts: an app that can only keep up with 20
/// updates a second simply skips the ones in between.
///
/// Once a window has been left alone for a moment, the mover checks that it
/// really is where it was sent, tries again if not, and reports what it ended
/// up as, so the engine can work with the truth.
final class WindowMover: @unchecked Sendable {
    struct Report: Sendable {
        let id: WindowID
        let requested: Rect
        let actual: Rect
    }

    private struct Job {
        let id: WindowID
        let element: AXUIElement
        let target: Rect
        /// Where the window was before we started moving it.
        let origin: Rect
    }

    /// Called on the main thread when a window has settled.
    var onReport: (@MainActor (Report) -> Void)?

    private let lock = NSLock()
    // All guarded by `lock`.
    private var queues: [pid_t: DispatchQueue] = [:]
    private var pending: [pid_t: [WindowID: Job]] = [:]
    private var busy: Set<pid_t> = []
    private var placed: [WindowID: Rect] = [:]
    /// Apps checked for enhanced UI, with the element to switch back on.
    private var enhanced: [pid_t: AXUIElement?] = [:]

    /// True when every window has arrived and been checked.
    var isIdle: Bool { locked { busy.isEmpty } }

    /// Send a window to `target` (rounded to whole points).
    func move(_ id: WindowID, element: AXUIElement, to target: Rect, origin: Rect) {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return }
        let job = Job(id: id, element: element, target: target.roundedToPoints, origin: origin)
        let queue: DispatchQueue? = locked {
            pending[pid, default: [:]][id] = job
            guard busy.insert(pid).inserted else { return nil }
            if let q = queues[pid] { return q }
            let q = DispatchQueue(label: "collide.mover.\(pid)", qos: .userInteractive)
            queues[pid] = q
            return q
        }
        queue?.async { self.drain(pid) }
    }

    /// Forget past positions and give apps their enhanced UI back. Call when
    /// a drag is completely finished.
    func finish() {
        let restore: [(DispatchQueue, AXUIElement)] = locked {
            let r = enhanced.compactMap { pid, app -> (DispatchQueue, AXUIElement)? in
                guard let app, let q = queues[pid] else { return nil }
                return (q, app)
            }
            enhanced.removeAll()
            placed.removeAll()
            if busy.isEmpty { queues.removeAll() }
            return r
        }
        for (q, app) in restore { q.async { EnhancedUI.turnOn(app) } }
    }

    // MARK: Per-app worker

    private func drain(_ pid: pid_t) {
        if locked({ enhanced[pid] == nil }) {
            let app = EnhancedUI.turnOff(pid)
            locked { enhanced[pid] = .some(app) }
        }
        var unchecked: [WindowID: Job] = [:]
        while true {
            if let job = next(pid) {
                let from = locked { placed[job.id] } ?? job.origin
                job.element.place(job.target, from: from)
                locked { placed[job.id] = job.target }
                unchecked[job.id] = job
                continue
            }
            guard let job = unchecked.values.first else {
                let done: Bool = locked {
                    guard pending[pid]?.isEmpty ?? true else { return false }
                    busy.remove(pid)
                    return true
                }
                if done { return } else { continue }
            }
            // Wait for a quiet moment: checking mid-drag would only slow it down.
            guard pause(0.05, pid), let actual = settle(job, pid) else { continue }
            unchecked[job.id] = nil
            locked { placed[job.id] = actual }
            let report = Report(id: job.id, requested: job.target, actual: actual)
            DispatchQueue.main.async { MainActor.assumeIsolated { self.onReport?(report) } }
        }
    }

    private func next(_ pid: pid_t) -> Job? {
        locked {
            guard let id = pending[pid]?.keys.first else { return nil }
            return pending[pid]?.removeValue(forKey: id)
        }
    }

    /// Sleep, unless new work arrives for this app. False if it did.
    private func pause(_ seconds: Double, _ pid: pid_t) -> Bool {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        repeat {
            if locked({ !(pending[pid]?.isEmpty ?? true) }) { return false }
            usleep(8_000)
        } while ProcessInfo.processInfo.systemUptime < end
        return locked { pending[pid]?.isEmpty ?? true }
    }

    /// The window's frame once it stops changing. Many apps apply a new size
    /// a few frames late, and reading too soon looks like a refusal.
    private func stableFrame(_ job: Job, _ pid: pid_t) -> Rect? {
        var last = job.element.frame
        for _ in 0..<12 {
            if let l = last, l.isClose(to: job.target, tolerance: 1) { return l }
            guard pause(0.03, pid) else { return nil }
            let now = job.element.frame
            if let now, let l = last, now.isClose(to: l) { return now }
            last = now
        }
        return last
    }

    /// Make sure the window got there. Nil when newer work interrupted.
    private func settle(_ job: Job, _ pid: pid_t) -> Rect? {
        let r = job.target
        var actual = r
        for attempt in 0..<4 {
            guard let f = stableFrame(job, pid) else {
                // Interrupted, or the window is gone and has nothing to report.
                return locked { pending[pid]?.isEmpty ?? true } ? r : nil
            }
            actual = f
            if f.isClose(to: r, tolerance: 1) { return f }
            if attempt < 3 {
                // Terminals size in whole character cells. If one rounded up,
                // ask for less each time until it rounds down instead of overlapping.
                let dw = f.width - r.width, dh = f.height - r.height
                let isRounding = max(dw, dh) > 1 && max(dw, dh) < 40
                let less = Double(attempt + 1)
                let ask = isRounding ? Size(width: r.width - max(0, dw) * less, height: r.height - max(0, dh) * less) : r.size
                job.element.place(Rect(origin: r.origin, size: ask), from: f)
            }
        }
        // The size is what it is. Line up the edge that matters: the one
        // that moved, which is the one facing the window being dragged.
        let o = job.origin
        var p = r.origin
        if abs(r.maxX - o.maxX) > 1, abs(r.minX - o.minX) <= 1 { p.x = r.maxX - actual.width }
        if abs(r.maxY - o.maxY) > 1, abs(r.minY - o.minY) <= 1 { p.y = r.maxY - actual.height }
        if abs(p.x - actual.minX) > 0.5 || abs(p.y - actual.minY) > 0.5 {
            job.element.setPosition(p)
            actual = job.element.frame ?? actual
        }
        return actual
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

extension Rect {
    /// Edges on whole points, so gaps come out even.
    var roundedToPoints: Rect {
        let x = minX.rounded(), y = minY.rounded()
        return Rect(x: x, y: y, width: maxX.rounded() - x, height: maxY.rounded() - y)
    }
}
