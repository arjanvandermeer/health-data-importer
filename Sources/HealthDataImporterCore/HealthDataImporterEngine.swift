import Foundation

public enum ImportProcessingStage: String, CaseIterable, Sendable {
    case reading
    case validatingInput
    case extracting
    case validatingResults
}

public typealias ImportProgressHandler = @Sendable (ImportProcessingStage) async -> Void

public struct PreparedImport: Sendable {
    public var completeness: DocumentCompleteness { document.completeness }
    public let sourceFileName: String
    public let documentType: String
    public let pageCount: Int?
    public let fileSizeBytes: Int64?
    public let originalOCRData: String
    public let modelInput: String

    fileprivate let document: ImportedDocument
    fileprivate let locallyInferredDate: String?
    fileprivate let inputValidation: PromptInjectionValidationOutcome
    fileprivate let modelRequest: PreparedModelExtraction?
    fileprivate let configuration: LLMConfiguration

    fileprivate init(
        document: ImportedDocument,
        locallyInferredDate: String?,
        inputValidation: PromptInjectionValidationOutcome,
        modelInput: String,
        configuration: LLMConfiguration,
        modelRequest: PreparedModelExtraction? = nil
    ) {
        sourceFileName = document.fileName
        documentType = document.documentType
        pageCount = document.pageCount
        fileSizeBytes = try? document.url.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init)
        originalOCRData = document.securityScanText
        self.modelInput = modelInput
        self.document = document
        self.locallyInferredDate = locallyInferredDate
        self.inputValidation = inputValidation
        self.modelRequest = modelRequest
        self.configuration = configuration
    }
}

public enum HealthDataImporterEngine {
    public static func prepareImport(
        at fileURL: URL,
        configuration: LLMConfiguration,
        promptInjectionPolicy: PromptInjectionPolicy = .blockSuspiciousContent,
        progress: @escaping ImportProgressHandler = { _ in }
    ) async throws -> PreparedImport {
        try await prepareImport(
            at: fileURL,
            configuration: configuration,
            pipeline: .live(promptInjectionPolicy: promptInjectionPolicy),
            progress: progress
        )
    }

    public static func continueImport(
        _ preparedImport: PreparedImport,
        configuration: LLMConfiguration,
        promptInjectionPolicy: PromptInjectionPolicy = .blockSuspiciousContent,
        acceptingPartialInput: Bool = false,
        progress: @escaping ImportProgressHandler = { _ in }
    ) async throws -> ProcessedImport {
        try await continueImport(
            preparedImport,
            configuration: configuration,
            pipeline: .live(promptInjectionPolicy: promptInjectionPolicy),
            acceptingPartialInput: acceptingPartialInput,
            progress: progress
        )
    }

    public static func processFile(
        at fileURL: URL,
        configuration: LLMConfiguration,
        promptInjectionPolicy: PromptInjectionPolicy = .blockSuspiciousContent,
        progress: @escaping ImportProgressHandler = { _ in }
    ) async throws -> String {
        try await processFile(
            at: fileURL,
            configuration: configuration,
            pipeline: .live(
                identityProvider: PlatformActiveUserIdentityProvider(),
                promptInjectionPolicy: promptInjectionPolicy
            ),
            progress: progress
        )
    }

    public static func processImport(
        at fileURL: URL,
        configuration: LLMConfiguration,
        promptInjectionPolicy: PromptInjectionPolicy = .blockSuspiciousContent,
        progress: @escaping ImportProgressHandler = { _ in }
    ) async throws -> ProcessedImport {
        try await processImport(
            at: fileURL,
            configuration: configuration,
            pipeline: .live(
                identityProvider: PlatformActiveUserIdentityProvider(),
                promptInjectionPolicy: promptInjectionPolicy
            ),
            progress: progress
        )
    }

    static func processFile(
        at fileURL: URL,
        configuration: LLMConfiguration,
        pipeline: HealthDataImportPipeline,
        progress: @escaping ImportProgressHandler = { _ in }
    ) async throws -> String {
        try await processImport(
            at: fileURL,
            configuration: configuration,
            pipeline: pipeline,
            progress: progress
        ).output
    }

