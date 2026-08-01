import Foundation

#if canImport(FoundationModels)
import FoundationModels
#endif

struct AppleFoundationModelProvider: HealthDataModelProvider {
    func extractAppleHealthData(from document: ImportedDocument, configuration: LLMConfiguration) async throws -> String {
#if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) {
            let model = SystemLanguageModel.default
            try AppleFoundationAvailability.requireAvailable(model)

            let session = LanguageModelSession(
                model: model,
                instructions: PromptResolver.systemPrompt(for: configuration)
            )
            let response: LanguageModelSession.Response<AppleFoundationHealthExtraction>
            do {
                response = try await session.respond(
                    to: AppleFoundationPromptBuilder.userPrompt(for: document),
                    generating: AppleFoundationHealthExtraction.self,
                    includeSchemaInPrompt: true,
                    options: GenerationOptions(sampling: .greedy, temperature: 0)
                )
            } catch let error as LanguageModelSession.GenerationError {
                throw LLMClientError.appleFoundationGenerationFailed(
                    error.errorDescription ?? error.localizedDescription
                )
            } catch {
                throw LLMClientError.appleFoundationGenerationFailed(error.localizedDescription)
            }
            let sanitized = AppleFoundationExtractionPostprocessor.sanitize(
                response.content,
                document: document
            )

            return try AppleFoundationJSONEncoder.encode(sanitized)
        }

        throw LLMClientError.appleFoundationModelsUnavailable(
            "FoundationModels requires iOS 26, macOS 26, or visionOS 26 at runtime."
        )
#else
        throw LLMClientError.appleFoundationModelsUnavailable(
            "FoundationModels is not available in this SDK build."
        )
#endif
    }
}

#if canImport(FoundationModels)
@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
enum AppleFoundationAvailability {
    static func requireAvailable(_ model: SystemLanguageModel) throws {
        guard model.isAvailable else {
            throw LLMClientError.appleFoundationModelsUnavailable(
                "SystemLanguageModel.default is \(description(for: model.availability))."
            )
        }
    }

    private static func description(for availability: SystemLanguageModel.Availability) -> String {
        switch availability {
        case .available:
            return "available"
        case .unavailable(let reason):
            return "unavailable: \(description(for: reason))"
        @unknown default:
            return "unavailable for an unknown reason"
        }
    }

    private static func description(for reason: SystemLanguageModel.Availability.UnavailableReason) -> String {
        switch reason {
        case .appleIntelligenceNotEnabled:
            return "Apple Intelligence is not enabled"
        case .deviceNotEligible:
            return "this device is not eligible"
        case .modelNotReady:
            return "the local model is not ready"
        @unknown default:
            return "unknown reason"
        }
    }
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
enum AppleFoundationPromptBuilder {
    static func userPrompt(for document: ImportedDocument) -> String {
        """
        INPUT METADATA
        fileName: \(document.fileName)
        documentType: \(document.documentType)
        originalCharacters: \(document.originalCharacterCount)
        sentCharacters: \(document.visibleCharacterCount)
        wasTruncated: \(document.wasTruncated)

        TASK
        Generate the structured Apple Health extraction value for this document.
        Use only facts present in DOCUMENT TEXT and INPUT METADATA.
        Preserve token placeholders exactly in all extracted fields.
        Preserve short sourceText snippets for every observation.
        Leave unknown scalar fields nil and unknown list fields empty.

        DOCUMENT TEXT
        ---

        \(document.text)
        ---
        """
    }
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
enum AppleFoundationExtractionPostprocessor {
    static func sanitize(
        _ extraction: AppleFoundationHealthExtraction,
        document: ImportedDocument
    ) -> AppleFoundationHealthExtraction {
        var sanitized = extraction
        sanitized.sourceSummary.fileName = document.fileName
        sanitized.sourceSummary.documentType = document.documentType
        sanitized.sourceSummary.truncated = document.wasTruncated

        let originalObservationCount = sanitized.observations.count
        sanitized.observations = sanitized.observations
            .map { AppleFoundationSourceEvidenceResolver.repair($0, documentText: document.text) }
            .filter { observation in
                isSourceTraceable(observation, documentText: document.text)
            }

        if sanitized.observations.count < originalObservationCount {
            sanitized.warnings.append(
                "Apple Foundation generated \(originalObservationCount - sanitized.observations.count) observations without source-traceable values; they were removed before validation."
            )
        }

        var clearedPatientFields = false
        if let name = nonEmpty(sanitized.patient.name),
           !isTraceable(name, in: document.text, sourceText: sanitized.patient.sourceText) {
            sanitized.patient.name = nil
            clearedPatientFields = true
        }
        if let dateOfBirth = nonEmpty(sanitized.patient.dateOfBirth),
           !isTraceable(dateOfBirth, in: document.text, sourceText: sanitized.patient.sourceText) {
            sanitized.patient.dateOfBirth = nil
            clearedPatientFields = true
        }
        if clearedPatientFields {
            sanitized.warnings.append(
                "Apple Foundation generated patient metadata that was not present in source text; those fields were cleared before validation."
            )
        }

        return sanitized
    }

