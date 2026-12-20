import Foundation
import Testing

@Test func reviewSelectionReplacesTheAcceptedStatusIcon() throws {
    let source = try String(
        contentsOf: workflowRepositoryRoot().appendingPathComponent("iOS/HealthDataImporterIOS/ImportHomeView.swift"),
        encoding: .utf8
    )
    let start = try #require(source.range(of: "private var validationResults: some View"))
    let end = try #require(source.range(of: "private var decisionActions: some View", range: start.upperBound..<source.endIndex))
    let rows = source[start.lowerBound..<end.lowerBound]
    #expect(rows.contains(".tint(.green)"))
    #expect(rows.contains("showsStatusIcon: observation.decision != .accepted || result.alreadySavedIndices.contains(observation.index)"))
    let rowStart = try #require(source.range(of: "private struct ImportObservationRow: View"))
    let rowEnd = try #require(source.range(of: "private struct WorkflowStageContext: View", range: rowStart.upperBound..<source.endIndex))
    #expect(source[rowStart.lowerBound..<rowEnd.lowerBound].contains("if showsStatusIcon {"))
}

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

@Test func openRouterReviewIsEventDrivenWithDailyRecoveryOnly() throws {
    let workflow = try String(
        contentsOf: workflowRepositoryRoot()
            .appendingPathComponent(".github/workflows/openrouter-pr-review.yml"),
        encoding: .utf8
    )

    #expect(workflow.contains("types: [opened, reopened, synchronize, ready_for_review]"))
    #expect(workflow.contains("New and updated PR heads are reviewed from GitHub events, without polling."))
    #expect(workflow.contains("Daily recovery and stale-issue maintenance only; never restore 15-minute polling."))
    #expect(workflow.components(separatedBy: "cron:").count == 3)
    #expect(workflow.contains("cron: \"7 3 * * *\""))
    #expect(workflow.contains("cron: \"13 2 * * *\""))
    #expect(!workflow.contains("*/15"))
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
    let appEnvironmentScript = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("scripts/generate-ios-app-env.sh"),
        encoding: .utf8
    )
    #expect(project.contains("XCLocalSwiftPackageReference"))
    #expect(project.contains("XCSwiftPackageProductDependency"))
    #expect(project.contains("productName = HealthDataImporterCore"))
    #expect(project.contains("HealthDataImporterCore in Frameworks"))
    #expect(!project.contains("../Sources/HealthDataImporterCore"))
    #expect(appSource.contains("import HealthDataImporterCore"))
    #expect(packageManifest.contains(".process(\"Resources\")"))
    #expect(project.contains("Generate App Environment"))
    #expect(project.contains("generate-ios-app-env.sh"))
    #expect(project.contains("AppEnv.local"))
    #expect(project.contains("require-hosted"))
    #expect(appEnvironmentScript.contains("OPENROUTER_PROXY_AUTH_TOKEN"))
    #expect(appEnvironmentScript.contains("ENVIRON[key]"))
    #expect(!appEnvironmentScript.contains("allowed[\"OPENROUTER_API_KEY\"]"))
    #expect(readme.contains("always uses Apple's `SystemLanguageModel.default` on device"))
    #expect(readme.contains("Xcode Cloud archive"))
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

