// swift-tools-version: 5.9
import PackageDescription
import Foundation

// Internal TestFlight diagnostic builds opt in through the build environment only.
let internalPerformanceDiagnostics = ProcessInfo.processInfo.environment["ZN_INTERNAL_PERFORMANCE"] == "1"

let package = Package(
    name: "ZnKeyboardCore",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "PinyinCore", targets: ["PinyinCore"])],
    targets: [
        .target(
            name: "PinyinCore",
            exclude: ["Resources"],
            swiftSettings: internalPerformanceDiagnostics ? [.define("ZN_INTERNAL_PERFORMANCE")] : []
        ),
        .executableTarget(name: "footprint", dependencies: ["PinyinCore"]),
        .executableTarget(name: "checks", dependencies: ["PinyinCore"]),
    ]
)
