import Foundation
import HealthDataImporterCore
import Observation

public enum ImportModelSelection: String, CaseIterable, Hashable, Sendable {
    case appleVision
    case appleFoundation
    case hosted

    public var processingDetail: String {
        switch self {
        case .appleVision: "On-device · Private"
        case .appleFoundation: "On-device · Private"
        case .hosted: "Remote · OpenRouter · Tokenized"
        }
    }
}

public struct HostedModelPrivacyCopy: Equatable, Sendable {
    public let selectedModelDisplayName: String
    public let tokenizeModelData: Bool

    public init(selectedModelDisplayName: String, tokenizeModelData: Bool = true) {
        self.selectedModelDisplayName = selectedModelDisplayName
        self.tokenizeModelData = tokenizeModelData
    }

    public var confirmationMessage: String {
        disclosureMessage
    }

    public var disclosureMessage: String {
        guard tokenizeModelData else {
            return "Original document text, filenames, and health values are sent to \(selectedModelDisplayName) through OpenRouter without tokenization."
        }
        return "Tokenized document data is sent to \(selectedModelDisplayName) through OpenRouter. "
            + "Tokenization is limited and does not guarantee anonymity."
    }
}

public struct ImportSettingsSnapshot: Equatable, Sendable {
    public var modelSelection: ImportModelSelection
    public var hostedModel: HostedImportModel
    public var enableIntermediateScreen: Bool
    public var requireImportReview: Bool
    public var enableDeveloperTools: Bool
    public var showProcessingDebugButtons: Bool
    public var requireFaceID: Bool
    public var tokenizeModelData: Bool

    public init(
        modelSelection: ImportModelSelection = .appleVision,
        hostedModel: HostedImportModel = .gemini,
        enableIntermediateScreen: Bool = true,
        requireImportReview: Bool = true,
        enableDeveloperTools: Bool = false,
        showProcessingDebugButtons: Bool = false,
        requireFaceID: Bool = false,
        tokenizeModelData: Bool = true
    ) {
        self.modelSelection = modelSelection
        self.hostedModel = hostedModel
        self.enableIntermediateScreen = enableIntermediateScreen
        self.requireImportReview = requireImportReview
        self.enableDeveloperTools = enableDeveloperTools
        self.showProcessingDebugButtons = showProcessingDebugButtons
        self.requireFaceID = requireFaceID
        self.tokenizeModelData = tokenizeModelData
    }

    public func configuration(environment: LLMConfiguration) -> LLMConfiguration {
        if modelSelection == .appleVision {
            return LLMConfiguration(
                provider: .appleVision, apiKey: "", model: "apple-vision", apiKeySource: "on-device",
                tokenizeModelData: tokenizeModelData
            )
        }
        guard modelSelection == .hosted else {
            return LLMConfiguration(
                provider: .appleFoundation, apiKey: "", model: "apple-foundation", apiKeySource: "on-device",
                tokenizeModelData: tokenizeModelData
            )
        }
        return LLMConfiguration(
            provider: .openRouter,
            apiKey: "",
            proxyAuthToken: environment.proxyAuthToken,
            model: hostedModel.modelID ?? "",
            apiKeySource: "configured proxy",
            endpoint: environment.endpoint,
            promptOverridePath: environment.promptOverridePath,
            requiresProxy: true,
            tokenizeModelData: tokenizeModelData
        )
    }

    public var processingDebugButtonsEnabled: Bool {
        enableDeveloperTools && showProcessingDebugButtons
    }
}

@MainActor
@Observable
public final class ImportSettingsStore {
    public var modelSelection: ImportModelSelection { didSet { persist() } }
    public var hostedModel: HostedImportModel { didSet { persist() } }
    public var enableIntermediateScreen: Bool { didSet { persist() } }
    public var requireImportReview: Bool { didSet { persist() } }
    public var enableDeveloperTools: Bool { didSet { persist() } }
    public var showProcessingDebugButtons: Bool { didSet { persist() } }
    public var requireFaceID: Bool { didSet { persist() } }
    public var tokenizeModelData: Bool { didSet { persist() } }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let keyPrefix: String

    public var snapshot: ImportSettingsSnapshot {
        ImportSettingsSnapshot(
            modelSelection: modelSelection,
            hostedModel: hostedModel,
            enableIntermediateScreen: enableIntermediateScreen,
            requireImportReview: requireImportReview,
            enableDeveloperTools: enableDeveloperTools,
            showProcessingDebugButtons: showProcessingDebugButtons,
            requireFaceID: requireFaceID,
            tokenizeModelData: tokenizeModelData
        )
    }

    public init(
        defaults: UserDefaults = .standard,
        keyPrefix: String = "health-data-importer.settings.v1"
    ) {
        self.defaults = defaults
        self.keyPrefix = keyPrefix
        let fallback = ImportSettingsSnapshot()
        tokenizeModelData = Self.boolValue(
            defaults: defaults,
            key: "\(keyPrefix).tokenizeModelData"
        ) ?? fallback.tokenizeModelData
        modelSelection = Self.enumValue(
            ImportModelSelection.self,
            defaults: defaults,
            key: "\(keyPrefix).modelSelection"
        ) ?? fallback.modelSelection
        hostedModel = Self.enumValue(
            HostedImportModel.self,
            defaults: defaults,
            key: "\(keyPrefix).hostedModel"
        ) ?? fallback.hostedModel
        enableIntermediateScreen = Self.boolValue(
            defaults: defaults,
            key: "\(keyPrefix).enableIntermediateScreen"
        ) ?? fallback.enableIntermediateScreen
        requireImportReview = Self.boolValue(
            defaults: defaults,
            key: "\(keyPrefix).requireImportReview"
        ) ?? fallback.requireImportReview
        enableDeveloperTools = Self.boolValue(
            defaults: defaults,
            key: "\(keyPrefix).enableDeveloperTools"
        ) ?? fallback.enableDeveloperTools
        showProcessingDebugButtons = Self.boolValue(
            defaults: defaults,
            key: "\(keyPrefix).showProcessingDebugButtons"
        ) ?? fallback.showProcessingDebugButtons
        requireFaceID = Self.boolValue(
            defaults: defaults,
            key: "\(keyPrefix).requireFaceID"
        ) ?? fallback.requireFaceID
    }

    private func persist() {
        defaults.set(tokenizeModelData, forKey: "\(keyPrefix).tokenizeModelData")
        defaults.set(modelSelection.rawValue, forKey: "\(keyPrefix).modelSelection")
        defaults.set(hostedModel.rawValue, forKey: "\(keyPrefix).hostedModel")
        defaults.set(enableIntermediateScreen, forKey: "\(keyPrefix).enableIntermediateScreen")
        defaults.set(requireImportReview, forKey: "\(keyPrefix).requireImportReview")
        defaults.set(enableDeveloperTools, forKey: "\(keyPrefix).enableDeveloperTools")
        defaults.set(showProcessingDebugButtons, forKey: "\(keyPrefix).showProcessingDebugButtons")
        defaults.set(requireFaceID, forKey: "\(keyPrefix).requireFaceID")
    }

    private static func enumValue<Value: RawRepresentable & Sendable>(
        _ type: Value.Type,
        defaults: UserDefaults,
        key: String
    ) -> Value? where Value.RawValue == String {
        guard let rawValue = defaults.string(forKey: key) else {
            return nil
        }
        return Value(rawValue: rawValue)
    }

    private static func boolValue(defaults: UserDefaults, key: String) -> Bool? {
        (defaults.object(forKey: key) as? NSNumber)?.boolValue
    }
}