@Test func iosImportWorkflowContainsImportReviewBeforeHistoricalDocuments() throws {
    let repositoryRoot = workflowRepositoryRoot()
    let appSource = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("iOS/HealthDataImporterIOS/ImportHomeView.swift"),
        encoding: .utf8
    )
    let uiTests = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("iOS/HealthDataImporterIOSUITests/HealthDataImporterIOSUITests.swift"),
        encoding: .utf8
    )
    let project = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("iOS/HealthDataImporterIOS.xcodeproj/project.pbxproj"),
        encoding: .utf8
    )

    for screen in ["UploadScreen", "BeforeAnalysisScreen", "ProcessingScreen", "ImportReviewScreen", "DocumentsScreen", "SummaryScreen"] {
        #expect(appSource.contains("struct \(screen)"))
    }
    let uploadScreen = try #require(appSource.components(separatedBy: "struct UploadScreen").last?
        .components(separatedBy: "struct BeforeAnalysisScreen").first)
    #expect(!uploadScreen.contains("uploadModelDescription"))
    #expect(!uploadScreen.contains(".accessibilityValue("))
    #expect(uploadScreen.contains("minHeight: 58"))
    #expect(uploadScreen.contains("minHeight: 46"))
    #expect(uiTests.contains("testUploadButtonOmitsModelDetailsAndRemainsPrimaryAction"))
    #expect(appSource.contains("Upload Health Document"))
    #expect(appSource.contains("View Uploaded Documents"))
    #expect(appSource.contains("Analyzing health data"))
    #expect(appSource.contains("Analyze Document"))
    #expect(appSource.contains("PROCESSING DATA · DEBUG ENABLED"))
    #expect(appSource.contains("Apple Health compatibility check"))
    #expect(appSource.contains("Delete Document and Values"))
    #expect(appSource.contains("OCR text"))
    #expect(appSource.contains("Model input"))
    #expect(appSource.contains("Model response"))
    #expect(appSource.contains("Untokenized data"))
    #expect(appSource.contains("copy-processing-data-"))
    #expect(appSource.contains("ProcessingDataCopyPolicy.copyableContent"))
    #expect(appSource.contains("UIPasteboard.general.string = copyableContent"))
    #expect(appSource.contains("Copied to clipboard"))
    #expect(appSource.contains(".disabled(copyableContent == nil)"))
    #expect(!appSource.contains("recordAction(\"copy_processing_data"))
    #expect(uiTests.contains("copy-processing-data-"))
    #expect(uiTests.contains("XCTAssertEqual(copy.label, \"Copied\")"))
    #expect(appSource.contains("review-filter-ready"))
    #expect(appSource.contains("review-filter-rejected"))
    #expect(appSource.contains("review-filter-unsupported"))
    #expect(appSource.contains("showProcessingDebugButtons"))
    #expect(appSource.contains("settings.snapshot.processingDebugButtonsEnabled"))
    #expect(appSource.contains("viewModel.acceptReview()"))
    #expect(appSource.contains("viewModel.rejectReview()"))
    #expect(appSource.contains("completionNoticePresentation"))
    #expect(appSource.contains("viewModel.dismissCompletionNotice()"))
    #expect(appSource.contains("accessibilityReduceMotion"))
    #expect(appSource.contains("viewModel.retryImport()"))
    #expect(!appSource.contains("accessibilityIdentifier(\"cancel-upload\")"))
    #expect(appSource.contains("SentryImportTelemetry.recordAction(\"open_settings_from_home\")"))
    #expect(appSource.contains("accessibilityIdentifier(\"home-settings\")"))
    #expect(uiTests.contains("testHomeSettingsActionOpensSettings"))
    #expect(uiTests.contains("app.buttons[\"home-settings\"].tap()"))
    #expect(appSource.contains("viewModel.cancelImport()"))
    #expect(appSource.contains("Button(role: .cancel, action: cancel)"))
    #expect(appSource.contains("Text(\"Cancel Analysis\")"))
    #expect(appSource.contains("state.isProcessing || viewModel.state.isAwaitingAnalysis"))
    #expect(!appSource.contains("accessibilityIdentifier(\"open-settings\")"))
    for screen in ["upload-screen", "before-analysis-screen", "processing-screen", "import-review-screen", "documents-screen", "summary-screen"] {
        #expect(appSource.contains("accessibilityIdentifier(\"\(screen)\")"))
        #expect(uiTests.contains("\"\(screen)\""))
    }
    #expect(uiTests.contains("XCTAttachment(screenshot: app.screenshot())"))
    #expect(project.contains("HealthDataImporterIOSUITests.xctest"))
    #expect(project.contains("com.apple.product-type.bundle.ui-testing"))
}