    static func processImport(
        at fileURL: URL,
        configuration: LLMConfiguration,
        pipeline: HealthDataImportPipeline,
        progress: @escaping ImportProgressHandler
    ) async throws -> ProcessedImport {
        try await pipeline.processImport(at: fileURL, configuration: configuration, progress: progress)
    }

    static func prepareImport(
        at fileURL: URL,
        configuration: LLMConfiguration,
        pipeline: HealthDataImportPipeline,
        progress: @escaping ImportProgressHandler
    ) async throws -> PreparedImport {
        try await pipeline.prepareImport(at: fileURL, configuration: configuration, progress: progress)
    }

    static func continueImport(
        _ preparedImport: PreparedImport,
        configuration: LLMConfiguration,
        pipeline: HealthDataImportPipeline,
        acceptingPartialInput: Bool = false,
        progress: @escaping ImportProgressHandler
    ) async throws -> ProcessedImport {
        try await pipeline.processPreparedImport(
            preparedImport,
            configuration: configuration,
            acceptingPartialInput: acceptingPartialInput,
            progress: progress
        )
    }
}

struct HealthDataImportPipeline {
    typealias DocumentLoader = @Sendable (URL) throws -> ImportedDocument
    typealias DateInferrer = @Sendable (String) -> String?
    typealias InputValidator = @Sendable (ImportedDocument) throws -> PromptInjectionValidationOutcome
    typealias ModelExtractor = @Sendable (
        ImportedDocument,
        LLMConfiguration,
        ImportProgressHandler
    ) async throws -> ModelExtractionResult
    typealias IdentityValidator = @Sendable (ParsedHealthKitResponse) async throws -> IdentityValidationReport
    typealias ResultValidator = @Sendable (ParsedHealthKitResponse, IdentityValidationReport) throws -> ValidationOutput
    typealias ResultFormatter = @Sendable (ValidationOutput) throws -> String

    let readDocument: DocumentLoader
    let inferDocumentDate: DateInferrer
    let validateInput: InputValidator
    let extractModelResult: ModelExtractor
    let validateIdentity: IdentityValidator
    let validateResult: ResultValidator
    let formatResult: ResultFormatter
    var prepareModelRequest: (@Sendable (ImportedDocument, LLMConfiguration) async throws -> PreparedModelExtraction)? = nil
    var readStructuredDocument: (@Sendable (URL) async throws -> ImportedDocument)? = nil

