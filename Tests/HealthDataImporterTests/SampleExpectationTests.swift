import Foundation
import Testing
@testable import HealthDataImporterCore

private let sampleExpectationFiles = [
    "dummy_health_report.expected.json",
    "dummy_health_report_out_of_range.expected.json"
]

@Test(arguments: sampleExpectationFiles)
func sampleExpectationMatchesDocumentAndValidator(_ expectationFile: String) throws {
    let expectation = try TestFixtures.sampleExpectation(expectationFile)
    let document = try DocumentReader.importDocument(from: TestFixtures.sampleURL(expectation.document))

    #expect(DocumentDateInferrer.inferPrimaryDate(from: document.text)?.date == expectation.primaryDate)
    #expect(document.text.contains(expectation.patient.name))
    #expect(document.text.contains(expectation.patient.dateOfBirth))
    #expect(document.text.contains(expectation.clinicianName))
    #expect(document.text.contains(expectation.organizationName))

    for observation in expectation.requiredObservations {
        #expect(
            document.text.contains(observation.sourceText),
            "\(expectation.document) no longer contains expected source text: \(observation.sourceText)"
        )
    }
    let rawExtraction = try extractionJSON(from: expectation)
    let output = try HealthKitValidator.validate(
        rawLLMResponse: rawExtraction,
        identityValidation: unverifiedIdentity()
    )

    #expect(output.validation.summary.totalObservations == expectation.requiredObservations.count)
    #expect(output.validation.summary.accepted == expectation.requiredAccepted.count)
    #expect(output.validation.summary.rejected == expectation.requiredRejected.count)
    #expect(output.validation.summary.unsupported == expectation.requiredUnsupported.count)

    for expected in expectation.requiredAccepted {
        let actual = try #require(matchingValidation(expected, in: output.validation.observations))
        #expect(actual.decision == .accept)
        #expect(actual.date == expectation.primaryDate)
        #expect(actual.appleHealthKey == expected.appleHealthKey)
    }

    for expected in expectation.requiredRejected {
        let actual = try #require(matchingValidation(expected, in: output.validation.observations))
        #expect(actual.decision == .reject)
        #expect(actual.date == expectation.primaryDate)
        #expect(actual.appleHealthKey == expected.appleHealthKey)
        #expect(actual.reasons.contains { $0.localizedCaseInsensitiveContains(expected.reasonContains ?? "") })
    }

    for expected in expectation.requiredUnsupported {
        let actual = try #require(matchingValidation(expected, in: output.validation.observations))
        #expect(actual.decision == .unsupported)
        #expect(actual.date == expectation.primaryDate)
        #expect(actual.appleHealthKey == nil)
    }
}

private func extractionJSON(from expectation: SampleExpectation) throws -> String {
    let observations = expectation.requiredObservations.map { observation in
        [
            "appleHealthCategory": observation.appleHealthCategory,
            "name": observation.name,
            "value": observation.value,
            "unit": observation.unit,
            "date": expectation.primaryDate,
            "sourceText": observation.sourceText
        ]
    }
    let object: [String: Any] = [
        "sourceSummary": ["inferredPrimaryDate": expectation.primaryDate],
        "patient": [
            "name": expectation.patient.name,
            "dateOfBirth": expectation.patient.dateOfBirth
        ],
        "clinician": ["name": expectation.clinicianName],
        "organization": ["name": expectation.organizationName],
        "observations": observations
    ]
    let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    return try #require(String(data: data, encoding: .utf8))
}

private func matchingValidation(
    _ expected: SampleExpectation.Observation,
    in observations: [ObservationValidation]
) -> ObservationValidation? {
    observations.first {
        $0.name == expected.name && $0.value == expected.value && $0.unit == expected.unit
    }
}

private func unverifiedIdentity() -> IdentityValidationReport {
    IdentityValidationReport(
        decision: .unableToVerify,
        extractedPatient: .init(name: nil, dateOfBirth: nil),
        activeUser: .init(
            localAccountFullName: nil,
            contactsMeCardName: nil,
            contactsMeCardDateOfBirth: nil,
            contactsStatus: "not tested",
            healthKitDateOfBirth: nil,
            healthKitStatus: "not tested"
        ),
        checks: [],
        reasons: []
    )
}