@Test func iosFigmaCopyDistinguishesOriginalFilesFromImportedHealthData() throws {
    let repositoryRoot = workflowRepositoryRoot()
    let appSource = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("iOS/HealthDataImporterIOS/ImportHomeView.swift"),
        encoding: .utf8
    )
    let uiTests = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("iOS/HealthDataImporterIOSUITests/HealthDataImporterIOSUITests.swift"),
        encoding: .utf8
    )

    #expect(appSource.contains("Delete Document and Values"))
    #expect(appSource.contains("Delete Original Document"))
    #expect(appSource.contains("Delete Analyzed Values"))
    #expect(appSource.contains("The original document will remain available."))
    #expect(appSource.contains("Imported health data is kept."))
    #expect(appSource.contains("Removes the archived original file, extracted data, and health samples added to Apple Health."))
    #expect(!appSource.contains("Remove All Health Data"))
    #expect(!appSource.contains("Remove document"))
    #expect(!appSource.contains("Removing this document also removes access to the original file."))

    let diagnosticHeading = "PROCESSING DATA · DEBUG ENABLED"
    #expect(appSource.contains("static let diagnosticHeading = \"\(diagnosticHeading)\""))
    #expect(appSource.components(separatedBy: "Text(ProcessingDataSheet.diagnosticHeading)").count == 4)
    #expect(!appSource.contains("PROCESSING DATA · VISIBLE WHEN DEBUG IS ON"))
    for label in ["OCR text", "Model input", "Model response", "Untokenized data"] {
        #expect(appSource.contains("case .") && appSource.contains("\"\(label)\""))
    }
    #expect(!appSource.contains("var shortTitle"))
    #expect(!appSource.contains("case .untokenized: \"Untokenized\""))

    #expect(appSource.components(separatedBy: "Label(\"Settings\", systemImage: \"gearshape\")").count == 2)
    #expect(appSource.contains("accessibilityIdentifier(\"home-settings\")"))
    #expect(!appSource.contains("accessibilityIdentifier(\"open-settings\")"))
    #expect(uiTests.contains("testSummaryDestructiveActionsStateTheirScope"))
    #expect(uiTests.contains("testSummaryDestructiveActionsAdaptToDarkModeAndAccessibilityText"))
    #expect(uiTests.contains("testDiagnosticTerminologyMatchesAcrossWorkflowScreens"))
}

@Test func documentProcessingStagesShareApprovedLayoutContract() throws {
    let repositoryRoot = workflowRepositoryRoot()
    let appSource = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("iOS/HealthDataImporterIOS/ImportHomeView.swift"),
        encoding: .utf8
    )
    let uiTests = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("iOS/HealthDataImporterIOSUITests/HealthDataImporterIOSUITests.swift"),
        encoding: .utf8
    )

    for title in ["Before Analysis", "Import Review"] {
        #expect(appSource.contains(".navigationTitle(\"\(title)\")"))
    }
    #expect(appSource.contains(".navigationTitle(state.failure?.documentRecovery == nil ? \"Analyzing\" : \"Before Analysis\")"))
    for contextIdentifier in [
        "before-analysis-document-context",
        "processing-model-metadata"
    ] {
        #expect(appSource.contains("accessibilityIdentifier: \"\(contextIdentifier)\""))
    }
    #expect(appSource.components(separatedBy: "ProcessingDataRows(").count == 4)
    #expect(appSource.contains("ForEach(ProcessingDataSheet.allCases)"))
    #expect(appSource.contains(".disabled(!available)"))
    #expect(appSource.contains("if available"))
    #expect(appSource.contains("badge: context.completeness.isPartial ? \"Partial\" : \"Ready\""))
    #expect(appSource.contains("badge: processingBadge"))
    #expect(appSource.contains("if state.failure?.documentRecovery != nil { return \"Not analyzed\" }"))
    #expect(appSource.contains("case .reading: return \"Reading\""))
    #expect(appSource.contains("case .validatingInput: return \"Checking safety\""))
    #expect(appSource.contains("default: return \"Analyzing\""))
    #expect(appSource.contains(".accessibilityIdentifier(\"review-document-context\")"))
    #expect(!appSource.contains("badge: result.completeness.isPartial ? \"Partial\" : \"Processed\""))
    #expect(uiTests.contains("testDocumentProcessingStagesUseApprovedTitlesContextsAndStatuses"))
    #expect(uiTests.contains("testDiagnosticTerminologyMatchesAcrossWorkflowScreens"))
    #expect(uiTests.contains("rows.map(\\.frame.minY).sorted()"))
}

