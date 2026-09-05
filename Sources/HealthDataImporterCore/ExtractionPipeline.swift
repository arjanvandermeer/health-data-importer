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

    func modelInputPreview(
        for document: ImportedDocument,
        configuration: LLMConfiguration
    ) async throws -> String {
        let prompt = try PromptResolver.resolve(for: configuration)
        let tokenizer = try DocumentTokenizer()
        let tokenized = try tokenizer.tokenizeDocument(
            fileName: document.modelFacingFileName,
            text: document.text
        )
        let tokenizedDocument = document.replacing(
            fileName: tokenized.tokenizedFileName,
            text: tokenized.tokenizedText
        )
        return try await providerFactory.provider(for: configuration).modelInputPreview(
            for: tokenizedDocument,
            configuration: configuration,
            prompt: prompt
        )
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
        let exchange = try await provider.extractAppleHealthDataExchange(
            from: tokenizedDocument,
            configuration: configuration,
            prompt: prompt
        )
        let response = try responseNormalizer.normalizeResponse(
            exchange.response,
            document: tokenizedDocument.replacing(
                fileName: tokenizedDocument.fileName,
                text: exchange.modelDocumentText ?? tokenizedDocument.text
            ),
            tokenizer: tokenizer,
            locallyInferredDate: locallyInferredDate
        )

        let normalizedContent = try response.serialized()
        return ModelExtractionResult(
            response: response,
            content: normalizedContent,
            promptSource: prompt.source,
            processingData: ProcessingDataRepresentations(
                originalOCRData: document.securityScanText,
                modelInput: exchange.modelInput,
                modelResponse: exchange.rawResponse,
                untokenizedData: normalizedContent
            )
        )
    }
}
