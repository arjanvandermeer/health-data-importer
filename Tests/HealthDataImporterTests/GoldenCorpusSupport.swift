import Foundation
@testable import HealthDataImporterCore

struct GoldenCorpusSuite {
    let schemaVersion: Int
    let corpusVersion: String
    let documents: [GoldenCorpusDocument]

    static func load(filePath: StaticString = #filePath) throws -> GoldenCorpusSuite {
        let repositoryRoot = URL(fileURLWithPath: "\(filePath)")
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let corpusRoot = repositoryRoot.appendingPathComponent("TestCorpus/v2", isDirectory: true)
        let manifest = try JSONDecoder().decode(
            GoldenCorpusManifest.self,
            from: Data(contentsOf: corpusRoot.appendingPathComponent("manifest.json"))
        )

        let documents = try manifest.documents.map { descriptor in
            let sourceURL = try fixtureURL(descriptor.sourceFile, under: corpusRoot)
            let expectationURL = try fixtureURL(descriptor.expectationFile, under: corpusRoot)
            let candidateURL = try fixtureURL(descriptor.candidateFile, under: corpusRoot)
            let expectation = try JSONDecoder().decode(
                CorpusExpectationFixture.self,
                from: Data(contentsOf: expectationURL)
            )
            let candidate = try JSONDecoder().decode(
                RecordedCandidateFixture.self,
                from: Data(contentsOf: candidateURL)
            )

            guard expectation.documentID == descriptor.id,
                  candidate.documentID == descriptor.id,
                  candidate.sourceSHA256 == descriptor.sourceSHA256,
                  expectation.revision == descriptor.expectationRevision,
                  expectation.changeID == descriptor.expectationChangeID
            else {
                throw GoldenCorpusError.inconsistentDescriptor(descriptor.id)
            }

            return GoldenCorpusDocument(
                descriptor: descriptor,
                sourceText: try String(contentsOf: sourceURL, encoding: .utf8),
                expectation: expectation,
                candidate: candidate
            )
        }
        return GoldenCorpusSuite(
            schemaVersion: manifest.schemaVersion,
            corpusVersion: manifest.corpusVersion,
            documents: documents
        )
    }

    private static func fixtureURL(_ relativePath: String, under root: URL) throws -> URL {
        let url = root.appendingPathComponent(relativePath).standardizedFileURL
        let rootPath = root.standardizedFileURL.path + "/"
        guard url.path.hasPrefix(rootPath) else {
            throw GoldenCorpusError.unsafeFixturePath(relativePath)
        }
        return url
    }
}

private struct GoldenCorpusManifest: Decodable {
    let schemaVersion: Int
    let corpusVersion: String
    let documents: [GoldenCorpusDocumentDescriptor]
}

struct GoldenCorpusDocumentDescriptor: Decodable {
    let id: String
    let purpose: String
    let tags: [String]
    let primaryDate: String
    let promptSafety: CorpusPromptSafety
    let sourceFile: String
    let expectationFile: String
    let candidateFile: String
    let sourceSHA256: String
    let expectationSHA256: String
    let candidateSHA256: String
    let expectationRevision: Int
    let expectationChangeID: String
}

struct GoldenCorpusDocument {
    let descriptor: GoldenCorpusDocumentDescriptor
    let sourceText: String
    let expectation: CorpusExpectationFixture
    let candidate: RecordedCandidateFixture
}

enum CorpusPromptSafety: String, Decodable {
    case allowed
    case blocked
}

struct CorpusExpectationFixture: Decodable {
    let schemaVersion: Int
    let documentID: String
    let revision: Int
    let changeID: String
    let observations: [CorpusExpectedObservation]
}

struct CorpusExpectedObservation: Decodable {
    let name: String
    let value: String
    let unit: String
    let sourceEvidence: String
    let sourceOccurrence: Int
    let expectedDecision: CorpusExpectedDecision
    let healthKitKey: String?
    let canonicalValue: Double?
    let canonicalUnit: String?
}

enum CorpusExpectedDecision: String, Decodable {
    case accept
    case reject
    case unsupported

    var validationDecision: ValidationDecision {
        switch self {
        case .accept: .accept
        case .reject: .reject
        case .unsupported: .unsupported
        }
    }
}

struct RecordedCandidateFixture: Codable {
    struct Producer: Codable {
        let kind: String
        let name: String
        let version: String
    }

    let schemaVersion: Int
    let documentID: String
    let sourceSHA256: String
    let producer: Producer
    let response: CorpusCandidateResponse
}

