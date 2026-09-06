import Foundation
@testable import HealthDataImporterCore

struct ProviderParitySuite {
    let revision: Int
    let changeID: String
    let documents: [ProviderParityDocument]

    static func load(filePath: StaticString = #filePath) throws -> ProviderParitySuite {
        let repositoryRoot = URL(fileURLWithPath: "\(filePath)")
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let suiteRoot = repositoryRoot
            .appendingPathComponent("TestCorpus/provider-parity/v1", isDirectory: true)
        let manifest = try JSONDecoder().decode(
            ProviderParityManifest.self,
            from: Data(contentsOf: suiteRoot.appendingPathComponent("manifest.json"))
        )

        let documents = try manifest.documents.map { descriptor in
            let expectationURL = try fixtureURL(descriptor.expectationFile, under: suiteRoot)
            let expectation = try JSONDecoder().decode(
                ProviderParityExpectation.self,
                from: Data(contentsOf: expectationURL)
            )
            guard expectation.documentID == descriptor.id else {
                throw ProviderParityError.inconsistentFixture(descriptor.id)
            }

            let sourceURL = repositoryRoot.appendingPathComponent(descriptor.sourceFile).standardizedFileURL
            guard sourceURL.path.hasPrefix(repositoryRoot.standardizedFileURL.path + "/") else {
                throw ProviderParityError.unsafeFixturePath(descriptor.sourceFile)
            }
            let recordings = try descriptor.recordings.map { recording in
                try loadRecording(recording, documentID: descriptor.id, suiteRoot: suiteRoot)
            }
            return ProviderParityDocument(
                id: descriptor.id,
                sourceURL: sourceURL,
                expectation: expectation,
                recordings: recordings
            )
        }
        return ProviderParitySuite(
            revision: manifest.goldenRevision,
            changeID: manifest.changeID,
            documents: documents
        )
    }

    static func loadGoldenReport(filePath: StaticString = #filePath) throws -> ProviderParityGoldenReport {
        let repositoryRoot = URL(fileURLWithPath: "\(filePath)")
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try JSONDecoder().decode(
            ProviderParityGoldenReport.self,
            from: Data(
                contentsOf: repositoryRoot.appendingPathComponent(
                    "TestCorpus/provider-parity/v1/reports/provider-parity.expected.json"
                )
            )
        )
    }

    private static func loadRecording(
        _ descriptor: ProviderParityRecordingDescriptor,
        documentID: String,
        suiteRoot: URL
    ) throws -> ProviderParityRecording {
        let url = try fixtureURL(descriptor.responseFile, under: suiteRoot)
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        guard let root = object as? [String: Any],
              root["documentID"] as? String == documentID,
              root["provider"] as? String == descriptor.provider,
              let model = root["model"] as? String,
              let response = root["response"] as? [String: Any]
        else {
            throw ProviderParityError.inconsistentFixture(documentID)
        }
        let responseData = try JSONSerialization.data(withJSONObject: response, options: [.sortedKeys])
        guard let rawResponse = String(data: responseData, encoding: .utf8) else {
            throw ProviderParityError.invalidFixtureEncoding(descriptor.responseFile)
        }
        return ProviderParityRecording(
            provider: descriptor.provider,
            model: model,
            rawResponse: rawResponse
        )
    }

    private static func fixtureURL(_ relativePath: String, under root: URL) throws -> URL {
        let url = root.appendingPathComponent(relativePath).standardizedFileURL
        guard url.path.hasPrefix(root.standardizedFileURL.path + "/") else {
            throw ProviderParityError.unsafeFixturePath(relativePath)
        }
        return url
    }
}

private struct ProviderParityManifest: Decodable {
    let goldenRevision: Int
    let changeID: String
    let documents: [ProviderParityDocumentDescriptor]
}

private struct ProviderParityDocumentDescriptor: Decodable {
    let id: String
    let sourceFile: String
    let expectationFile: String
    let recordings: [ProviderParityRecordingDescriptor]
}

private struct ProviderParityRecordingDescriptor: Decodable {
    let provider: String
    let responseFile: String
}

