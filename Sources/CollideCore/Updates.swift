import Foundation

/// A release version such as "1.4.2" (a leading "v" is fine). Anything that
/// isn't plain dotted numbers, like "1.5.0-beta", doesn't parse.
public struct AppVersion: Comparable, CustomStringConvertible, Sendable {
    public let parts: [Int]

    public init?(_ text: String) {
        let t = text.hasPrefix("v") ? String(text.dropFirst()) : text
        let numbers = t.split(separator: ".", omittingEmptySubsequences: false).map { piece in
            piece.allSatisfy { $0.isASCII && $0.isNumber } ? Int(piece) : nil
        }
        guard !numbers.isEmpty, !numbers.contains(nil) else { return nil }
        parts = numbers.compactMap { $0 }
    }

    public var description: String { parts.map(String.init).joined(separator: ".") }

    private func part(_ i: Int) -> Int { i < parts.count ? parts[i] : 0 }

    public static func == (a: AppVersion, b: AppVersion) -> Bool { !(a < b) && !(b < a) }

    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        for i in 0..<max(a.parts.count, b.parts.count) where a.part(i) != b.part(i) {
            return a.part(i) < b.part(i)
        }
        return false
    }
}

/// The part of GitHub's "latest release" answer the updater needs.
public struct AppRelease: Equatable, Sendable {
    public let version: AppVersion
    /// The Collide-<version>.zip download.
    public let download: URL

    /// nil when the answer isn't a release with a Collide zip attached (the
    /// release workflow attaches it a little after creating the release).
    public init?(json: Data) {
        struct Payload: Decodable {
            struct Asset: Decodable { var name: String; var browser_download_url: URL }
            var tag_name: String
            var assets: [Asset]
        }
        guard let p = try? JSONDecoder().decode(Payload.self, from: json),
              let v = AppVersion(p.tag_name),
              let asset = p.assets.first(where: { $0.name == "Collide-\(v).zip" }) else { return nil }
        version = v
        download = asset.browser_download_url
    }
}
