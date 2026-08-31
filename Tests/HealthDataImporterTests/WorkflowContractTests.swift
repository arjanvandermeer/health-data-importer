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
    #expect(project.contains("INFOPLIST_KEY_SentryDSN = \"$(SENTRY_DSN)\""))
    #expect(app.contains("SentryImportTelemetry.start()"))
    #expect(home.contains("recordingTelemetry { event in"))
    #expect(home.contains("SentryImportTelemetry.record(event)"))
    #expect(telemetry.contains("options.sendDefaultPii = false"))
    #expect(telemetry.contains("options.attachScreenshot = false"))
    #expect(telemetry.contains("options.attachViewHierarchy = false"))
    #expect(telemetry.contains("options.enableMemoryIntrospection = false"))
    #expect(!telemetry.contains("fileName"))
    #expect(!telemetry.contains("document.text"))
    #expect(!telemetry.contains("patient"))
    #expect(!telemetry.contains("observations"))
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

    let budgetSource = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("Sources/HealthDataImporterCore/AppleFoundationRequestBudget.swift"),
        encoding: .utf8
    )
    #expect(budgetSource.contains("#if compiler(>=6.3)"))
    #expect(budgetSource.contains("extension SystemLanguageModel: AppleFoundationTokenCounting"))
    #expect(budgetSource.contains("counter.tokenCount"))
    #expect(budgetSource.contains("prepareFallback("))
}

@Test func iosArchiveConfigurationContainsAppStoreMetadataAndIcon() throws {
    let repositoryRoot = workflowRepositoryRoot()
    let project = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("iOS/HealthDataImporterIOS.xcodeproj/project.pbxproj"),
        encoding: .utf8
    )
    let iconData = try Data(
        contentsOf: repositoryRoot.appendingPathComponent(
            "iOS/HealthDataImporterIOS/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
        )
    )

    #expect(project.contains("INFOPLIST_KEY_NSHealthShareUsageDescription"))
    #expect(project.contains("INFOPLIST_KEY_NSHealthUpdateUsageDescription"))
    #expect(project.contains("INFOPLIST_KEY_CFBundleIconName = AppIcon;"))
    #expect(project.components(separatedBy: "INFOPLIST_KEY_ITSAppUsesNonExemptEncryption = NO;").count == 3)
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
    #expect(entitlements.contains("<string>NSFileProtectionComplete</string>"))
    #expect(entitlements.contains("<string>CloudKit</string>"))
    #expect(!entitlements.contains("<string>CloudDocuments</string>"))
    #expect(!entitlements.contains("com.apple.developer.ubiquity-container-identifiers"))
    #expect(!entitlements.contains("<key>aps-environment</key>"))
    #expect(!entitlements.contains("com.apple.developer.healthkit.recalibrate-estimates"))
}

@Test func iosArchivesOnlyToEncryptedPrivateCloudKitRecords() throws {
    let repositoryRoot = workflowRepositoryRoot()
    let storeSource = try String(
        contentsOf: repositoryRoot.appendingPathComponent(
            "Sources/HealthDataImporterAppSupport/CloudKitImportedDocumentStore.swift"
        ),
        encoding: .utf8
    )
    let viewModelSource = try String(
        contentsOf: repositoryRoot.appendingPathComponent(
            "Sources/HealthDataImporterAppSupport/ImportViewModel.swift"
        ),
        encoding: .utf8
    )
    let debugEntitlements = try String(
        contentsOf: repositoryRoot.appendingPathComponent(
            "iOS/HealthDataImporterIOS/HealthDataImporterIOS.entitlements"
        ),
        encoding: .utf8
    )

    #expect(storeSource.contains("container.privateCloudDatabase"))
    #expect(!storeSource.contains("container.publicCloudDatabase"))
    #expect(!storeSource.contains("container.sharedCloudDatabase"))
    #expect(!storeSource.contains("record.encryptedValues[Field.fileName]"))
    #expect(storeSource.contains("record.encryptedValues[Field.extractionJSON]"))
    #expect(storeSource.contains("record[Field.documentAsset] = CKAsset"))
    #expect(storeSource.contains("FileProtectionType.complete"))
    #expect(viewModelSource.contains("CloudKitImportArchiveCoordinator.archive"))
    #expect(viewModelSource.contains("CloudKitImportedDocumentStore().scan()"))
    #expect(!viewModelSource.contains("            ImportArchiveCoordinator.archive("))
    #expect(debugEntitlements.contains("<string>NSFileProtectionComplete</string>"))
    #expect(debugEntitlements.contains("<string>CloudKit</string>"))
    #expect(!debugEntitlements.contains("<string>CloudDocuments</string>"))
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
