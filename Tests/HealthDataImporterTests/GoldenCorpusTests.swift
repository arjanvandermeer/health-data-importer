import Foundation
import Testing
@testable import HealthDataImporterCore

struct GoldenCorpusTests {
    @Test func independentCorpusCoversCatalogAndReportsPerfectMetrics() throws {
        let corpus = try GoldenCorpusSuite.load()
        let catalog = try loadCatalogEntries()
        #expect(corpus.schemaVersion == 2)
        #expect(corpus.corpusVersion == "v2")
        #expect(Set(corpus.documents.flatMap(\.descriptor.tags)).isSuperset(of: requiredCorpusTags))
        #expect(corpus.documents.allSatisfy { document in
            document.descriptor.sourceFile != document.descriptor.expectationFile
                && document.descriptor.sourceFile != document.descriptor.candidateFile
                && document.descriptor.expectationFile != document.descriptor.candidateFile
                && ["recorded-offline-candidate", "blocked-before-model"]
                    .contains(document.candidate.producer.kind)
        })

        let expectedKeys = Set(
            corpus.documents.flatMap(\.expectation.observations).compactMap(\.healthKitKey)
        )
        #expect(expectedKeys == Set(catalog.map(\.healthKitIdentifier)))

        let evaluation = try GoldenCorpusEvaluator.evaluate(corpus.documents)
        let report = evaluation.report
        print("Golden corpus metrics: \(report)")
        #expect(evaluation.findings.isEmpty, "\(evaluation.findings.joined(separator: "\n"))")
        #expect(report.precision == 1)
        #expect(report.recall == 1)
        #expect(report.missingObservations == 0)
        #expect(report.unexpectedObservations == 0)
        #expect(report.duplicateObservations == 0)
        #expect(report.mismatchedObservations == 0)
        #expect(report.validationMismatches == 0)
        #expect(report.falseAcceptances == 0)
        #expect(report.falseRejections == 0)
        #expect(report.unsupportedClassification == 1)
        #expect(report.traceability == 1)
    }

    @Test func evaluatorDetectsMissingUnexpectedDuplicateAndMismatchedCandidates() throws {
        let document = makeDocument(
            sourceText: "Heart rate: 72 bpm\nWeight: 70 kg\nTemperature: 36.8 degC",
            expected: [
                expected("Heart rate", "72", "bpm", "Heart rate: 72 bpm"),
                expected("Weight", "70", "kg", "Weight: 70 kg"),
                expected("Temperature", "36.8", "degC", "Temperature: 36.8 degC")
            ],
            candidates: [
                candidate("Heart rate", "72", "bpm", "Heart rate: 72 bpm"),
                candidate("Heart rate", "72", "bpm", "Heart rate: 72 bpm"),
                candidate("Weight", "999", "kg", "Weight: 999 kg"),
                candidate("Step count", "100", "count", "Step count: 100 count")
            ]
        )

        let result = try GoldenCorpusEvaluator.evaluate([document])

        #expect(result.report.exactMatches == 1)
        #expect(result.report.missingObservations == 1)
        #expect(result.report.unexpectedObservations == 1)
        #expect(result.report.duplicateObservations == 1)
        #expect(result.report.mismatchedObservations == 1)
        #expect(result.report.falseAcceptances == 2)
        #expect(result.report.falseRejections == 1)
        #expect(result.report.precision == 0.25)
        #expect(result.report.recall == 1.0 / 3.0)
        #expect(result.findings.count >= 4)
    }

    @Test func evaluatorUsesInjectedExtractionOutputInsteadOfExpectedTruth() throws {
        let corpus = try GoldenCorpusSuite.load()
        let document = try #require(
            corpus.documents.first { $0.descriptor.id == "all-supported-metrics-table" }
        )

        let pipeline = EmptyCorpusExtractionPipeline()
        let result = try GoldenCorpusEvaluator.evaluate([document], using: pipeline)

        #expect(result.report.exactMatches == 0)
        #expect(result.report.missingObservations == document.expectation.observations.count)
        #expect(result.report.recall == 0)
        #expect(pipeline.inputs.count == 1)
        #expect(pipeline.inputs[0].documentID == document.descriptor.id)
        #expect(pipeline.inputs[0].sourceText == document.sourceText)
        #expect(pipeline.inputs[0].sourceSHA256 == document.descriptor.sourceSHA256)
    }

    @Test func traceabilityRequiresDistinctExactSourceOccurrences() throws {
        let expectation = expected("Heart rate", "72", "bpm", "Heart rate: 72 bpm")
        let secondExpectation = CorpusExpectedObservation(
            name: expectation.name,
            value: expectation.value,
            unit: expectation.unit,
            sourceEvidence: expectation.sourceEvidence,
            sourceOccurrence: 2,
            expectedDecision: expectation.expectedDecision,
            healthKitKey: expectation.healthKitKey,
            canonicalValue: expectation.canonicalValue,
            canonicalUnit: expectation.canonicalUnit
        )
        let document = makeDocument(
            sourceText: "Heart rate: 72 bpm",
            expected: [expectation, secondExpectation],
            candidates: [
                candidate("Heart rate", "72", "bpm", "Heart rate: 72 bpm"),
                candidate("Heart rate", "72", "bpm", "Heart rate: 72 bpm")
            ]
        )

        let result = try GoldenCorpusEvaluator.evaluate([document])

        #expect(result.report.exactMatches == 2)
        #expect(result.report.traceability == 0.5)
        #expect(result.findings.contains { $0.contains("source occurrence") })
    }

    @Test func generatedCatalogBoundariesAreAcceptedDeterministically() throws {
        let catalog = try loadCatalogEntries()
        let observations: [[String: Any]] = catalog.flatMap { mapping in
            let unit = mapping.units.map(\.unit).first { !$0.isEmpty } ?? "count"
            if mapping.valueKind == "bloodPressure",
               let systolic = mapping.components.first(where: { $0.role == "systolic" }),
               let diastolic = mapping.components.first(where: { $0.role == "diastolic" }) {
                return [
                    (systolic.minimum, diastolic.minimum),
                    (systolic.maximum, diastolic.maximum)
                ].map { values in
                    [
                        "name": mapping.aliases[0],
                        "value": "\(values.0)/\(values.1)",
                        "unit": unit,
                        "date": "2026-07-09",
                        "sourceText": "\(mapping.aliases[0]): \(values.0)/\(values.1) \(unit)"
                    ]
                }
            }
            return [mapping.minimum, mapping.maximum].map { value in
                [
                    "name": mapping.aliases[0],
                    "value": String(value),
                    "unit": unit,
                    "date": "2026-07-09",
                    "sourceText": "\(mapping.aliases[0]): \(value) \(unit)"
                ]
            }
        }
        let data = try JSONSerialization.data(
            withJSONObject: ["observations": observations],
            options: [.sortedKeys]
        )
        let raw = try #require(String(data: data, encoding: .utf8))
        let output = try HealthKitValidator.validate(
            rawLLMResponse: raw,
            identityValidation: testCorpusIdentity()
        )
        #expect(output.validation.summary.totalObservations == catalog.count * 2)
        #expect(output.validation.summary.accepted == catalog.count * 2)
        #expect(output.validation.summary.rejected == 0)
    }

    @Test func generatedUnicodeTokenLimitsAndNestedJSONRoundTripExactly() throws {
        let fixedInputs = [
            "Patient name: Zoë Ångström\nBMI 22,9 kg/m²",
            "患者メモ ❤️ pulse +72 bpm",
            "Cafe\u{301}: -0.0001 mmol/L and 9.99E+12 count",
            "Boundary 0 20 30 45 50 160 240 260 100000"
        ]
        var generator = CorpusGenerator(state: 0xC0FFEE)
        let generated = (0..<100).map { index in
            "case-\(index)-\(generator.next())-Δ-\(generator.next() % 10_000).\(generator.next() % 1_000)"
        }
        for input in fixedInputs + generated {
            let tokenizer = try DocumentTokenizer()
            let tokenized = try tokenizer.tokenize(input)
            #expect(tokenizer.detokenize(tokenized) == input)
        }

        let limited = try DocumentTokenizer(maxTokenCount: 4)
        let withinLimit = "values 10 20 30 40"
        #expect(limited.detokenize(try limited.tokenize(withinLimit)) == withinLimit)
        #expect(throws: DocumentTokenizerError.self) {
            try limited.tokenize("values 10 20 30 40 50")
        }

        let nestedTokenizer = try DocumentTokenizer()
        _ = try nestedTokenizer.tokenize("Patient name: Zoë Ångström; result 72 bpm")
        let nameToken = try #require(
            nestedTokenizer.tokenMap.first { $0.value == "Zoë Ångström" }?.key
        )
        let valueToken = try #require(nestedTokenizer.tokenMap.first { $0.value == "72" }?.key)
        let nested: [String: Any] = [
            "patient": ["name": nameToken],
            "groups": [["value": valueToken], ["unchanged": true]],
            "null": NSNull()
        ]
        let restored = nestedTokenizer.detokenizeJSONValue(nested) as? [String: Any]
        let patient = restored?["patient"] as? [String: Any]
        let groups = restored?["groups"] as? [[String: Any]]
        #expect(patient?["name"] as? String == "Zoë Ångström")
        #expect(groups?.first?["value"] as? String == "72")
        #expect(groups?[1]["unchanged"] as? Bool == true)
    }

    private func makeDocument(
        sourceText: String,
        expected: [CorpusExpectedObservation],
        candidates: [CorpusCandidateObservation]
    ) -> GoldenCorpusDocument {
        let descriptor = GoldenCorpusDocumentDescriptor(
            id: "evaluator-regression",
            purpose: "Evaluator regression",
            tags: [],
            primaryDate: "2026-07-05",
            promptSafety: .allowed,
            sourceFile: "source.txt",
            expectationFile: "expected.json",
            candidateFile: "candidate.json",
            sourceSHA256: "source",
            expectationSHA256: "expected",
            candidateSHA256: "candidate",
            expectationRevision: 1,
            expectationChangeID: "test-r1"
        )
        return GoldenCorpusDocument(
            descriptor: descriptor,
            sourceText: sourceText,
            expectation: CorpusExpectationFixture(
                schemaVersion: 1,
                documentID: descriptor.id,
                revision: 1,
                changeID: descriptor.expectationChangeID,
                observations: expected
            ),
            candidate: RecordedCandidateFixture(
                schemaVersion: 1,
                documentID: descriptor.id,
                sourceSHA256: descriptor.sourceSHA256,
                producer: .init(kind: "recorded-offline-candidate", name: "test", version: "1"),
                response: .init(
                    sourceSummary: .init(inferredPrimaryDate: descriptor.primaryDate),
                    observations: candidates
                )
            )
        )
    }

    private func expected(
        _ name: String,
        _ value: String,
        _ unit: String,
        _ source: String
    ) -> CorpusExpectedObservation {
        let mapping: (String, Double, String)
        switch name {
        case "Heart rate":
            mapping = ("HKQuantityTypeIdentifier.heartRate", 72, "count/min")
        case "Weight":
            mapping = ("HKQuantityTypeIdentifier.bodyMass", 70, "kg")
        default:
            mapping = ("HKQuantityTypeIdentifier.bodyTemperature", 36.8, "degC")
        }
        return CorpusExpectedObservation(
            name: name,
            value: value,
            unit: unit,
            sourceEvidence: source,
            sourceOccurrence: 1,
            expectedDecision: .accept,
            healthKitKey: mapping.0,
            canonicalValue: mapping.1,
            canonicalUnit: mapping.2
        )
    }

    private func candidate(
        _ name: String,
        _ value: String,
        _ unit: String,
        _ source: String
    ) -> CorpusCandidateObservation {
        CorpusCandidateObservation(
            name: name,
            value: value,
            unit: unit,
            date: "2026-07-05",
            sourceText: source
        )
    }
}