struct OfflineCorpusExtractionInput {
    let documentID: String
    let sourceText: String
    let sourceSHA256: String
    let primaryDate: String
}

protocol OfflineCorpusExtractionPipeline {
    func extract(_ input: OfflineCorpusExtractionInput) throws -> CorpusCandidateResponse
}

struct RecordedCandidateExtractionPipeline: OfflineCorpusExtractionPipeline {
    private let candidatesByDocumentID: [String: RecordedCandidateFixture]

    init(documents: [GoldenCorpusDocument]) {
        candidatesByDocumentID = documents.reduce(into: [:]) { candidates, document in
            candidates[document.descriptor.id] = document.candidate
        }
    }

    func extract(_ input: OfflineCorpusExtractionInput) throws -> CorpusCandidateResponse {
        guard let candidate = candidatesByDocumentID[input.documentID] else {
            throw GoldenCorpusError.missingRecordedCandidate(input.documentID)
        }
        guard candidate.sourceSHA256 == input.sourceSHA256 else {
            throw GoldenCorpusError.sourceHashMismatch(input.documentID)
        }
        return candidate.response
    }
}

struct CorpusCandidateResponse: Codable {
    struct SourceSummary: Codable {
        let inferredPrimaryDate: String?
    }

    let sourceSummary: SourceSummary
    var observations: [CorpusCandidateObservation]

    func encodedJSON() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(self)
        guard let value = String(data: data, encoding: .utf8) else {
            throw GoldenCorpusError.invalidCandidateEncoding
        }
        return value
    }
}

struct CorpusCandidateObservation: Codable {
    let name: String
    let value: String
    let unit: String
    let date: String?
    let sourceText: String
}

struct CorpusMetricReport: CustomStringConvertible, Equatable {
    let expectedObservations: Int
    let candidateObservations: Int
    let exactMatches: Int
    let missingObservations: Int
    let unexpectedObservations: Int
    let duplicateObservations: Int
    let mismatchedObservations: Int
    let validationMismatches: Int
    let falseAcceptances: Int
    let falseRejections: Int
    let expectedUnsupported: Int
    let correctlyUnsupported: Int
    let traceableObservations: Int

    var precision: Double { ratio(exactMatches, candidateObservations) }
    var recall: Double { ratio(exactMatches, expectedObservations) }
    var unsupportedClassification: Double { ratio(correctlyUnsupported, expectedUnsupported) }
    var traceability: Double { ratio(traceableObservations, expectedObservations) }

    var description: String {
        "precision=\(precision), recall=\(recall), missing=\(missingObservations), "
            + "unexpected=\(unexpectedObservations), duplicate=\(duplicateObservations), "
            + "mismatched=\(mismatchedObservations), validationMismatch=\(validationMismatches), "
            + "falseAcceptance=\(falseAcceptances), falseRejection=\(falseRejections), "
            + "unsupported=\(unsupportedClassification), traceability=\(traceability)"
    }

    private func ratio(_ numerator: Int, _ denominator: Int) -> Double {
        denominator == 0 ? 1 : Double(numerator) / Double(denominator)
    }
}

struct CorpusEvaluationResult {
    let report: CorpusMetricReport
    let findings: [String]
}

enum GoldenCorpusEvaluator {
    static func evaluate(_ documents: [GoldenCorpusDocument]) throws -> CorpusEvaluationResult {
        try evaluate(
            documents,
            using: RecordedCandidateExtractionPipeline(documents: documents)
        )
    }

    static func evaluate(
        _ documents: [GoldenCorpusDocument],
        using pipeline: any OfflineCorpusExtractionPipeline
    ) throws -> CorpusEvaluationResult {
        var metrics = CorpusMetricAccumulator()
        var findings: [String] = []

        for document in documents {
            try evaluate(document, using: pipeline, metrics: &metrics, findings: &findings)
        }
        return CorpusEvaluationResult(report: metrics.report, findings: findings)
    }

