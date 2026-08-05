struct LLMClient {
    private let providerFactory: ModelProviderFactory
    private let extractionPipeline: ExtractionPipeline

    init(providerOverride: (any HealthDataModelProvider)? = nil) {
        let providerFactory = ModelProviderFactory(providerOverride: providerOverride)
        self.providerFactory = providerFactory
        extractionPipeline = ExtractionPipeline(providerFactory: providerFactory)
    }

    func extractAppleHealthData(
        from document: ImportedDocument,
        configuration: LLMConfiguration,
        progress: ImportProgressHandler = { _ in }
    ) async throws -> String {
        _ = try PromptInjectionValidator.validate(document: document)
        return try await extractValidatedAppleHealthData(
            from: document,
            configuration: configuration,
            progress: progress
        )
    }

    func extractValidatedAppleHealthData(
        from document: ImportedDocument,
        configuration: LLMConfiguration,
        progress: ImportProgressHandler = { _ in }
    ) async throws -> String {
        try await extractValidatedAppleHealthDataResult(
            from: document,
            configuration: configuration,
            progress: progress
        ).content
    }

    func extractValidatedAppleHealthDataResult(
        from document: ImportedDocument,
        configuration: LLMConfiguration,
        progress: ImportProgressHandler = { _ in }
    ) async throws -> ModelExtractionResult {
        try await extractionPipeline.extract(
            from: document,
            configuration: configuration,
            progress: progress
        )
    }

    func provider(for configuration: LLMConfiguration) -> any HealthDataModelProvider {
        providerFactory.provider(for: configuration)
    }
}
