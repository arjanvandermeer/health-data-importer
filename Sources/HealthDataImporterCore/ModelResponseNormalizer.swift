import Foundation

struct ModelResponseNormalizer: Sendable {
    func normalize(
        _ content: String,
        document: ImportedDocument,
        tokenizer: any DocumentDetokenizing,
        locallyInferredDate: InferredDocumentDate?
    ) throws -> String {
        try normalizeResponse(
            HealthKitResponseParser.parseProviderResponse(content),
            document: document, tokenizer: tokenizer,
            locallyInferredDate: locallyInferredDate
        ).serialized()
    }

    func normalizeResponse(
        _ response: ParsedHealthKitResponse,
        document: ImportedDocument,
        tokenizer: any DocumentDetokenizing,
        locallyInferredDate: InferredDocumentDate?
    ) throws -> ParsedHealthKitResponse {
        var object = response.root.mapValues(\.foundationValue)
        try ExtractionResponsePostprocessor.normalize(&object, document: document)
        let detokenized = LocalDateJSONRewriter.apply(
            to: tokenizer.detokenizeJSONValue(object), locallyInferredDate: locallyInferredDate
        )
        guard var root = detokenized as? [String: Any] else { throw ValidationError.expectedObject }
        ExtractionResponsePostprocessor.normalizeMetadata(
            &root, documentText: tokenizer.detokenize(document.text)
        )
        return try SourceDatePolicy.apply(
            to: ParsedHealthKitResponse(root: root.mapValues(JSONValue.init(any:))),
            source: document.securityScanText
        )
    }
}
