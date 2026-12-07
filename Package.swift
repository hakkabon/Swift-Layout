// swift-tools-version: 6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "SwiftLayout",
    platforms: [
        .iOS(.v15),
        .macOS(.v12),
        .macCatalyst(.v15)
    ],
    products: [
        .library(name: "SwiftLayout", targets: ["SwiftLayout"])
    ],
    dependencies: [],
    targets: [
        // The Swift Wrapper Source Target
        .target(
            name: "SwiftLayout",
            dependencies: ["LayoutFFI"]
        ),
        // Unit tests plus coordinator/rendering snapshots. The suite covers
        // id stability, route normalization, labels, segments, placement,
        // and a real layout call through the FFI boundary. Snapshots live in
        // Tests/Snapshots; refresh them deliberately with UPDATE_SNAPSHOTS=1.
        .testTarget(
            name: "SwiftLayoutTests",
            dependencies: ["SwiftLayout"]
        ),
        // The Auto-Injected Binary Target
        .binaryTarget(
            name: "LayoutFFI",
            url: "https://github.com/hakkabon/Layout/releases/download/v0.0.6/Layout.xcframework.zip",
            checksum: "6738e9b40aa72bca3faaf60c4ef85d8d0529d53ca8af970d8166f6d119a73103"
        )
    ]
)
