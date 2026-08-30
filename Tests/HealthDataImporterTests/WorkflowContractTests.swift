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

@Test func pullRequestReviewUsesEventsWithoutContinuousScheduledPolling() throws {
    let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let workflow = try String(
        contentsOf: repositoryRoot
            .appendingPathComponent(".github/workflows/openrouter-pr-review.yml"),
        encoding: .utf8
    )

    #expect(workflow.contains("pull_request_target:"))
    for event in ["opened", "reopened", "synchronize", "ready_for_review"] {
        #expect(workflow.contains("      - \(event)"))
    }
    #expect(workflow.contains("cron: '13 2 * * *'"))
    #expect(!workflow.contains("cron: \"7,22,37,52 * * * *\""))
    #expect(!workflow.contains("name: Dispatch unreviewed pull request heads"))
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
    #expect(appEnvironmentScript.contains("OPENROUTER_PROXY_AUTH_TOKEN"))
    #expect(!appEnvironmentScript.contains("OPENROUTER_API_KEY"))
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
