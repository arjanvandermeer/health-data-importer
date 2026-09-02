import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

extension AppleFoundationModelProvider {
    func modelInputPreview(
        for document: ImportedDocument,
        configuration _: LLMConfiguration,
        prompt: ResolvedPrompt
    ) async throws -> String {
#if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) {
            let model = SystemLanguageModel.default
            try AppleFoundationAvailability.requireAvailable(model)
            return try await AppleFoundationRequestBudget.prepare(
                document: document,
                instructions: prompt.content,
                model: model
            ).userPrompt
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
}
