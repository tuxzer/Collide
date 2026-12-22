import AppKit
import CollideCore
import Security

/// Keeps Collide up to date from its GitHub releases: checks a few times a
/// day, and installs when you click Update or once the Mac has been idle for
/// a while.
@MainActor
final class Updater: ObservableObject {
    enum Status: Equatable {
        case idle, checking, upToDate, installing
        case failed(String)
    }

    @Published private(set) var status: Status = .idle
    /// A newer release than the one running, if the last check found one.
    @Published private(set) var available: AppRelease?

    let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"

    private let store: SettingsStore
    /// False while Collide's own windows are open, so an automatic update
    /// never closes something you're looking at.
    var canRestart: () -> Bool = { true }

    private var timer: Timer?
    private var nextCheck = Date().addingTimeInterval(15)
    /// Automatic installs get one try per check, so a failure can't repeat every minute.
    private var triedInstall = false

    private static let checkInterval: TimeInterval = 6 * 3600
    private static let retryInterval: TimeInterval = 3600
    private static let idleBeforeInstall: TimeInterval = 5 * 60

    init(store: SettingsStore) { self.store = store }

    func start() {
        // Builds made on your own Mac can't be replaced by a release (the
        // signatures differ), so they don't look for updates by themselves.
        guard !UpdateInstaller.isLocalBuild else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer?.tolerance = 20
    }

    private func tick() {
        guard store.settings.updateAutomatically, status != .checking, status != .installing else { return }
        if available != nil, !triedInstall, canRestart(), Self.idleTime >= Self.idleBeforeInstall {
            triedInstall = true
            Task { await install() }
        } else if Date() >= nextCheck {
            Task { await check() }
        }
    }

    /// Seconds since the last mouse or keyboard input.
    private static var idleTime: TimeInterval {
        guard let any = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
    }

    func check() async {
        guard status != .checking, status != .installing else { return }
        status = .checking
        do {
            let latest = try await UpdateInstaller.latestRelease(from: UpdateInstaller.feed)
            available = AppVersion(currentVersion).map { latest.version > $0 } == true ? latest : nil
            triedInstall = false
            nextCheck = Date().addingTimeInterval(Self.checkInterval)
            status = available == nil ? .upToDate : .idle
        } catch {
            Log.info("update check: \(error.localizedDescription)")
            nextCheck = Date().addingTimeInterval(Self.retryInterval)
            status = .failed(error.localizedDescription)
        }
    }

    /// Installs the available release and restarts Collide. Returns only if it failed.
    func install() async {
        guard let release = available, status != .checking, status != .installing else { return }
        status = .installing
        do {
            try await UpdateInstaller.install(release)
            try UpdateInstaller.relaunchAfterExit()
            NSApp.terminate(nil)
        } catch {
            Log.info("update install: \(error.localizedDescription)")
            status = .failed(error.localizedDescription)
        }
    }
}

struct UpdateError: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// The steps of an update, without any UI.
enum UpdateInstaller {
    static let feed = URL(string: "https://api.github.com/repos/tuxzer/collide/releases/latest")!

    static func latestRelease(from feed: URL) async throws -> AppRelease {
        let data = try await fetch(feed)
        guard let release = AppRelease(json: data) else {
            throw UpdateError("The latest release has no download yet. Try again in a few minutes.")
        }
        return release
    }

    /// Downloads the release, checks it, and swaps it in for the running app.
    static func install(_ release: AppRelease) async throws {
        let app = Bundle.main.bundleURL
        guard !isLocalBuild else {
            throw UpdateError("This copy was built locally, so it can't update itself. Install a release from GitHub.")
        }
        // macOS runs apps opened straight from Downloads out of a read-only copy.
        guard !app.path.contains("/AppTranslocation/"),
              FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
            throw UpdateError("Move Collide to your Applications folder, open it from there, and try again.")
        }

        let zipData = try await fetch(release.download)
        // On the app's own volume, so the final swap is a rename.
        let work = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                               appropriateFor: app, create: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let zip = work.appendingPathComponent("update.zip")
        try zipData.write(to: zip)
        try run("/usr/bin/ditto", ["-x", "-k", zip.path, work.path])

        let new = work.appendingPathComponent("Collide.app")
        try verify(new, is: release.version)
        _ = try FileManager.default.replaceItemAt(app, withItemAt: new)
        Log.info("updated to \(release.version)")
    }

    /// Opens the app again as soon as this process is gone.
    static func relaunchAfterExit() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; exec /usr/bin/open \"$2\"",
                       "sh", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath]
        try p.run()
    }

    // MARK: Signature

    /// True for ad-hoc signed or unsigned builds, which have no lasting identity to match updates against.
    static let isLocalBuild: Bool = {
        guard let me = try? runningCode() else { return true }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(me, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let certificates = (info as? [CFString: Any])?[kSecCodeInfoCertificates] as? [Any] else { return true }
        return certificates.isEmpty
    }()

    /// The new app must meet the running app's own signing requirement. That
    /// proves it came from the same signer, and it's the same test macOS uses
    /// to decide whether the Accessibility permission still applies.
    private static func verify(_ new: URL, is version: AppVersion) throws {
        var requirement: SecRequirement?
        var code: SecStaticCode?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        guard SecCodeCopyDesignatedRequirement(try runningCode(), [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCreateWithPath(new as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else {
            throw UpdateError("The download isn't signed by the same developer, so it wasn't installed.")
        }
        let plist = NSDictionary(contentsOf: new.appendingPathComponent("Contents/Info.plist"))
        guard let found = plist?["CFBundleShortVersionString"] as? String, AppVersion(found) == version else {
            throw UpdateError("The download isn't version \(version), so it wasn't installed.")
        }
    }

    private static func runningCode() throws -> SecStaticCode {
        var me: SecCode?
        var onDisk: SecStaticCode?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
              SecCodeCopyStaticCode(me, [], &onDisk) == errSecSuccess, let onDisk else {
            throw UpdateError("Collide couldn't read its own signature.")
        }
        return onDisk
    }

    // MARK: Helpers

    private static func fetch(_ url: URL) async throws -> Data {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw UpdateError(http.statusCode == 404
                ? "No releases found on GitHub."
                : "GitHub answered with an error (\(http.statusCode)). Try again later.")
        }
        return data
    }

    private static func run(_ tool: String, _ arguments: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = arguments
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw UpdateError("The download couldn't be opened.") }
    }
}

/// `Collide --update-from <url>` installs the release that URL describes and
/// restarts, without any UI. scripts/test-update.sh uses it; the signature
/// check applies as usual.
@MainActor
enum UpdateCommand {
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--update-from"), i + 1 < args.count,
              let feed = URL(string: args[i + 1]) else { return false }
        Task {
            do {
                try await UpdateInstaller.install(UpdateInstaller.latestRelease(from: feed))
                try UpdateInstaller.relaunchAfterExit()
                exit(0)
            } catch {
                print(error.localizedDescription)
                exit(1)
            }
        }
        RunLoop.main.run()
        return true
    }
}
