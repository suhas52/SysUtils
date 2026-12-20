// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "sys-utilities",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "SysUtilities", targets: ["SysUtilities"]),
        .library(name: "SysUtilitiesCore", targets: ["SysUtilitiesCore"])
    ],
    targets: [
        .target(
            name: "SysUtilitiesAudioRT",
            path: "Sources/SysUtilitiesAudioRT",
            linkerSettings: [
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreAudio")
            ]
        ),
        .target(
            name: "SysUtilitiesCore",
            dependencies: ["SysUtilitiesAudioRT"],
            path: "Sources/SysUtilitiesCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("IOKit"),
                .linkedFramework("AVKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("QuickLookThumbnailing"),
                .linkedFramework("Vision")
            ]
        ),
        .executableTarget(
            name: "SysUtilities",
            dependencies: ["SysUtilitiesCore"],
            path: "Sources/SysUtilities"
        ),
        .testTarget(
            name: "SysUtilitiesTests",
            dependencies: ["SysUtilitiesCore", "SysUtilitiesAudioRT"],
            path: "Tests/SysUtilitiesTests"
        )
    ]
)
