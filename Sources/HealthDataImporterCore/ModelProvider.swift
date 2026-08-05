enum ModelResponseNormalization: Sendable {
    case standard
    case openRouter
}

protocol HealthDataModelProvider: Sendable {
    var responseNormalization: ModelResponseNormalization { get }

    func extractAppleHealthData(
        from document: ImportedDocument,
        configuration: LLMConfiguration,
        prompt: ResolvedPrompt
    ) async throws -> String
}

extension HealthDataModelProvider {
    var responseNormalization: ModelResponseNormalization { .standard }
}

struct ModelProviderFactory: Sendable {
    private let providerOverride: (any HealthDataModelProvider)?

    init(providerOverride: (any HealthDataModelProvider)? = nil) {
        self.providerOverride = providerOverride
    }

    func provider(for configuration: LLMConfiguration) -> any HealthDataModelProvider {
        if let providerOverride {
            return providerOverride
        }

        switch configuration.provider {
        case .openRouter:
            return OpenRouterModelProvider()
        case .appleFoundation:
            return AppleFoundationModelProvider()
        }
    }
}
