// swift-tools-version: 6.2
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "health-data-importer",
    platforms: [
        .macOS(.v14),
        .iOS(.v17)
    ],
    products: [
        .library(
            name: "HealthDataImporterCore",
            targets: ["HealthDataImporterCore"]
        ),
        .executable(
            name: "health-data-importer",
            targets: ["HealthDataImporter"]
        ),
        .executable(
            name: "HealthDataImporterApp",
            targets: ["HealthDataImporterApp"]
        )
    ],
    targets: [
        .target(
            name: "HealthDataImporterCore",
            resources: [
                .process("Resources")
            ]
        ),
        .executableTarget(
            name: "HealthDataImporter",
            dependencies: ["HealthDataImporterCore"]
        ),
        .executableTarget(
            name: "HealthDataImporterApp",
            dependencies: ["HealthDataImporterCore"],
            resources: [
                .copy("Resources")
            ]
        ),
        .testTarget(
            name: "HealthDataImporterTests",
            dependencies: ["HealthDataImporterCore"]
        ),
    ]
)