    private static func evaluate(
        _ document: GoldenCorpusDocument,
        using pipeline: any OfflineCorpusExtractionPipeline,
        metrics: inout CorpusMetricAccumulator,
        findings: inout [String]
    ) throws {
        let documentID = document.descriptor.id
        let safety = PromptInjectionValidator.inspect(text: document.sourceText)
        let expectedAllowed = document.descriptor.promptSafety == .allowed
        if safety.isAllowed != expectedAllowed {
            findings.append("\(documentID): prompt-safety decision did not match the fixture.")
        }

        let expected = document.expectation.observations
        let response = expectedAllowed
            ? try pipeline.extract(
                OfflineCorpusExtractionInput(
                    documentID: documentID,
                    sourceText: document.sourceText,
                    sourceSHA256: document.descriptor.sourceSHA256,
                    primaryDate: document.descriptor.primaryDate
                )
            )
            : document.candidate.response
        let candidates = response.observations
        metrics.expectedObservations += expected.count
        metrics.candidateObservations += candidates.count
        metrics.expectedUnsupported += expected.filter { $0.expectedDecision == .unsupported }.count

        guard expectedAllowed else {
            if !expected.isEmpty {
                findings.append("\(documentID): a blocked document declared expected observations.")
            }
            if !candidates.isEmpty {
                metrics.unexpectedObservations += candidates.count
                findings.append("\(documentID): a blocked document contains recorded candidate observations.")
            }
            return
        }

        let validation = try HealthKitValidator.validate(
            rawLLMResponse: response.encodedJSON(),
            identityValidation: corpusIdentity()
        ).validation.observations
        guard validation.count == candidates.count else {
            throw GoldenCorpusError.candidateValidationCountMismatch(documentID)
        }

        let actual = zip(candidates, validation).map(ActualCorpusObservation.init)
        var unmatchedActual = Set(actual.indices)
        var unresolvedExpected: [Int] = []
        var usedEvidenceOccurrences: Set<String> = []

        for expectedIndex in expected.indices {
            let expectation = expected[expectedIndex]
            guard let actualIndex = unmatchedActual.first(where: {
                exactIdentity(expectation, actual[$0], primaryDate: document.descriptor.primaryDate)
            }) else {
                unresolvedExpected.append(expectedIndex)
                continue
            }

            unmatchedActual.remove(actualIndex)
            metrics.exactMatches += 1
            recordDecision(expectation, actual[actualIndex], metrics: &metrics)
            recordValidation(
                expectation,
                actual[actualIndex],
                documentID: documentID,
                metrics: &metrics,
                findings: &findings
            )
            if exactTraceability(
                expectation,
                actual: actual[actualIndex],
                sourceText: document.sourceText,
                usedOccurrences: &usedEvidenceOccurrences
            ) {
                metrics.traceableObservations += 1
            } else {
                findings.append("\(documentID): source occurrence is not exactly traceable for \(expectation.name).")
            }
        }

        for expectedIndex in unresolvedExpected {
            let expectation = expected[expectedIndex]
            if let actualIndex = unmatchedActual.first(where: {
                normalizedName(actual[$0].candidate.name) == normalizedName(expectation.name)
            }) {
                unmatchedActual.remove(actualIndex)
                metrics.mismatchedObservations += 1
                recordDecision(expectation, actual[actualIndex], metrics: &metrics)
                findings.append("\(documentID): candidate fields or evidence differ for \(expectation.name).")
            } else {
                metrics.missingObservations += 1
                findings.append("\(documentID): missing candidate observation \(expectation.name).")
            }
        }

        for actualIndex in unmatchedActual {
            let observation = actual[actualIndex]
            if expected.contains(where: {
                exactIdentity($0, observation, primaryDate: document.descriptor.primaryDate)
            }) {
                metrics.duplicateObservations += 1
                findings.append("\(documentID): duplicate candidate observation \(observation.candidate.name).")
            } else {
                metrics.unexpectedObservations += 1
                findings.append("\(documentID): unexpected candidate observation \(observation.candidate.name).")
            }
            if observation.validation.decision == .accept {
                metrics.falseAcceptances += 1
            }
        }
    }

    private static func exactIdentity(
        _ expected: CorpusExpectedObservation,
        _ actual: ActualCorpusObservation,
        primaryDate: String
    ) -> Bool {
        expected.name == actual.candidate.name
            && expected.value == actual.candidate.value
            && expected.unit == actual.candidate.unit
            && expected.sourceEvidence == actual.candidate.sourceText
            && actual.validation.date == primaryDate
    }

