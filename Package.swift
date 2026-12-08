// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Collide",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "Collide", targets: ["Collide"]),
        .library(name: "CollideCore", targets: ["CollideCore"]),
    ],
    targets: [
        // Pure geometry + window model. No AppKit, no Accessibility: builds and
        // tests anywhere. The collision/layout engine (step 2) lives here.
        .target(name: "CollideCore"),
        // The macOS menu bar app: Accessibility permission, window tracking,
        // and (later) applying engine output back to real windows.
        .executableTarget(name: "Collide", dependencies: ["CollideCore"]),
        .testTarget(name: "CollideCoreTests", dependencies: ["CollideCore"]),
    ]
)
