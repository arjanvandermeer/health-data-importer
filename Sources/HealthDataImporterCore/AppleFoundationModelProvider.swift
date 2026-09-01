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
#if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) {
            let model = SystemLanguageModel.default
            try AppleFoundationAvailability.requireAvailable(model)
            let preparedRequest = try await AppleFoundationRequestBudget.prepare(
                document: document,
                instructions: prompt.content,
                model: model
            )
            let session = LanguageModelSession(
                model: model,
                instructions: prompt.content
            )
            let pipelineOutput: AppleFoundationObservationCandidatePipelineOutput<AppleFoundationHealthExtraction>
            do {
                pipelineOutput = try await AppleFoundationObservationCandidatePipeline.run(
                    candidates: preparedRequest.candidates
                ) { candidates in
                    let response = try await session.respond(
                        to: preparedRequest.userPrompt,
                        generating: AppleFoundationMetadataExtraction.self,
                        includeSchemaInPrompt: true,
                        options: Self.deterministicGenerationOptions()
                    )
                    return (
                        metadata: response.content.healthExtraction,
                        classifications: response.content.observationClassifications.map {
                            AppleFoundationObservationClassification(
                                candidateID: $0.candidateID,
                                name: $0.name,
                                appleHealthCategory: $0.appleHealthCategory
                            )
                        }
                    )
                }
            } catch let error as LanguageModelSession.GenerationError {
                throw LLMClientError.appleFoundationGenerationFailed(
                    error.errorDescription ?? error.localizedDescription
                )
            } catch {
                throw LLMClientError.appleFoundationGenerationFailed(error.localizedDescription)
            }
            var extraction = pipelineOutput.metadata
            extraction.observations = pipelineOutput.reconciliation.observations
            let sanitized = AppleFoundationExtractionPostprocessor.sanitize(
                extraction,
                document: preparedRequest.document
            )
            return ModelProviderExchange(
                modelInput: preparedRequest.userPrompt,
                rawResponse: try AppleFoundationJSONEncoder.encode(
                    sanitized,
                    diagnostics: pipelineOutput.reconciliation.diagnostics
                )
            )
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