    func prepareImport(
        at fileURL: URL,
        configuration: LLMConfiguration,
        progress: @escaping ImportProgressHandler = { _ in }
    ) async throws -> PreparedImport {
        await progress(.reading)
        try Task.checkCancellation()
        let document: ImportedDocument
        if configuration.provider == .appleVision, let readStructuredDocument {
            document = try await readStructuredDocument(fileURL)
        } else {
            document = try readDocument(fileURL)
        }
        guard document.completeness.omissions.isEmpty else { throw DocumentCompletenessError.tooLong }
        guard !document.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DocumentCompletenessError.noReadableText
        }
        let locallyInferredDate = inferDocumentDate(document.text)
        await progress(.validatingInput)
        try Task.checkCancellation()
        let inputValidation = try validateInput(document)
        try Task.checkCancellation()
        let request = try await prepareModelRequest?(document, configuration)
        let modelInput: String
        if let request {
            modelInput = request.modelInput
        } else {
            modelInput = try await ExtractionPipeline(providerFactory: ModelProviderFactory())
                .modelInputPreview(for: document, configuration: configuration)
        }
        try Task.checkCancellation()
        return PreparedImport(
            document: document,
            locallyInferredDate: locallyInferredDate,
            inputValidation: inputValidation,
            modelInput: modelInput,
            configuration: configuration,
            modelRequest: request
        )
    }

    func processPreparedImport(
        _ preparedImport: PreparedImport,
        configuration: LLMConfiguration,
        acceptingPartialInput: Bool = false,
        progress: @escaping ImportProgressHandler = { _ in }
    ) async throws -> ProcessedImport {
        guard configuration == preparedImport.configuration else {
            throw ImportError.preparedConfigurationChanged
        }
        guard !preparedImport.completeness.isPartial || acceptingPartialInput else {
            throw DocumentCompletenessError.partialConsentRequired
        }
        let extraction: ModelExtractionResult
        if let request = preparedImport.modelRequest {
            extraction = try await request.execute(progress: progress)
        } else {
            extraction = try await extractModelResult(preparedImport.document, configuration, progress)
        }
        let result = try SourceDatePolicy.apply(to: extraction.response, source: preparedImport.document.securityScanText)
        try Task.checkCancellation()
        await progress(.validatingResults)
        try Task.checkCancellation()
        let identityValidation = try await validateIdentity(result)
        try Task.checkCancellation()
        var validated = try SourceEvidenceVerifier(catalog: HealthKitMetricCatalog.load()).validate(
            validateResult(result, identityValidation), source: preparedImport.document.securityScanText
        )
        validated.documentCompleteness = preparedImport.completeness
        validated.partialInputAccepted = preparedImport.completeness.isPartial && acceptingPartialInput
        validated.importProvenance = ImportProvenance(configuration: configuration)
        try Task.checkCancellation()

        return ProcessedImport(
            output: try formatResult(validated),
            documentDate: result.fallbackDate ?? preparedImport.locallyInferredDate,
            inputValidation: preparedImport.inputValidation,
            promptSource: extraction.promptSource,
            processingData: extraction.processingData
        )
    }

    func processFile(
        at fileURL: URL,
        configuration: LLMConfiguration,
        progress: @escaping ImportProgressHandler = { _ in }
    ) async throws -> String {
        try await processImport(at: fileURL, configuration: configuration, progress: progress).output
    }

    func processImport(
        at fileURL: URL,
        configuration: LLMConfiguration,
        progress: @escaping ImportProgressHandler = { _ in }
    ) async throws -> ProcessedImport {
        let preparedImport = try await prepareImport(
            at: fileURL,
            configuration: configuration,
            progress: progress
        )
        return try await processPreparedImport(
            preparedImport,
            configuration: configuration,
            progress: progress
        )
    }

}

struct ModelExtractionResult: Sendable, Equatable {
    let content: String
    let response: ParsedHealthKitResponse
    let promptSource: PromptSource
    let processingData: ProcessingDataRepresentations

    init(
        response: ParsedHealthKitResponse,
        content: String,
        promptSource: PromptSource,
        processingData: ProcessingDataRepresentations
    ) {
        self.response = response
        self.content = content
        self.promptSource = promptSource
        self.processingData = processingData
    }

    init(
        content: String,
        promptSource: PromptSource,
        processingData: ProcessingDataRepresentations = .empty
    ) throws {
        self.content = content
        response = try HealthKitResponseParser().parse(content)
        self.promptSource = promptSource
        self.processingData = processingData
    }
}

public struct ProcessingDataRepresentations: Sendable, Equatable, Hashable {
    public let originalOCRData: String
    public let modelInput: String
    public let modelResponse: String
    public let untokenizedData: String
    public let documentLayoutJSON: String?

    public init(
        originalOCRData: String,
        modelInput: String,
        modelResponse: String,
        untokenizedData: String,
        documentLayoutJSON: String? = nil
    ) {
        self.originalOCRData = originalOCRData
        self.modelInput = modelInput
        self.modelResponse = modelResponse
        self.untokenizedData = untokenizedData
        self.documentLayoutJSON = documentLayoutJSON
    }

    static let empty = ProcessingDataRepresentations(
        originalOCRData: "",
        modelInput: "",
        modelResponse: "",
        untokenizedData: ""
    )
}

public struct ProcessedImport: Sendable {
    public let output: String
    public let documentDate: String?
    public let inputValidation: PromptInjectionValidationOutcome
    public let promptSource: PromptSource?
    public let processingData: ProcessingDataRepresentations?

    public init(
        output: String,
        documentDate: String?,
        inputValidation: PromptInjectionValidationOutcome = .allowed,
        promptSource: PromptSource? = nil,
        processingData: ProcessingDataRepresentations? = nil
    ) {
        self.output = output
        self.documentDate = documentDate
        self.inputValidation = inputValidation
        self.promptSource = promptSource
        self.processingData = processingData
    }
}

public enum OutputFormatter {
    public static func prettyPrinted<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        return String(data: data, encoding: .utf8) ?? ""
    }
}
