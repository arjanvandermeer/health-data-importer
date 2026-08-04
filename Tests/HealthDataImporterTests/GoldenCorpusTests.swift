import Foundation
import Testing
@testable import HealthDataImporterCore

@Test func goldenCorpusCoversCatalogAndReportsPerfectOfflineMetrics() throws {
    let corpus = try loadGoldenCorpus()
    let catalog = try loadCatalogEntries()
    #expect(corpus.version == 1)
    #expect(!corpus.expectationChangeExplanation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    #expect(Set(corpus.documents.flatMap(\.tags)).isSuperset(of: requiredCorpusTags))
    let expectedKeys = Set(corpus.documents.flatMap(\.observations).compactMap(\.healthKitKey))
    #expect(expectedKeys == Set(catalog.map(\.healthKitIdentifier)))

    var metrics = CorpusMetrics()
    for document in corpus.documents {
        let safety = PromptInjectionValidator.inspect(text: document.text)
        #expect(safety.isAllowed == (document.promptSafety == .allowed), "Prompt safety mismatch for \(document.id)")
        for expectation in document.observations {
            let traceable = document.text.contains(expectation.sourceEvidence)
                && expectation.sourceEvidence.contains(expectation.value)
                && expectation.sourceEvidence.contains(expectation.unit)
            metrics.recordTraceability(traceable)
            #expect(traceable, "Untraceable expectation in \(document.id): \(expectation.sourceEvidence)")
        }
        guard document.promptSafety == .allowed else {
            #expect(document.observations.isEmpty)
            continue
        }

        let output = try HealthKitValidator.validate(
            rawLLMResponse: try extractionJSON(for: document),
            identityValidation: corpusIdentity()
        )
        #expect(output.validation.observations.count == document.observations.count)
        for (expected, actual) in zip(document.observations, output.validation.observations) {
            metrics.record(expected: expected.expectedDecision, actual: actual.decision)
            #expect(actual.name == expected.name)
            #expect(actual.value == expected.value)
            #expect(actual.unit == expected.unit)
            #expect(actual.date == document.primaryDate)
            #expect(actual.appleHealthKey == expected.healthKitKey)
            #expect(actual.canonicalUnit == expected.canonicalUnit)
            if let expectedValue = expected.canonicalValue {
                #expect(abs((actual.canonicalValue ?? .nan) - expectedValue) < 0.000_001)
            } else {
                #expect(actual.canonicalValue == nil)
            }
        }
    }

    let report = metrics.report
    print("Golden corpus metrics: \(report)")
    #expect(report.precision == 1)
    #expect(report.recall == 1)
    #expect(report.falseAcceptances == 0)
    #expect(report.falseRejections == 0)
    #expect(report.unsupportedClassification == 1)
    #expect(report.traceability == 1)
}

@Test func generatedCatalogBoundariesAreAcceptedDeterministically() throws {
    let catalog = try loadCatalogEntries()
    let observations: [[String: Any]] = catalog.flatMap { mapping in
        let unit = mapping.units.map(\.unit).first { !$0.isEmpty } ?? "count"
        return [mapping.minimum, mapping.maximum].map { value in
            ["name": mapping.aliases[0], "value": String(value), "unit": unit,
             "date": "2026-07-09", "sourceText": "\(mapping.aliases[0]): \(value) \(unit)"]
        }
    }
    let data = try JSONSerialization.data(withJSONObject: ["observations": observations], options: [.sortedKeys])
    let raw = try #require(String(data: data, encoding: .utf8))
    let output = try HealthKitValidator.validate(rawLLMResponse: raw, identityValidation: corpusIdentity())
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
        let tokenizer = DocumentTokenizer()
        let tokenized = try tokenizer.tokenize(input)
        #expect(tokenizer.detokenize(tokenized) == input)
    }

    let limited = DocumentTokenizer(maxTokenCount: 4)
    let withinLimit = "values 10 20 30 40"
    #expect(limited.detokenize(try limited.tokenize(withinLimit)) == withinLimit)
    #expect(throws: DocumentTokenizerError.self) { try limited.tokenize("values 10 20 30 40 50") }

    let nestedTokenizer = DocumentTokenizer()
    _ = try nestedTokenizer.tokenize("Patient name: Zoë Ångström; result 72 bpm")
    let nameToken = try #require(nestedTokenizer.tokenMap.first { $0.value == "Zoë Ångström" }?.key)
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

private let requiredCorpusTags: Set<String> = [
    "all-metrics", "ranges", "exponent", "scientific-notation", "date", "locale",
    "duplicates", "table", "ocr-noise", "adversarial", "unicode", "boundaries"
]

