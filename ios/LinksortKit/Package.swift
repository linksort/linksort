// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LinksortKit",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "LinksortKit", targets: ["LinksortKit"]),
    ],
    targets: [
        .target(
            name: "LinksortKit",
            path: "Sources/LinksortKit",
            resources: [
                .copy("Resources/Fonts"),
            ],
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency"),
            ]
        ),
        .testTarget(
            name: "LinksortKitTests",
            dependencies: ["LinksortKit"],
            path: "Tests/LinksortKitTests",
            resources: [
                .copy("Fixtures"),
            ]
        ),
    ]
)
