import Foundation
import Testing
@testable import HealthDataImporterCore

@Test func structuredTableRendererPreservesEveryCellWithoutInventingContent() {
    let rendered = StructuredTableText.render(rows: [
        ["Test", "Result", "Unit", "Reference range", "Previous result"],
        ["Blood\npressure", "122 / 78", "mm\tHg", "90-140\r\n60-90", "120/80"]
    ])
    #expect(rendered == """
    [Document table]
    Test\tResult\tUnit\tReference range\tPrevious result
    Blood pressure\t122 / 78\tmm Hg\t90-140 60-90\t120/80
    [/Document table]
    """)
    #expect(StructuredTableText.render(rows: []) == "[Document table]\n[/Document table]")
}

@Test func structuredTableUsesReorderedHeadersAndPreservesDecimalEvidence() throws {
    let source = "Laboratory Results\n" + StructuredTableText.render(rows: [
        ["Reference range", "Unit", "Result", "Test"],
        ["3.9-5.5", "mmol/L", "+05,400", "Glucose"]
    ])
    let analysis = StructuredTableText.analyze(source)
    let measurement = try #require(analysis.measurements.first)
    let row = "3.9-5.5\tmmol/L\t+05,400\tGlucose"
    #expect(analysis.measurements.count == 1)
    #expect(analysis.tableLineIndices == Set(1...4))
    #expect(analysis.unsupportedTableCount == 0)
    #expect(measurement.label == "Glucose")
    #expect(measurement.value == "+05,400")
    #expect(measurement.unit == "mmol/L")
    #expect(measurement.sourceText == row)
    #expect(measurement.lineIndex == 3)
    #expect((source as NSString).substring(with: NSRange(
        location: measurement.sourceOffset, length: measurement.sourceLength
    )) == row)

    let candidate = try #require(ObservationCandidateExtractor.extract(from: source).first)
    #expect(candidate.rawLabel == "Glucose")
    #expect(candidate.value == "+05,400")
    #expect(candidate.unit == "mmol/L")
    #expect(candidate.sourceText == row)
    #expect(candidate.deterministicCategory == "lab")
    let verifier = try SourceEvidenceVerifier(catalog: HealthKitMetricCatalog.load())
    let evidence = try #require(verifier.verify([
        "name": "Blood glucose", "value": "+05,400", "unit": "mmol/L", "sourceText": row
    ], in: source))
    #expect(evidence.sourceOffset == measurement.sourceOffset)
    #expect(evidence.sourceLength == row.utf16.count)
    #expect(evidence.originalValue == "+05,400")
    #expect(evidence.originalUnit == "mmol/L")
    #expect(verifier.verify([
        "name": "Glucose", "value": "5.4", "unit": "mmol/L", "sourceText": row
    ], in: source) == nil)
}

@Test func structuredTableRecognizesDutchHeadersAndSeparateUnitCells() throws {
    let source = StructuredTableText.render(rows: [
        [" EENHEID ", "Uitslag", "Bepaling", "Referentiewaarden"],
        ["mmol/L", "5,40", "Glucose", "3,9 - 5,5"],
        ["kg", "78", "Weight", "60-90"]
    ])
    let analysis = StructuredTableText.analyze(source)
    #expect(analysis.measurements.map(\.label) == ["Glucose", "Weight"])
    #expect(analysis.measurements.map(\.value) == ["5,40", "78"])
    #expect(analysis.measurements.map(\.unit) == ["mmol/L", "kg"])
    #expect(analysis.unsupportedTableCount == 0)
    let candidates = try ObservationCandidateExtractor.extract(from: source)
    #expect(candidates.map(\.value) == ["5,40", "78"])
}

@Test(arguments: ["5", "+5.40", "-0,050", "000.400", "TOKEN_AAAA"])
func structuredTablePreservesEntireScalarValues(_ value: String) throws {
    let source = StructuredTableText.render(rows: [["Test", "Result", "Unit"], ["Glucose", value, "mmol/L"]])
    let measurement = try #require(StructuredTableText.analyze(source).measurements.first)
    #expect(measurement.value == value)
    #expect(try ObservationCandidateExtractor.extract(from: source).first?.value == value)
    let evidence = try SourceEvidenceVerifier(catalog: HealthKitMetricCatalog.load()).verify([
        "name": "Glucose", "value": value, "unit": "mmol/L", "sourceText": measurement.sourceText
    ], in: source)
    #expect(evidence?.originalValue == value)
}

@Test(arguments: [
    "<5", ">=5", "5-7", "5 to 7", "5 / 7", "5 7", "5.0 6.0", "5.4 mmol/L 7",
    "5 +/- 1", "TOKEN_AAAA-TOKEN_AAAB", "5 H", "5.4 mg/dL", "5e2", "NaN", ""
])
func structuredTableRejectsNonScalarResultCellsWithoutGenericFallback(_ value: String) throws {
    let source = StructuredTableText.render(rows: [["Test", "Result", "Unit"], ["Height", value, "cm"]])
    let analysis = StructuredTableText.analyze(source)
    #expect(analysis.measurements.isEmpty)
    #expect(analysis.unsupportedTableCount == 1)
    #expect(try ObservationCandidateExtractor.extract(from: source).isEmpty)
    #expect(try SourceEvidenceVerifier(catalog: HealthKitMetricCatalog.load()).verify([
        "name": "Height", "value": "5", "sourceText": source
    ], in: source) == nil)
}

@Test(arguments: [
    ["Test", "Result", "Result"],
    ["Test", "Value", "Results"],
    ["Test", "Result", "Previous result"],
    ["Test", "2026-11-21", "2026-11-20"],
    ["Test", "Result", "Date"],
    ["Test", "Result", "Unknown"],
    ["Test", "Name", "Result"],
    ["Test", "Unit", "Units", "Result"],
    ["Test", "Reference range", "Unit"],
    ["Column A", "Column B", "Column C"]
])
func structuredTableRejectsAmbiguousOrUnknownHeaders(_ headers: [String]) throws {
    let source = StructuredTableText.render(rows: [headers, ["Height", "178", "cm"]])
    let analysis = StructuredTableText.analyze(source)
    #expect(analysis.measurements.isEmpty)
    #expect(analysis.unsupportedTableCount == 1)
    #expect(analysis.tableLineIndices == Set(0...3))
    #expect(try ObservationCandidateExtractor.extract(from: source).isEmpty)
    #expect(try SourceEvidenceVerifier(catalog: HealthKitMetricCatalog.load()).verify([
        "name": "Height", "value": "178", "unit": "cm", "sourceText": "Height\t178\tcm"
    ], in: source) == nil)
}

@Test func structuredTableCannotVerifyReferenceOrCommentValuesAsResults() throws {
    let source = StructuredTableText.render(rows: [
        ["Test", "Reference range", "Result", "Unit", "Comment"],
        ["Height", "178 cm", "180", "cm", "Weight 78 kg"],
        ["Weight", "60-90", "80", "kg", "Height 178 cm"]
    ])
    let verifier = try SourceEvidenceVerifier(catalog: HealthKitMetricCatalog.load())
    #expect(try ObservationCandidateExtractor.extract(from: source).map(\.value) == ["180", "80"])
    for observation in [
        ["name": "Height", "value": "178", "unit": "cm", "sourceText": source],
        ["name": "Weight", "value": "78", "unit": "kg", "sourceText": source],
        ["name": "Height", "value": "80", "unit": "kg", "sourceText": source],
        ["name": "Height", "value": "180", "unit": "kg", "sourceText": source],
        ["name": "Height", "value": "180", "unit": "CM", "sourceText": source],
        ["name": "Height", "value": "180", "sourceText": source]
    ] {
        #expect(verifier.verify(observation, in: source) == nil)
    }
    #expect(verifier.verify([
        "name": "Stature", "value": "180", "unit": "cm", "sourceText": source
    ], in: source) != nil)
}

@Test func structuredTableDuplicateRowsRemainSeparateOrderedOccurrences() throws {
    let row = "Height\t178\tcm"
    let source = "Weight 78 kg\n" + StructuredTableText.render(rows: [
        ["Test", "Result", "Unit"], ["Height", "178", "cm"], ["Height", "178", "cm"]
    ]) + "\nHeight 178 cm"
    let candidates = try ObservationCandidateExtractor.extract(from: source)
    #expect(candidates.map(\.rawLabel) == ["Weight", "Height", "Height", "Height"])
    #expect(candidates.map(\.id) == ["CANDIDATE_AAAA", "CANDIDATE_AAAB", "CANDIDATE_AAAC", "CANDIDATE_AAAD"])
    #expect(candidates[1].sourceText == row)
    #expect(candidates[2].sourceText == row)
    let evidence = try SourceEvidenceVerifier(catalog: HealthKitMetricCatalog.load()).evidenceCandidates([
        "name": "Height", "value": "178", "unit": "cm", "sourceText": source
    ], in: source)
    #expect(evidence.count == 3)
    #expect(Set(evidence.map(\.occurrenceID)).count == 3)
    #expect(evidence.map(\.sourceOffset) == evidence.map(\.sourceOffset).sorted())
    #expect(evidence.prefix(2).allSatisfy { $0.sourceLength == row.utf16.count })
}

@Test func structuredTableTokenizedFieldsRemainVerbatimAndTraceable() throws {
    let source = "Laboratory Results\n" + StructuredTableText.render(rows: [
        ["Test", "Result", "Unit", "Reference range"],
        ["TOKEN_HEMOGLOBIN_A_ONE_C", "TOKEN_AAAA", "TOKEN_AAAB", "TOKEN_AAAC-TOKEN_AAAD"]
    ])
    let candidates = try ObservationCandidateExtractor.extract(from: source)
    let candidate = try #require(candidates.first)
    #expect(candidates.count == 1)
    #expect(candidate.rawLabel == "TOKEN_HEMOGLOBIN_A_ONE_C")
    #expect(candidate.value == "TOKEN_AAAA")
    #expect(candidate.unit == "TOKEN_AAAB")
    #expect(candidate.deterministicCategory == "lab")
    let verifier = try SourceEvidenceVerifier(catalog: HealthKitMetricCatalog.load())
    let evidence = verifier.verify([
        "name": candidate.rawLabel, "value": candidate.value, "unit": "TOKEN_AAAB", "sourceText": candidate.sourceText
    ], in: source)
    #expect(evidence?.originalValue == "TOKEN_AAAA")
    #expect(evidence?.originalUnit == "TOKEN_AAAB")
    #expect(verifier.verify([
        "name": candidate.rawLabel, "value": "TOKEN_AAAC", "unit": "TOKEN_AAAB", "sourceText": candidate.sourceText
    ], in: source) == nil)
}

@Test func structuredTableRetainsSafeRowsOfPartlyMalformedTables() throws {
    let source = StructuredTableText.render(rows: [
        ["Test", "Result", "Unit"], ["Height", "178", "cm"], ["Weight", "78"],
        ["Glucose", "<5.4", "mmol/L"], ["Weight", "80", "kg"], ["", "5", "mg"],
        ["Height", "180", "cm", "extra"], ["Height", "181", "cm 2"]
    ])
    let analysis = StructuredTableText.analyze(source)
    #expect(analysis.measurements.map(\.value) == ["178", "80"])
    #expect(analysis.unsupportedTableCount == 1)
    #expect(analysis.tableLineIndices == Set(0...9))
    #expect(try ObservationCandidateExtractor.extract(from: source).map(\.value) == ["178", "80"])
    let verifier = try SourceEvidenceVerifier(catalog: HealthKitMetricCatalog.load())
    #expect(verifier.verify(["name": "Weight", "value": "78", "sourceText": source], in: source) == nil)
    #expect(verifier.verify(["name": "Height", "value": "180", "unit": "cm", "sourceText": source], in: source) == nil)
}

@Test(arguments: [
    "[Document table]\nTest\tResult\tUnit\nHeight\t178\tcm",
    "[Document table]\nTest\tResult\tUnit\n[Document table]\nHeight\t178\tcm\n[/Document table]\n[/Document table]",
    "[Document table]\nHeight\t178\tcm\n[/Document table]",
    "[Document table]\n\n[/Document table]"
])
func structuredTableMalformedBlocksAreQuarantined(_ source: String) throws {
    let analysis = StructuredTableText.analyze(source)
    #expect(analysis.measurements.isEmpty)
    #expect(analysis.unsupportedTableCount == 1)
    #expect(analysis.tableLineIndices.count == source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count)
    #expect(try ObservationCandidateExtractor.extract(from: source).isEmpty)
    #expect(try SourceEvidenceVerifier(catalog: HealthKitMetricCatalog.load()).verify([
        "name": "Height", "value": "178", "unit": "cm", "sourceText": source
    ], in: source) == nil)
}

@Test func structuredTableUsesUTF16OffsetsAndPhysicalCRLFLines() throws {
    let row = "Caf\u{00e9} marker\t-0,0050\t\u{00b5}g/L"
    let source = "Report \u{1f9ea}\r\n[Document table]\r\nTest\tResult\tUnit\r\n\r\n" + row + "\r\n[/Document table]"
    let analysis = StructuredTableText.analyze(source)
    let measurement = try #require(analysis.measurements.first)
    #expect(analysis.tableLineIndices == Set(1...5))
    #expect(measurement.lineIndex == 4)
    #expect(measurement.sourceOffset == (source as NSString).range(of: row).location)
    #expect(measurement.sourceLength == row.utf16.count)
    #expect(measurement.sourceText == row)
    #expect(try ObservationCandidateExtractor.extract(from: source).first?.sourceText == row)
    let evidence = try SourceEvidenceVerifier(catalog: HealthKitMetricCatalog.load()).verify([
        "name": "Caf\u{00e9} marker", "value": "-0,0050", "unit": "\u{00b5}g/L", "sourceText": row
    ], in: source)
    #expect(evidence?.sourceOffset == measurement.sourceOffset)
    #expect(evidence?.sourceLength == row.utf16.count)
}

@Test func structuredTableCombinedUnitsAndBloodPressureKeepExactSubstrings() throws {
    let source = StructuredTableText.render(rows: [
        ["Measurement", "Value"], ["Glucose", "5,40 mmol/L"],
        ["Blood pressure", "122 / 78 mmHg"], ["Body fat percentage", "23.40%"],
        ["Novel marker", "TOKEN_AAAA TOKEN_AAAB"], ["Cell count", "5.40 10^9/L"], ["BMI", "23.40"]
    ])
    let analysis = StructuredTableText.analyze(source)
    #expect(analysis.measurements.map(\.value) == ["5,40", "122 / 78", "23.40", "TOKEN_AAAA", "5.40", "23.40"])
    #expect(analysis.measurements.map(\.unit) == ["mmol/L", "mmHg", "%", "TOKEN_AAAB", "10^9/L", nil])
    #expect(analysis.unsupportedTableCount == 0)
    let verifier = try SourceEvidenceVerifier(catalog: HealthKitMetricCatalog.load())
    let evidence = try #require(verifier.verify([
        "name": "BP", "value": "122/78", "unit": "mmHg", "sourceText": "Blood pressure\t122 / 78 mmHg"
    ], in: source))
    #expect(evidence.originalValue == "122 / 78")
    #expect(evidence.originalUnit == "mmHg")
}

@Test(arguments: ["5e2", "5 e2", "5.4E-2", "5to7", "TOKEN_AAAATOKEN_AAAB", "5 mmol/L 7", "5 7"])
func structuredTableRejectsAmbiguousCombinedCells(_ value: String) throws {
    let source = StructuredTableText.render(rows: [["Test", "Result"], ["Height", value]])
    #expect(StructuredTableText.analyze(source).measurements.isEmpty)
    #expect(try ObservationCandidateExtractor.extract(from: source).isEmpty)
    #expect(try SourceEvidenceVerifier(catalog: HealthKitMetricCatalog.load()).verify([
        "name": "Height", "value": "5", "sourceText": source
    ], in: source) == nil)
}

@Test func structuredTableQuoteMustContainTheActualSelectedRow() throws {
    let source = StructuredTableText.render(rows: [
        ["Test", "Result", "Unit", "Reference range"], ["Height", "178", "cm", "160-190"], ["Weight", "78", "kg", "60-90"]
    ])
    let verifier = try SourceEvidenceVerifier(catalog: HealthKitMetricCatalog.load())
    #expect(verifier.verify([
        "name": "Height", "value": "178", "unit": "cm", "sourceText": "Height\t178\tcm"
    ], in: source) == nil)
    #expect(verifier.verify([
        "name": "Height", "value": "178", "unit": "cm", "sourceText": "Weight\t78\tkg\t60-90"
    ], in: source) == nil)
    #expect(verifier.verify([
        "name": "Height", "value": "178", "unit": "cm", "sourceText": "Height 178 cm 160-190"
    ], in: source) != nil)
}

@Test func structuredTablePaddedCellsKeepFullRawRowEvidence() throws {
    let row = "  Height  \t  +178,00  \t  cm  "
    let source = "[Document table]\n Test \t Result \t Unit \n" + row + "\n[/Document table]"
    let measurement = try #require(StructuredTableText.analyze(source).measurements.first)
    #expect(measurement.label == "Height")
    #expect(measurement.value == "+178,00")
    #expect(measurement.unit == "cm")
    let candidate = try #require(ObservationCandidateExtractor.extract(from: source).first)
    #expect(candidate.sourceText == row)
    let evidence = try #require(SourceEvidenceVerifier(catalog: HealthKitMetricCatalog.load()).verify([
        "name": "Height", "value": "+178,00", "unit": "cm", "sourceText": row
    ], in: source))
    #expect(evidence.sourceOffset == measurement.sourceOffset)
    #expect(evidence.sourceLength == row.utf16.count)
    #expect((source as NSString).substring(with: NSRange(
        location: evidence.sourceOffset, length: evidence.sourceLength
    )) == row)
    #expect(evidence.originalValue == "+178,00")
    #expect(evidence.originalUnit == "cm")
}

@Test func structuredTablePreservesNonTableBehaviorAndSectionScopes() throws {
    let source = """
    Height 178 cm
    Laboratory Results
    \(StructuredTableText.render(rows: [["Test", "Result"], ["Novel marker", "5"]]))
    Assessment
    \(StructuredTableText.render(rows: [["Test", "Result"], ["Invented marker", "8"], ["Weight", "78"]]))
    Weight 80 kg
    [/Document table]
    """
    let candidates = try ObservationCandidateExtractor.extract(from: source)
    #expect(candidates.map(\.rawLabel) == ["Height", "Novel marker", "Weight", "Weight"])
    #expect(candidates.map(\.deterministicCategory) == ["bodyMeasurement", "lab", "bodyMeasurement", "bodyMeasurement"])
    #expect(StructuredTableText.analyze(source).unsupportedTableCount == 1)
    let evidence = try SourceEvidenceVerifier(catalog: HealthKitMetricCatalog.load()).verify([
        "name": "Height", "value": "178", "unit": "cm", "sourceText": "Height 178 cm"
    ], in: source)
    #expect(evidence?.sourceOffset == 0)
    #expect(evidence?.sourceLength == 13)
}
