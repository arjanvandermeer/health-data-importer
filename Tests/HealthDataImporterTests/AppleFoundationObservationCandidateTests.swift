import Foundation
import Testing
@testable import HealthDataImporterCore

#if canImport(FoundationModels)
private let appleFoundationCandidateExpectationFiles = [
    "dummy_health_report.expected.json",
    "dummy_health_report_out_of_range.expected.json"
]

@Test(arguments: appleFoundationCandidateExpectationFiles)
func appleFoundationCandidatesPreserveEverySampleObservation(
    _ expectationFile: String
) throws {
    guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else {
        return
    }

    let expectation = try TestFixtures.sampleExpectation(expectationFile)
    let document = try DocumentReader.importDocument(
        from: TestFixtures.sampleURL(expectation.document)
    )
    let tokenizer = try DocumentTokenizer()
    let tokenized = try tokenizer.tokenizeDocument(
        fileName: document.fileName,
        text: document.text
    )
    let candidates = try AppleFoundationObservationCandidateExtractor.extract(
        from: tokenized.tokenizedText
    )
    let actual = candidates.map {
        CandidateFixtureObservation(
            name: tokenizer.detokenize($0.deterministicName),
            value: tokenizer.detokenize($0.value),
            unit: tokenizer.detokenize($0.unit ?? ""),
            category: $0.deterministicCategory,
            sourceText: tokenizer.detokenize($0.sourceText)
        )
    }

    let actualDescription = actual
        .map { "\($0.name)=\($0.value) \($0.unit) [\($0.category)]" }
        .joined(separator: ", ")
    #expect(actual.count == expectation.requiredObservations.count, "Unexpected candidates: \(actualDescription)")
    #expect(candidates.map(\.id) == (0..<candidates.count).map(candidateID))

    for expected in expectation.requiredObservations {
        #expect(actual.contains {
            $0.name == expected.name
                && $0.value == expected.value
                && $0.unit == expected.unit
                && $0.category == expected.appleHealthCategory
                && $0.sourceText == expected.sourceText
        }, "Missing exact candidate evidence for \(expected.name) in \(expectation.document)")
    }
}

@Test func appleFoundationCandidateExtractionPreservesOrderedTokenizedEvidence() throws {
    guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else {
        return
    }

    let text = """
    Body Measurements
    Height TOKEN_AAAA cm Self-reported
    Weight TOKEN_AAAB kg BMI TOKEN_AAAC TOKEN_AAAD
    Vital Signs
    Blood pressure TOKEN_AAAE/TOKEN_AAAF mmHg
    Body fat percentage 23.4%
    Laboratory Results
    TOKEN_HEMOGLOBIN_A_ONE_C TOKEN_AAAG mmol/mol < TOKEN_AAAH
    Creatinine TOKEN_AAAI umol/L TOKEN_AAAJ - TOKEN_AAAK
    Target glucose TOKEN_AAAL-TOKEN_AAAM mmol/L
    """

    let candidates = try AppleFoundationObservationCandidateExtractor.extract(from: text)
    #expect(candidates.count == 8)

    #expect(candidates.map(\.id) == [
        "CANDIDATE_AAAA", "CANDIDATE_AAAB", "CANDIDATE_AAAC", "CANDIDATE_AAAD",
        "CANDIDATE_AAAE", "CANDIDATE_AAAF", "CANDIDATE_AAAG", "CANDIDATE_AAAH"
    ])
    #expect(candidates.map(\.rawLabel) == [
        "Height", "Weight", "BMI", "Blood pressure", "Body fat percentage",
        "TOKEN_HEMOGLOBIN_A_ONE_C", "Creatinine", "Target glucose"
    ])
    #expect(candidates.map(\.value) == [
        "TOKEN_AAAA", "TOKEN_AAAB", "TOKEN_AAAC", "TOKEN_AAAE/TOKEN_AAAF",
        "23.4", "TOKEN_AAAG", "TOKEN_AAAI", "TOKEN_AAAL-TOKEN_AAAM"
    ])
    #expect(candidates.map(\.unit) == [
        "cm", "kg", "TOKEN_AAAD", "mmHg", "%", "mmol/mol", "umol/L", "mmol/L"
    ])
    #expect(candidates.map(\.sourceText) == [
        "Height TOKEN_AAAA cm Self-reported",
        "Weight TOKEN_AAAB kg BMI TOKEN_AAAC TOKEN_AAAD",
        "Weight TOKEN_AAAB kg BMI TOKEN_AAAC TOKEN_AAAD",
        "Blood pressure TOKEN_AAAE/TOKEN_AAAF mmHg",
        "Body fat percentage 23.4%",
        "TOKEN_HEMOGLOBIN_A_ONE_C TOKEN_AAAG mmol/mol < TOKEN_AAAH",
        "Creatinine TOKEN_AAAI umol/L TOKEN_AAAJ - TOKEN_AAAK",
        "Target glucose TOKEN_AAAL-TOKEN_AAAM mmol/L"
    ])
    #expect(candidates.map(\.deterministicCategory) == [
        "bodyMeasurement", "bodyMeasurement", "bodyMeasurement", "vital",
        "bodyMeasurement", "lab", "lab", "lab"
    ])
    #expect(try #require(candidates[safe: 5]).deterministicName == "TOKEN_HEMOGLOBIN_A_ONE_C")
}

