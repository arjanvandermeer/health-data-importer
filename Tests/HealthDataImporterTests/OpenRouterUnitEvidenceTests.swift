import Foundation
import Testing
@testable import HealthDataImporterCore

// The shared pipeline preserves model quotes; source candidates now own complete unit evidence.
@Test func openRouterPreservesShortQuoteAndExtractsAdjacentTokenizedUnitLocally() throws {
    let quote = "eGFR TOKEN_AAAA"
    let result = try unitEvidenceObservation(source: "\(quote) TOKEN_AAAB > TOKEN_AAAC", quote: quote)
    #expect(result["sourceText"] as? String == quote)
    #expect(result["value"] as? String == "TOKEN_AAAA")
    #expect(result["unit"] as? String == "TOKEN_AAAB")
    let candidates = try ObservationCandidateExtractor.extract(from: "\(quote) TOKEN_AAAB")
    let candidate = try #require(candidates.first)
    #expect(candidate.value == "TOKEN_AAAA")
    #expect(candidate.unit == "TOKEN_AAAB")
    #expect(candidate.sourceText == "\(quote) TOKEN_AAAB")
}

@Test func openRouterUnitEvidencePreservesExactWhitespaceAndLiteralUnit() throws {
    let result = try unitEvidenceObservation(
        source: "eGFR TOKEN_AAAA\tmL/min/1.73m2 > TOKEN_AAAC",
        quote: "eGFR TOKEN_AAAA", unit: "mL/min/1.73m2"
    )
    #expect(result["sourceText"] as? String == "eGFR TOKEN_AAAA")
    let source = "eGFR 95\tmL/min/1.73m2"
    let evidence = try #require(SourceEvidenceVerifier(catalog: HealthKitMetricCatalog.load()).verify([
        "name": "eGFR", "value": "95", "unit": "mL/min/1.73m2", "sourceText": source
    ], in: source))
    #expect(evidence.originalUnit == "mL/min/1.73m2")
    #expect((source as NSString).substring(with: NSRange(location: evidence.sourceOffset, length: evidence.sourceLength)) == source)
}

@Test(arguments: [
    "eGFR TOKEN_AAAA\nTOKEN_AAAB",
    "eGFR TOKEN_AAAA\r\nTOKEN_AAAB",
    "eGFR TOKEN_AAAA other measurement TOKEN_AAAB",
    "eGFR TOKEN_AAAA TOKEN_AAABC",
    "eGFR TOKEN_AAAA TOKEN_AAAC",
    "eGFR TOKEN_AAAD TOKEN_AAAB",
    "eGFR TOKEN_AAAA TOKEN_AAAB\neGFR TOKEN_AAAA TOKEN_AAAC"
])
func openRouterDoesNotRepairAmbiguousOrUnrelatedUnitEvidence(_ source: String) throws {
    let quote = "eGFR TOKEN_AAAA"
    #expect(try unitEvidenceObservation(source: source, quote: quote)["sourceText"] as? String == quote)
}

@Test func openRouterKeepsCompleteEvidenceAndUnknownFieldsUnchanged() throws {
    let source = "eGFR TOKEN_AAAA TOKEN_AAAB"
    #expect(try unitEvidenceObservation(source: source, quote: source)["sourceText"] as? String == source)
    for unit in ["", "\nTOKEN_AAAB"] {
        #expect(try unitEvidenceObservation(source: source, quote: "eGFR TOKEN_AAAA", unit: unit)["sourceText"] as? String == "eGFR TOKEN_AAAA")
    }
    #expect(try unitEvidenceObservation(source: source, quote: "")["sourceText"] as? String == "")
    #expect(try unitEvidenceObservation(source: source, quote: "eGFR")["sourceText"] as? String == "eGFR")
}

private func unitEvidenceObservation(
    source: String, quote: String, unit: String = "TOKEN_AAAB"
) throws -> [String: Any] {
    let data = try JSONSerialization.data(withJSONObject: ["observations": [[
        "name": "eGFR", "value": "TOKEN_AAAA", "unit": unit, "sourceText": quote
    ]]])
    let document = ImportedDocument(
        url: URL(fileURLWithPath: "/tmp/synthetic.txt"), fileName: "TOKEN_FILENAME", documentType: "text",
        text: source, originalCharacterCount: source.count, visibleCharacterCount: source.count, wasTruncated: false
    )
    let response = try ExtractionResponsePostprocessor.sanitize(String(decoding: data, as: UTF8.self), document: document)
    let root = try #require(JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any])
    let observations = try #require(root["observations"] as? [[String: Any]])
    return try #require(observations.first)
}