struct ProviderParityDocument {
    let id: String
    let sourceURL: URL
    let expectation: ProviderParityExpectation
    let recordings: [ProviderParityRecording]
}

struct ProviderParityRecording {
    let provider: String
    let model: String
    let rawResponse: String
}

struct ProviderParityExpectation: Codable {
    struct Metadata: Codable {
        let primaryDate: String
        let patientName: String
        let patientDateOfBirth: String
        let clinicianName: String
        let organizationName: String
    }

    struct Observation: Codable {
        let name: String
        let value: String
        let unit: String
        let date: String
        let appleHealthCategory: String
        let decision: ProviderParityDecision
        let appleHealthKey: String?
        let sourceText: String
    }

    let documentID: String
    let metadata: Metadata
    let observations: [Observation]
}

enum ProviderParityDecision: String, Codable {
    case accept
    case reject
    case unsupported

    init(_ decision: ValidationDecision) {
        switch decision {
        case .accept: self = .accept
        case .reject: self = .reject
        case .unsupported: self = .unsupported
        }
    }
}

struct ProviderParityGoldenReport: Codable, Equatable {
    let schemaVersion: Int
    let goldenRevision: Int
    let changeID: String
    let reports: [ProviderParityReport]
}

struct ProviderParityReport: Codable, Equatable, CustomStringConvertible {
    struct FieldChange: Codable, Equatable {
        let field: String
        let expected: String
        let actual: String
    }

    struct ObservationChange: Codable, Equatable {
        let name: String
        let fields: [FieldChange]
    }

    struct DecisionObservation: Codable, Equatable {
        let name: String
        let reasons: [String]
    }

    struct ProviderAssessment: Codable, Equatable {
        let provider: String
        let model: String
        let metadataChanges: [FieldChange]
        let added: [String]
        let missed: [String]
        let changed: [ObservationChange]
        let rejected: [DecisionObservation]
        let unsupported: [String]
        let traceabilityFailures: [String]

        var blockingFindings: [String] {
            metadataChanges.map { "\(provider): metadata \($0.field) expected \($0.expected), got \($0.actual)" }
                + missed.map { "\(provider): missed \($0)" }
                + changed.map { "\(provider): changed \($0.name)" }
                + traceabilityFailures.map { "\(provider): \($0)" }
        }
    }

    struct PairwiseDifference: Codable, Equatable {
        let firstProvider: String
        let secondProvider: String
        let onlyInFirst: [String]
        let onlyInSecond: [String]
        let changed: [ObservationChange]
    }

    let documentID: String
    let providers: [ProviderAssessment]
    let pairwiseDifferences: [PairwiseDifference]

    var blockingFindings: [String] {
        providers.flatMap(\.blockingFindings)
    }

    var description: String {
        var lines = ["Provider parity report for \(documentID)"]
        for provider in providers {
            lines.append("[\(provider.provider)] model=\(provider.model)")
            lines.append("  added: \(render(provider.added))")
            lines.append("  missed: \(render(provider.missed))")
            lines.append("  changed: \(render(provider.changed.map(\.name)))")
            lines.append("  rejected: \(render(provider.rejected.map(\.name)))")
            lines.append("  unsupported: \(render(provider.unsupported))")
            lines.append("  metadata: \(render(provider.metadataChanges.map(\.field)))")
            lines.append("  traceability: \(render(provider.traceabilityFailures))")
        }
        for difference in pairwiseDifferences {
            lines.append("[\(difference.firstProvider) vs \(difference.secondProvider)]")
            lines.append("  only in first: \(render(difference.onlyInFirst))")
            lines.append("  only in second: \(render(difference.onlyInSecond))")
            lines.append("  changed: \(render(difference.changed.map(\.name)))")
        }
        return lines.joined(separator: "\n")
    }

    private func render(_ values: [String]) -> String {
        values.isEmpty ? "none" : values.joined(separator: ", ")
    }
}