private final class EmptyCorpusExtractionPipeline: OfflineCorpusExtractionPipeline {
    private(set) var inputs: [OfflineCorpusExtractionInput] = []

    func extract(_ input: OfflineCorpusExtractionInput) throws -> CorpusCandidateResponse {
        inputs.append(input)
        return CorpusCandidateResponse(
            sourceSummary: .init(inferredPrimaryDate: input.primaryDate),
            observations: []
        )
    }
}

private let requiredCorpusTags: Set<String> = [
    "all-metrics", "ranges", "exponent", "scientific-notation", "date", "locale",
    "duplicates", "table", "ocr-noise", "adversarial", "unicode", "boundaries"
]

private struct CatalogEntry: Decodable {
    let healthKitIdentifier: String
    let aliases: [String]
    let minimum: Double
    let maximum: Double
    let units: [UnitEntry]
    let valueKind: String?
    let components: [ComponentEntry]

    struct UnitEntry: Decodable {
        let unit: String
    }

    struct ComponentEntry: Decodable {
        let role: String
        let minimum: Double
        let maximum: Double
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        healthKitIdentifier = try container.decode(String.self, forKey: .healthKitIdentifier)
        aliases = try container.decode([String].self, forKey: .aliases)
        minimum = try container.decode(Double.self, forKey: .minimum)
        maximum = try container.decode(Double.self, forKey: .maximum)
        units = try container.decode([UnitEntry].self, forKey: .units)
        valueKind = try container.decodeIfPresent(String.self, forKey: .valueKind)
        components = try container.decodeIfPresent([ComponentEntry].self, forKey: .components) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case aliases
        case components
        case healthKitIdentifier
        case maximum
        case minimum
        case units
        case valueKind
    }
}

private struct CorpusGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state
    }
}

private func loadCatalogEntries() throws -> [CatalogEntry] {
    let url = try #require(
        ResourceBundle.current.url(forResource: "healthkit-metrics", withExtension: "json")
    )
    return try JSONDecoder().decode([CatalogEntry].self, from: Data(contentsOf: url))
}

private func testCorpusIdentity() -> IdentityValidationReport {
    IdentityValidationReport(
        decision: .unableToVerify,
        extractedPatient: .init(name: nil, dateOfBirth: nil),
        activeUser: .init(
            localAccountFullName: nil,
            contactsMeCardName: nil,
            contactsMeCardDateOfBirth: nil,
            contactsStatus: "synthetic corpus",
            healthKitDateOfBirth: nil,
            healthKitStatus: "synthetic corpus"
        ),
        checks: [],
        reasons: []
    )
}
