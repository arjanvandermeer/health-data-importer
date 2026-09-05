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

    func modelInputPreview(for document: ImportedDocument, configuration: LLMConfiguration) async throws -> String {
        try await prepare(document: document, configuration: configuration).modelInput
    }

    func prepare(document: ImportedDocument, configuration: LLMConfiguration) async throws -> PreparedModelExtraction {
        guard document.completeness.addingOmissions(from: document.compressionMetadata, source: document.securityScanText).omissions.isEmpty else {
            throw DocumentCompletenessError.tooLong
        }
        let prompt = try PromptResolver.resolve(for: configuration)
        let tokenizer = try DocumentTokenizer()
        let tokenized = try tokenizer.tokenizeDocument(fileName: document.modelFacingFileName, text: document.text)
        let tokenizedDocument = document.replacing(fileName: tokenized.tokenizedFileName, text: tokenized.tokenizedText)
        let request = try await providerFactory.provider(for: configuration).prepareRequest(
            for: tokenizedDocument, configuration: configuration, prompt: prompt
        )
        return PreparedModelExtraction(
            request: request, document: tokenizedDocument,
            detokenizer: tokenizer.detokenizer, promptSource: prompt.source,
            locallyInferredDate: DocumentDateInferrer.inferPrimaryDate(from: document.text),
            responseNormalizer: responseNormalizer
        )
    }

    func extract(
        from document: ImportedDocument,
        configuration: LLMConfiguration,
        progress: ImportProgressHandler = { _ in }
    ) async throws -> ModelExtractionResult {
        try await prepare(document: document, configuration: configuration).execute(progress: progress)
    }
}

struct PreparedModelExtraction: Sendable {
    let request: PreparedProviderRequest
    let document: ImportedDocument
    let detokenizer: DocumentDetokenizer
    let promptSource: PromptSource
    let locallyInferredDate: InferredDocumentDate?
    let responseNormalizer: ModelResponseNormalizer

    var modelInput: String { request.modelInput }

    func execute(progress: ImportProgressHandler) async throws -> ModelExtractionResult {
        await progress(.extracting)
        try Task.checkCancellation()
        let exchange = try await request.send()
        let response = try responseNormalizer.normalizeResponse(
            exchange.response,
            document: document.replacing(fileName: document.fileName, text: exchange.modelDocumentText ?? document.text),
            tokenizer: detokenizer, locallyInferredDate: locallyInferredDate
        )
        let content = try response.serialized()
        return ModelExtractionResult(
            response: response, content: content, promptSource: promptSource,
            processingData: ProcessingDataRepresentations(
                originalOCRData: document.securityScanText,
                modelInput: request.modelInput,
                modelResponse: exchange.rawResponse,
                untokenizedData: content
            )
        )
    }
}
