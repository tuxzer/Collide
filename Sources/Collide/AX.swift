import Foundation
import ApplicationServices
import CollideCore

/// Private but stable API (used by AeroSpace, yabai, Rectangle, Amethyst...) that
/// maps an AX window element to its CoreGraphics window number.
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

/// Thin, typed wrappers over the C Accessibility API.
extension AXUIElement {
    func copy(_ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    func string(_ attribute: String) -> String? { copy(attribute) as? String }
    func bool(_ attribute: String) -> Bool? { (copy(attribute) as? NSNumber)?.boolValue }

    func element(_ attribute: String) -> AXUIElement? {
        guard let v = copy(attribute), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    func elements(_ attribute: String) -> [AXUIElement] {
        (copy(attribute) as? [AXUIElement]) ?? []
    }

    private func axValue(_ attribute: String) -> AXValue? {
        guard let v = copy(attribute), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        return (v as! AXValue)
    }

    var windowID: WindowID? {
        var id = CGWindowID(0)
        guard _AXUIElementGetWindow(self, &id) == .success, id != 0 else { return nil }
        return id
    }

    var role: String? { string(kAXRoleAttribute) }
    var subrole: String? { string(kAXSubroleAttribute) }
    var title: String { string(kAXTitleAttribute) ?? "" }
    var isMinimized: Bool { bool(kAXMinimizedAttribute) ?? false }
    var isFullscreen: Bool { bool("AXFullScreen") ?? false }
    var isModal: Bool { bool(kAXModalAttribute) ?? false }

    /// Frame in AX coordinates (top-left origin of the primary display).
    var frame: Rect? {
        guard let pv = axValue(kAXPositionAttribute), let sv = axValue(kAXSizeAttribute) else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        guard AXValueGetValue(pv, .cgPoint, &p), AXValueGetValue(sv, .cgSize, &s) else { return nil }
        return Rect(x: p.x, y: p.y, width: s.width, height: s.height)
    }

    /// Move + resize. Size is set before and after the move so the window
    /// isn't clamped by the screen edge at its old position.
    @discardableResult
    func setFrame(_ r: Rect) -> Bool {
        var size = CGSize(width: r.width, height: r.height)
        var pos = CGPoint(x: r.minX, y: r.minY)
        guard let s = AXValueCreate(.cgSize, &size), let p = AXValueCreate(.cgPoint, &pos) else { return false }
        AXUIElementSetAttributeValue(self, kAXSizeAttribute as CFString, s)
        let a = AXUIElementSetAttributeValue(self, kAXPositionAttribute as CFString, p)
        let b = AXUIElementSetAttributeValue(self, kAXSizeAttribute as CFString, s)
        return a == .success && b == .success
    }

    func setPosition(_ p: Point) {
        var pos = CGPoint(x: p.x, y: p.y)
        guard let v = AXValueCreate(.cgPoint, &pos) else { return }
        AXUIElementSetAttributeValue(self, kAXPositionAttribute as CFString, v)
    }

    func setSize(_ size: Size) {
        var cg = CGSize(width: size.width, height: size.height)
        guard let v = AXValueCreate(.cgSize, &cg) else { return }
        AXUIElementSetAttributeValue(self, kAXSizeAttribute as CFString, v)
    }

    /// `setFrame` with as few calls as possible, for live updates. Shrinks
    /// before moving and moves before growing, so the window doesn't cover
    /// its neighbours on the way.
    func place(_ r: Rect, from: Rect) {
        let moves = abs(r.minX - from.minX) > 0.25 || abs(r.minY - from.minY) > 0.25
        let grows = r.width > from.width + 0.25 || r.height > from.height + 0.25
        let shrinks = r.width < from.width - 0.25 || r.height < from.height - 0.25
        if shrinks || (grows && !moves) { setSize(r.size) }
        if moves {
            setPosition(r.origin)
            if grows { setSize(r.size) }
        }
    }

    /// What the classifier needs, or nil when the app didn't answer. A busy
    /// or still-launching app must not be mistaken for one with odd windows.
    func traits(bundleID: String?) -> WindowTraits? {
        guard let role, let subrole, let size = frame?.size else { return nil }
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(self, kAXSizeAttribute as CFString, &settable) == .success else { return nil }
        return WindowTraits(
            role: role,
            subrole: subrole,
            size: size,
            isResizable: settable.boolValue,
            isModal: isModal,
            hasFullScreenButton: element("AXFullScreenButton") != nil,
            hasMinimizeButton: element(kAXMinimizeButtonAttribute) != nil,
            bundleID: bundleID
        )
    }
}

/// Some apps (Chrome, Electron apps, anything a screen reader has poked) run
/// with `AXEnhancedUserInterface` on. While it's on, every frame change we
/// make is animated by the app and arrives late or half-applied, so windows
/// lag behind and land in the wrong place. Window managers (Rectangle, yabai,
/// AeroSpace) switch it off while moving windows and back on afterwards.
enum EnhancedUI {
    private static let attribute = "AXEnhancedUserInterface" as CFString

    /// Switch it off. Returns the app to switch back on, or nil if it wasn't on.
    static func turnOff(_ pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard app.bool(attribute as String) == true else { return nil }
        AXUIElementSetAttributeValue(app, attribute, kCFBooleanFalse)
        return app
    }

    static func turnOn(_ app: AXUIElement) {
        AXUIElementSetAttributeValue(app, attribute, kCFBooleanTrue)
    }

    /// Run `body` with enhanced UI off for every window it moves.
    static func around<T>(_ elements: [AXUIElement], _ body: () -> T) -> T {
        var pids: Set<pid_t> = []
        for e in elements {
            var pid: pid_t = 0
            if AXUIElementGetPid(e, &pid) == .success { pids.insert(pid) }
        }
        let apps = pids.compactMap(turnOff)
        defer { apps.forEach(turnOn) }
        return body()
    }
}
