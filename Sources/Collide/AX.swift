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

    func isSettable(_ attribute: String) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(self, attribute as CFString, &settable) == .success && settable.boolValue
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
    /// isn't clamped by the screen edge at its old position. The collision
    /// engine (step 2) will drive windows through this.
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

    /// Like `setFrame`, for a window whose edge has to land exactly (a
    /// neighbour that follows a dragged edge). Some apps only take sizes in
    /// steps (terminals size by character cells), so the size they settle on
    /// can be a few points off. When that happens the window is moved so the
    /// edge that changed (compared with `from`) sits exactly where asked and
    /// the rounding goes to the far edge, which keeps the gap to the window
    /// being dragged even. Returns where the window really is.
    @discardableResult
    func setFrame(_ r: Rect, from: Rect) -> Rect {
        setFrame(r)
        guard abs(r.width - from.width) > 0.5 || abs(r.height - from.height) > 0.5,
              let actual = frame else { return r }
        // Big differences are a minimum size, not rounding: leave those to the engine.
        let dw = actual.width - r.width, dh = actual.height - r.height
        guard abs(dw) > 0.5 || abs(dh) > 0.5, abs(dw) < 40, abs(dh) < 40 else { return actual }
        var x = r.minX, y = r.minY
        let movedLeft = abs(r.minX - from.minX) > 0.5, movedRight = abs(r.maxX - from.maxX) > 0.5
        let movedTop = abs(r.minY - from.minY) > 0.5, movedBottom = abs(r.maxY - from.maxY) > 0.5
        if movedRight && !movedLeft { x = r.maxX - actual.width }
        if movedBottom && !movedTop { y = r.maxY - actual.height }
        let placed = Rect(x: x, y: y, width: actual.width, height: actual.height)
        if abs(x - actual.minX) > 0.5 || abs(y - actual.minY) > 0.5 { setPosition(placed.origin) }
        return placed
    }

    func traits(bundleID: String?) -> WindowTraits {
        let size = frame?.size ?? .zero
        return WindowTraits(
            role: role,
            subrole: subrole,
            size: size,
            isResizable: isSettable(kAXSizeAttribute),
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
@MainActor
final class EnhancedUISuspender {
    private static let attribute = "AXEnhancedUserInterface" as CFString
    private var suspended: [pid_t: AXUIElement] = [:]
    private var checked: Set<pid_t> = []

    /// Switch it off for `pid` (once per suspension) if the app has it on.
    func suspend(_ pid: pid_t) {
        guard checked.insert(pid).inserted else { return }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, Self.attribute, &value) == .success,
              (value as? NSNumber)?.boolValue == true else { return }
        AXUIElementSetAttributeValue(app, Self.attribute, kCFBooleanFalse)
        suspended[pid] = app
    }

    func suspend(windowOf element: AXUIElement) {
        var pid: pid_t = 0
        if AXUIElementGetPid(element, &pid) == .success { suspend(pid) }
    }

    /// Put everything back the way the apps had it.
    func resumeAll() {
        for app in suspended.values { AXUIElementSetAttributeValue(app, Self.attribute, kCFBooleanTrue) }
        suspended.removeAll()
        checked.removeAll()
    }

    /// Run `body` with enhanced UI off for every window it moves.
    static func around<T>(_ elements: [AXUIElement], _ body: () -> T) -> T {
        let s = EnhancedUISuspender()
        for e in elements { s.suspend(windowOf: e) }
        defer { s.resumeAll() }
        return body()
    }
}