@Test func appleFoundationCandidateExtractionDeduplicatesWithoutReordering() throws {
    guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else {
        return
    }

    let candidates = try AppleFoundationObservationCandidateExtractor.extract(
        from: "Height TOKEN_AAAA cm\nHeight TOKEN_AAAA cm\nWeight TOKEN_AAAB kg"
    )

    #expect(candidates.map(\.rawLabel) == ["Height", "Weight"])
    #expect(candidates.map(\.id) == ["CANDIDATE_AAAA", "CANDIDATE_AAAB"])
}

@Test func appleFoundationCandidateExtractionClassifiesActivityAndNutritionMetrics() throws {
    guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else {
        return
    }

    let candidates = try AppleFoundationObservationCandidateExtractor.extract(from: """
    Activity
    Steps TOKEN_AAAA count
    Nutrition
    Dietary water TOKEN_AAAB mL
    """)

    #expect(candidates.map(\.rawLabel) == ["Steps", "Dietary water"])
    #expect(candidates.map(\.deterministicCategory) == ["activity", "nutrition"])
}

@Test func appleFoundationReconciliationKeepsEveryCandidateUnderBadClassifications() throws {
    guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else {
        return
    }

    let candidates = [
        candidate(id: "CANDIDATE_AAAA", label: "Test A", value: "TOKEN_AAAA"),
        candidate(id: "CANDIDATE_AAAB", label: "Test B", value: "TOKEN_AAAB"),
        candidate(id: "CANDIDATE_AAAC", label: "Test C", value: "TOKEN_AAAC"),
        candidate(id: "CANDIDATE_AAAD", label: "Height", value: "TOKEN_AAAD", category: "bodyMeasurement")
    ]
    let classifications = [
        AppleFoundationObservationClassification(
            candidateID: "CANDIDATE_AAAC",
            name: "Test C",
            appleHealthCategory: "lab"
        ),
        AppleFoundationObservationClassification(
            candidateID: "CANDIDATE_AAAB",
            name: "Test B",
            appleHealthCategory: "vital"
        ),
        AppleFoundationObservationClassification(
            candidateID: "CANDIDATE_AAAB",
            name: "Test B",
            appleHealthCategory: "lab"
        ),
        AppleFoundationObservationClassification(
            candidateID: "CANDIDATE_AAAD",
            name: "Height",
            appleHealthCategory: "not-a-category"
        ),
        AppleFoundationObservationClassification(
            candidateID: "CANDIDATE_ZZZZ",
            name: "Hallucinated",
            appleHealthCategory: "vital"
        )
    ]

    let result = AppleFoundationObservationReconciler.reconcile(
        candidates: candidates,
        classifications: classifications
    )

    #expect(result.observations.map(\.name) == ["Test A", "Test B", "Test C", "Height"])
    #expect(result.observations.map(\.value) == ["TOKEN_AAAA", "TOKEN_AAAB", "TOKEN_AAAC", "TOKEN_AAAD"])
    #expect(result.observations.map(\.appleHealthCategory) == ["other", "other", "lab", "bodyMeasurement"])
    #expect(result.diagnostics.candidateCount == 4)
    #expect(result.diagnostics.modelClassifiedCount == 1)
    #expect(result.diagnostics.deterministicFallbackCount == 3)
}

