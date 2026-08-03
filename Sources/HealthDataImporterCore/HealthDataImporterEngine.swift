import Foundation

public enum HealthDataImporterEngine {
    public static func processFile(at fileURL: URL, configuration: LLMConfiguration) async throws -> String {
        try await processImport(at: fileURL, configuration: configuration).output
    }

    public static func processImport(at fileURL: URL, configuration: LLMConfiguration) async throws -> ProcessedImport {
        let document = try DocumentReader.importDocument(from: fileURL)
        let locallyInferredDate = DocumentDateInferrer.inferPrimaryDate(from: document.text)?.date
        let result = try await LLMClient().extractAppleHealthData(
            from: document,
            configuration: configuration
        )
        let identityValidation = await PatientIdentityValidator.validate(rawLLMResponse: result)
        let validated = try HealthKitValidator.validate(
            rawLLMResponse: result,
            identityValidation: identityValidation
        )

        return ProcessedImport(
            output: try OutputFormatter.prettyPrinted(validated),
            documentDate: extractedDocumentDate(from: result) ?? locallyInferredDate
        )
    }

    private static func extractedDocumentDate(from modelResult: String) -> String? {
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
