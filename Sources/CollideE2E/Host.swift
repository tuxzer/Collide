import AppKit

/// A stand-in for "some app with a window". Its habits are set on the command
/// line; the driver tells it where to put its window over stdin.
///
///     CollideE2E host [--min 700x300] [--step 24] [--slow 80]
@MainActor
final class Host: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var windows: [NSWindow] = []
    private let options: [String: String]

    init(options: [String: String]) { self.options = options }

    static func run(_ arguments: [String]) {
        var options: [String: String] = [:]
        var i = 0
        while i + 1 < arguments.count { options[arguments[i]] = arguments[i + 1]; i += 2 }
        let app = NSApplication.shared
        let host = Host(options: options)
        app.delegate = host
        app.setActivationPolicy(.regular)
        Thread.detachNewThread {
            while let line = readLine() {
                DispatchQueue.main.async { MainActor.assumeIsolated { host.command(line) } }
            }
            exit(0) // the driver is gone
        }
        app.run()
        _ = host
    }

    /// `frame x y w h` moves the window (AppKit coordinates), opening it if
    /// needed; `close` closes it; `front` raises it.
    private func command(_ line: String) {
        let parts = line.split(separator: " ").map(String.init)
        switch parts.first {
        case "frame":
            let n = parts.dropFirst().compactMap(Double.init)
            guard n.count == 4 else { return }
            let w = windows.first ?? open()
            w.setFrame(NSRect(x: n[0], y: n[1], width: n[2], height: n[3]), display: true)
            w.orderFrontRegardless()
        case "front":
            NSApp.activate(ignoringOtherApps: true)
            windows.first?.makeKeyAndOrderFront(nil)
        case "close":
            windows.first?.close()
            windows.removeAll()
        default: break
        }
    }

    private func open() -> NSWindow {
        let w = HostWindow(contentRect: NSRect(x: 100, y: 100, width: 600, height: 400),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = options["--name"] ?? "Window"
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.fullScreenPrimary]
        w.delegate = self
        if let m = options["--min"]?.split(separator: "x").compactMap({ Double($0) }), m.count == 2 {
            w.floor = NSSize(width: m[0], height: m[1])
            w.minSize = w.floor
        }
        w.step = Double(options["--step"] ?? "") ?? 0
        windows.append(w)
        return w
    }

    func windowDidResize(_ notification: Notification) {
        if let ms = Double(options["--slow"] ?? "") { usleep(useconds_t(ms * 1000)) }
    }
}

final class HostWindow: NSWindow {
    var floor = NSSize.zero
    var step = 0.0

    override func setFrame(_ r: NSRect, display: Bool) {
        var size = NSSize(width: max(r.width, floor.width), height: max(r.height, floor.height))
        if step > 0 { // like a terminal: whole character cells, rounded to the nearest
            size.width = (size.width / step).rounded() * step
            size.height = (size.height / step).rounded() * step
        }
        super.setFrame(NSRect(x: r.minX, y: r.maxY - size.height, width: size.width, height: size.height), display: display)
    }
}