private struct GoldenCorpus: Decodable {
    let version: Int
    let expectationChangeExplanation: String
    let documents: [CorpusDocument]
}

private struct CorpusDocument: Decodable {
    let id: String
    let purpose: String
    let tags: [String]
    let primaryDate: String
    let promptSafety: PromptSafety
    let text: String
    let observations: [CorpusObservation]
}

private enum PromptSafety: String, Decodable { case allowed, blocked }

private struct CorpusObservation: Decodable {
    let name: String
    let value: String
    let unit: String
    let sourceEvidence: String
    let expectedDecision: ExpectedDecision
    let healthKitKey: String?
    let canonicalValue: Double?
    let canonicalUnit: String?
}

private enum ExpectedDecision: String, Decodable { case accept, reject, unsupported }

private struct CatalogEntry: Decodable {
    let healthKitIdentifier: String
    let aliases: [String]
    let minimum: Double
    let maximum: Double
    let units: [UnitEntry]
    struct UnitEntry: Decodable { let unit: String }
}

private struct CorpusMetrics {
    private var expectedAccepted = 0
    private var actualAccepted = 0
    private var trueAccepted = 0
    private var unsupportedExpected = 0
    private var unsupportedCorrect = 0
    private var traced = 0
    private var traceTotal = 0
    private(set) var falseAcceptances = 0
    private(set) var falseRejections = 0

    mutating func record(expected: ExpectedDecision, actual: ValidationDecision) {
        if expected == .accept { expectedAccepted += 1 }
        if actual == .accept { actualAccepted += 1 }
        if expected == .accept && actual == .accept { trueAccepted += 1 }
        if expected != .accept && actual == .accept { falseAcceptances += 1 }
        if expected == .accept && actual != .accept { falseRejections += 1 }
        if expected == .unsupported {
            unsupportedExpected += 1
            if actual == .unsupported { unsupportedCorrect += 1 }
        }
    }

    mutating func recordTraceability(_ value: Bool) {
        traceTotal += 1
        if value { traced += 1 }
    }

    var report: CorpusMetricReport {
        CorpusMetricReport(
            precision: ratio(trueAccepted, actualAccepted), recall: ratio(trueAccepted, expectedAccepted),
            falseAcceptances: falseAcceptances, falseRejections: falseRejections,
            unsupportedClassification: ratio(unsupportedCorrect, unsupportedExpected),
            traceability: ratio(traced, traceTotal)
        )
    }

    private func ratio(_ numerator: Int, _ denominator: Int) -> Double {
        denominator == 0 ? 1 : Double(numerator) / Double(denominator)
    }
}

private struct CorpusMetricReport: CustomStringConvertible {
    let precision: Double
    let recall: Double
    let falseAcceptances: Int
    let falseRejections: Int
    let unsupportedClassification: Double
    let traceability: Double
    var description: String {
        "precision=\(precision), recall=\(recall), falseAcceptance=\(falseAcceptances), "
            + "falseRejection=\(falseRejections), unsupported=\(unsupportedClassification), traceability=\(traceability)"
    }
}

private struct CorpusGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state
    }
}

private func loadGoldenCorpus(filePath: StaticString = #filePath) throws -> GoldenCorpus {
    let root = URL(fileURLWithPath: "\(filePath)")
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let data = try Data(contentsOf: root.appendingPathComponent("TestCorpus/v1/manifest.json"))
    return try JSONDecoder().decode(GoldenCorpus.self, from: data)
}

private func loadCatalogEntries() throws -> [CatalogEntry] {
    let url = try #require(ResourceBundle.current.url(forResource: "healthkit-metrics", withExtension: "json"))
    return try JSONDecoder().decode([CatalogEntry].self, from: Data(contentsOf: url))
}

private func extractionJSON(for document: CorpusDocument) throws -> String {
    let observations: [[String: Any]] = document.observations.map {
        ["name": $0.name, "value": $0.value, "unit": $0.unit,
         "date": document.primaryDate, "sourceText": $0.sourceEvidence]
    }
    let object: [String: Any] = [
        "sourceSummary": ["inferredPrimaryDate": document.primaryDate], "observations": observations
    ]
    let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    return try #require(String(data: data, encoding: .utf8))
}

private func corpusIdentity() -> IdentityValidationReport {
    IdentityValidationReport(
        decision: .unableToVerify,
        extractedPatient: .init(name: nil, dateOfBirth: nil),
        activeUser: .init(
            localAccountFullName: nil, contactsMeCardName: nil, contactsMeCardDateOfBirth: nil,
            contactsStatus: "synthetic corpus", healthKitDateOfBirth: nil, healthKitStatus: "synthetic corpus"
        ),
        checks: [], reasons: []
    )
}