enum ProviderParityHarness {
    static func evaluate(
        document: ProviderParityDocument,
        documentText: String,
        recordings: [ProviderParityRecording]? = nil
    ) throws -> ProviderParityReport {
        let snapshots = try (recordings ?? document.recordings)
            .map { try snapshot(from: $0, documentText: documentText) }
            .sorted { $0.provider < $1.provider }
        let assessments = snapshots.map {
            assess($0, against: document.expectation, documentText: documentText)
        }
        var pairwise: [ProviderParityReport.PairwiseDifference] = []
        for firstIndex in snapshots.indices {
            for secondIndex in snapshots.indices where secondIndex > firstIndex {
                pairwise.append(compare(snapshots[firstIndex], snapshots[secondIndex]))
            }
        }
        return ProviderParityReport(
            documentID: document.id,
            providers: assessments,
            pairwiseDifferences: pairwise
        )
    }

    private static func snapshot(
        from recording: ProviderParityRecording,
        documentText: String
    ) throws -> ProviderParitySnapshot {
        guard let data = recording.rawResponse.data(using: .utf8),
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            throw ProviderParityError.invalidFixtureEncoding(recording.provider)
        }
        let validation = try HealthKitValidator.validate(
            rawLLMResponse: recording.rawResponse,
            identityValidation: parityIdentity()
        ).validation.observations
        let rawObservations = root["observations"] as? [[String: Any]] ?? []
        guard rawObservations.count == validation.count else {
            throw ProviderParityError.validationCountMismatch(recording.provider)
        }

