import Foundation

public enum HealthDataImporterEngine {
    public static func processFile(at fileURL: URL, configuration: LLMConfiguration) async throws -> String {
        try await processFile(at: fileURL, configuration: configuration, pipeline: .live)
    }

    public static func processImport(at fileURL: URL, configuration: LLMConfiguration) async throws -> ProcessedImport {
        try await processImport(at: fileURL, configuration: configuration, pipeline: .live)
    }

    static func processFile(
        at fileURL: URL,
        configuration: LLMConfiguration,
        pipeline: HealthDataImportPipeline
    ) async throws -> String {
        try await processImport(at: fileURL, configuration: configuration, pipeline: pipeline).output
    }

    static func processImport(
        at fileURL: URL,
        configuration: LLMConfiguration,
        pipeline: HealthDataImportPipeline
    ) async throws -> ProcessedImport {
        try await pipeline.processImport(at: fileURL, configuration: configuration)
    }
}

struct HealthDataImportPipeline {
    typealias DocumentLoader = @Sendable (URL) throws -> ImportedDocument
    typealias DateInferrer = @Sendable (String) -> String?
    typealias ModelExtractor = @Sendable (ImportedDocument, LLMConfiguration) async throws -> String
    typealias IdentityValidator = @Sendable (String) async throws -> IdentityValidationReport
    typealias ResultValidator = @Sendable (String, IdentityValidationReport) throws -> ValidationOutput
    typealias ResultFormatter = @Sendable (ValidationOutput) throws -> String

    let readDocument: DocumentLoader
    let inferDocumentDate: DateInferrer
    let extractModelResult: ModelExtractor
    let validateIdentity: IdentityValidator
    let validateResult: ResultValidator
    let formatResult: ResultFormatter

    func processFile(at fileURL: URL, configuration: LLMConfiguration) async throws -> String {
        try await processImport(at: fileURL, configuration: configuration).output
    }

    func processImport(at fileURL: URL, configuration: LLMConfiguration) async throws -> ProcessedImport {
        let document = try readDocument(fileURL)
        let locallyInferredDate = inferDocumentDate(document.text)
        let result = try await extractModelResult(document, configuration)
        let identityValidation = try await validateIdentity(result)
        let validated = try validateResult(result, identityValidation)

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
