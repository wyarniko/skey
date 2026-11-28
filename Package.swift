// swift-tools-version: 6.0
import PackageDescription

let swift5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "skey",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "skey", targets: ["skey"]),
        .executable(name: "skeyctl", targets: ["skeyctl"]),
    ],
    targets: [
        // Pure logic: config, key model, label generation, grid geometry, hotkey matching.
        // Foundation + CoreGraphics + Combine only, no AppKit. Fully unit-tested.
        .target(name: "SkeyCore", swiftSettings: swift5),
        // macOS integration: event tap, key translation, mouse synthesis, Accessibility scanning.
        .target(name: "SkeyPlatform", dependencies: ["SkeyCore"], swiftSettings: swift5),
        // Click-through overlay windows that draw hints, grid, scroll frames and HUD.
        .target(name: "SkeyOverlay", dependencies: ["SkeyCore", "SkeyPlatform"], swiftSettings: swift5),
        // Mode state machines (hints, scroll, grid) and the coordinator that routes keys.
        .target(name: "SkeyModes", dependencies: ["SkeyCore", "SkeyPlatform", "SkeyOverlay"], swiftSettings: swift5),
        // The menu bar app: status item, settings, onboarding, URL scheme.
        .executableTarget(
            name: "skey",
            dependencies: ["SkeyCore", "SkeyPlatform", "SkeyOverlay", "SkeyModes"],
            swiftSettings: swift5
        ),
        // Developer CLI: scan a running app's AX tree, find scroll areas, render overlays to PNG.
        // Read-only: never posts events or installs event taps.
        .executableTarget(
            name: "skey-probe",
            dependencies: ["SkeyCore", "SkeyPlatform", "SkeyOverlay"],
            swiftSettings: swift5
        ),
        // Command line tool for Raycast, Karabiner, skhd and scripts: sends `SkeyCommand`s to the running app
        // (distributed notification) or launches it through the skey:// URL scheme.
        .executableTarget(
            name: "skeyctl",
            dependencies: ["SkeyCore"],
            swiftSettings: swift5
        ),
        .testTarget(name: "SkeyCoreTests", dependencies: ["SkeyCore"], swiftSettings: swift5),
        // Pure parts of the platform layer (HID mapping text, layout tables, window matching). Read-only system queries only.
        .testTarget(name: "SkeyPlatformTests", dependencies: ["SkeyCore", "SkeyPlatform"], swiftSettings: swift5),
        // Mode state machines driven with fakes; never opens windows or posts events.
        .testTarget(name: "SkeyModesTests", dependencies: ["SkeyCore", "SkeyPlatform", "SkeyOverlay", "SkeyModes"], swiftSettings: swift5),
        // Pure parts of the app and skeyctl (command handling, Hyperkey lifecycle with a fake remapper, settings
        // validation, argument parsing). Executable targets are imported with @testable; nothing is launched or posted.
        .testTarget(name: "SkeyAppTests", dependencies: ["skey", "skeyctl", "SkeyCore", "SkeyPlatform", "SkeyModes"], swiftSettings: swift5),
    ]
)
