import Foundation

extension HealthDataImportPipeline {
    static var live: HealthDataImportPipeline {
        live(identityProvider: PlatformActiveUserIdentityProvider())
    }

    static func live(
        promptInjectionPolicy: PromptInjectionPolicy
    ) -> HealthDataImportPipeline {
        live(
            identityProvider: PlatformActiveUserIdentityProvider(),
            promptInjectionPolicy: promptInjectionPolicy
        )
    }

    static func live(
        identityProvider: any ActiveUserIdentityProviding,
        promptInjectionPolicy: PromptInjectionPolicy = .blockSuspiciousContent
    ) -> HealthDataImportPipeline {
        let identityValidator = PatientIdentityValidator(identityProvider: identityProvider)
        return HealthDataImportPipeline(
            readDocument: { try DocumentReader.importDocument(from: $0) },
            inferDocumentDate: { DocumentDateInferrer.inferPrimaryDate(from: $0)?.date },
            validateInput: {
                try PromptInjectionValidator.validate(document: $0, policy: promptInjectionPolicy)
            },
            extractModelResult: { document, configuration, progress in
                try await LLMClient().extractValidatedAppleHealthDataResult(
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
