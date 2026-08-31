struct ExtractionPipeline: Sendable {
    private let providerFactory: ModelProviderFactory
    private let responseNormalizer: ModelResponseNormalizer

    init(
        providerFactory: ModelProviderFactory,
        responseNormalizer: ModelResponseNormalizer = ModelResponseNormalizer()
    ) {
        self.providerFactory = providerFactory
        self.responseNormalizer = responseNormalizer
    }

    func extract(
        from document: ImportedDocument,
        configuration: LLMConfiguration,
        progress: ImportProgressHandler = { _ in }
    ) async throws -> ModelExtractionResult {
        let prompt = try PromptResolver.resolve(for: configuration)
        let tokenizer = try DocumentTokenizer()
        let locallyInferredDate = DocumentDateInferrer.inferPrimaryDate(from: document.text)
        let tokenized = try tokenizer.tokenizeDocument(
            fileName: document.modelFacingFileName,
            text: document.text
        )
        let tokenizedDocument = document.replacing(
            fileName: tokenized.tokenizedFileName,
            text: tokenized.tokenizedText
        )
        let provider = providerFactory.provider(for: configuration)

        await progress(.extracting)
        try Task.checkCancellation()
        let content = try await provider.extractAppleHealthData(
            from: tokenizedDocument,
            configuration: configuration,
            prompt: prompt
        )

        return ModelExtractionResult(
            content: try responseNormalizer.normalize(
                content,
                from: provider,
                document: tokenizedDocument,
                tokenizer: tokenizer,
                locallyInferredDate: locallyInferredDate
            ),
            promptSource: prompt.source
        )
    }
}
