import Foundation
import Testing
@testable import HealthDataImporterCore

@Test func validatesMappedVitalsAndMeasurements() throws {
    let raw = """
    {
      "patient": {"name": "Alex Sample", "dateOfBirth": "01 Jan 1985"},
      "observations": [
        {"appleHealthCategory": "bodyMeasurement", "name": "Height", "value": "178", "unit": "cm", "date": "2026-07-05"},
        {"appleHealthCategory": "vital", "name": "Blood pressure", "value": "122/78", "unit": "mmHg", "date": "2026-07-05"},
        {"appleHealthCategory": "lab", "name": "Fasting glucose", "value": "5.1", "unit": "mmol/L", "date": "2026-07-05"}
      ]
    }
    """
    let identity = IdentityValidationReport(
        decision: .unableToVerify,
        extractedPatient: .init(name: "Alex Sample", dateOfBirth: "01 Jan 1985"),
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

    let output = try HealthKitValidator.validate(rawLLMResponse: raw, identityValidation: identity)

    #expect(output.validation.summary.totalObservations == 3)
    #expect(output.validation.summary.accepted == 3)
    #expect(output.validation.observations[0].appleHealthKey == "HKQuantityTypeIdentifier.height")
    #expect(output.validation.observations[1].appleHealthKey == "HKCorrelationTypeIdentifier.bloodPressure")
    #expect(output.validation.observations[2].appleHealthKey == "HKQuantityTypeIdentifier.bloodGlucose")
}

@Test func rejectsOutOfRangeValues() throws {
    let raw = """
    {
      "patient": {},
      "observations": [
        {"appleHealthCategory": "bodyMeasurement", "name": "Height", "value": "999", "unit": "cm", "date": "2026-07-05"}
      ]
    }
    """
    let identity = IdentityValidationReport(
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

    let output = try HealthKitValidator.validate(rawLLMResponse: raw, identityValidation: identity)

    #expect(output.validation.summary.accepted == 0)
    #expect(output.validation.observations[0].decision == .reject)
    #expect(output.validation.observations[0].reasons.contains { $0.contains("outside plausible range") })
}

@Test func marksUnmappedObservationsAsUnsupportedRatherThanRejected() throws {
    let raw = """
    {
      "patient": {},
      "observations": [
        {"appleHealthCategory": "lab", "name": "Total cholesterol", "value": "5.4", "unit": "mmol/L", "date": "2026-07-05"},
        {"appleHealthCategory": "bodyMeasurement", "name": "Height", "value": "999", "unit": "cm", "date": "2026-07-05"}
      ]
    }
    """
    let identity = IdentityValidationReport(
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

    let output = try HealthKitValidator.validate(rawLLMResponse: raw, identityValidation: identity)

    #expect(output.validation.summary.accepted == 0)
    #expect(output.validation.summary.unsupported == 1)
    #expect(output.validation.summary.rejected == 1)
    #expect(output.validation.observations[0].decision == .unsupported)
    #expect(output.validation.observations[1].decision == .reject)
}

@Test func usesDocumentPrimaryDateWhenObservationDateIsMissing() throws {
    let raw = """
    {
      "sourceSummary": {"inferredPrimaryDate": "2026-07-05"},
      "patient": {},
      "observations": [
        {"appleHealthCategory": "vital", "name": "Temperature", "value": "36.7", "unit": "C", "date": null}
      ]
    }
    """
    let identity = IdentityValidationReport(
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

    let output = try HealthKitValidator.validate(rawLLMResponse: raw, identityValidation: identity)

    #expect(output.validation.summary.accepted == 1)
    #expect(output.validation.observations[0].decision == .accept)
    #expect(output.validation.observations[0].date == "2026-07-05")
    #expect(!output.validation.observations[0].reasons.contains("Missing observation date."))
}

@Test func usesDocumentPrimaryDateForBloodPressureWhenObservationDateIsMissing() throws {
    let raw = """
    {
      "sourceSummary": {"inferredPrimaryDate": "2026-07-05"},
      "patient": {},
      "observations": [
        {"appleHealthCategory": "vital", "name": "Blood pressure", "value": "122/78", "unit": "mmHg", "date": null}
      ]
    }
    """
    let identity = IdentityValidationReport(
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

    let output = try HealthKitValidator.validate(rawLLMResponse: raw, identityValidation: identity)

    #expect(output.validation.summary.accepted == 1)
    #expect(output.validation.observations[0].decision == .accept)
    #expect(output.validation.observations[0].date == "2026-07-05")
    #expect(!output.validation.observations[0].reasons.contains("Missing observation date."))
}

@Test func acceptsBMIRedactedExponentUnitFromOpenRouterNumericGuardrail() throws {
    let raw = """
    {
      "patient": {},
      "observations": [
        {"appleHealthCategory": "vital", "name": "BMI", "value": "23.4", "unit": "kg/m[REDACTED]", "date": "2026-07-05"}
      ]
    }
    """
    let identity = IdentityValidationReport(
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

    let output = try HealthKitValidator.validate(rawLLMResponse: raw, identityValidation: identity)

    #expect(output.validation.summary.accepted == 1)
    #expect(output.validation.observations[0].appleHealthKey == "HKQuantityTypeIdentifier.bodyMassIndex")
    #expect(output.validation.observations[0].canonicalValue == 23.4)
    #expect(output.validation.observations[0].appleHealthCategory == "bodyMeasurement")
}

@Test func acceptsBMISuperscriptExponentUnit() throws {
    let raw = """
    {
      "patient": {},
      "observations": [
        {"appleHealthCategory": "vital", "name": "BMI", "value": "23.4", "unit": "kg/m²", "date": "2026-07-05"}
      ]
    }
    """
    let identity = IdentityValidationReport(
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

    let output = try HealthKitValidator.validate(rawLLMResponse: raw, identityValidation: identity)

    #expect(output.validation.summary.accepted == 1)
    #expect(output.validation.observations[0].appleHealthKey == "HKQuantityTypeIdentifier.bodyMassIndex")
}

@Test func infersReportDateFromLocalDocumentText() {
    let text = """
    Patient name: Alex Sample
    Report date: 05 Jul 2026
    Height 178 cm
    """

    let inferred = DocumentDateInferrer.inferPrimaryDate(from: text)

    #expect(inferred?.date == "2026-07-05")
    #expect(inferred?.basis == "reportDate")
}

#if os(macOS)
@Test func infersReportDateFromSamplePDFText() throws {
    let sampleURL = TestFixtures.sampleURL("dummy_health_report_out_of_range.pdf")
    let document = try DocumentReader.importDocument(from: sampleURL)

    let inferred = DocumentDateInferrer.inferPrimaryDate(from: document.text)

    #expect(inferred?.date == "2026-07-05")
    #expect(inferred?.basis == "reportDate")
}
#endif

@Test func localDocumentSummaryDoesNotOverwriteIndividualMeasurementDates() throws {
    let modelObject: [String: Any] = [
        "sourceSummary": [
            "inferredPrimaryDate": "2024-07-01",
            "primaryDateBasis": "reportDate"
        ],
        "observations": [
            [
                "name": "Temperature",
                "value": "36.7",
                "unit": "C",
                "date": "2024-07-01"
            ]
        ],
        "warnings": []
    ]

    let rewritten = LocalDateJSONRewriter.apply(
        to: modelObject,
        locallyInferredDate: InferredDocumentDate(date: "2026-07-05", basis: "reportDate")
    )

    let root = try #require(rewritten as? [String: Any])
    let sourceSummary = try #require(root["sourceSummary"] as? [String: Any])
    let observations = try #require(root["observations"] as? [[String: Any]])
    let warnings = try #require(root["warnings"] as? [String])

    #expect(sourceSummary["inferredPrimaryDate"] as? String == "2026-07-05")
    #expect(observations.first?["date"] as? String == "2024-07-01")
    #expect(warnings.contains { $0.contains("model date was missing or disagreed") })
}

@Test func skipsAmbiguousNumericDocumentDates() {
    let text = "Report date: 05/07/2026"

    #expect(DocumentDateInferrer.inferPrimaryDate(from: text) == nil)
}

@Test func repairsTrailingCommaJSONFromModels() throws {
    let raw = """
    {
      "patient": {},
      "observations": [
        {"name": "Height", "value": "178", "unit": "cm", "date": "2026-07-05",},
      ],
    }
    """
    let identity = IdentityValidationReport(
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

    let output = try HealthKitValidator.validate(rawLLMResponse: raw, identityValidation: identity)

    #expect(output.validation.summary.accepted == 1)
}

@Test func detectsIncompleteModelJSONBeforeValidation() {
    let partial = """
    {"sourceSummary":{"fileName":"TOKEN_FILENAME"},"patient":{"name":"TOKEN_AAAA"}
    """

    #expect(JSONResultFormatter.appearsIncompleteJSON(partial))
}

@Test func completeJSONDoesNotLookIncomplete() {
    let complete = """
    {"sourceSummary":{"fileName":"TOKEN_FILENAME"},"patient":{"name":"TOKEN_AAAA"}}
    """

    #expect(!JSONResultFormatter.appearsIncompleteJSON(complete))
}