@Test func auditedContentActionFramesWrapLabelsBeforeButtonStyling() throws {
    let appSource = try String(
        contentsOf: workflowRepositoryRoot()
            .appendingPathComponent("iOS/HealthDataImporterIOS/ImportHomeView.swift"),
        encoding: .utf8
    )

    for identifier in [
        "upload-health-document",
        "view-uploaded-documents",
        "analyze-document",
        "cancel-before-analysis",
        "cancel-analysis",
        "continue-to-import-review",
        "accept-ready-metrics",
        "reject-import"
    ] {
        let identifierSource = ".accessibilityIdentifier(\"\(identifier)\")"
        let identifierRange = try #require(appSource.range(of: identifierSource))
        let buttonStart = try #require(
            appSource.range(
                of: "Button",
                options: .backwards,
                range: appSource.startIndex..<identifierRange.lowerBound
            )
        )
        let buttonSource = appSource[buttonStart.lowerBound..<identifierRange.lowerBound]
        let labelFrame = try #require(buttonSource.range(of: ".frame(maxWidth: .infinity"))
        let buttonStyle = try #require(buttonSource.range(of: ".buttonStyle"))

        #expect(
            labelFrame.lowerBound < buttonStyle.lowerBound,
            "\(identifier) must size its label before applying the button style so the visible control fills the content column."
        )
    }
}

@Test func completedProcessingScenarioKeepsOnDeviceProviderMetadata() throws {
    let source = try String(
        contentsOf: workflowRepositoryRoot()
            .appendingPathComponent("iOS/HealthDataImporterIOS/ImportUITestScenario.swift"),
        encoding: .utf8
    )
    let start = try #require(source.range(of: "case .processingComplete:"))
    let end = try #require(source.range(of: "case .processingReading:", range: start.upperBound..<source.endIndex))
    let scenario = source[start.upperBound..<end.lowerBound]
    #expect(scenario.contains("providerCapability: Self.applePreparation.providerCapability"))
}

@Test func documentsScreenHasNoSettingsRouteButKeepsSorting() throws {
    let source = try String(
        contentsOf: workflowRepositoryRoot()
            .appendingPathComponent("iOS/HealthDataImporterIOS/ImportHomeView.swift"),
        encoding: .utf8
    )
    let start = try #require(source.range(of: "struct DocumentsScreen: View"))
    let end = try #require(source.range(of: "struct SummaryScreen: View", range: start.upperBound..<source.endIndex))
    let documents = source[start.upperBound..<end.lowerBound]
    #expect(!documents.contains("openSettings"))
    #expect(!documents.contains("gearshape"))
    #expect(documents.contains("accessibilityIdentifier(\"documents-sort-order\")"))
    #expect(source.contains("accessibilityIdentifier(\"home-settings\")"))
}

