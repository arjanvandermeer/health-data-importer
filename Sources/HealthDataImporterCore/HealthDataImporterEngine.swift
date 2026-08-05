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
        progress: @escaping ImportProgressHandler = { _ in }
    ) async throws -> String {
        try await processFile(at: fileURL, configuration: configuration, pipeline: .live, progress: progress)
    }

    public static func processImport(
        at fileURL: URL,
        configuration: LLMConfiguration,
        progress: @escaping ImportProgressHandler = { _ in }
    ) async throws -> ProcessedImport {
        try await processImport(at: fileURL, configuration: configuration, pipeline: .live, progress: progress)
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
    typealias ModelExtractor = @Sendable (ImportedDocument, LLMConfiguration, ImportProgressHandler) async throws -> String
    typealias IdentityValidator = @Sendable (String) async throws -> IdentityValidationReport
    typealias ResultValidator = @Sendable (String, IdentityValidationReport) throws -> ValidationOutput
    typealias ResultFormatter = @Sendable (ValidationOutput) throws -> String

    let readDocument: DocumentLoader
    let inferDocumentDate: DateInferrer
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
        let result = try await extractModelResult(document, configuration, progress)
        try Task.checkCancellation()
        await progress(.validatingResults)
        try Task.checkCancellation()
        let identityValidation = try await validateIdentity(result)
        try Task.checkCancellation()
        let validated = try validateResult(result, identityValidation)
        try Task.checkCancellation()

        return ProcessedImport(
            output: try formatResult(validated),
            documentDate: extractedDocumentDate(from: result) ?? locallyInferredDate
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

public struct ProcessedImport: Sendable {
    public let output: String
    public let documentDate: String?

    public init(output: String, documentDate: String?) {
        self.output = output
        self.documentDate = documentDate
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
