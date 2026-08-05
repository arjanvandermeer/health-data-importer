import Foundation

struct ModelResponseNormalizer: Sendable {
    func normalize(
        _ content: String,
        from provider: any HealthDataModelProvider,
        document: ImportedDocument,
        tokenizer: DocumentTokenizer,
        locallyInferredDate: InferredDocumentDate?
    ) throws -> String {
        let providerNormalized: String
        switch provider.responseNormalization {
        case .standard:
            providerNormalized = content
        case .openRouter:
            providerNormalized = try OpenRouterExtractionPostprocessor.sanitize(
                content,
                document: document
            )
        }

        return try detokenize(
            providerNormalized,
            tokenizer: tokenizer,
            locallyInferredDate: locallyInferredDate
        )
    }

    private func detokenize(
        _ content: String,
        tokenizer: DocumentTokenizer,
        locallyInferredDate: InferredDocumentDate?
    ) throws -> String {
        let cleaned = JSONResultFormatter.cleanedJSONCandidate(content)
        let repaired = JSONRepair.repairCommonModelJSONIssues(cleaned)

        for candidate in [cleaned, repaired] {
            guard let data = candidate.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) else {
                continue
            }

            let detokenized = LocalDateJSONRewriter.apply(
                to: tokenizer.detokenizeJSONValue(object),
                locallyInferredDate: locallyInferredDate
            )
            guard JSONSerialization.isValidJSONObject(detokenized) else {
                return tokenizer.detokenize(content)
            }

            let detokenizedData = try JSONSerialization.data(withJSONObject: detokenized)
            return String(data: detokenizedData, encoding: .utf8) ?? tokenizer.detokenize(content)
        }

        if JSONResultFormatter.appearsIncompleteJSON(cleaned) {
            throw LLMClientError.outputIncomplete(Self.preview(cleaned))
        }

        return tokenizer.detokenize(content)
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
