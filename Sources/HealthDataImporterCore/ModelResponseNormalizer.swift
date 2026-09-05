import Foundation

struct ModelResponseNormalizer: Sendable {
    func normalize(
        _ content: String,
        from provider: any HealthDataModelProvider,
        document: ImportedDocument,
        tokenizer: DocumentTokenizer,
        locallyInferredDate: InferredDocumentDate?
    ) throws -> String {
        try normalizeResponse(
            content, from: provider, document: document, tokenizer: tokenizer,
            locallyInferredDate: locallyInferredDate
        ).serialized()
    }

    func normalizeResponse(
        _ content: String,
        from provider: any HealthDataModelProvider,
        document: ImportedDocument,
        tokenizer: DocumentTokenizer,
        locallyInferredDate: InferredDocumentDate?
    ) throws -> ParsedHealthKitResponse {
        let cleaned = JSONResultFormatter.cleanedJSONCandidate(content)
        let repaired = JSONRepair.repairCommonModelJSONIssues(cleaned)

        for candidate in [cleaned, repaired] {
            guard let data = candidate.data(using: .utf8),
                  var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }

            if provider.responseNormalization == .openRouter {
                try OpenRouterExtractionPostprocessor.normalize(&object, document: document)
            }
            let detokenized = LocalDateJSONRewriter.apply(
                to: tokenizer.detokenizeJSONValue(object),
                locallyInferredDate: locallyInferredDate
            )
            guard let root = detokenized as? [String: Any] else {
                throw ValidationError.expectedObject
            }
            return ParsedHealthKitResponse(root: try root.mapValues(JSONValue.init(any:)))
        }

        if JSONResultFormatter.appearsIncompleteJSON(cleaned) {
            throw LLMClientError.outputIncomplete(Self.preview(cleaned))
        }

        throw ValidationError.invalidLLMJSON(Self.preview(cleaned), "Expected a JSON object.")
    }

    private static func preview(_ value: String) -> String {
        let compact = value
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if compact.count <= 1_400 {
            return compact
        }

        return String(compact.prefix(1_400)) + "..."
    }
}
