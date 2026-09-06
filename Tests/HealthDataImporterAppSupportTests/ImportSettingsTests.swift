import Foundation
import HealthDataImporterAppSupport
import HealthDataImporterCore
import Testing

@Test func hostedImportModelsExposeStableDisplayNames() {
    #expect(HostedImportModel.allCases.map(\.displayName) == ["Gemini 2.5 Flash-Lite", "Claude Sonnet 5", "GPT-5.4"])
}

@Test func hostedModelPrivacyCopyIsProviderNeutralAcrossModelSelections() {
    let selections = ["Gemini 2.5 Flash Lite", "GPT-4o mini"]

    for selection in selections {
        let copy = HostedModelPrivacyCopy(
            selectedModelDisplayName: selection
        )
        let confirmation = copy.confirmationMessage
        let disclosure = copy.disclosureMessage

        #expect(copy.selectedModelDisplayName == selection)
        #expect(confirmation.contains("A remote language model will process the tokenized document data."))
        #expect(confirmation.localizedCaseInsensitiveContains("tokenization does not guarantee anonymity"))
        #expect(disclosure.contains("Tokenized document data is sent to a remote language model."))
        #expect(disclosure.localizedCaseInsensitiveContains("tokenization is limited"))
        #expect(disclosure.localizedCaseInsensitiveContains("does not guarantee anonymity"))
        #expect(!confirmation.localizedCaseInsensitiveContains(selection))
        #expect(!disclosure.localizedCaseInsensitiveContains(selection))
        #expect(!confirmation.localizedCaseInsensitiveContains("OpenRouter"))
        #expect(!disclosure.localizedCaseInsensitiveContains("OpenRouter"))
    }
}

@MainActor
@Test func importSettingsUsePrivacyPreservingProductDefaults() {
    let suiteName = "ImportSettingsTests.defaults.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let settings = ImportSettingsStore(defaults: defaults)

    #expect(settings.snapshot == ImportSettingsSnapshot())
    #expect(settings.modelSelection == .appleFoundation)
    #expect(settings.enableIntermediateScreen)
    #expect(settings.requireImportReview)
    #expect(!settings.showProcessingDebugButtons)
    #expect(!settings.requireFaceID)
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
    settings.enableIntermediateScreen = false
    settings.requireImportReview = false
    settings.showProcessingDebugButtons = true
    settings.requireFaceID = true

    let reloaded = ImportSettingsStore(defaults: defaults, keyPrefix: prefix)
    #expect(
        reloaded.snapshot == ImportSettingsSnapshot(
            modelSelection: .hosted,
            hostedModel: .gemini,
            enableIntermediateScreen: false,
            requireImportReview: false,
            showProcessingDebugButtons: true,
            requireFaceID: true
        )
    )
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

    #expect(settings.modelSelection == .appleFoundation)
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
    #expect(ImportSettingsSnapshot().configuration(environment: environment).provider == .appleFoundation)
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