@Test func iosDeveloperSettingsInstallBundledSamplePDFsLocally() throws {
    let repositoryRoot = workflowRepositoryRoot()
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
    let settingsSource = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("iOS/HealthDataImporterIOS/SettingsScreen.swift"),
        encoding: .utf8
    )
    let installer = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("Sources/HealthDataImporterAppSupport/SampleFileInstaller.swift"),
        encoding: .utf8
    )
    let infoPlist = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("iOS/HealthDataImporterIOS/Info.plist"),
        encoding: .utf8
    )
    let uiTests = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("iOS/HealthDataImporterIOSUITests/HealthDataImporterIOSUITests.swift"),
        encoding: .utf8
    )

    #expect(project.contains("lastKnownFileType = folder; name = Samples; path = ../Samples"))
    #expect(project.contains("Samples in Resources"))
    #expect(!project.contains("dummy_health_report.pdf in Resources"))
    #expect(appSource.contains("SettingsScreen("))
    #expect(appSource.contains("settings: settings"))
    #expect(appSource.contains("faceIDLockController: faceIDLockController"))
    #expect(settingsSource.contains("struct SettingsScreen"))
    // #227 replaces the old single debug toggle section with a master-gated group.
    #expect(settingsSource.contains("DEVELOPER TOOLS"))
    #expect(settingsSource.contains("enable-developer-tools"))
    #expect(settingsSource.contains("export-apple-health-data"))
    #expect(settingsSource.contains("Install Sample Files"))
    #expect(settingsSource.contains("Copies bundled fictional reports to this device for testing."))
    #expect(settingsSource.contains("exclamationmark.triangle.fill"))
    #expect(settingsSource.contains("sample-files-installed"))
    #expect(settingsSource.contains("sample-files-install-error"))
    // #210 makes the bundled workbook and HTML samples available alongside PDFs.
    #expect(installer.contains("[\"pdf\", \"html\", \"htm\", \"xlsx\"].contains(url.pathExtension.lowercased())"))
    #expect(installer.contains("values.isRegularFile == true && values.isSymbolicLink != true"))
    #expect(installer.contains("for: .documentDirectory"))
    #expect(installer.contains("FileProtectionType.complete"))
    #expect(installer.contains("isExcludedFromBackup = true"))
    #expect(!installer.contains("ubiquity"))
    #expect(infoPlist.contains("<key>UIFileSharingEnabled</key>"))
    #expect(uiTests.contains("install-sample-files"))
    #expect(uiTests.contains("sample-files-install-error"))
}

@Test func processingVerificationPayloadsStayOutOfTelemetryAndRequireExplicitClipboardAction() throws {
    let repositoryRoot = workflowRepositoryRoot()
    let telemetry = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("iOS/HealthDataImporterIOS/SentryImportTelemetry.swift"),
        encoding: .utf8
    )
    let home = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("iOS/HealthDataImporterIOS/ImportHomeView.swift"),
        encoding: .utf8
    )

    for sensitiveName in ["originalOCRData", "modelInput", "modelResponse", "untokenizedData"] {
        #expect(!telemetry.contains(sensitiveName))
    }
    #expect(home.contains("Button(action: copyContent)"))
    #expect(home.contains("UIPasteboard.general.string = copyableContent"))
    #expect(home.components(separatedBy: "UIPasteboard.general.string =").count == 2)
    #expect(!home.contains("NSPasteboard"))
    #expect(home.contains(".textSelection(.enabled)"))
    #expect(home.contains("SentryImportTelemetry.recordAction(sheet.telemetryAction)"))
}

@Test func iosImportWorkflowDefaultsOnDeviceAndGatesHostedConfiguration() throws {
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
    let settings = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("Sources/HealthDataImporterAppSupport/ImportSettings.swift"),
        encoding: .utf8
    )

    #expect(appSource.contains("settings.configuration(environment:"))
    #expect(settings.contains("provider: .appleFoundation"))
    #expect(settings.contains("model: \"apple-foundation\""))
    #expect(settings.contains("apiKeySource: \"on-device\""))
    #expect(settings.contains("guard modelSelection == .hosted else"))
    #expect(settings.contains("provider: .openRouter"))
    #expect(settings.contains("requiresProxy: true"))
    #expect(appSource.contains("EnvLoader.loadLLMConfiguration"))
    #expect(settings.contains("modelSelection: ImportModelSelection = .appleVision"))
    #expect(settings.contains("provider: .appleVision"))
    #expect(settings.contains("model: \"apple-vision\""))
    #expect(!appSource.contains("cloudflare-worker"))
    #expect(project.contains("IPHONEOS_DEPLOYMENT_TARGET = 26.0"))
    #expect(!project.contains("IPHONEOS_DEPLOYMENT_TARGET = 17.0"))
}

