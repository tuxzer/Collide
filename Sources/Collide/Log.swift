import Foundation
import os

enum Log {
    static let logger = Logger(subsystem: "com.tuxzer.collide", category: "windows")
    /// When on, every window change is also printed to stdout (handy with `swift run`).
    static var verbose = ProcessInfo.processInfo.environment["COLLIDE_VERBOSE"] != nil

    static func info(_ message: @autoclosure () -> String) {
        let m = message()
        logger.info("\(m, privacy: .public)")
        if verbose { print("[collide] \(m)") }
    }
}
