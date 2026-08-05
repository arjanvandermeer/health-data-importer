import Foundation

extension HealthDataImportPipeline {
    static var live: HealthDataImportPipeline {
        live(identityProvider: PlatformActiveUserIdentityProvider())
    }

    static func live(identityProvider: any ActiveUserIdentityProviding) -> HealthDataImportPipeline {
        let identityValidator = PatientIdentityValidator(identityProvider: identityProvider)
        return HealthDataImportPipeline(
            readDocument: { try DocumentReader.importDocument(from: $0) },
            inferDocumentDate: { DocumentDateInferrer.inferPrimaryDate(from: $0)?.date },
            extractModelResult: { document, configuration, progress in
                try await LLMClient().extractAppleHealthData(
                    from: document,
                    configuration: configuration,
                    progress: progress
                )
            },
            validateIdentity: { await identityValidator.validate(rawLLMResponse: $0) },
            validateResult: { result, identity in
                try HealthKitValidator.validate(rawLLMResponse: result, identityValidation: identity)
            },
            formatResult: { try OutputFormatter.prettyPrinted($0) }
        )
    }
}
