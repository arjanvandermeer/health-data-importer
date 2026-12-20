import Foundation
import HealthDataImporterAppSupport
import HealthDataImporterCore
import Testing

@MainActor
@Test func tokenizationDefaultsOnAndPersistsAcrossEveryProvider() {
    let suite = "tokenization.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let prefix = "settings"
    defaults.set("hosted", forKey: "\(prefix).modelSelection")
    let settings = ImportSettingsStore(defaults: defaults, keyPrefix: prefix)
    #expect(settings.tokenizeModelData)
    #expect(ImportSettingsSnapshot().tokenizeModelData)
    let base = LLMConfiguration(apiKey: "secret", proxyAuthToken: "proxy", model: "test", apiKeySource: "test")
    #expect(base.tokenizeModelData)
    for enabled in [false, true] {
        settings.tokenizeModelData = enabled
        for selection in ImportModelSelection.allCases {
            settings.modelSelection = selection
            let reloaded = ImportSettingsStore(defaults: defaults, keyPrefix: prefix)
            #expect(reloaded.tokenizeModelData == enabled)
            let config = reloaded.snapshot.configuration(environment: base)
            #expect(config.tokenizeModelData == enabled)
            #expect(config.apiKey.isEmpty)
            #expect(ImportProviderCapability(configuration: config).tokenizeModelData == enabled)
            if selection == .hosted, !enabled {
                #expect(ImportProviderCapability(configuration: config).processingDetail.contains("Not tokenized"))
            }
        }
    }
    let copy = HostedModelPrivacyCopy(selectedModelDisplayName: "GPT-5.4", tokenizeModelData: false)
    #expect(copy.confirmationMessage == copy.disclosureMessage)
    #expect(copy.disclosureMessage.contains("Original document text, filenames, and health values"))
    #expect(copy.disclosureMessage.contains("without tokenization"))
}

@Test func hostedImportModelsExposeStableDisplayNames() {
    #expect(HostedImportModel.allCases.map(\.displayName) == [
        "Gemini 2.5 Flash-Lite",
        "Gemini 3.8 Flash",
        "Claude Sonnet 5",
        "Claude Sonnet 5.5",
        "GPT-5.4",
        "GPT-6 Luna",
        "GPT-6.1 Sol",
        "o3 Mini",
        "ScaleDown Extract",
        "Cloudflare Clairic"
    ])
}

@Test func providerDisclosureUsesConfiguredModelAndNeverEndpointSecrets() {
    for model in HostedImportModel.allCases {
        let capability = ImportProviderCapability(configuration: LLMConfiguration(
            provider: .openRouter, apiKey: "private-key", model: model.modelID!, apiKeySource: "test"
        ))
        #expect(capability.isHosted)
        #expect(capability.modelName == model.displayName)
        #expect(capability.processingDetail == ImportModelSelection.hosted.processingDetail)
        #expect(!capability.modelName.contains("private-key"))
    }
    let custom = ImportProviderCapability(configuration: LLMConfiguration(
        provider: .openRouter, apiKey: "", model: "vendor/model-v2", apiKeySource: "test"
    ))
    #expect(custom.modelName == "vendor/model-v2")
    let apple = ImportProviderCapability(configuration: LLMConfiguration(
        provider: .appleFoundation, apiKey: "", model: "apple-foundation", apiKeySource: "test"
    ))
    #expect(!apple.isHosted)
    #expect(apple.modelName == "Apple Foundation Models")
    #expect(apple.processingDetail == "On-device · Private")
}

@Test func hostedModelPrivacyCopyNamesTheSelectedDestinationConsistently() {
    let selections = ["Gemini 2.5 Flash-Lite", "Claude Sonnet 5", "GPT-5.4", "GPT-4o mini"]

    for selection in selections {
        let copy = HostedModelPrivacyCopy(
            selectedModelDisplayName: selection
        )
        let confirmation = copy.confirmationMessage
        let disclosure = copy.disclosureMessage

        #expect(copy.selectedModelDisplayName == selection)
        #expect(confirmation == disclosure)
        #expect(disclosure.contains("Tokenized document data is sent to \(selection) through OpenRouter."))
        #expect(disclosure.localizedCaseInsensitiveContains("tokenization is limited"))
        #expect(disclosure.localizedCaseInsensitiveContains("does not guarantee anonymity"))
        #expect(!disclosure.contains("On-device"))
    }
}

@MainActor
@Test func importSettingsUsePrivacyPreservingProductDefaults() {
    let suiteName = "ImportSettingsTests.defaults.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let settings = ImportSettingsStore(defaults: defaults)

    #expect(settings.snapshot == ImportSettingsSnapshot())
    #expect(settings.modelSelection == .appleVision)
    #expect(defaults.object(forKey: "health-data-importer.settings.v1.enableIntermediateScreen") == nil)
    #expect(!settings.enableDeveloperTools)
    #expect(!settings.showProcessingDebugButtons)
    #expect(!settings.snapshot.processingDebugButtonsEnabled)
    #expect(!settings.requireFaceID)
}

