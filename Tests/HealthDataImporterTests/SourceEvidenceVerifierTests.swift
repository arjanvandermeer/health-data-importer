import Foundation
import Testing
@testable import HealthDataImporterCore

@Test func sourceEvidencePreservesOriginalOccurrenceAndRepresentations() throws {
    let source = "Report\nHeight: 178 cm\nHeight: 178 cm"
    let evidence = try #require(SourceEvidenceVerifier(catalog: HealthKitMetricCatalog.load()).verify([
        "name": "Height", "value": "178", "unit": "cm", "sourceText": "Height: 178 cm"
    ], in: source))
    #expect(evidence.originalValue == "178")
    #expect(evidence.originalUnit == "cm")
    #expect(evidence.sourceOffset == 7)
    #expect(evidence.sourceLength == 14)
    #expect(evidence.occurrenceID == "source:7:14")
}

@Test(arguments: [
    ["name": "Height", "value": "178", "unit": "cm", "sourceText": ""],
    ["name": "Height", "value": "178", "unit": "cm", "sourceText": "Height 178 cm"],
    ["name": "Height", "value": "78", "unit": "cm", "sourceText": "Height 178 cm; Weight 78 kg"],
    ["name": "Height", "value": "178", "unit": "m", "sourceText": "Height 178 cm; Weight 78 kg"],
    ["name": "Weight", "value": "178", "unit": "cm", "sourceText": "Height 178 cm; Weight 78 kg"],
    ["name": "Height", "value": "178 trailing garbage", "unit": "cm", "sourceText": "Height 178 cm; Weight 78 kg"]
])
func sourceEvidenceRejectsMissingQuotesAndMixedMeasurements(_ observation: [String: String]) throws {
    let source = observation["sourceText"] == "Height 178 cm"
        ? "Height 179 cm" : "Height 178 cm; Weight 78 kg"
    #expect(try SourceEvidenceVerifier(catalog: HealthKitMetricCatalog.load()).verify(observation, in: source) == nil)
}

@Test func sourceEvidenceSupportsNarrativeAndCompositeMeasurements() throws {
    let verifier = try SourceEvidenceVerifier(catalog: HealthKitMetricCatalog.load())
    #expect(verifier.verify([
        "name": "Height", "value": "178", "unit": "cm", "sourceText": "Height was measured at 178 cm"
    ], in: "Height was measured at 178 cm") != nil)
    let evidence = verifier.verify([
        "name": "Blood Pressure", "value": "122 / 78", "unit": "mmHg", "sourceText": "Blood pressure 122 / 78 mmHg"
    ], in: "Blood pressure 122 / 78 mmHg")
    #expect(evidence?.originalValue == "122 / 78")
    #expect(evidence?.originalUnit == "mmHg")
    #expect(verifier.verify([
        "name": "Novel Marker", "value": "5", "sourceText": "Novel Marker 5"
    ], in: "Novel Marker 5")?.originalUnit == nil)
}
