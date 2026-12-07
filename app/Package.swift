// swift-tools-version: 6.2
import Foundation
import PackageDescription

let lib = ProcessInfo.processInfo.environment["ZWEI_LIB_DIR"] ?? "../target/release"

let package = Package(
    name: "Zwei",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "CZwei", path: "Sources/CZwei"),
        .executableTarget(
            name: "Zwei",
            dependencies: ["CZwei"],
            path: "Sources/Zwei",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .unsafeFlags(["-L", lib]),
                .linkedLibrary("zwei_core"),
                .linkedLibrary("sqlite3"),
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("IOKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("UserNotifications"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("Quartz"),
            ]
        ),
    ]
)
