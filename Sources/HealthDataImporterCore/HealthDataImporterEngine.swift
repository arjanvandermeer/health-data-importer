import Foundation

public enum HealthDataImporterEngine {
    public static func processFile(at fileURL: URL, configuration: LLMConfiguration) async throws -> String {
        let document = try DocumentReader.importDocument(from: fileURL)
        let result = try await LLMClient().extractAppleHealthData(
            from: document,
            configuration: configuration
        )
        let identityValidation = await PatientIdentityValidator.validate(rawLLMResponse: result)
        let validated = try HealthKitValidator.validate(
            rawLLMResponse: result,
            identityValidation: identityValidation
        )

        return try OutputFormatter.prettyPrinted(validated)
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
