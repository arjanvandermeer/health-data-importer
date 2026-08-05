import Foundation

#if canImport(FoundationModels)
@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
enum AppleFoundationJSONEncoder {
    static func encode(
        _ extraction: AppleFoundationHealthExtraction,
        diagnostics: AppleFoundationProviderDiagnostics? = nil
    ) throws -> String {
        var jsonObject = extraction.jsonObject
        if let diagnostics {
            jsonObject["providerMetadata"] = [
                "provider": "apple-foundation",
                "modelCallCount": diagnostics.modelCallCount,
                "candidateCount": diagnostics.candidateCount,
                "modelClassifiedCount": diagnostics.modelClassifiedCount,
                "deterministicFallbackCount": diagnostics.deterministicFallbackCount
            ]
        }
        let data = try JSONSerialization.data(
            withJSONObject: jsonObject,
            options: [.sortedKeys, .withoutEscapingSlashes]
        )

        return String(data: data, encoding: .utf8) ?? "{}"
    }
}
#endif
