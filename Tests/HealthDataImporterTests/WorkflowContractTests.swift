import Foundation
import Testing

@Test func liveModelCanaryRunsOpenRouterRegressionTests() throws {
    let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let workflowURL = repositoryRoot
        .appendingPathComponent(".github/workflows/live-model-canary.yml")
    let workflow = try String(contentsOf: workflowURL, encoding: .utf8)

    #expect(workflow.contains("LLM_PROVIDER: openrouter"))
    #expect(workflow.contains("swift test --filter liveModel"))
    #expect(!workflow.contains("swift test --filter liveOpenRouter"))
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
