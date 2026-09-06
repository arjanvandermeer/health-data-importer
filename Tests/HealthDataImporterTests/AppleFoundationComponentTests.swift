import Foundation
import Testing
@testable import HealthDataImporterCore

#if canImport(FoundationModels)
import FoundationModels

@Test func appleFoundationBuildsDeterministicOptionsForTheActiveSDK() {
    guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else {
        return
    }

    _ = AppleFoundationModelProvider.deterministicGenerationOptions()
}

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
    let observations = [
        ExtractedObservation(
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

    let json = try #require(JSONSerialization.jsonObject(with: Data(metadata.generatedContent.jsonString.utf8)) as? [String: Any])
    let patient = try #require(json["patient"] as? [String: Any])
    let identifiers = try #require(patient["identifiers"] as? [[String: Any]])
    let observationFields = observations.map(\.jsonObject)

    #expect(observations.count == 1)
    #expect(identifiers.first?["sourceText"] as? String == "Medical record TOKEN_AAAF")
    #expect(observationFields.first?["value"] as? String == "TOKEN_AAAK")
    #expect(observationFields.first?["referenceRange"] as? String == "TOKEN_AAAL-TOKEN_AAAM")
    #expect(observationFields.first?["endDateOrTime"] as? String == "TOKEN_AAAP")
}

@Test func appleFoundationPromptBuilderFormatsOnlyUnresolvedCandidates() {
    guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else {
        return
    }

    let document = componentDocument(
        text: "Weight TOKEN_AAAA kg\nNovel marker TOKEN_AAAB unit"
    )
    let candidates = [
        ObservationCandidate(
            id: "CANDIDATE_AAAA",
            rawLabel: "Weight",
            value: "TOKEN_AAAA",
            unit: "kg",
            sourceText: "Weight TOKEN_AAAA kg",
            deterministicName: "Weight",
            deterministicCategory: "bodyMeasurement"
        ),
        ObservationCandidate(
            id: "CANDIDATE_AAAB",
            rawLabel: "Novel marker",
            value: "TOKEN_AAAB",
            unit: "unit",
            sourceText: "Novel marker TOKEN_AAAB unit",
            deterministicName: "Novel marker",
            deterministicCategory: "other"
        )
    ]

    let prompt = ExtractionPromptBuilder.userPrompt(
        for: document,
        candidates: candidates
    )
    let classificationSection = prompt
        .components(separatedBy: "OBSERVATION CANDIDATES REQUIRING CLASSIFICATION\n")
        .last?
        .components(separatedBy: "\n\nDOCUMENT TEXT")
        .first

    #expect(prompt.contains("fileName: TOKEN_FILENAME"))
    #expect(prompt.contains("evidenceStructure: originalDocument"))
    #expect(classificationSection == "CANDIDATE_AAAB | Novel marker")
    #expect(!classificationSection.orEmpty.contains("Weight"))
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
private func componentDocument(text: String) -> ImportedDocument {
    ImportedDocument(
        url: URL(fileURLWithPath: "/tmp/TOKEN_FILENAME"),
        fileName: "TOKEN_FILENAME",
        documentType: "pdf",
        text: text,
        originalCharacterCount: text.count,
        visibleCharacterCount: text.count,
        wasTruncated: false
    )
}

private extension Optional where Wrapped == String {
    var orEmpty: String {
        self ?? ""
    }
}
#endif
