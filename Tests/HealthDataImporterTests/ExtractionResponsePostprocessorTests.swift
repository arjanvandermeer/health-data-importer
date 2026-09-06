import Foundation
import Testing
@testable import HealthDataImporterCore

@Test func sharedMetadataNormalizationSeparatesSourceFieldLabelsFromValues() {
    var root: [String: Any] = [
        "clinician": ["name": "Clinician Dr. Demo Clinician", "sourceText": "Clinician Dr. Demo Clinician"],
        "organization": ["name": "Clinic Example Wellness Clinic", "sourceText": "Clinic Example Wellness Clinic"]
    ]
    ExtractionResponsePostprocessor.normalizeMetadata(
        &root, documentText: "Clinician Dr. Demo Clinician\nClinic Example Wellness Clinic"
    )
    let clinician = root["clinician"] as? [String: String]
    let organization = root["organization"] as? [String: String]
    #expect(clinician?["name"] == "Dr. Demo Clinician")
    #expect(organization?["name"] == "Example Wellness Clinic")
    #expect(clinician?["sourceText"] == "Clinician Dr. Demo Clinician")
    #expect(organization?["sourceText"] == "Clinic Example Wellness Clinic")
}

@Test func sharedMetadataNormalizationPreservesNamesAndDoesNotInventEvidence() {
    var root: [String: Any] = [
        "clinician": ["name": "Dr. Demo Clinician"],
        "organization": ["name": "Clinic Invented Organization"]
    ]
    ExtractionResponsePostprocessor.normalizeMetadata(&root, documentText: "Dr. Demo Clinician")
    #expect((root["clinician"] as? [String: String])?["name"] == "Dr. Demo Clinician")
    #expect((root["organization"] as? [String: Any])?["name"] is NSNull)
}

@Test func sharedMetadataNormalizationRecoversOnlyUniqueLabelledFields() {
    var root: [String: Any] = [:]
    ExtractionResponsePostprocessor.normalizeMetadata(
        &root, documentText: "Clinic: Example Wellness Clinic\nClinician First Person\nClinician Second Person"
    )
    #expect((root["organization"] as? [String: String])?["name"] == "Example Wellness Clinic")
    #expect(root["clinician"] == nil)
}

@Test func sharedMetadataNormalizationSeparatesFlattenedPDFColumns() {
    var root: [String: Any] = [:]
    ExtractionResponsePostprocessor.normalizeMetadata(
        &root,
        documentText: "Patient Sample Person Clinician Dr. Demo Clinician\nClinic Example Wellness Clinic Status Sample only"
    )
    #expect((root["clinician"] as? [String: String])?["name"] == "Dr. Demo Clinician")
    #expect((root["organization"] as? [String: String])?["name"] == "Example Wellness Clinic")
}

@Test func sharedCandidateClassificationCannotChangeSourceMeasurementsOrInventIDs() throws {
    let document = candidateDocument("Height TOKEN_AAAA cm\nNovel marker TOKEN_AAAB mg/L")
    var root: [String: Any] = ["observationClassifications": [
        ["candidateID": "CANDIDATE_AAAA", "name": "Weight", "appleHealthCategory": "nutrition", "value": "999"],
        ["candidateID": "CANDIDATE_AAAB", "name": "Height", "appleHealthCategory": "vital"],
        ["candidateID": "CANDIDATE_ZZZZ", "name": "Fabricated marker", "appleHealthCategory": "lab"]
    ]]
    try ExtractionResponsePostprocessor.normalize(&root, document: document)
    let observations = try #require(root["observations"] as? [[String: Any]])
    #expect(observations.count == 2)
    #expect(observations[0]["name"] as? String == "Height")
    #expect(observations[0]["value"] as? String == "TOKEN_AAAA")
    #expect(observations[0]["unit"] as? String == "cm")
    #expect(observations[1]["name"] as? String == "Novel marker")
    #expect(observations[1]["value"] as? String == "TOKEN_AAAB")
    #expect(observations[1]["unit"] as? String == "mg/L")
    #expect(root["observationClassifications"] == nil)
}

@Test func sharedLegacyNormalizationRecoversMissingUnitsOnlyFromMatchingCandidates() throws {
    let text = "Height TOKEN_AAAA cm\nWeight TOKEN_AAAB kg"
    var root: [String: Any] = ["observations": [
        ["name": "Height", "value": "TOKEN_AAAA", "sourceText": "Height TOKEN_AAAA cm"],
        ["name": "Weight", "value": "TOKEN_ZZZZ", "sourceText": "Weight TOKEN_AAAB kg"]
    ]]
    try ExtractionResponsePostprocessor.normalize(&root, document: candidateDocument(text))
    let observations = try #require(root["observations"] as? [[String: Any]])
    #expect(observations[0]["unit"] as? String == "cm")
    #expect(observations[1]["unit"] == nil)
    #expect(observations[1]["value"] as? String == "TOKEN_ZZZZ")
}

private func candidateDocument(_ text: String) -> ImportedDocument {
    ImportedDocument(
        url: URL(fileURLWithPath: "/tmp/synthetic.html"), fileName: "synthetic.html", documentType: "html",
        text: text, originalCharacterCount: text.count, visibleCharacterCount: text.count, wasTruncated: false
    )
}

