import Foundation

extension HealthDataImportPipeline {
    static let live = HealthDataImportPipeline(
        readDocument: { try DocumentReader.importDocument(from: $0) },
        inferDocumentDate: { DocumentDateInferrer.inferPrimaryDate(from: $0)?.date },
        extractModelResult: { document, configuration in
            try await LLMClient().extractAppleHealthData(from: document, configuration: configuration)
        },
        validateIdentity: { await PatientIdentityValidator.validate(rawLLMResponse: $0) },
        validateResult: { result, identity in
            try HealthKitValidator.validate(rawLLMResponse: result, identityValidation: identity)
        },
        formatResult: { try OutputFormatter.prettyPrinted($0) }
    )
}
