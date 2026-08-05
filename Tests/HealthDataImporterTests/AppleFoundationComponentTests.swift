import Foundation
import Testing
@testable import HealthDataImporterCore

#if canImport(FoundationModels)
import FoundationModels

@Test func appleFoundationAvailabilityDescribesEveryKnownState() {
    guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else {
        return
    }

    #expect(AppleFoundationAvailability.description(for: .available) == "available")
    #expect(
        AppleFoundationAvailability.description(
            for: SystemLanguageModel.Availability.unavailable(.appleIntelligenceNotEnabled)
        ) == "unavailable: Apple Intelligence is not enabled"
    )
    #expect(
        AppleFoundationAvailability.description(
            for: SystemLanguageModel.Availability.unavailable(.deviceNotEligible)
        ) == "unavailable: this device is not eligible"
    )
    #expect(
        AppleFoundationAvailability.description(
            for: SystemLanguageModel.Availability.unavailable(.modelNotReady)
        ) == "unavailable: the local model is not ready"
    )
}

@Test func appleFoundationGeneratedDTOsConvertEveryPopulatedFieldToJSON() throws {
    guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else {
        return
    }

    let metadata = AppleFoundationMetadataExtraction(
        sourceSummary: AppleFoundationSourceSummary(
            fileName: "TOKEN_FILENAME",
            documentType: "pdf",
            inferredPrimaryDate: "TOKEN_AAAA-TOKEN_AAAB-TOKEN_AAAC",
            primaryDateBasis: "reportDate",
            dateRangeFound: false,
            truncated: false
        ),
        patient: AppleFoundationPatient(
            name: "TOKEN_NAME",
            age: "TOKEN_AAAD",
            dateOfBirth: "TOKEN_AAAE",
            sex: "female",
            identifiers: [
                AppleFoundationPatientIdentifier(
                    type: "medical-record",
                    value: "TOKEN_AAAF",
                    sourceText: "Medical record TOKEN_AAAF"
                )
            ],
            sourceText: "Patient TOKEN_NAME"
        ),
        clinician: AppleFoundationClinician(
            name: "TOKEN_CLINICIAN",
            role: "doctor",
            specialty: "cardiology",
            identifier: "TOKEN_AAAG",
            sourceText: "Doctor TOKEN_CLINICIAN"
        ),
        organization: AppleFoundationOrganization(
            name: "Example Clinic",
            address: "Example Street TOKEN_AAAH",
            phone: "TOKEN_AAAI",
            sourceText: "Example Clinic"
        ),
        encounter: AppleFoundationEncounter(
            date: "TOKEN_AAAJ",
            type: "checkup",
            reason: "annual review",
            sourceText: "Annual review TOKEN_AAAJ"
        ),
        medications: ["Medication"],
        conditions: ["Condition"],
        allergies: ["Allergy"],
        immunizations: ["Immunization"],
        procedures: ["Procedure"],
        appointments: ["Appointment"],
        warnings: ["Warning"],
        observationClassifications: []
    )
    var extraction = metadata.healthExtraction
    extraction.observations = [
        AppleFoundationObservation(
            appleHealthCategory: "bodyMeasurement",
            name: "Height",
            value: "TOKEN_AAAK",
            unit: "cm",
            referenceRange: "TOKEN_AAAL-TOKEN_AAAM",
            status: "final",
            date: "TOKEN_AAAN",
            time: "TOKEN_AAAO",
            endDateOrTime: "TOKEN_AAAP",
            sourceText: "Height TOKEN_AAAK cm"
        )
    ]

    let json = extraction.jsonObject
    let patient = try #require(json["patient"] as? [String: Any])
    let identifiers = try #require(patient["identifiers"] as? [[String: Any]])
    let observations = try #require(json["observations"] as? [[String: Any]])

    #expect(extraction.observations.count == 1)
    #expect(identifiers.first?["sourceText"] as? String == "Medical record TOKEN_AAAF")
    #expect(observations.first?["value"] as? String == "TOKEN_AAAK")
    #expect(observations.first?["referenceRange"] as? String == "TOKEN_AAAL-TOKEN_AAAM")
    #expect(observations.first?["endDateOrTime"] as? String == "TOKEN_AAAP")
}
#endif
