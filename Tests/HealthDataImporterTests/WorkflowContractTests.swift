import Foundation
import Testing

@Test func liveModelCanaryRunsFullOpenRouterAndSelectableProviderParityTests() throws {
    let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let workflowURL = repositoryRoot
        .appendingPathComponent(".github/workflows/live-model-canary.yml")
    let workflow = try String(contentsOf: workflowURL, encoding: .utf8)

    #expect(workflow.contains("providers:"))
    #expect(workflow.contains("openrouter,apple-foundation"))
    #expect(workflow.contains("secrets.OPENROUTER_GITHUBPR_APIKEY"))
    #expect(workflow.contains("LIVE_OPENROUTER_REGRESSION_TESTS=1"))
    #expect(workflow.contains("liveModelNormalSampleRegression|liveModelOutOfRangeSampleRegression"))
    #expect(workflow.contains("swift test --filter liveModelProviderParityRegression"))
    #expect(workflow.contains("SKIPPED: full OpenRouter live regressions"))
    #expect(workflow.contains("SKIPPED: Apple Foundation live parity"))
}

@Test func iosProjectConsumesTheLocalCorePackageWithoutMirroredSources() throws {
    let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let project = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("iOS/HealthDataImporterIOS.xcodeproj/project.pbxproj"),
        encoding: .utf8
    )
    let appSource = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("iOS/HealthDataImporterIOS/ImportHomeView.swift"),
        encoding: .utf8
    )
    let packageManifest = try String(
        contentsOf: repositoryRoot.appendingPathComponent("Package.swift"),
        encoding: .utf8
    )
    let readme = try String(
        contentsOf: repositoryRoot.appendingPathComponent("README.md"),
        encoding: .utf8
    )
    #expect(project.contains("XCLocalSwiftPackageReference"))
    #expect(project.contains("XCSwiftPackageProductDependency"))
    #expect(project.contains("productName = HealthDataImporterCore"))
    #expect(project.contains("HealthDataImporterCore in Frameworks"))
    #expect(!project.contains("../Sources/HealthDataImporterCore"))
    #expect(appSource.contains("import HealthDataImporterCore"))
    #expect(packageManifest.contains(".process(\"Resources\")"))
    #expect(!project.contains("Generate App Environment"))
    #expect(!project.contains("AppEnv.local"))
    #expect(readme.contains("always uses Apple's `SystemLanguageModel.default` on device"))
    #expect(!readme.contains("For local simulator runs, an app-target build phase"))
}

@Test func iosImportWorkflowUsesCancellableAppSupportInsteadOfViewOwnedState() throws {
    let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let project = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("iOS/HealthDataImporterIOS.xcodeproj/project.pbxproj"),
        encoding: .utf8
    )
    let appSource = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("iOS/HealthDataImporterIOS/ImportHomeView.swift"),
        encoding: .utf8
    )
    let packageManifest = try String(
        contentsOf: repositoryRoot.appendingPathComponent("Package.swift"),
        encoding: .utf8
    )

    #expect(packageManifest.contains("HealthDataImporterAppSupport"))
    #expect(project.contains("HealthDataImporterAppSupport in Frameworks"))
    #expect(appSource.contains("import HealthDataImporterAppSupport"))
    #expect(appSource.contains("ImportViewModel"))
    #expect(appSource.contains("viewModel.cancelImport()"))
    #expect(!appSource.contains("@State private var isProcessing"))
    #expect(!appSource.contains("filenameExtension: \"doc\""))
    #expect(!appSource.contains("Text(resultText)"))
}

