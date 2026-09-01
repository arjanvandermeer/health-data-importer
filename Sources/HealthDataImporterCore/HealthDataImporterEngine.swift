import Foundation

public enum ImportProcessingStage: String, CaseIterable, Sendable {
    case reading
    case validatingInput
    case extracting
    case validatingResults
}

public typealias ImportProgressHandler = @Sendable (ImportProcessingStage) async -> Void

public enum HealthDataImporterEngine {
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
    typealias IdentityValidator = @Sendable (String) async throws -> IdentityValidationReport
    typealias ResultValidator = @Sendable (String, IdentityValidationReport) throws -> ValidationOutput
    typealias ResultFormatter = @Sendable (ValidationOutput) throws -> String

    let readDocument: DocumentLoader
    let inferDocumentDate: DateInferrer
    let validateInput: InputValidator
    let extractModelResult: ModelExtractor
    let validateIdentity: IdentityValidator
    let validateResult: ResultValidator
    let formatResult: ResultFormatter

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
        await progress(.reading)
        try Task.checkCancellation()
        let document = try readDocument(fileURL)
        let locallyInferredDate = inferDocumentDate(document.text)
        await progress(.validatingInput)
        try Task.checkCancellation()
        let inputValidation = try validateInput(document)
        try Task.checkCancellation()
        let extraction = try await extractModelResult(document, configuration, progress)
        let result = extraction.content
        try Task.checkCancellation()
        await progress(.validatingResults)
        try Task.checkCancellation()
        let identityValidation = try await validateIdentity(result)
        try Task.checkCancellation()
        let validated = try validateResult(result, identityValidation)
        try Task.checkCancellation()

        return ProcessedImport(
            output: try formatResult(validated),
            documentDate: extractedDocumentDate(from: result) ?? locallyInferredDate,
            inputValidation: inputValidation,
            promptSource: extraction.promptSource,
            processingData: extraction.processingData
        )
    }

    private func extractedDocumentDate(from modelResult: String) -> String? {
        let cleaned = JSONResultFormatter.cleanedJSONCandidate(modelResult)
        let repaired = JSONRepair.repairCommonModelJSONIssues(cleaned)
        for candidate in [cleaned, repaired] {
            guard let data = candidate.data(using: .utf8),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let summary = root["sourceSummary"] as? [String: Any],
                  let date = summary["inferredPrimaryDate"] as? String,
                  !date.isEmpty else {
                continue
            }
            return date
        }
        return nil
    }
}

struct ModelExtractionResult: Sendable, Equatable {
    let content: String
    let promptSource: PromptSource
    let processingData: ProcessingDataRepresentations

    init(
        content: String,
        promptSource: PromptSource,
        processingData: ProcessingDataRepresentations = .empty
    ) {
        self.content = content
        self.promptSource = promptSource
        self.processingData = processingData
    }
}

public struct ProcessingDataRepresentations: Sendable, Equatable, Hashable {
    public let originalOCRData: String
    public let modelInput: String
    public let modelResponse: String
    public let untokenizedData: String

    public init(
        originalOCRData: String,
        modelInput: String,
        modelResponse: String,
        untokenizedData: String
    ) {
        self.originalOCRData = originalOCRData
        self.modelInput = modelInput
        self.modelResponse = modelResponse
        self.untokenizedData = untokenizedData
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