    private static func isSourceTraceable(_ observation: AppleFoundationObservation, documentText: String) -> Bool {
        guard let value = nonEmpty(observation.value),
              let sourceText = nonEmpty(observation.sourceText),
              normalizedContains(documentText, sourceText),
              normalizedContains(sourceText, value) else {
            return false
        }

        if let unit = nonEmpty(observation.unit), !unitIsTraceable(unit, in: sourceText) {
            return false
        }

        return true
    }

    private static func isTraceable(_ value: String, in documentText: String, sourceText: String?) -> Bool {
        normalizedContains(documentText, value) || sourceText.map { normalizedContains($0, value) } == true
    }

    private static func unitIsTraceable(_ unit: String, in sourceText: String) -> Bool {
        AppleFoundationSourceEvidenceResolver.unitIsTraceable(unit, in: sourceText)
    }

    fileprivate static func normalizedContains(_ haystack: String, _ needle: String) -> Bool {
        let normalizedNeedle = normalizeText(needle)
        guard !normalizedNeedle.isEmpty else {
            return true
        }

        return normalizeText(haystack).contains(normalizedNeedle)
    }

    fileprivate static func normalizeText(_ value: String) -> String {
        value.lowercased()
            .replacingOccurrences(of: #"[\s\u{00A0}]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    fileprivate static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }

        return trimmed
    }
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
enum AppleFoundationSourceEvidenceResolver {
    static func repair(_ observation: AppleFoundationObservation, documentText: String) -> AppleFoundationObservation {
        if let sourceText = AppleFoundationExtractionPostprocessor.nonEmpty(observation.sourceText),
           AppleFoundationExtractionPostprocessor.normalizedContains(documentText, sourceText) {
            return observation
        }

        guard let evidence = evidenceLine(for: observation, documentText: documentText) else {
            return observation
        }

        var repaired = observation
        repaired.sourceText = evidence
        return repaired
    }

    static func unitIsTraceable(_ unit: String, in sourceText: String) -> Bool {
        let normalizedUnit = normalizeUnit(unit)
        guard !normalizedUnit.isEmpty else {
            return true
        }

        let normalizedSource = normalizeUnit(sourceText)
        if normalizedSource.contains(normalizedUnit) {
            return true
        }

        switch normalizedUnit {
        case "count":
            return ["count", "step", "steps", "time", "times"].contains { normalizedSource.contains($0) }
        case "bpm", "beatsperminute":
            return ["bpm", "beatsperminute", "beatsmin"].contains { normalizedSource.contains($0) }
        case "degc", "c", "celsius":
            return ["degc", "celsius"].contains { normalizedSource.contains($0) }
                || isolatedUnit("c", appearsIn: sourceText)
        case "degf", "f", "fahrenheit":
            return ["degf", "fahrenheit"].contains { normalizedSource.contains($0) }
                || isolatedUnit("f", appearsIn: sourceText)
        case "percent":
            return sourceText.contains("%") || normalizedSource.contains("percent")
        default:
            return false
        }
    }

    private static func evidenceLine(
        for observation: AppleFoundationObservation,
        documentText: String
    ) -> String? {
        guard let value = AppleFoundationExtractionPostprocessor.nonEmpty(observation.value) else {
            return nil
        }

        return documentText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .compactMap { line -> (line: String, score: Int)? in
                let score = evidenceScore(
                    line: line,
                    observationName: observation.name,
                    value: value,
                    unit: observation.unit
                )
                return score > 0 ? (line, score) : nil
            }
            .max { $0.score < $1.score }?
            .line
    }

    private static func evidenceScore(line: String, observationName: String, value: String, unit: String?) -> Int {
        guard AppleFoundationExtractionPostprocessor.normalizedContains(line, value) else {
            return 0
        }

        var score = 1
        if lineContainsObservationName(observationName, line: line) {
            score += 3
        }
        if let unit = AppleFoundationExtractionPostprocessor.nonEmpty(unit),
           unitIsTraceable(unit, in: line) {
            score += 2
        }

        return score >= 4 ? score : 0
    }

    private static func lineContainsObservationName(_ name: String, line: String) -> Bool {
        let normalizedLine = normalizeUnit(line)
        for alias in observationAliases(for: name) where normalizedLine.contains(normalizeUnit(alias)) {
            return true
        }

        return false
    }

    private static func observationAliases(for name: String) -> [String] {
        switch AppleFoundationExtractionPostprocessor.normalizeText(name) {
        case "height":
            return ["height"]
        case "weight", "body mass":
            return ["weight", "body mass"]
        case "bmi":
            return ["bmi", "body mass index"]
        case "body fat percentage":
            return ["body fat", "body fat percentage"]
        case "waist circumference":
            return ["waist", "waist circumference"]
        case "heart rate":
            return ["heart rate", "pulse"]
        case "resting heart rate", "resting pulse":
            return ["resting heart rate", "resting pulse", "pulse"]
        case "hrv":
            return ["hrv", "heart rate variability"]
        case "blood pressure":
            return ["blood pressure", "bp"]
        case "respiratory rate":
            return ["respiratory rate", "respiration"]
        case "oxygen saturation":
            return ["oxygen saturation", "spo2"]
        case "temperature":
            return ["temperature", "temp"]
        case "step count", "steps":
            return ["step count", "steps"]
        case "fasting glucose":
            return ["fasting glucose", "glucose"]
        case "blood glucose":
            return ["blood glucose", "glucose"]
        case "dietary energy", "calories":
            return ["dietary energy", "calories", "calorie"]
        case "water":
            return ["water", "hydration"]
        default:
            return [name]
        }
    }

    private static func isolatedUnit(_ unit: String, appearsIn sourceText: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: unit)
        let pattern = #"(?i)(^|[^A-Za-z])\#(escaped)([^A-Za-z]|$)"#
        return sourceText.range(of: pattern, options: .regularExpression) != nil
    }

    private static func normalizeText(_ value: String) -> String {
        value.lowercased()
            .replacingOccurrences(of: #"[\s\u{00A0}]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizeUnit(_ value: String) -> String {
        value.lowercased()
            .replacingOccurrences(of: "²", with: "2")
            .replacingOccurrences(of: #"[^a-z0-9%]+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "%", with: "percent")
    }
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
enum AppleFoundationJSONEncoder {
    static func encode(_ extraction: AppleFoundationHealthExtraction) throws -> String {
        let data = try JSONSerialization.data(
            withJSONObject: extraction.jsonObject,
            options: [.sortedKeys, .withoutEscapingSlashes]
        )

        return String(data: data, encoding: .utf8) ?? "{}"
    }
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
@Generable(description: "Structured Apple Health import extraction from one medical document.")
struct AppleFoundationHealthExtraction: Sendable {
    var sourceSummary: AppleFoundationSourceSummary
    var patient: AppleFoundationPatient
    var clinician: AppleFoundationClinician
    var organization: AppleFoundationOrganization
    var encounter: AppleFoundationEncounter
    @Guide(description: "Concrete supported Apple Health observations in source document order.", .maximumCount(30))
    var observations: [AppleFoundationObservation]
    @Guide(description: "Medication statements present in the document.", .maximumCount(30))
    var medications: [String]
    @Guide(description: "Condition statements present in the document.", .maximumCount(30))
    var conditions: [String]
    @Guide(description: "Allergy statements present in the document.", .maximumCount(30))
    var allergies: [String]
    @Guide(description: "Immunization statements present in the document.", .maximumCount(30))
    var immunizations: [String]
    @Guide(description: "Procedure statements present in the document.", .maximumCount(30))
    var procedures: [String]
    @Guide(description: "Appointment or follow-up statements present in the document.", .maximumCount(30))
    var appointments: [String]
    @Guide(description: "Trust, ambiguity, unsupported-lab, sample-document, or extraction warnings.", .maximumCount(20))
    var warnings: [String]
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
@Generable(description: "Source document metadata.")
struct AppleFoundationSourceSummary: Sendable {
    var fileName: String?
    var documentType: String?
    var inferredPrimaryDate: String?
    @Guide(description: "Basis for the inferred primary clinical date.", .anyOf([
        "specimenDate",
        "measurementDate",
        "reportDate",
        "encounterDate",
        "visitDate",
        "documentDate",
        "unknown"
    ]))
    var primaryDateBasis: String
    var dateRangeFound: Bool?
    var truncated: Bool
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
@Generable(description: "Patient identifier copied from the document.")
struct AppleFoundationPatientIdentifier: Sendable {
    var type: String
    var value: String
    var sourceText: String?
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
@Generable(description: "Patient metadata copied from the document.")
struct AppleFoundationPatient: Sendable {
    var name: String?
    var age: String?
    var dateOfBirth: String?
    var sex: String?
    @Guide(description: "Patient identifiers copied from the document.", .maximumCount(12))
    var identifiers: [AppleFoundationPatientIdentifier]
    var sourceText: String?
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
@Generable(description: "Clinician metadata copied from the document.")
struct AppleFoundationClinician: Sendable {
    var name: String?
    var role: String?
    var specialty: String?
    var identifier: String?
    var sourceText: String?
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
@Generable(description: "Organization metadata copied from the document.")
struct AppleFoundationOrganization: Sendable {
    var name: String?
    var address: String?
    var phone: String?
    var sourceText: String?
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
@Generable(description: "Encounter metadata copied from the document.")
struct AppleFoundationEncounter: Sendable {
    var date: String?
    var type: String?
    var reason: String?
    var sourceText: String?
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
@Generable(description: "A single supported Apple Health observation copied from the document.")
struct AppleFoundationObservation: Sendable {
    @Guide(description: "Apple Health category for this observation.", .anyOf([
        "vital",
        "bodyMeasurement",
        "activity",
        "workout",
        "sleep",
        "mindfulness",
        "lab",
        "nutrition",
        "symptom",
        "clinicalContext",
        "other"
    ]))
    var appleHealthCategory: String
    @Guide(description: "Shortest supported observation name.", .anyOf([
        "Height",
        "Weight",
        "Body Mass",
        "BMI",
        "Body Fat Percentage",
        "Waist Circumference",
        "Heart Rate",
        "Resting Heart Rate",
        "Resting pulse",
        "HRV",
        "Blood pressure",
        "Respiratory Rate",
        "Oxygen saturation",
        "Temperature",
        "Step Count",
        "Steps",
        "Fasting glucose",
        "Blood glucose",
        "Dietary Energy",
        "Calories",
        "Water"
    ]))
    var name: String
    var value: String?
    var unit: String?
    var referenceRange: String?
    var status: String?
    var date: String?
    var time: String?
    var endDateOrTime: String?
    var sourceText: String?
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
private extension AppleFoundationHealthExtraction {
    var jsonObject: [String: Any] {
        [
            "sourceSummary": sourceSummary.jsonObject,
            "patient": patient.jsonObject,
            "clinician": clinician.jsonObject,
            "organization": organization.jsonObject,
            "encounter": encounter.jsonObject,
            "observations": observations.map(\.jsonObject),
            "medications": medications,
            "conditions": conditions,
            "allergies": allergies,
            "immunizations": immunizations,
            "procedures": procedures,
            "appointments": appointments,
            "warnings": warnings
        ]
    }
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
private extension AppleFoundationSourceSummary {
    var jsonObject: [String: Any] {
        [
            "fileName": fileName ?? NSNull(),
            "documentType": documentType ?? NSNull(),
            "inferredPrimaryDate": inferredPrimaryDate ?? NSNull(),
            "primaryDateBasis": primaryDateBasis,
            "dateRangeFound": dateRangeFound ?? NSNull(),
            "truncated": truncated
        ]
    }
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
private extension AppleFoundationPatientIdentifier {
    var jsonObject: [String: Any] {
        [
            "type": type,
            "value": value,
            "sourceText": sourceText ?? NSNull()
        ]
    }
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
private extension AppleFoundationPatient {
    var jsonObject: [String: Any] {
        [
            "name": name ?? NSNull(),
            "age": age ?? NSNull(),
            "dateOfBirth": dateOfBirth ?? NSNull(),
            "sex": sex ?? NSNull(),
            "identifiers": identifiers.map(\.jsonObject),
            "sourceText": sourceText ?? NSNull()
        ]
    }
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
private extension AppleFoundationClinician {
    var jsonObject: [String: Any] {
        [
            "name": name ?? NSNull(),
            "role": role ?? NSNull(),
            "specialty": specialty ?? NSNull(),
            "identifier": identifier ?? NSNull(),
            "sourceText": sourceText ?? NSNull()
        ]
    }
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
private extension AppleFoundationOrganization {
    var jsonObject: [String: Any] {
        [
            "name": name ?? NSNull(),
            "address": address ?? NSNull(),
            "phone": phone ?? NSNull(),
            "sourceText": sourceText ?? NSNull()
        ]
    }
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
private extension AppleFoundationEncounter {
    var jsonObject: [String: Any] {
        [
            "date": date ?? NSNull(),
            "type": type ?? NSNull(),
            "reason": reason ?? NSNull(),
            "sourceText": sourceText ?? NSNull()
        ]
    }
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
private extension AppleFoundationObservation {
    var jsonObject: [String: Any] {
        [
            "appleHealthCategory": appleHealthCategory,
            "name": name,
            "value": value ?? NSNull(),
            "unit": unit ?? NSNull(),
            "referenceRange": referenceRange ?? NSNull(),
            "status": status ?? NSNull(),
            "date": date ?? NSNull(),
            "time": time ?? NSNull(),
            "endDateOrTime": endDateOrTime ?? NSNull(),
            "sourceText": sourceText ?? NSNull()
        ]
    }
}
#endif