@Test func iosImportWorkflowAlwaysUsesTheOnDeviceAppleModel() throws {
    let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let appSource = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("iOS/HealthDataImporterIOS/ImportHomeView.swift"),
        encoding: .utf8
    )
    let project = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("iOS/HealthDataImporterIOS.xcodeproj/project.pbxproj"),
        encoding: .utf8
    )

    #expect(appSource.contains("provider: .appleFoundation"))
    #expect(appSource.contains("model: \"apple-foundation\""))
    #expect(appSource.contains("apiKeySource: \"on-device\""))
    #expect(!appSource.contains("EnvLoader.loadLLMConfiguration"))
    #expect(!appSource.contains("cloudflare-worker"))
    #expect(project.contains("IPHONEOS_DEPLOYMENT_TARGET = 26.0"))
    #expect(!project.contains("IPHONEOS_DEPLOYMENT_TARGET = 17.0"))
}

@Test func iosSentryTelemetryIsBuildConfiguredAndExcludesHealthData() throws {
    let repositoryRoot = workflowRepositoryRoot()
    let project = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("iOS/HealthDataImporterIOS.xcodeproj/project.pbxproj"),
        encoding: .utf8
    )
    let telemetry = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("iOS/HealthDataImporterIOS/SentryImportTelemetry.swift"),
        encoding: .utf8
    )
    let app = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("iOS/HealthDataImporterIOS/HealthDataImporterIOSApp.swift"),
        encoding: .utf8
    )
    let home = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("iOS/HealthDataImporterIOS/ImportHomeView.swift"),
        encoding: .utf8
    )

    #expect(project.contains("sentry-cocoa.git"))
    #expect(project.contains("version = 9.24.0"))
    #expect(project.components(separatedBy: "INFOPLIST_FILE = HealthDataImporterIOS/Info.plist;").count == 3)
    let infoPlist = try String(
        contentsOf: repositoryRoot.appendingPathComponent("iOS/HealthDataImporterIOS/Info.plist"),
        encoding: .utf8
    )
    #expect(infoPlist.contains("<key>GitCommitSHA</key>"))
    #expect(infoPlist.contains("<string>$(CI_COMMIT)</string>"))
    #expect(infoPlist.contains("<key>SentryDSN</key>"))
    #expect(infoPlist.contains("<string>$(SENTRY_DSN)</string>"))
    #expect(app.contains("SentryImportTelemetry.start()"))
    #expect(home.contains("recordingTelemetry(with: SentryImportTelemetry.recorder)"))
    #expect(home.contains("Text(AppBuildIdentity.displayName)"))
    #expect(telemetry.contains("static let recorder: @Sendable (ImportTelemetryEvent) -> Void"))
    #expect(telemetry.contains("String(commit.prefix(7))"))
    #expect(telemetry.contains("\"app_build\": AppBuildIdentity.buildNumber"))
    #expect(telemetry.contains("\"git_commit\": AppBuildIdentity.shortCommit ?? \"local\""))
    #expect(telemetry.contains("options.sendDefaultPii = false"))
    #expect(telemetry.contains("options.attachScreenshot = false"))
    #expect(telemetry.contains("options.attachViewHierarchy = false"))
    #expect(telemetry.contains("options.enableMemoryIntrospection = false"))
    #expect(!telemetry.contains("fileName"))
    #expect(!telemetry.contains("document.text"))
    #expect(!telemetry.contains("patient"))
    #expect(!telemetry.contains("observations"))
}

@Test func iosAssetCatalogDefinesAccentColor() throws {
    let accentColor = try String(
        contentsOf: workflowRepositoryRoot()
            .appendingPathComponent("iOS/HealthDataImporterIOS/Assets.xcassets/AccentColor.colorset/Contents.json"),
        encoding: .utf8
    )

    #expect(accentColor.contains("\"idiom\" : \"universal\""))
    #expect(accentColor.contains("\"color-space\" : \"srgb\""))
}

@Test func repositoryIgnoresLocalWorktreeContainer() throws {
    let gitignore = try String(
        contentsOf: workflowRepositoryRoot().appendingPathComponent(".gitignore"),
        encoding: .utf8
    )

    #expect(gitignore.components(separatedBy: .newlines).contains("/.worktrees/"))
}

