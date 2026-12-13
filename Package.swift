// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "DisplayPilot",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "DisplayPilot", targets: ["DisplayPilot"]),
        .executable(name: "dpctl", targets: ["dpctl"]),
        .library(name: "DisplayPilotCore", targets: ["DisplayPilotCore"]),
    ],
    targets: [
        // Thin Objective-C shim around private macOS display APIs
        // (CGVirtualDisplay, DisplayServices, SkyLight, MonitorPanel, IOAVService).
        .target(
            name: "CPrivateAPI",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("Foundation"),
            ]
        ),
        // All display logic. Shared by the menu bar app and the CLI.
        .target(
            name: "DisplayPilotCore",
            dependencies: ["CPrivateAPI"],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("AppKit"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
            ]
        ),
        .executableTarget(
            name: "DisplayPilot",
            dependencies: ["DisplayPilotCore"],
            linkerSettings: [
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreAudio"),
            ]
        ),
        .executableTarget(
            name: "dpctl",
            dependencies: ["DisplayPilotCore"]
        ),
    ]
)
