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

@Test func appleFoundationPromptBuilderFormatsOnlyUnresolvedCandidates() {
    guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else {
        return
    }

    let document = componentDocument(
        text: "Weight TOKEN_AAAA kg\nNovel marker TOKEN_AAAB unit"
    )
    let candidates = [
        AppleFoundationObservationCandidate(
            id: "CANDIDATE_AAAA",
            rawLabel: "Weight",
            value: "TOKEN_AAAA",
            unit: "kg",
            sourceText: "Weight TOKEN_AAAA kg",
            deterministicName: "Weight",
            deterministicCategory: "bodyMeasurement"
        ),
        AppleFoundationObservationCandidate(
            id: "CANDIDATE_AAAB",
            rawLabel: "Novel marker",
            value: "TOKEN_AAAB",
            unit: "unit",
            sourceText: "Novel marker TOKEN_AAAB unit",
            deterministicName: "Novel marker",
            deterministicCategory: "other"
        )
    ]

    let prompt = AppleFoundationPromptBuilder.userPrompt(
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

@Test func appleFoundationPostprocessorPinsMetadataAndDropsUntraceableObservations() {
    guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else {
        return
    }

    let document = componentDocument(text: "Height TOKEN_AAAA cm")
    let observations = [
        componentObservation(
            name: "Height",
            value: "TOKEN_AAAA",
            unit: "cm",
            sourceText: "Height TOKEN_AAAA cm"
        ),
        componentObservation(
            name: "Weight",
            value: "TOKEN_AAAB",
            unit: "kg",
            sourceText: "Weight TOKEN_AAAB kg"
        )
    ]
    let extraction = componentExtraction(observations: observations)

    let sanitized = AppleFoundationExtractionPostprocessor.sanitize(
        extraction,
        document: document
    )

    #expect(sanitized.sourceSummary.fileName == "TOKEN_FILENAME")
    #expect(sanitized.sourceSummary.documentType == "pdf")
    #expect(sanitized.observations.map(\.name) == ["Height"])
    #expect(sanitized.warnings == [
        "Apple Foundation generated 1 observations without source-traceable values; they were removed before validation."
    ])
}

@Test func appleFoundationPostprocessorDropsInventedPatientPlaceholdersButKeepsSourceTokens() throws {
    guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else {
        return
    }

    let document = componentDocument(
        text: """
        Patient name TOKEN_AAAA Report ID TOKEN_AAAB
        Date of birth TOKEN_AAAC
        Age TOKEN_AAAD
        """
    )
    var extraction = componentExtraction(observations: [])
    extraction.patient = AppleFoundationPatient(
        name: "TOKEN_AAAA",
        age: "TOKEN_AGE",
        dateOfBirth: "TOKEN_AAAC",
        sex: "---",
        identifiers: [
            AppleFoundationPatientIdentifier(
                type: "TOKEN_IDENTIFIER_TYPE",
                value: "TOKEN_IDENTIFIER_VALUE",
                sourceText: "TOKEN_IDENTIFIER_TYPE TOKEN_IDENTIFIER_VALUE"
            ),
            AppleFoundationPatientIdentifier(
                type: "Report ID",
                value: "TOKEN_AAAB",
                sourceText: "Patient name TOKEN_AAAA Report ID TOKEN_AAAB"
            )
        ],
        sourceText: "Patient name TOKEN_AAAA Report ID TOKEN_AAAB"
    )

    let sanitized = AppleFoundationExtractionPostprocessor.sanitize(
        extraction,
        document: document
    )

    #expect(sanitized.patient.name == "TOKEN_AAAA")
    #expect(sanitized.patient.age == nil)
    #expect(sanitized.patient.dateOfBirth == "TOKEN_AAAC")
    #expect(sanitized.patient.sex == nil)
    #expect(sanitized.patient.identifiers.count == 1)
    #expect(sanitized.patient.identifiers.first?.type == "Report ID")
    #expect(sanitized.patient.identifiers.first?.value == "TOKEN_AAAB")
    #expect(
        sanitized.warnings.contains(
            "Apple Foundation generated patient metadata that was not present in source text; those fields were cleared before validation."
        )
    )
}

