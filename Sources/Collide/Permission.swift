import AppKit
import ApplicationServices
import CoreGraphics

enum AccessibilityPermission {
    static var isGranted: Bool { AXIsProcessTrusted() }

    /// Shows the system "allow Collide to control this computer" prompt if needed.
    @discardableResult
    static func request() -> Bool {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    static func openSettings() { PrivacyPane.accessibility.open() }
}

/// Input Monitoring: needed later to see which modifier is held while dragging.
enum InputMonitoringPermission {
    static var isGranted: Bool { CGPreflightListenEventAccess() }
    static func request() { _ = CGRequestListenEventAccess() }
}

/// Screen Recording (optional): live window thumbnails in previews.
enum ScreenRecordingPermission {
    static var isGranted: Bool { CGPreflightScreenCaptureAccess() }
    static func request() { _ = CGRequestScreenCaptureAccess() }
}

enum PrivacyPane: String {
    case accessibility = "Privacy_Accessibility"
    case inputMonitoring = "Privacy_ListenEvent"
    case screenRecording = "Privacy_ScreenCapture"

    func open() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(rawValue)") {
            NSWorkspace.shared.open(url)
        }
    }
}
