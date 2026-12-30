// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PhotoSweep",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "PhotoSweepCore", targets: ["PhotoSweepCore"]),
        .executable(name: "PhotoSweepApp", targets: ["PhotoSweepApp"])
    ],
    targets: [
        .target(
            name: "PhotoSweepCore",
            dependencies: []
        ),
        .executableTarget(
            name: "PhotoSweepApp",
            dependencies: ["PhotoSweepCore"],
            linkerSettings: [
                .linkedFramework("AVKit")
            ]
        ),
        .testTarget(
            name: "PhotoSweepCoreTests",
            dependencies: ["PhotoSweepCore"]
        )
    ]
)
