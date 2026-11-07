import Foundation

#if canImport(FoundationModels)
import FoundationModels

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
struct AppleFoundationPreparedRequest: Sendable {
    let document: ImportedDocument
    let candidates: [ObservationCandidate]
    let userPrompt: String
    let measuredInputTokens: Int?
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
protocol AppleFoundationTokenCounting: Sendable {
    var contextSize: Int { get }
    func tokenCount(for prompt: FoundationModels.Prompt) async throws -> Int
    func tokenCount(for instructions: Instructions) async throws -> Int
    func tokenCount(for schema: GenerationSchema) async throws -> Int
}

#if compiler(>=6.3)
@available(iOS 26.4, macOS 26.4, visionOS 26.4, *)
extension SystemLanguageModel: AppleFoundationTokenCounting {}
#endif

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
enum AppleFoundationRequestBudgetError: LocalizedError, Equatable {
    case fixedRequestExceedsContext(contextSize: Int, requiredTokens: Int)
    case documentCannotFit(contextSize: Int, requiredTokens: Int)

    var errorDescription: String? {
        switch self {
        case .fixedRequestExceedsContext(let contextSize, let requiredTokens):
            return "The Apple Foundation Models instructions and output schema require \(requiredTokens) tokens, exceeding the \(contextSize)-token context window. Use the bundled Apple Foundation prompt or choose OpenRouter."
        case .documentCannotFit(let contextSize, let requiredTokens):
            return "The document cannot fit Apple Foundation Models' \(contextSize)-token context window (\(requiredTokens) tokens required). Use a smaller document or choose OpenRouter."
        }
    }
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
enum AppleFoundationRequestBudget {
    static func prepare(
        document: ImportedDocument,
        instructions: String,
        model: SystemLanguageModel,
        tokenCounter: (any AppleFoundationTokenCounting)? = nil
    ) async throws -> AppleFoundationPreparedRequest {
#if compiler(>=6.3)
        if #available(iOS 26.4, macOS 26.4, visionOS 26.4, *) {
            return try await prepareTokenCounted(
                document: document,
                instructions: instructions,
                counter: tokenCounter ?? model
            )
        }
#endif

        return try await prepareFallback(document: document, instructions: instructions)
    }

    static func prepareTokenCounted(
        document: ImportedDocument,
        instructions: String,
        counter: any AppleFoundationTokenCounting
    ) async throws -> AppleFoundationPreparedRequest {
        try Task.checkCancellation()
        let instructionTokens = try await counter.tokenCount(
            for: Instructions(instructions)
        )
        // A token counter can return a value after its caller is cancelled.
        try Task.checkCancellation()
        let schemaTokens = try await counter.tokenCount(
            for: AppleFoundationMetadataExtraction.generationSchema
        )
        try Task.checkCancellation()
        let fixedTokens = instructionTokens
            + schemaTokens
            + AppleFoundationInputBudget.reservedResponseTokens
            + AppleFoundationInputBudget.safetyMarginTokens
        guard fixedTokens < counter.contextSize else {
            throw AppleFoundationRequestBudgetError.fixedRequestExceedsContext(
                contextSize: counter.contextSize,
                requiredTokens: fixedTokens
            )
        }

        return try await prepareMeasured(
            document: document,
            contextSize: counter.contextSize,
            fixedTokens: fixedTokens
        ) { userPrompt in
            try await counter.tokenCount(for: FoundationModels.Prompt(userPrompt))
        }
    }

    static func prepareMeasured(
        document: ImportedDocument,
        contextSize: Int,
        fixedTokens: Int,
        promptTokenCount: (String) async throws -> Int
    ) async throws -> AppleFoundationPreparedRequest {
        try Task.checkCancellation()
        let availablePromptTokens = contextSize - fixedTokens
        guard availablePromptTokens > 0 else {
            throw AppleFoundationRequestBudgetError.fixedRequestExceedsContext(
                contextSize: contextSize,
                requiredTokens: fixedTokens
            )
        }

        let candidates = try ObservationCandidateExtractor.extract(from: document.text)
        let userPrompt = ExtractionPromptBuilder.userPrompt(for: document, candidates: candidates)
        let promptTokens = try await promptTokenCount(userPrompt)
        try Task.checkCancellation()
        guard promptTokens <= availablePromptTokens else {
            throw AppleFoundationRequestBudgetError.documentCannotFit(
                contextSize: contextSize, requiredTokens: fixedTokens + promptTokens
            )
        }
        return AppleFoundationPreparedRequest(
            document: document, candidates: candidates, userPrompt: userPrompt,
            measuredInputTokens: fixedTokens + promptTokens
        )
    }

    static func prepareFallback(
        document: ImportedDocument,
        instructions: String
    ) async throws -> AppleFoundationPreparedRequest {
        try Task.checkCancellation()
        let estimatedInstructionAndSchemaTokens = fallbackTokenEstimate(instructions)
            + AppleFoundationInputBudget.fallbackSchemaTokenAllowance
        let fixedTokens = max(
            AppleFoundationInputBudget.fallbackFixedRequestTokenAllowance,
            estimatedInstructionAndSchemaTokens
        ) + AppleFoundationInputBudget.reservedResponseTokens
            + AppleFoundationInputBudget.safetyMarginTokens

        let prepared = try await prepareMeasured(
            document: document,
            contextSize: AppleFoundationInputBudget.contextSize,
            fixedTokens: fixedTokens,
            promptTokenCount: { fallbackTokenEstimate($0) }
        )
        return AppleFoundationPreparedRequest(
            document: prepared.document,
            candidates: prepared.candidates,
            userPrompt: prepared.userPrompt,
            measuredInputTokens: nil
        )
    }

    static func fallbackTokenEstimate(_ text: String) -> Int {
        var asciiCharacters = 0
        var nonASCIIBytes = 0
        for character in text {
            if character.isASCII {
                asciiCharacters += 1
            } else {
                nonASCIIBytes += String(character).utf8.count
            }
        }
        return Int(ceil(Double(asciiCharacters) / 3.0)) + nonASCIIBytes
    }

}
#endif
