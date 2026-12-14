// swift-tools-version: 6.4
import Foundation
import PackageDescription

// scripts/build.sh selects the shipped native renderer. Plain SwiftPM builds
// can still omit the flag to compare the original SwiftUI row.
let lyricsExperiment = ProcessInfo.processInfo.environment["VALORA_LYRICS_EXPERIMENT"] == "1"

// Valora: Swift 6 language mode migration of the Alcove music revival sources.
// Deployment baseline is macOS 27.0; no compatibility layer for older systems.
let package = Package(
    name: "Valora",
    platforms: [.macOS("27.0")],
    products: [
        .executable(name: "Valora", targets: ["Valora"])
    ],
    targets: [
        .target(name: "ReferenceCore"),
        .target(
            name: "NativeBridge",
            publicHeadersPath: "include",
            cSettings: [.unsafeFlags(["-fobjc-arc"])],
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("IOKit"),
                .linkedFramework("IOBluetooth"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("AppKit")
            ]
        ),
        .executableTarget(
            name: "Valora",
            dependencies: [
                "NativeBridge", "ReferenceCore"
            ],
            // package.py copies these directly into Contents/Resources.
            // Debug tests read the same JSON files relative to #filePath.
            exclude: ["Resources/SolarTerms"],
            resources: [.copy("Resources/Notch/ChatGPTMark.png")],
            // Development-only verification suites, audits and preview surfaces
            // are compiled out of release builds. The users' release app must
            // not contain their implementations or executable entry points.
            swiftSettings: [
                .define("VALORA_DEVELOPMENT", .when(configuration: .debug))
            ] + (lyricsExperiment ? [.define("VALORA_LYRICS_EXPERIMENT")] : []),
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("CoreBluetooth"),
                .linkedFramework("EventKit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AVKit")
            ]
        ),
        .testTarget(name: "ReferenceCoreTests", dependencies: ["ReferenceCore"],
                    exclude: ["Fixtures/qq-qrc-studio.hex"]),
        .testTarget(name: "ValoraTests", dependencies: ["Valora", "ReferenceCore"],
                    exclude: ["Fixtures/range_http_server.py"],
                    swiftSettings: lyricsExperiment ? [.define("VALORA_LYRICS_EXPERIMENT")] : [])
    ],
    swiftLanguageModes: [.v6]
)
