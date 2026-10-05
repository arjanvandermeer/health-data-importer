import Foundation
import Testing
@testable import HealthDataImporterCore

@Test(arguments: [
    ("Weight 75 (kg)", "Weight", "75", "(kg)", 75.0),
    ("Weight (kg) 75", "Weight", "75", "(kg)", 75.0),
    ("Height 178 (cm)", "Height", "178", "(cm)", 178.0),
    ("Height (cm): 178", "Height", "178", "(cm)", 178.0),
    ("Weight ( kg ) 75", "Weight", "75", "( kg )", 75.0)
])
func parenthesizedUnitsPreserveSourceAndValidate(
    source: String, name: String, value: String, unit: String, expectedValue: Double
) throws {
    let catalog = try HealthKitMetricCatalog.load()
    for tokenize in [false, true] {
        let tokenizer = try DocumentTokenizer()
        let text = tokenize
            ? try tokenizer.tokenizeDocument(fileName: "sample.txt", text: source).tokenizedText
            : source
        let candidates = try ObservationCandidateExtractor.extract(from: text)
        let candidate = try #require(candidates.first)
        #expect(candidates.count == 1)
        func restored(_ text: String) -> String { tokenize ? tokenizer.detokenize(text) : text }
        #expect(restored(candidate.deterministicName) == name)
        #expect(restored(candidate.value) == value)
        #expect(restored(candidate.unit ?? "") == unit)
        #expect(restored(candidate.sourceText) == source)
        let observation: [String: Any] = [
            "name": restored(candidate.deterministicName), "value": restored(candidate.value),
            "unit": restored(candidate.unit ?? ""), "sourceText": restored(candidate.sourceText),
            "date": "2026-10-04"
        ]
        let evidence = try #require(SourceEvidenceVerifier(catalog: catalog).verify(observation, in: source))
        #expect(evidence.originalValue == value)
        #expect(evidence.originalUnit == unit)
        #expect(evidence.sourceOffset == 0)
        #expect(evidence.sourceLength == source.utf16.count)
        let result = HealthKitObservationValidator(catalog: catalog).validate(
            index: 0, observation: observation, fallbackDate: nil
        )
        #expect(result.decision == .accept)
        #expect(result.canonicalValue == expectedValue)
    }
}

@Test func parenthesizedUnitsCannotBeBorrowedFromAnotherMeasurement() throws {
    let verifier = try SourceEvidenceVerifier(catalog: HealthKitMetricCatalog.load())
    let source = "Weight (kg) 75; Height (cm) 178"
    #expect(verifier.verify([
        "name": "Weight", "value": "75", "unit": "(cm)", "sourceText": source
    ], in: source) == nil)
    #expect(verifier.verify([
        "name": "Height", "value": "75", "unit": "(cm)", "sourceText": source
    ], in: source) == nil)
    #expect(verifier.verify([
        "name": "Weight", "value": "75", "unit": "(kg)", "sourceText": "Weight 75"
    ], in: "Weight 75\nUnrelated units (kg)") == nil)
}

@Test func parenthesizedUnitNormalizationDoesNotAcceptAnnotationsOrBrokenDelimiters() throws {
    let mapping = try #require(HealthKitMetricCatalog.load().mapping(for: "Weight"))
    #expect(mapping.convert(75, from: "(kg)") == 75)
    for unit in ["(kg", "kg)", "((kg))", "(kg estimated)", "kg (estimated)", "(lb/kg)"] {
        #expect(!mapping.supports(unit: unit))
        #expect(mapping.convert(75, from: unit) == nil)
    }
}

@Test func conflictingExplicitUnitsMustNotBecomeAnAcceptedMeasurement() throws {
    let catalog = try HealthKitMetricCatalog.load()
    let source = "Weight (kg) 75 lb"
    let candidate = try #require(ObservationCandidateExtractor.extract(from: source).first)
    #expect(candidate.sourceText == source)
    let result = HealthKitObservationValidator(catalog: catalog).validate(index: 0, observation: [
        "name": candidate.deterministicName, "value": candidate.value,
        "unit": candidate.unit ?? "", "sourceText": candidate.sourceText, "date": "2026-10-04"
    ], fallbackDate: nil)
    #expect(result.decision != .accept)
}
