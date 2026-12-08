import AppKit
import CollideCore

/// Window frames straight from the window server (CoreGraphics).
///
/// While you drag a window by its title bar, the window server moves it and
/// only tells the owning app now and then. Reading the frame through
/// Accessibility therefore lags or stays frozen until the drop in many apps,
/// which made collisions feel like they "sometimes don't work". The window
/// server's own bounds are always current, so drags read from here.
///
/// CG bounds use the same top-left-origin global space as AX.
enum WindowServer {
    struct Info {
        let id: WindowID
        let pid: pid_t
        let frame: Rect
    }

    /// Normal-level windows on the current Space(s), front to back.
    static func onScreen(excludingPID: pid_t? = nil) -> [Info] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        return list.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? Int32, pid != excludingPID,
                  let n = info[kCGWindowNumber as String] as? NSNumber,
                  let frame = bounds(info) else { return nil }
            return Info(id: n.uint32Value, pid: pid, frame: frame)
        }
    }

    /// Current frame of one window, or nil if it's gone.
    static func frame(of id: WindowID) -> Rect? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(id)) as? [[String: Any]],
              let info = list.first else { return nil }
        return bounds(info)
    }

    private static func bounds(_ info: [String: Any]) -> Rect? {
        guard let b = info[kCGWindowBounds as String] as? NSDictionary,
              let r = CGRect(dictionaryRepresentation: b as CFDictionary) else { return nil }
        return Rect(x: r.minX, y: r.minY, width: r.width, height: r.height)
    }
}
