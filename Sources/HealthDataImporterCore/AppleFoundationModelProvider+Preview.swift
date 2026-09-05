import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

extension AppleFoundationModelProvider {
    func modelInputPreview(
        for document: ImportedDocument,
        configuration: LLMConfiguration,
        prompt: ResolvedPrompt
    ) async throws -> String {
        try await prepareRequest(for: document, configuration: configuration, prompt: prompt).modelInput
    }
}
