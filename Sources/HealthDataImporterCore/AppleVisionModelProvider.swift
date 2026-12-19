import Foundation

/// Vision reads the pages during preparation. This stage only reconciles source
/// candidates and labelled metadata; it never invokes a generative model.
struct AppleVisionModelProvider: HealthDataModelProvider {
    func prepareRequest(for document: ImportedDocument, configuration: LLMConfiguration, prompt: ResolvedPrompt) async throws -> PreparedProviderRequest {
        guard configuration.promptOverridePath == nil else { throw PromptResolverError.unsupportedForStructuredExtraction }
        try Task.checkCancellation()
        let input = document.text
        let candidates = try ObservationCandidateExtractor.extract(from: input)
        let tables = StructuredTableText.analyze(input)
        var warnings = ["On-device extraction uses source text and table headers, not a generative language model. Review unfamiliar measurements and clinical narrative in the source."]
        if tables.unsupportedTableCount > 0 {
            warnings.append("\(tables.unsupportedTableCount) table(s) have ambiguous or unsupported result columns and were not interpreted. Review those tables in the source.")
        }
        let root: [String: Any] = [
            "sourceSummary": [
                "fileName": document.fileName, "documentType": document.documentType,
                "inferredPrimaryDate": NSNull(), "primaryDateBasis": "source context",
                "dateRangeFound": NSNull(), "truncated": document.wasTruncated
            ],
            "patient": [:], "clinician": [:], "organization": [:], "encounter": [:],
            "medications": [], "conditions": [], "allergies": [], "immunizations": [],
            "procedures": [], "appointments": [], "warnings": warnings,
            "observationClassifications": [],
            "extractionDiagnostics": [
                "modelCallCount": 0, "candidateCount": candidates.count,
                "modelClassifiedCount": 0, "deterministicFallbackCount": candidates.count
            ]
        ]
        let raw = String(decoding: try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys]), as: UTF8.self)
        return PreparedProviderRequest(modelInput: input) {
            try Task.checkCancellation()
            return try ModelProviderExchange(modelInput: input, rawResponse: raw)
        }
    }

    func extractAppleHealthData(from document: ImportedDocument, configuration: LLMConfiguration, prompt: ResolvedPrompt) async throws -> String {
        try await prepareRequest(for: document, configuration: configuration, prompt: prompt).send().rawResponse
    }
}
