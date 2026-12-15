// swift-tools-version:6.0
//
// SkyDock — a free, open-source live island for the MacBook notch.
//
// Targets
//   SkyDockKit          Platform-independent logic (parsers, transforms, IPC protocol,
//                       timers, geometry). Builds and is unit-tested on macOS and Linux.
//   SkyDockApp          The macOS menu-bar/notch application (AppKit + SwiftUI). Its binary is
//                       renamed to "SkyDock" inside the .app bundle by scripts/build-app.sh.
//   SkyDockCLI          Command-line companion, product `skydock` (`skydock notify`, `skydock run`, `skydock chat`…).
//
// Target and directory names differ by more than letter case on purpose: macOS file systems are
// case-insensitive, so "SkyDock" and "skydock" would collide.
//   SkyDockMediaBridge  Tiny Objective-C dylib that reads Now Playing state through
//                       MediaRemote when hosted by the system Perl interpreter
//                       (required on macOS 15.4+ where MediaRemote is entitlement-gated).
//   SkyDockDaemonCore   The agent hub's engine (macOS): SQLite store, ACP agent pool, MCP and
//                       A2A services, automations. Linked into `skydockd`.
//   SkyDockDaemon       Product `skydockd`, the background service the app starts as a LaunchAgent.

import PackageDescription

var products: [Product] = [
    .library(name: "SkyDockKit", targets: ["SkyDockKit"]),
    .executable(name: "skydock", targets: ["SkyDockCLI"]),
]

var targets: [Target] = [
    .target(
        name: "SkyDockKit",
        path: "Sources/SkyDockKit"
    ),
    .executableTarget(
        name: "SkyDockCLI",
        dependencies: ["SkyDockKit"],
        path: "Sources/SkyDockCLI"
    ),
    .testTarget(
        name: "SkyDockKitTests",
        dependencies: ["SkyDockKit"],
        path: "Tests/SkyDockKitTests"
    ),
]

#if os(macOS)
products += [
    .executable(name: "SkyDockApp", targets: ["SkyDockApp"]),
    .executable(name: "skydockd", targets: ["SkyDockDaemon"]),
    .library(name: "SkyDockMediaBridge", type: .dynamic, targets: ["SkyDockMediaBridge"]),
]
targets += [
    .executableTarget(
        name: "SkyDockApp",
        dependencies: ["SkyDockKit"],
        path: "Sources/SkyDockApp",
        linkerSettings: [
            .linkedFramework("AppKit"),
            .linkedFramework("SwiftUI"),
            .linkedFramework("IOKit"),
            .linkedFramework("EventKit"),
            .linkedFramework("AVFoundation"),
            .linkedFramework("CoreAudio"),
            .linkedFramework("ServiceManagement"),
            .linkedFramework("Carbon"),
            .linkedFramework("Quartz"),
        ]
    ),
    .target(
        name: "SkyDockDaemonCore",
        dependencies: ["SkyDockKit"],
        path: "Sources/SkyDockDaemonCore",
        linkerSettings: [
            .linkedLibrary("sqlite3"),
            .linkedFramework("IOKit"),
            .linkedFramework("Security"),
            .linkedFramework("CoreServices"),
        ]
    ),
    .executableTarget(
        name: "SkyDockDaemon",
        dependencies: ["SkyDockDaemonCore", "SkyDockKit"],
        path: "Sources/SkyDockDaemon"
    ),
    .testTarget(
        name: "SkyDockDaemonTests",
        dependencies: ["SkyDockDaemonCore", "SkyDockKit"],
        path: "Tests/SkyDockDaemonTests"
    ),
    .target(
        name: "SkyDockMediaBridge",
        path: "Sources/SkyDockMediaBridge",
        cSettings: [
            .unsafeFlags(["-fobjc-arc"]),
        ],
        linkerSettings: [
            .linkedFramework("Foundation"),
        ]
    ),
]
#endif

let package = Package(
    name: "SkyDock",
    platforms: [
        .macOS(.v13),
    ],
    products: products,
    targets: targets,
    // Swift 6 toolchain (Swift Testing needs it), Swift 5 language mode until the sources move
    // to strict concurrency checking.
    swiftLanguageModes: [.v5]
)
