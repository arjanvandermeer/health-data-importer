import Foundation
import Testing
@testable import HealthDataImporterCore

@Test func parsesConfiguredLLMProviderAliases() {
    #expect(LLMProvider(configuredValue: "open-router") == .openRouter)
    #expect(LLMProvider(configuredValue: "remote") == .openRouter)
    #expect(LLMProvider(configuredValue: "Apple Foundation Models") == .appleFoundation)
    #expect(LLMProvider(configuredValue: "foundationmodels") == .appleFoundation)
    #expect(LLMProvider(configuredValue: "unknown-provider") == nil)
}

@Test func envLoaderReadsProviderFromNearestEnvFile() throws {
    let fileManager = FileManager.default
    let root = fileManager.temporaryDirectory
        .appendingPathComponent("health-data-importer-envloader-\(UUID().uuidString)", isDirectory: true)
    let nested = root.appendingPathComponent("nested", isDirectory: true)
    try fileManager.createDirectory(at: nested, withIntermediateDirectories: true)
    try """
    LLM_PROVIDER=apple-foundation
    OPENROUTER_PROXY_AUTH_TOKEN=proxy-token-from-env-file
    """.write(
        to: root.appendingPathComponent(".env"),
        atomically: true,
        encoding: .utf8
    )

    defer {
        try? fileManager.removeItem(at: root)
    }

    let configuration = EnvLoader.loadLLMConfiguration(
        sourceFilePath: nested.appendingPathComponent("report.pdf").path,
        environment: [:]
    )

    #expect(configuration.provider == .appleFoundation)
    #expect(configuration.proxyAuthToken == "proxy-token-from-env-file")
}

@Test func envLoaderPreservesAnExplicitlyBlankPromptOverride() {
    let configuration = EnvLoader.loadLLMConfiguration(
        environment: ["LLM_PROMPT_PATH": "  \t"]
    )

    #expect(configuration.promptOverridePath == "  \t")
    #expect(throws: PromptResolverError.explicitOverrideEmpty(path: "<configured value>")) {
        try PromptResolver.resolve(for: configuration)
    }
}