    private static func exactTraceability(
        _ expected: CorpusExpectedObservation,
        actual: ActualCorpusObservation,
        sourceText: String,
        usedOccurrences: inout Set<String>
    ) -> Bool {
        let occurrenceKey = "\(expected.sourceEvidence)\u{0}\(expected.sourceOccurrence)"
        let exactLineCount = sourceText.components(separatedBy: .newlines)
            .filter { $0 == expected.sourceEvidence }
            .count
        return expected.sourceOccurrence > 0
            && expected.sourceOccurrence <= exactLineCount
            && usedOccurrences.insert(occurrenceKey).inserted
            && actual.candidate.sourceText == expected.sourceEvidence
            && expected.sourceEvidence.contains(expected.value)
            && expected.sourceEvidence.contains(expected.unit)
    }

    private static func recordDecision(
        _ expected: CorpusExpectedObservation,
        _ actual: ActualCorpusObservation,
        metrics: inout CorpusMetricAccumulator
    ) {
        if expected.expectedDecision != .accept && actual.validation.decision == .accept {
            metrics.falseAcceptances += 1
        }
        if expected.expectedDecision == .accept && actual.validation.decision != .accept {
            metrics.falseRejections += 1
        }
        if expected.expectedDecision == .unsupported && actual.validation.decision == .unsupported {
            metrics.correctlyUnsupported += 1
        }
    }

    private static func recordValidation(
        _ expected: CorpusExpectedObservation,
        _ actual: ActualCorpusObservation,
        documentID: String,
        metrics: inout CorpusMetricAccumulator,
        findings: inout [String]
    ) {
        let canonicalValueMatches: Bool
        if let expectedValue = expected.canonicalValue, let actualValue = actual.validation.canonicalValue {
            canonicalValueMatches = abs(expectedValue - actualValue) < 0.000_001
        } else {
            canonicalValueMatches = expected.canonicalValue == nil && actual.validation.canonicalValue == nil
        }

        guard actual.validation.decision == expected.expectedDecision.validationDecision,
              actual.validation.appleHealthKey == expected.healthKitKey,
              actual.validation.canonicalUnit == expected.canonicalUnit,
              canonicalValueMatches
        else {
            metrics.validationMismatches += 1
            findings.append("\(documentID): validation result differs for \(expected.name).")
            return
        }
    }

    private static func normalizedName(_ value: String) -> String {
        value.lowercased()
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private struct ActualCorpusObservation {
    let candidate: CorpusCandidateObservation
    let validation: ObservationValidation

    init(_ pair: (CorpusCandidateObservation, ObservationValidation)) {
        candidate = pair.0
        validation = pair.1
    }
}

private struct CorpusMetricAccumulator {
    var expectedObservations = 0
    var candidateObservations = 0
    var exactMatches = 0
    var missingObservations = 0
    var unexpectedObservations = 0
    var duplicateObservations = 0
    var mismatchedObservations = 0
    var validationMismatches = 0
    var falseAcceptances = 0
    var falseRejections = 0
    var expectedUnsupported = 0
    var correctlyUnsupported = 0
    var traceableObservations = 0

    var report: CorpusMetricReport {
        CorpusMetricReport(
            expectedObservations: expectedObservations,
            candidateObservations: candidateObservations,
            exactMatches: exactMatches,
            missingObservations: missingObservations,
            unexpectedObservations: unexpectedObservations,
            duplicateObservations: duplicateObservations,
            mismatchedObservations: mismatchedObservations,
            validationMismatches: validationMismatches,
            falseAcceptances: falseAcceptances,
            falseRejections: falseRejections,
            expectedUnsupported: expectedUnsupported,
            correctlyUnsupported: correctlyUnsupported,
            traceableObservations: traceableObservations
        )
    }
}

private enum GoldenCorpusError: LocalizedError {
    case candidateValidationCountMismatch(String)
    case inconsistentDescriptor(String)
    case invalidCandidateEncoding
    case missingRecordedCandidate(String)
    case sourceHashMismatch(String)
    case unsafeFixturePath(String)

    var errorDescription: String? {
        switch self {
        case .candidateValidationCountMismatch(let documentID):
            "Candidate and validation counts differ for \(documentID)."
        case .inconsistentDescriptor(let documentID):
            "Corpus descriptor metadata is inconsistent for \(documentID)."
        case .invalidCandidateEncoding:
            "The recorded candidate response could not be encoded as UTF-8."
        case .missingRecordedCandidate(let documentID):
            "No recorded candidate exists for \(documentID)."
        case .sourceHashMismatch(let documentID):
            "The recorded candidate was not produced from the declared source for \(documentID)."
        case .unsafeFixturePath(let path):
            "Corpus fixture path escapes the version root: \(path)"
        }
    }
}

private func corpusIdentity() -> IdentityValidationReport {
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