@Test func appleFoundationCandidatePipelineInvokesItsResponderExactlyOnce() async throws {
    guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else {
        return
    }

    let counter = AppleFoundationRequestCounter()
    let output = try await AppleFoundationObservationCandidatePipeline.run(
        documentText: "Novel marker TOKEN_AAAA unit"
    ) { candidates in
        await counter.recordCall()
        return (
            metadata: "metadata",
            classifications: [
                AppleFoundationObservationClassification(
                    candidateID: try #require(candidates.first?.id),
                    name: "Novel marker",
                    appleHealthCategory: "lab"
                )
            ]
        )
    }
    let requestCount = await counter.count

    #expect(requestCount == 1)
    #expect(output.metadata == "metadata")
    #expect(output.reconciliation.observations.count == 1)
    #expect(output.reconciliation.diagnostics.modelClassifiedCount == 1)
}

@Test func appleFoundationCandidatePipelineAcceptsPrecomputedBudgetedCandidates() async throws {
    guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else {
        return
    }

    let candidates = try AppleFoundationObservationCandidateExtractor.extract(
        from: "Novel marker TOKEN_AAAA unit"
    )
    let output = try await AppleFoundationObservationCandidatePipeline.run(
        candidates: candidates
    ) { receivedCandidates in
        #expect(receivedCandidates == candidates)
        return (metadata: "metadata", classifications: [])
    }

    #expect(output.metadata == "metadata")
    #expect(output.reconciliation.observations.count == 1)
    #expect(output.reconciliation.diagnostics.modelCallCount == 1)
}

@Test func appleFoundationReconciliationAcceptsOnlyTraceableRegistryAndCatalogAliases() throws {
    guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else {
        return
    }

    let candidates = [
        candidate(
            id: "CANDIDATE_AAAA",
            label: "TOKEN_HEMOGLOBIN_A_ONE_C",
            value: "TOKEN_AAAA",
            unit: "mmol/mol"
        ),
        candidate(
            id: "CANDIDATE_AAAB",
            label: "Weight",
            value: "TOKEN_AAAB",
            unit: "kg"
        ),
        candidate(
            id: "CANDIDATE_AAAC",
            label: "Novel marker",
            value: "TOKEN_AAAC"
        )
    ]
    let result = AppleFoundationObservationReconciler.reconcile(
        candidates: candidates,
        classifications: [
            .init(
                candidateID: "CANDIDATE_AAAA",
                name: "HbA1c",
                appleHealthCategory: "lab"
            ),
            .init(
                candidateID: "CANDIDATE_AAAB",
                name: "Body mass",
                appleHealthCategory: "bodyMeasurement"
            ),
            .init(
                candidateID: "CANDIDATE_AAAC",
                name: "Invented marker",
                appleHealthCategory: "lab"
            )
        ]
    )

    #expect(result.observations.map(\.name) == ["HbA1c", "Body mass", "Novel marker"])
    #expect(result.observations.map(\.appleHealthCategory) == ["lab", "bodyMeasurement", "other"])
    #expect(result.diagnostics.modelClassifiedCount == 2)
}

@Test func appleFoundationCandidateLimitErrorIsActionable() {
    let error = AppleFoundationObservationCandidateError.tooManyCandidates(456_976)
    #expect(error.errorDescription?.contains("more than 456976 observation candidates") == true)
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
private func candidate(
    id: String,
    label: String,
    value: String,
    unit: String? = "unit",
    category: String = "other"
) -> AppleFoundationObservationCandidate {
    AppleFoundationObservationCandidate(
        id: id,
        rawLabel: label,
        value: value,
        unit: unit,
        sourceText: "\(label) \(value) \(unit ?? "")".trimmingCharacters(in: .whitespaces),
        deterministicName: label,
        deterministicCategory: category
    )
}

private actor AppleFoundationRequestCounter {
    private(set) var count = 0

    func recordCall() {
        count += 1
    }
}

private struct CandidateFixtureObservation {
    let name: String
    let value: String
    let unit: String
    let category: String
    let sourceText: String
}

private func candidateID(_ index: Int) -> String {
    var value = index
    var suffix = Array(repeating: Character("A"), count: 4)
    for position in stride(from: suffix.count - 1, through: 0, by: -1) {
        suffix[position] = Character(UnicodeScalar(65 + value % 26)!)
        value /= 26
    }
    return "CANDIDATE_" + String(suffix)
}

private extension Array {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
#endif