@Test func iosHostedPrivacyCopyUsesImportProvenanceWithoutHardcodedProviderNames() throws {
    let repositoryRoot = workflowRepositoryRoot()
    let settingsScreen = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("iOS/HealthDataImporterIOS/SettingsScreen.swift"),
        encoding: .utf8
    )
    let home = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("iOS/HealthDataImporterIOS/ImportHomeView.swift"),
        encoding: .utf8
    )

    #expect(settingsScreen.contains("HostedModelPrivacyCopy("))
    #expect(settingsScreen.contains(".confirmationMessage"))
    #expect(settingsScreen.contains(".disclosureMessage"))
    #expect(home.contains("providerCapability: viewModel.providerCapability"))
    #expect(home.contains("selectedModelDisplayName: providerCapability.modelName"))
    #expect(home.contains("message: providerCapability.privacyDisclosure"))
    #expect(!home.contains("private var reviewModelDetail"))
    #expect(!home.contains("settings.hostedModel.displayName"))
    #expect(!settingsScreen.contains("sent to Gemini"))
    #expect(!home.contains("sent to Gemini"))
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
    let readme = try String(
        contentsOf: repositoryRoot.appendingPathComponent("README.md"),
        encoding: .utf8
    )
    let infoPlist = try String(
        contentsOf: repositoryRoot.appendingPathComponent("iOS/HealthDataImporterIOS/Info.plist"),
        encoding: .utf8
    )

    #expect(project.contains("sentry-cocoa.git"))
    #expect(project.contains("version = 9.24.0"))
    #expect(project.contains("productName = SentrySwiftUI"))
    #expect(!project.contains("INFOPLIST_KEY_SentryDSN"))
    #expect(project.components(separatedBy: "INFOPLIST_FILE = HealthDataImporterIOS/Info.plist;").count == 3)
    #expect(infoPlist.contains("<key>SentryDSN</key>"))
    #expect(infoPlist.contains("<string>$(SENTRY_DSN)</string>"))
    #expect(infoPlist.contains("<key>GitCommitSHA</key>"))
    #expect(infoPlist.contains("<string>$(CI_COMMIT)</string>"))
    #expect(app.contains("SentryImportTelemetry.start()"))
    #expect(app.contains("SentryImportTelemetry.recordAppLaunch()"))
    #expect(home.contains("SentryImportTelemetry.recorder"))
    #expect(home.contains("Text(AppBuildIdentity.displayName)"))
    #expect(home.contains("import SentrySwiftUI"))
    #expect(home.contains(".sentryTrace(\"Import Home\", waitForFullDisplay: true)"))
    #expect(home.contains("SentrySDK.reportFullyDisplayed()"))
    #expect(home.contains("SentryImportTelemetry.recordAction(\"select_health_document\")"))
    #expect(home.contains("SentryImportTelemetry.recordAppState(telemetryName(for: phase))"))
    #expect(telemetry.contains("options.sendDefaultPii = false"))
    #expect(telemetry.contains("object(forInfoDictionaryKey: \"SentryDSN\")"))
    #expect(!telemetry.contains("private static let dsn = \"https://"))
    #expect(telemetry.contains("static let recorder: @Sendable (ImportTelemetryEvent) -> Void"))
    #expect(telemetry.contains("commit.unicodeScalars.allSatisfy(hexadecimal.contains)"))
    #expect(telemetry.contains("\"app_build\": AppBuildIdentity.buildNumber"))
    #expect(telemetry.contains("\"git_commit\": AppBuildIdentity.shortCommit ?? \"local\""))
    #expect(telemetry.contains("options.attachScreenshot = false"))
    #expect(telemetry.contains("options.attachViewHierarchy = false"))
    #expect(telemetry.contains("options.enableMemoryIntrospection = false"))
    #expect(telemetry.contains("options.enableLogs = true"))
    #expect(telemetry.contains("options.enableMetrics = true"))
    #expect(telemetry.contains("options.sampleRate = 1.0"))
    #expect(telemetry.contains("options.tracesSampleRate = 1.0"))
    #expect(telemetry.contains("options.enableAutoSessionTracking = true"))
    #expect(telemetry.contains("options.enableAppHangTracking = true"))
    #expect(telemetry.contains("options.enableWatchdogTerminationTracking = true"))
    #expect(telemetry.contains("options.enableMetricKit = true"))
    #expect(telemetry.contains("options.enableTimeToFullDisplayTracing = true"))
    #expect(telemetry.contains("options.enableCaptureFailedRequests = true"))
    #expect(telemetry.contains("options.configureProfiling"))
    #expect(telemetry.contains("SentrySDK.startTransaction"))
    #expect(telemetry.contains("operation: \"health.import\""))
    #expect(telemetry.contains("operation: \"ui.action\""))
    #expect(telemetry.contains("SentrySDK.logger.info(\"mobile.app.launched\""))
    #expect(telemetry.contains("SentrySDK.logger.info(\"mobile.app.lifecycle\""))
    #expect(telemetry.contains("SentrySDK.logger.info(\"mobile.ui.action\""))
    #expect(telemetry.contains("SentrySDK.logger.info(\"mobile.health_import\""))
    #expect(telemetry.contains("key: \"mobile.app.launch\""))
    #expect(telemetry.contains("key: \"mobile.app.lifecycle\""))
    #expect(telemetry.contains("key: \"mobile.ui.action\""))
    #expect(telemetry.contains("key: \"health.import.event\""))
    #expect(telemetry.contains("key: \"health.import.stage.duration\""))
    #expect(telemetry.contains("key: \"health.import.duration\""))
    #expect(telemetry.contains("name: \"import.duration\""))
    #expect(telemetry.contains("name: \"stage.\\(stage).duration\""))
    #expect(telemetry.contains("durations[measurement.stage, default: 0] += measurement.durationMilliseconds"))
    #expect(telemetry.contains("unit: MeasurementUnitDuration.millisecond"))
    #expect(telemetry.contains("unit: .millisecond"))
    #expect(telemetry.contains("guard outcome == .failed || outcome == .timedOut else"))
    #expect(telemetry.contains("SentryMessage(formatted: \"Health document import failed\")"))
    #expect(!telemetry.contains("health_import_finished"))
    #expect(!telemetry.contains("SentrySDK.capture(message:"))
    #expect(!telemetry.contains("fileName"))
    #expect(!telemetry.contains("document.text"))
    #expect(!telemetry.contains("patient"))
    #expect(!telemetry.contains("observations"))
    #expect(!telemetry.contains("selectedURL"))
    #expect(readme.contains("Session Replay is intentionally disabled"))
    #expect(readme.contains("Routine launches, successful or cancelled imports, and button activity use"))
    #expect(readme.contains("imports create error events"))
    #expect(readme.contains("Revisit these rates before broad production rollout"))
    #expect(readme.contains("`mobile.app.launch`"))
    #expect(readme.contains("`health.import.stage.duration`"))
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
    let infoPlist = try String(
        contentsOf: repositoryRoot.appendingPathComponent("iOS/HealthDataImporterIOS/Info.plist"),
        encoding: .utf8
    )

    #expect(infoPlist.contains("<key>NSHealthShareUsageDescription</key>"))
    #expect(infoPlist.contains("<key>NSHealthUpdateUsageDescription</key>"))
    #expect(infoPlist.contains("Write only the health measurements you review and approve to Apple Health."))
    #expect(!infoPlist.contains("does not currently write data to Apple Health"))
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

