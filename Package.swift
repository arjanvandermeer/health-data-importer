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
        .library(
            name: "HealthDataImporterAppSupport",
            targets: ["HealthDataImporterAppSupport"]
        ),
        .executable(
            name: "health-data-importer",
            targets: ["HealthDataImporter"]
        )
    ],
    targets: [
        .target(
            name: "HealthDataImporterCore",
            resources: [
                .process("Resources")
            ]
        ),
        .target(
            name: "HealthDataImporterCLIKit",
            dependencies: ["HealthDataImporterCore"]
        ),
        .target(
            name: "HealthDataImporterAppSupport",
            dependencies: ["HealthDataImporterCore"]
        ),
        .executableTarget(
            name: "HealthDataImporter",
            dependencies: ["HealthDataImporterCLIKit"]
        ),
        .testTarget(
            name: "HealthDataImporterTests",
            dependencies: ["HealthDataImporterCore"]
        ),
        .testTarget(
            name: "HealthDataImporterCLIKitTests",
            dependencies: ["HealthDataImporterCLIKit", "HealthDataImporterCore"]
        ),
        .testTarget(
            name: "HealthDataImporterAppSupportTests",
            dependencies: ["HealthDataImporterAppSupport", "HealthDataImporterCore"]
        ),
    ]
)