@Test func qualityGateUsesAnIsolatedXcodeDerivedDataDirectory() throws {
    let qualityGate = try String(
        contentsOf: workflowRepositoryRoot().appendingPathComponent("scripts/quality-gate.sh"),
        encoding: .utf8
    )

    #expect(qualityGate.contains("mktemp -d \"${TMPDIR:-/tmp}/health-data-importer-quality-derived-data.XXXXXX\""))
    #expect(qualityGate.contains("trap cleanup EXIT"))
    #expect(qualityGate.contains("temporary_paths+=(\"$derived_data\")"))
    #expect(!qualityGate.contains("derived_data=\"${TMPDIR:-/tmp}/health-data-importer-quality-derived-data\""))
}

@Test func appleFoundationGenerationOptionsSupportXcode26AndXcode27() throws {
    let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let providerSource = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("Sources/HealthDataImporterCore/AppleFoundationModelProvider.swift"),
        encoding: .utf8
    )

    #expect(providerSource.contains("#if compiler(>=6.4)"))
    #expect(providerSource.contains("GenerationOptions(samplingMode: .greedy"))
    #expect(providerSource.contains("GenerationOptions(sampling: .greedy"))
}

@Test func iosArchiveConfigurationContainsAppStoreMetadataAndIcon() throws {
    let repositoryRoot = workflowRepositoryRoot()
    let project = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("iOS/HealthDataImporterIOS.xcodeproj/project.pbxproj"),
        encoding: .utf8
    )
    let infoPlist = try String(
        contentsOf: repositoryRoot.appendingPathComponent("iOS/HealthDataImporterIOS/Info.plist"),
        encoding: .utf8
    )
    let iconData = try Data(
        contentsOf: repositoryRoot.appendingPathComponent(
            "iOS/HealthDataImporterIOS/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
        )
    )

    #expect(infoPlist.contains("<key>NSHealthShareUsageDescription</key>"))
    #expect(infoPlist.contains("<key>NSHealthUpdateUsageDescription</key>"))
    #expect(infoPlist.contains("<key>CFBundleIconName</key>"))
    #expect(infoPlist.contains("<string>AppIcon</string>"))
    #expect(infoPlist.contains("<key>ITSAppUsesNonExemptEncryption</key>"))
    #expect(infoPlist.contains("<false/>"))
    #expect(project.components(separatedBy: "GENERATE_INFOPLIST_FILE = NO;").count == 3)
    #expect(!project.contains("INFOPLIST_KEY_"))
    #expect(project.contains("ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;"))
    #expect(project.components(separatedBy: "CURRENT_PROJECT_VERSION = 6;").count == 3)
    #expect(pngDimensions(iconData) == [1024, 1024])
}

@Test func iosReleaseEntitlementsUseProductionICloudContainer() throws {
    let entitlements = try String(
        contentsOf: workflowRepositoryRoot().appendingPathComponent(
            "iOS/HealthDataImporterIOS/HealthDataImporterIOSRelease.entitlements"
        ),
        encoding: .utf8
    )

    #expect(entitlements.contains("<key>com.apple.developer.icloud-container-environment</key>"))
    #expect(entitlements.contains("<string>Production</string>"))
    #expect(entitlements.contains("<string>iCloud.com.arjanvandermeer.health-data-importer</string>"))
    #expect(!entitlements.contains("<key>aps-environment</key>"))
    #expect(!entitlements.contains("com.apple.developer.healthkit.recalibrate-estimates"))
}

private func workflowRepositoryRoot() -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
}

private func pngDimensions(_ data: Data) -> [UInt32]? {
    guard data.count >= 24,
          Array(data.prefix(8)) == [137, 80, 78, 71, 13, 10, 26, 10] else {
        return nil
    }

    let width = data[16..<20].reduce(UInt32.zero) { ($0 << 8) | UInt32($1) }
    let height = data[20..<24].reduce(UInt32.zero) { ($0 << 8) | UInt32($1) }
    return [width, height]
}
