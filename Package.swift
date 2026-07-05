// swift-tools-version: 6.2
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "health-data-importer",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(
            name: "health-data-importer",
            targets: ["HealthDataImporter"]
        )
    ],
    targets: [
        .executableTarget(
            name: "HealthDataImporter",
            resources: [
                .process("Resources")
            ]
        ),
        .testTarget(
            name: "HealthDataImporterTests",
            dependencies: ["HealthDataImporter"]
        ),
    ]
)