@Test func sharedMetadataUsesTheSyntheticPDFFieldBoundaries() throws {
    let expectation = try TestFixtures.sampleExpectation("dummy_health_report.expected.json")
    let document = try DocumentReader.importDocument(from: TestFixtures.sampleURL(expectation.document))
    var root: [String: Any] = [:]
    ExtractionResponsePostprocessor.normalizeMetadata(&root, documentText: document.text)
    #expect((root["clinician"] as? [String: String])?["name"] == expectation.clinicianName,
            "Synthetic PDF text: \(document.text)")
    #expect((root["organization"] as? [String: String])?["name"] == expectation.organizationName)
    #expect((root["patient"] as? [String: String])?["name"] == expectation.patient.name)
    #expect((root["patient"] as? [String: String])?["dateOfBirth"] == expectation.patient.dateOfBirth)
}

@Test func sharedCandidatesPreserveNarrativeCompositeAndUnfamiliarMeasurements() throws {
    let text = "Her height was measured at 178 cm\nWeight 78 kg and BMI 24.6 kg/m2\nNovel marker 7 widgets"
    let candidates = try ObservationCandidateExtractor.extract(from: text)
    #expect(candidates.count == 4)
    #expect(candidates.contains { $0.deterministicName == "Height" && $0.value == "178" && $0.unit == "cm" })
    #expect(candidates.contains { $0.deterministicName == "BMI" && $0.value == "24.6" && $0.unit == "kg/m2" })
    #expect(candidates.contains { $0.rawLabel == "Novel marker" && $0.value == "7" && $0.unit == "widgets" })
    #expect(candidates.allSatisfy { text.contains($0.sourceText) })
}

@Test func candidateClassificationCannotTurnATargetIntoAMeasuredWeight() throws {
    let candidates = try ObservationCandidateExtractor.extract(from: "Target weight 70 kg")
    #expect(candidates.first?.deterministicName == "Target weight")
    let result = ObservationReconciler.reconcile(candidates: candidates, classifications: [
        ObservationClassification(candidateID: "CANDIDATE_AAAA", name: "Weight", appleHealthCategory: "bodyMeasurement")
    ])
    #expect(result.observations.first?.name == "Target weight")
    #expect(result.diagnostics.modelClassifiedCount == 0)
}

@Test func sharedMetadataRetainsSourceIdentityAndRejectsInventedFieldsAndIdentifiers() throws {
    let source = "Patient name Alex Sample Report ID DHR-123\nDate of birth 01 Jan 1985 Report date 05 Jul 2026\nSex Not specified"
    var root: [String: Any] = [
        "patient": [
            "name": "Invented Patient", "dateOfBirth": "2000-01-01", "age": "99", "sourceText": "Invented quote",
            "identifiers": [
                ["type": "Report ID", "value": "DHR-123"],
                ["type": "Report ID", "value": "TOKEN_INVENTED"],
                ["type": "", "value": ""]
            ]
        ]
    ]
    ExtractionResponsePostprocessor.normalizeMetadata(&root, documentText: source)
    let patient = try #require(root["patient"] as? [String: Any])
    #expect(patient["name"] as? String == "Alex Sample")
    #expect(patient["dateOfBirth"] as? String == "01 Jan 1985")
    #expect(patient["sex"] as? String == "Not specified")
    #expect(patient["age"] is NSNull)
    #expect(patient["sourceText"] is NSNull)
    #expect((patient["identifiers"] as? [[String: String]]) == [["type": "Report ID", "value": "DHR-123"]])
    #expect((root["warnings"] as? [String])?.contains("Model metadata unsupported by the source was removed.") == true)
}

@Test func sharedMetadataScrubsInventedPlaceholdersAcrossMetadataAndClinicalLists() {
    var root: [String: Any] = [:]
    for object in ["clinician", "organization", "encounter"] {
        root[object] = ["name": "TOKEN_INVENTED", "sourceText": "TOKEN_INVENTED"]
    }
    for key in ["medications", "conditions", "allergies", "immunizations", "procedures", "appointments", "warnings"] {
        root[key] = ["TOKEN_INVENTED", "TOKEN_AAAA and TOKEN_INVENTED", "Source fact"]
    }
    ExtractionResponsePostprocessor.normalizeMetadata(&root, documentText: "TOKEN_AAAA Source fact")
    for object in ["clinician", "organization", "encounter"] {
        #expect((root[object] as? [String: Any])?["name"] is NSNull)
        #expect((root[object] as? [String: Any])?["sourceText"] is NSNull)
    }
    for key in ["medications", "conditions", "allergies", "immunizations", "procedures", "appointments"] {
        #expect(root[key] as? [String] == ["Source fact"])
    }
    #expect(!(root["warnings"] as? [String] ?? []).contains("TOKEN_INVENTED"))
}

@Test func sharedLegacyResponseSeparatesCombinedValuesAndRefreshesInternalTraceWarnings() throws {
    var root: [String: Any] = [
        "sourceSummary": ["fileName": "Invented file", "documentType": "pdf", "truncated": true],
        "observations": [["name": "Height", "value": "TOKEN_AAAA cm", "sourceText": "Height TOKEN_AAAA cm"]],
        "warnings": ["Apple Foundation generated 3 observations without source-traceable values; they were removed before validation.", "sample warning", "sample warning"]
    ]
    try ExtractionResponsePostprocessor.normalize(&root, document: candidateDocument("Height TOKEN_AAAA cm"))
    let summary = try #require(root["sourceSummary"] as? [String: Any])
    let observation = try #require((root["observations"] as? [[String: Any]])?.first)
    #expect(summary["fileName"] as? String == "synthetic.html")
    #expect(summary["documentType"] as? String == "html")
    #expect(summary["truncated"] as? Bool == false)
    #expect(observation["value"] as? String == "TOKEN_AAAA")
    #expect(observation["unit"] as? String == "cm")
    #expect(root["warnings"] as? [String] == ["sample warning"])
}