        let observations = zip(rawObservations, validation).map { raw, validated in
            ProviderParitySnapshot.Observation(
                name: string(raw["name"]),
                value: string(raw["value"]),
                unit: string(raw["unit"]),
                date: validated.date ?? "",
                appleHealthCategory: string(raw["appleHealthCategory"]),
                decision: ProviderParityDecision(validated.decision),
                appleHealthKey: validated.appleHealthKey,
                sourceText: string(raw["sourceText"]),
                reasons: validated.reasons
            )
        }
        return ProviderParitySnapshot(
            provider: recording.provider,
            model: recording.model,
            metadata: .init(
                primaryDate: nestedString(root, "sourceSummary", "inferredPrimaryDate"),
                patientName: nestedString(root, "patient", "name"),
                patientDateOfBirth: nestedString(root, "patient", "dateOfBirth"),
                clinicianName: nestedString(root, "clinician", "name"),
                organizationName: nestedString(root, "organization", "name")
            ),
            observations: observations
        )
    }

    private static func assess(
        _ snapshot: ProviderParitySnapshot,
        against expectation: ProviderParityExpectation,
        documentText: String
    ) -> ProviderParityReport.ProviderAssessment {
        var metadataChanges: [ProviderParityReport.FieldChange] = []
        appendChange("primaryDate", expectation.metadata.primaryDate, snapshot.metadata.primaryDate, to: &metadataChanges)
        appendChange("patient.name", expectation.metadata.patientName, snapshot.metadata.patientName, to: &metadataChanges)
        appendChange(
            "patient.dateOfBirth",
            expectation.metadata.patientDateOfBirth,
            snapshot.metadata.patientDateOfBirth,
            to: &metadataChanges
        )
        appendChange("clinician.name", expectation.metadata.clinicianName, snapshot.metadata.clinicianName, to: &metadataChanges)
        appendChange(
            "organization.name",
            expectation.metadata.organizationName,
            snapshot.metadata.organizationName,
            to: &metadataChanges
        )

        var unmatched = Set(snapshot.observations.indices)
        var missed: [String] = []
        var changed: [ProviderParityReport.ObservationChange] = []
        for expected in expectation.observations {
            guard let index = unmatched.first(where: {
                normalizedName(snapshot.observations[$0].name) == normalizedName(expected.name)
            }) else {
                missed.append(observationSignature(expected))
                continue
            }
            unmatched.remove(index)
            let actual = snapshot.observations[index]
            let fields = observationChanges(expected: expected, actual: actual)
            if !fields.isEmpty {
                changed.append(.init(name: expected.name, fields: fields))
            }
        }

        let added = unmatched.map { observationSignature(snapshot.observations[$0]) }.sorted()
        let rejected = snapshot.observations
            .filter { $0.decision == .reject }
            .map { ProviderParityReport.DecisionObservation(name: $0.name, reasons: $0.reasons) }
            .sorted { $0.name < $1.name }
        let unsupported = snapshot.observations
            .filter { $0.decision == .unsupported }
            .map(\.name)
            .sorted()
        let traceabilityFailures = snapshot.observations.compactMap { observation -> String? in
            guard !observation.sourceText.isEmpty,
                  documentText.contains(observation.sourceText),
                  observation.sourceText.contains(observation.value),
                  (observation.unit.isEmpty || observation.sourceText.contains(observation.unit)),
                  sourceSupportsName(observation.name, sourceText: observation.sourceText)
            else {
                return "untraceable \(observationSignature(observation))"
            }
            return nil
        }.sorted()

        return .init(
            provider: snapshot.provider,
            model: snapshot.model,
            metadataChanges: metadataChanges,
            added: added,
            missed: missed.sorted(),
            changed: changed.sorted { $0.name < $1.name },
            rejected: rejected,
            unsupported: unsupported,
            traceabilityFailures: traceabilityFailures
        )
    }

    private static func compare(
        _ first: ProviderParitySnapshot,
        _ second: ProviderParitySnapshot
    ) -> ProviderParityReport.PairwiseDifference {
        let firstByName = observationsByName(first.observations)
        let secondByName = observationsByName(second.observations)
        let firstNames = Set(firstByName.keys)
        let secondNames = Set(secondByName.keys)
        let onlyInFirst = firstNames.subtracting(secondNames).compactMap { firstByName[$0].map(observationSignature) }.sorted()
        let onlyInSecond = secondNames.subtracting(firstNames).compactMap { secondByName[$0].map(observationSignature) }.sorted()
        let changed = firstNames.intersection(secondNames).compactMap { name -> ProviderParityReport.ObservationChange? in
            guard let firstObservation = firstByName[name], let secondObservation = secondByName[name] else {
                return nil
            }
            let fields = observationChanges(first: firstObservation, second: secondObservation)
            return fields.isEmpty ? nil : .init(name: firstObservation.name, fields: fields)
        }.sorted { $0.name < $1.name }
        return .init(
            firstProvider: first.provider,
            secondProvider: second.provider,
            onlyInFirst: onlyInFirst,
            onlyInSecond: onlyInSecond,
            changed: changed
        )
    }

    private static func observationChanges(
        expected: ProviderParityExpectation.Observation,
        actual: ProviderParitySnapshot.Observation
    ) -> [ProviderParityReport.FieldChange] {
        var changes: [ProviderParityReport.FieldChange] = []
        appendChange("value", expected.value, actual.value, to: &changes)
        appendChange("unit", expected.unit, actual.unit, to: &changes)
        appendChange("date", expected.date, actual.date, to: &changes)
        appendChange("appleHealthCategory", expected.appleHealthCategory, actual.appleHealthCategory, to: &changes)
        appendChange("decision", expected.decision.rawValue, actual.decision.rawValue, to: &changes)
        appendChange("appleHealthKey", expected.appleHealthKey ?? "null", actual.appleHealthKey ?? "null", to: &changes)
        return changes
    }

    private static func observationsByName(
        _ observations: [ProviderParitySnapshot.Observation]
    ) -> [String: ProviderParitySnapshot.Observation] {
        observations.reduce(into: [:]) { result, observation in
            let name = normalizedName(observation.name)
            if result[name] == nil {
                result[name] = observation
            }
        }
    }

    private static func observationChanges(
        first: ProviderParitySnapshot.Observation,
        second: ProviderParitySnapshot.Observation
    ) -> [ProviderParityReport.FieldChange] {
        var changes: [ProviderParityReport.FieldChange] = []
        appendChange("value", first.value, second.value, to: &changes)
        appendChange("unit", first.unit, second.unit, to: &changes)
        appendChange("date", first.date, second.date, to: &changes)
        appendChange("appleHealthCategory", first.appleHealthCategory, second.appleHealthCategory, to: &changes)
        appendChange("decision", first.decision.rawValue, second.decision.rawValue, to: &changes)
        appendChange("appleHealthKey", first.appleHealthKey ?? "null", second.appleHealthKey ?? "null", to: &changes)
        return changes
    }

    private static func appendChange(
        _ field: String,
        _ expected: String,
        _ actual: String,
        to changes: inout [ProviderParityReport.FieldChange]
    ) {
        if expected != actual {
            changes.append(.init(field: field, expected: expected, actual: actual))
        }
    }

    private static func observationSignature(_ observation: ProviderParityExpectation.Observation) -> String {
        "\(observation.name) | \(observation.value) \(observation.unit)"
    }

    private static func observationSignature(_ observation: ProviderParitySnapshot.Observation) -> String {
        "\(observation.name) | \(observation.value) \(observation.unit)"
    }

    private static func normalizedName(_ value: String) -> String {
        value.lowercased()
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func sourceSupportsName(_ name: String, sourceText: String) -> Bool {
        let normalizedObservationName = normalizedName(name)
        let normalizedSourceText = normalizedName(sourceText)
        let aliases: [String: [String]] = [
            "body mass": ["weight"],
            "heart rate": ["pulse"],
            "resting heart rate": ["resting pulse"],
            "blood glucose": ["glucose", "blood sugar"],
            "step count": ["steps"],
            "dietary energy": ["calories", "energy consumed"],
            "dietary water": ["water", "water intake"],
            "activity": ["runs", "brisk walks"],
            "hemoglobin a1c": ["hba1c"],
            "sleep": ["hours average", "late bedtime"]
        ]
        return normalizedSourceText.contains(normalizedObservationName)
            || aliases[normalizedObservationName, default: []].contains {
                normalizedSourceText.contains($0)
            }
    }

    private static func string(_ value: Any?) -> String {
        if value is NSNull || value == nil { return "" }
        return String(describing: value!)
    }

    private static func nestedString(_ root: [String: Any], _ objectKey: String, _ valueKey: String) -> String {
        string((root[objectKey] as? [String: Any])?[valueKey])
    }
}