@Test func iosAppRegistersSupportedHealthDocumentsForExternalOpening() throws {
    let repositoryRoot = workflowRepositoryRoot()
    let infoPlistURL = repositoryRoot.appendingPathComponent("iOS/HealthDataImporterIOS/Info.plist")
    let infoPlistData = try Data(contentsOf: infoPlistURL)
    let infoPlist = try #require(
        PropertyListSerialization.propertyList(from: infoPlistData, format: nil) as? [String: Any]
    )
    let documentTypes = try #require(infoPlist["CFBundleDocumentTypes"] as? [[String: Any]])
    let healthDocument = try #require(documentTypes.first)
    let contentTypes = try #require(healthDocument["LSItemContentTypes"] as? [String])
    let home = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent("iOS/HealthDataImporterIOS/ImportHomeView.swift"),
        encoding: .utf8
    )

    #expect(healthDocument["CFBundleTypeRole"] as? String == "Viewer")
    #expect(healthDocument["LSHandlerRank"] as? String == "Alternate")
    #expect(Set(contentTypes) == ["com.adobe.pdf", "public.html", "org.openxmlformats.spreadsheetml.sheet"])
    #expect(home.contains("UTType(filenameExtension: \"xlsx\")"))
    #expect(infoPlist["LSSupportsOpeningDocumentsInPlace"] as? Bool == true)
    #expect(home.contains(".onOpenURL { url in"))
    #expect(home.contains("path = []"))
    #expect(home.contains("viewModel.handleExternalDocument(url)"))
    #expect(
        home.contains(
            "viewModel.handleExternalDocument(url)\n            updateNavigation(for: viewModel.state)"
        )
    )
    #expect(home.contains("SentryImportTelemetry.recordAction(\"external_document_opened\")"))
}

