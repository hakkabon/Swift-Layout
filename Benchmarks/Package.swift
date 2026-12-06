// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LayoutBenchmark",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "layout-benchmark", targets: ["LayoutBenchmark"])
    ],
    dependencies: [
        .package(path: "..")
    ],
    targets: [
        .target(
            name: "LayoutBenchmarkCore",
            dependencies: [
                .product(name: "SwiftLayout", package: "Swift-Layout")
            ],
            path: "Sources/LayoutBenchmarkCore"
        ),
        .executableTarget(
            name: "LayoutBenchmark",
            dependencies: ["LayoutBenchmarkCore"],
            path: "Sources/LayoutBenchmark"
        ),
        .testTarget(
            name: "LayoutBenchmarkCoreTests",
            dependencies: ["LayoutBenchmarkCore"],
            path: "Tests/LayoutBenchmarkCoreTests"
        )
    ]
)