private struct ProviderParitySnapshot {
    struct Metadata {
        let primaryDate: String
        let patientName: String
        let patientDateOfBirth: String
        let clinicianName: String
        let organizationName: String
    }

    struct Observation {
        let name: String
        let value: String
        let unit: String
        let date: String
        let appleHealthCategory: String
        let decision: ProviderParityDecision
        let appleHealthKey: String?
        let sourceText: String
        let reasons: [String]
    }

    let provider: String
    let model: String
    let metadata: Metadata
    let observations: [Observation]
}

private enum ProviderParityError: LocalizedError {
    case inconsistentFixture(String)
    case invalidFixtureEncoding(String)
    case unsafeFixturePath(String)
    case validationCountMismatch(String)

    var errorDescription: String? {
        switch self {
        case .inconsistentFixture(let fixture): "Provider parity fixture is inconsistent: \(fixture)"
        case .invalidFixtureEncoding(let fixture): "Provider parity fixture is not valid JSON: \(fixture)"
        case .unsafeFixturePath(let path): "Provider parity fixture path escapes its root: \(path)"
        case .validationCountMismatch(let provider): "Provider and validation observations differ for \(provider)"
        }
    }
}

private func parityIdentity() -> IdentityValidationReport {
    IdentityValidationReport(
        decision: .unableToVerify,
        extractedPatient: .init(name: nil, dateOfBirth: nil),
        activeUser: .init(
            localAccountFullName: nil,
            contactsMeCardName: nil,
            contactsMeCardDateOfBirth: nil,
            contactsStatus: "provider parity fixture",
            healthKitDateOfBirth: nil,
            healthKitStatus: "provider parity fixture"
        ),
        checks: [],
        reasons: []
    )
}