@Test func appleFoundationPostprocessorScrubsInventedPlaceholdersFromAllMetadataSections() {
    guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else {
        return
    }

    let document = componentDocument(text: "Clinic Example Wellness Clinic\nCondition asthma")
    var extraction = componentExtraction(observations: [])
    extraction.sourceSummary.inferredPrimaryDate = "TOKEN_DATE"
    extraction.sourceSummary.primaryDateBasis = "TOKEN_DATE_BASIS"
    extraction.clinician.name = "TOKEN_CLINICIAN"
    extraction.organization.name = "Example Wellness Clinic"
    extraction.organization.address = "TOKEN_ADDRESS"
    extraction.conditions = ["asthma", "TOKEN_CONDITION"]

    let sanitized = AppleFoundationExtractionPostprocessor.sanitize(extraction, document: document)

    #expect(sanitized.sourceSummary.inferredPrimaryDate == nil)
    #expect(sanitized.sourceSummary.primaryDateBasis == "unknown")
    #expect(sanitized.clinician.name == nil)
    #expect(sanitized.organization.name == "Example Wellness Clinic")
    #expect(sanitized.organization.address == nil)
    #expect(sanitized.conditions == ["asthma"])
    #expect(
        sanitized.warnings.contains(
            "Apple Foundation generated placeholder metadata that was not present in source text; it was removed before validation."
        )
    )
}

@Test func appleFoundationEvidenceResolversRepairObservationAndPatientFields() {
    guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else {
        return
    }

    let documentText = """
    Patient name TOKEN_PATIENT Report ID TOKEN_AAAA
    Date of birth TOKEN_AAAB
    Sex female
    Height TOKEN_AAAC cm
    """
    let observation = componentObservation(
        name: "Height",
        value: "TOKEN_AAAC",
        unit: nil,
        sourceText: nil
    )
    let patient = AppleFoundationPatient(
        name: nil,
        age: nil,
        dateOfBirth: nil,
        sex: nil,
        identifiers: [],
        sourceText: nil
    )

    let repairedObservation = AppleFoundationSourceEvidenceResolver.repair(
        observation,
        documentText: documentText
    )
    let repairedPatient = AppleFoundationPatientEvidenceResolver.repair(
        patient,
        documentText: documentText
    )

    #expect(repairedObservation.appleHealthCategory == "bodyMeasurement")
    #expect(repairedObservation.unit == "cm")
    #expect(repairedObservation.sourceText == "Height TOKEN_AAAC cm")
    #expect(repairedPatient.name == "TOKEN_PATIENT")
    #expect(repairedPatient.dateOfBirth == "TOKEN_AAAB")
    #expect(repairedPatient.sex == "female")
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

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
private func componentObservation(
    name: String,
    value: String,
    unit: String?,
    sourceText: String?
) -> AppleFoundationObservation {
    AppleFoundationObservation(
        appleHealthCategory: "other",
        name: name,
        value: value,
        unit: unit,
        referenceRange: nil,
        status: nil,
        date: nil,
        time: nil,
        endDateOrTime: nil,
        sourceText: sourceText
    )
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
private func componentExtraction(
    observations: [AppleFoundationObservation]
) -> AppleFoundationHealthExtraction {
    AppleFoundationHealthExtraction(
        sourceSummary: AppleFoundationSourceSummary(
            fileName: "wrong.pdf",
            documentType: "wrong",
            inferredPrimaryDate: nil,
            primaryDateBasis: "unknown",
            dateRangeFound: nil,
            truncated: true
        ),
        patient: AppleFoundationPatient(
            name: nil,
            age: nil,
            dateOfBirth: nil,
            sex: nil,
            identifiers: [],
            sourceText: nil
        ),
        clinician: AppleFoundationClinician(
            name: nil,
            role: nil,
            specialty: nil,
            identifier: nil,
            sourceText: nil
        ),
        organization: AppleFoundationOrganization(
            name: nil,
            address: nil,
            phone: nil,
            sourceText: nil
        ),
        encounter: AppleFoundationEncounter(
            date: nil,
            type: nil,
            reason: nil,
            sourceText: nil
        ),
        observations: observations,
        medications: [],
        conditions: [],
        allergies: [],
        immunizations: [],
        procedures: [],
        appointments: [],
        warnings: []
    )
}

private extension Optional where Wrapped == String {
    var orEmpty: String {
        self ?? ""
    }
}
#endif
