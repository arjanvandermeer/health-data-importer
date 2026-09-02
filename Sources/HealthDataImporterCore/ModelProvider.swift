enum ModelResponseNormalization: Sendable {
    case standard
    case openRouter
}

struct ModelProviderExchange: Sendable, Equatable {
    let modelInput: String
    let rawResponse: String
}

protocol HealthDataModelProvider: Sendable {
    var responseNormalization: ModelResponseNormalization { get }

    func modelInputPreview(
        for document: ImportedDocument,
        configuration: LLMConfiguration,
        prompt: ResolvedPrompt
    ) async throws -> String

    func extractAppleHealthData(
        from document: ImportedDocument,
        configuration: LLMConfiguration,
        prompt: ResolvedPrompt
    ) async throws -> String

    func extractAppleHealthDataExchange(
        from document: ImportedDocument,
        configuration: LLMConfiguration,
        prompt: ResolvedPrompt
    ) async throws -> ModelProviderExchange
}

extension HealthDataModelProvider {
    var responseNormalization: ModelResponseNormalization { .standard }

    func modelInputPreview(
        for document: ImportedDocument,
        configuration _: LLMConfiguration,
        prompt _: ResolvedPrompt
    ) async throws -> String {
        Prompt.userMessage(for: document)
    }

    func extractAppleHealthDataExchange(
        from document: ImportedDocument,
        configuration: LLMConfiguration,
        prompt: ResolvedPrompt
    ) async throws -> ModelProviderExchange {
        ModelProviderExchange(
            modelInput: Prompt.userMessage(for: document),
            rawResponse: try await extractAppleHealthData(
                from: document,
                configuration: configuration,
                prompt: prompt
            )
        )
    }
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
