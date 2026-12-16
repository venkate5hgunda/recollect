// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "Recollect",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "RecollectCore", targets: ["RecollectCore"]),
        .executable(name: "Recollect", targets: ["RecollectApp"]),
        .executable(name: "recollect-cli", targets: ["RecollectCLI"])
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.12.1")
    ],
    targets: [
        .target(
            name: "RecollectCore",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift")],
            path: "src/RecollectCore"
        ),
        .executableTarget(
            name: "RecollectApp",
            dependencies: ["RecollectCore"],
            path: "src/RecollectApp",
            resources: [.copy("Resources/Brand")],
            linkerSettings: [.linkedFramework("AVKit")]
        ),
        .executableTarget(
            name: "RecollectCLI",
            dependencies: ["RecollectCore"],
            path: "src/RecollectCLI"
        ),
        .testTarget(
            name: "RecollectCoreTests",
            dependencies: ["RecollectCore", .product(name: "GRDB", package: "GRDB.swift")],
            path: "tests/RecollectCoreTests"
        ),
        .testTarget(
            name: "RecollectAppTests",
            dependencies: ["RecollectApp", "RecollectCore"],
            path: "tests/RecollectAppTests",
            resources: [.copy("Fixtures")]
        )
    ]
)
