// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "EhViewerKit",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(name: "Domain", targets: ["Domain"]),
        .library(name: "Database", targets: ["Database"]),
        .library(name: "EHNetworking", targets: ["EHNetworking"]),
        .library(name: "ReaderCore", targets: ["ReaderCore"]),
        .library(name: "DownloadCore", targets: ["DownloadCore"]),
        .library(name: "Storage", targets: ["Storage"]),
        .library(name: "Features", targets: ["Features"])
    ],
    targets: [
        .target(
            name: "Domain",
            path: "Sources/Domain"
        ),
        .target(
            name: "Database",
            dependencies: ["Domain"],
            path: "Sources/Database",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .target(
            name: "EHNetworking",
            dependencies: ["Domain"],
            path: "Sources/EHNetworking"
        ),
        .target(
            name: "ReaderCore",
            dependencies: ["Domain"],
            path: "Sources/ReaderCore"
        ),
        .target(
            name: "DownloadCore",
            dependencies: ["Domain"],
            path: "Sources/DownloadCore"
        ),
        .target(
            name: "Storage",
            dependencies: ["Domain"],
            path: "Sources/Storage",
            linkerSettings: [.linkedLibrary("z")]
        ),
        .target(
            name: "Features",
            dependencies: ["Domain", "EHNetworking", "ReaderCore", "DownloadCore"],
            path: "Sources/Features"
        ),
        .testTarget(
            name: "DomainTests",
            dependencies: ["Domain"],
            path: "Tests/DomainTests"
        ),
        .testTarget(
            name: "DatabaseTests",
            dependencies: ["Database"],
            path: "Tests/DatabaseTests",
            resources: [.copy("Resources")]
        ),
        .testTarget(
            name: "EHNetworkingTests",
            dependencies: ["EHNetworking", "Domain"],
            path: "Tests/EHNetworkingTests",
            resources: [.copy("Resources")]
        ),
        .testTarget(
            name: "ReaderCoreTests",
            dependencies: ["ReaderCore"],
            path: "Tests/ReaderCoreTests"
        ),
        .testTarget(
            name: "DownloadCoreTests",
            dependencies: ["DownloadCore"],
            path: "Tests/DownloadCoreTests",
            resources: [.copy("Resources")]
        ),
        .testTarget(
            name: "StorageTests",
            dependencies: ["Storage"],
            path: "Tests/StorageTests"
        ),
        .testTarget(
            name: "FeaturesTests",
            dependencies: ["Features"],
            path: "Tests/FeaturesTests",
            resources: [.copy("Resources")]
        )
    ]
)