@Test func returningNavigationToHomeAbandonsPendingImportReview() throws {
    let home = try String(
        contentsOf: workflowRepositoryRoot()
            .appendingPathComponent("iOS/HealthDataImporterIOS/ImportHomeView.swift"),
        encoding: .utf8
    )

    #expect(home.contains(".onChange(of: path)"))
    #expect(home.contains("if routes.isEmpty"))
    #expect(home.contains("viewModel.handleNavigationReturnedToHome()"))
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
    let homeSource = try String(
        contentsOf: repositoryRoot.appendingPathComponent(
            "iOS/HealthDataImporterIOS/ImportHomeView.swift"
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
    #expect(storeSource.contains("record.encryptedValues[Field.fileName]"))
    #expect(!storeSource.contains("record[Field.fileName]"))
    #expect(storeSource.contains("record.encryptedValues[Field.contentLength]"))
    #expect(storeSource.contains("record.encryptedValues[Field.contentSHA256]"))
    #expect(storeSource.contains("record.encryptedValues[Field.extractionJSON]"))
    #expect(storeSource.contains("record.encryptedValues[Field.originalRemovedAt]"))
    #expect(storeSource.contains("record.encryptedValues[Field.healthKitReceiptJSON]"))
    #expect(storeSource.contains("record[Field.documentAsset] = CKAsset"))
    #expect(storeSource.contains("FileProtectionType.complete"))
    #expect(viewModelSource.contains("CloudKitImportArchiveCoordinator.archive"))
    #expect(viewModelSource.contains("liveDocumentStore.assertNotDuplicate"))
    #expect(viewModelSource.contains("liveDocumentStore.scan()"))
    #expect(!viewModelSource.contains("            ImportArchiveCoordinator.archive("))
    #expect(homeSource.contains("try await store.retrieve(id: file.id"))
    #expect(homeSource.contains("try await store.removeOriginal(id: file.id)"))
    #expect(homeSource.contains("try await deletionCoordinator.delete(file)"))
    #expect(!homeSource.contains("ImportedFileStore().fileURL"))
    #expect(!homeSource.contains("ImportedFileStore().deleteHealthData"))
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

@Test func iosMobileVitalsDoesNotBecomeAChildOfTheLaunchProfiler() throws {
    let telemetry = try String(
        contentsOf: workflowRepositoryRoot()
            .appendingPathComponent("iOS/HealthDataImporterIOS/SentryImportTelemetry.swift"),
        encoding: .utf8
    )
    // Sentry 9.24 only attaches display measurements to root transactions.
    // Trace-lifecycle launch profiling makes SwiftUI ui.load a child of `launch`.
    #expect(telemetry.contains("$0.profileAppStarts = false"))
    #expect(!telemetry.contains("$0.profileAppStarts = true"))
    #expect(telemetry.contains("options.enableTimeToFullDisplayTracing = true"))
    #expect(telemetry.contains("options.enablePreWarmedAppStartTracing = true"))
}
