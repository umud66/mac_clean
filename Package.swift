// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacClean",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "MacCleanCore", targets: ["MacCleanCore"]),
        .executable(name: "MacClean", targets: ["MacClean"])
    ],
    targets: [
        .target(
            name: "MacCleanCore",
            path: "Sources/MacCleanCore",
            linkerSettings: [
                .linkedFramework("IOKit")
            ]
        ),
        .executableTarget(
            name: "MacClean",
            dependencies: ["MacCleanCore"],
            path: "Sources/MacClean"
        ),
        .testTarget(
            name: "MacCleanCoreTests",
            dependencies: ["MacCleanCore"],
            path: "Tests/MacCleanCoreTests"
        )
    ]
)