@MainActor
@Test func visionSelectionPersistsWithoutMigratingAnExplicitFoundationChoice() {
    let suite = "ImportSettingsTests.vision.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = ImportSettingsStore(defaults: defaults)
    let environment = LLMConfiguration(apiKey: "not-local", proxyAuthToken: "not-local", model: "ignored", apiKeySource: "test")
    let configuration = settings.snapshot.configuration(environment: environment)
    #expect(configuration.provider == .appleVision)
    #expect(configuration.model == "apple-vision")
    #expect(configuration.apiKey.isEmpty)
    #expect(configuration.proxyAuthToken.isEmpty)
    let capability = ImportProviderCapability(configuration: configuration)
    #expect(capability.name == "Apple Vision")
    #expect(!capability.isHosted)
    #expect(capability.privacyDisclosure.contains("No document data is sent"))
    settings.modelSelection = .appleFoundation
    #expect(ImportSettingsStore(defaults: defaults).modelSelection == .appleFoundation)
    settings.modelSelection = .appleVision
    #expect(ImportSettingsStore(defaults: defaults).modelSelection == .appleVision)
}

@MainActor
@Test func importSettingsPersistEveryUserChoice() {
    let suiteName = "ImportSettingsTests.persistence.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let prefix = "test.settings"

    let settings = ImportSettingsStore(defaults: defaults, keyPrefix: prefix)
    settings.modelSelection = .hosted
    settings.hostedModel = .gemini
    defaults.set(true, forKey: "\(prefix).enableIntermediateScreen")
    settings.enableDeveloperTools = true
    settings.showProcessingDebugButtons = true
    settings.requireFaceID = true

    let reloaded = ImportSettingsStore(defaults: defaults, keyPrefix: prefix)
    #expect(defaults.object(forKey: "\(prefix).enableIntermediateScreen") == nil)
    #expect(
        reloaded.snapshot == ImportSettingsSnapshot(
            modelSelection: .hosted,
            hostedModel: .gemini,
            enableDeveloperTools: true,
            showProcessingDebugButtons: true,
            requireFaceID: true
        )
    )
}

@MainActor
@Test func legacyReviewOptOutDoesNotAffectSettings() {
    let suiteName = "ImportSettingsTests.legacyReview.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let prefix = "test.settings"
    let original = ImportSettingsStore(defaults: defaults, keyPrefix: prefix).snapshot

    defaults.set(false, forKey: "\(prefix).requireImportReview")

    #expect(ImportSettingsStore(defaults: defaults, keyPrefix: prefix).snapshot == original)
}

@MainActor
@Test func developerToolsMasterSwitchGatesDebugControlsWithoutForgettingPreference() {
    let suiteName = "ImportSettingsTests.developerTools.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let settings = ImportSettingsStore(defaults: defaults)
    settings.showProcessingDebugButtons = true

    #expect(!settings.snapshot.processingDebugButtonsEnabled)
    settings.enableDeveloperTools = true
    #expect(settings.snapshot.processingDebugButtonsEnabled)
    settings.enableDeveloperTools = false
    #expect(!settings.snapshot.processingDebugButtonsEnabled)
    #expect(settings.showProcessingDebugButtons)
}

@MainActor
@Test func importSettingsIgnoreUnknownPersistedModelValues() {
    let suiteName = "ImportSettingsTests.invalid.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let prefix = "test.settings"
    defaults.set("future-provider", forKey: "\(prefix).modelSelection")
    defaults.set("future-model", forKey: "\(prefix).hostedModel")

    let settings = ImportSettingsStore(defaults: defaults, keyPrefix: prefix)

    #expect(settings.modelSelection == .appleVision)
    #expect(settings.hostedModel.rawValue == "future-model")
    #expect(settings.hostedModel.modelID == nil)
}

@MainActor
@Test(arguments: HostedImportModel.allCases)
func hostedModelsPersistAndRouteExactly(_ model: HostedImportModel) throws {
    let suiteName = "ImportSettingsTests.models.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let settings = ImportSettingsStore(defaults: defaults)
    settings.modelSelection = .hosted
    settings.hostedModel = model
    let reloaded = ImportSettingsStore(defaults: defaults)
    #expect(reloaded.hostedModel == model)
    let environment = LLMConfiguration(
        apiKey: "must-not-be-bundled", proxyAuthToken: "proxy-token", model: "ignored-env-model",
        apiKeySource: "test", endpoint: URL(string: "https://proxy.example/v1/chat/completions")!,
        promptOverridePath: "/test/prompt.txt"
    )
    let configuration = reloaded.snapshot.configuration(environment: environment)
    #expect(configuration.model == model.modelID)
    #expect(configuration.provider == .openRouter)
    #expect(configuration.endpoint == environment.endpoint)
    #expect(configuration.proxyAuthToken == "proxy-token")
    #expect(configuration.apiKey.isEmpty)
    #expect(configuration.requiresProxy)
    #expect(configuration.promptOverridePath == environment.promptOverridePath)
    #expect(ImportSettingsSnapshot().configuration(environment: environment).provider == .appleVision)
}

@MainActor
@Test func unknownHostedSelectionSurvivesUnrelatedSettingsEditsWithoutFallback() {
    let suiteName = "ImportSettingsTests.unavailable.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let prefix = "test.settings"
    defaults.set("hosted", forKey: "\(prefix).modelSelection")
    defaults.set("retired-model", forKey: "\(prefix).hostedModel")
    let settings = ImportSettingsStore(defaults: defaults, keyPrefix: prefix)
    settings.requireFaceID = true
    #expect(settings.modelSelection == .hosted)
    #expect(defaults.string(forKey: "\(prefix).hostedModel") == "retired-model")
    let environment = LLMConfiguration(apiKey: "", model: "ignored", apiKeySource: "test")
    #expect(settings.snapshot.configuration(environment: environment).model.isEmpty)
    settings.hostedModel = .gpt54
    #expect(ImportSettingsStore(defaults: defaults, keyPrefix: prefix).hostedModel == .gpt54)
}
