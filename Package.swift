// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RaycastLike",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "RaycastLike", targets: ["RaycastLike"]),
        .library(name: "RaycastLikeCore", targets: ["RaycastLikeCore"])
    ],
    targets: [
        .target(
            name: "RaycastLikeAudioRT",
            path: "Sources/RaycastLikeAudioRT",
            linkerSettings: [
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreAudio")
            ]
        ),
        .target(
            name: "RaycastLikeCore",
            dependencies: ["RaycastLikeAudioRT"],
            path: "Sources/RaycastLikeCore",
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
            name: "RaycastLike",
            dependencies: ["RaycastLikeCore"],
            path: "Sources/RaycastLike"
        ),
        .testTarget(
            name: "RaycastLikeTests",
            dependencies: ["RaycastLikeCore", "RaycastLikeAudioRT"],
            path: "Tests/RaycastLikeTests"
        )
    ]
)
