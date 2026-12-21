// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SakuraWallpaperCore",
    platforms: [
        .macOS(.v12)
    ],
    products: [
        .library(name: "SakuraWallpaperCore", targets: ["SakuraWallpaperCore"])
    ],
    targets: [
        .target(
            name: "SakuraWallpaperCore",
            path: "Sources/SakuraWallpaperCore",
            linkerSettings: [
                .linkedFramework("Cocoa"),
                .linkedFramework("AVKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("ImageIO"),
                .linkedFramework("IOKit")
            ]
        ),
        .testTarget(
            name: "SakuraWallpaperCoreTests",
            dependencies: ["SakuraWallpaperCore"],
            path: "Tests/SakuraWallpaperCoreTests"
        )
    ]
)
