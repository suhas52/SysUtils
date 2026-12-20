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
            name: "RaycastLikeCore",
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
            dependencies: ["RaycastLikeCore"],
            path: "Tests/RaycastLikeTests"
        )
    ]
)
