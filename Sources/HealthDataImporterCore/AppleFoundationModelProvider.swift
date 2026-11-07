import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif
struct AppleFoundationModelProvider: HealthDataModelProvider {
    func extractAppleHealthData(from document: ImportedDocument,
        configuration: LLMConfiguration,
        prompt: ResolvedPrompt
    ) async throws -> String {
        try await extractAppleHealthDataExchange(
            from: document,
            configuration: configuration,
            prompt: prompt
        ).rawResponse
    }
    func extractAppleHealthDataExchange(
        from document: ImportedDocument,
        configuration: LLMConfiguration,
        prompt: ResolvedPrompt
    ) async throws -> ModelProviderExchange {
        try await prepareRequest(for: document, configuration: configuration, prompt: prompt).send()
    }

    func prepareRequest(for document: ImportedDocument, configuration: LLMConfiguration, prompt: ResolvedPrompt) async throws -> PreparedProviderRequest {
#if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) {
            let model = SystemLanguageModel.default
            try AppleFoundationAvailability.requireAvailable(model)
            let preparedRequest: AppleFoundationPreparedRequest
            do {
                preparedRequest = try await AppleFoundationRequestBudget.prepare(document: document, instructions: prompt.content, model: model)
            } catch AppleFoundationRequestBudgetError.documentCannotFit {
                throw DocumentCompletenessError.tooLong
            }
            return Self.preparedGeneration(
                modelInput: preparedRequest.userPrompt,
                modelDocumentText: preparedRequest.document.text
            ) { userPrompt in
                let session = LanguageModelSession(
                    model: model,
                    instructions: prompt.content
                )
                do {
                    let response = try await session.respond(
                        to: userPrompt,
                        generating: AppleFoundationMetadataExtraction.self,
                        includeSchemaInPrompt: true,
                        options: Self.deterministicGenerationOptions()
                    )
                    return response.rawContent.jsonString
                } catch let error as LanguageModelSession.GenerationError {
                    throw LLMClientError.appleFoundationGenerationFailed(
                        error.errorDescription ?? error.localizedDescription
                    )
                }
            }
        }
        throw LLMClientError.appleFoundationModelsUnavailable(
            "FoundationModels requires iOS 26, macOS 26, or visionOS 26 at runtime."
        )
#else
        throw LLMClientError.appleFoundationModelsUnavailable(
            "FoundationModels is not available in this SDK build."
        )
#endif
    }

    static func preparedGeneration(
        modelInput: String,
        modelDocumentText: String,
        generate: @escaping @Sendable (String) async throws -> String
    ) -> PreparedProviderRequest {
        PreparedProviderRequest(modelInput: modelInput) {
            try Task.checkCancellation()
            let rawResponse = try await generate(modelInput)
            try Task.checkCancellation()
            return try ModelProviderExchange(
                modelInput: modelInput,
                rawResponse: rawResponse,
                modelDocumentText: modelDocumentText
            )
        }
    }

#if canImport(FoundationModels)
    @available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
    static func deterministicGenerationOptions() -> GenerationOptions {
#if compiler(>=6.4)
        var options = GenerationOptions(samplingMode: .greedy, temperature: 0)
#else
        var options = GenerationOptions(sampling: .greedy, temperature: 0)
#endif
        options.maximumResponseTokens = AppleFoundationInputBudget.reservedResponseTokens
        return options
    }
#endif
}
