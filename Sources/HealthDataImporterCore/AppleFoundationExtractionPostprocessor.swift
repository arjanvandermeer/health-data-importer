import Foundation

#if canImport(FoundationModels)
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
        let repairedPatient = AppleFoundationPatientEvidenceResolver.repair(
            sanitized.patient,
            documentText: document.text
        )
        let patientResult = sanitizePatient(repairedPatient, documentText: document.text)
        sanitized.patient = patientResult.patient
        sanitized.warnings.removeAll {
            $0.hasPrefix("Apple Foundation generated ")
                && $0.contains("source-traceable values")
        }

        let originalObservationCount = sanitized.observations.count
        let traceableObservations = sanitizeObservations(
            sanitized.observations,
            documentText: document.text
        )
        sanitized.observations = traceableObservations

        if traceableObservations.count < originalObservationCount {
            sanitized.warnings.append(
                "Apple Foundation generated \(originalObservationCount - traceableObservations.count) observations without source-traceable values; they were removed before validation."
            )
        }

        if patientResult.clearedFields {
            sanitized.warnings.append(
                "Apple Foundation generated patient metadata that was not present in source text; those fields were cleared before validation."
            )
        }

        if scrubUntraceablePlaceholders(&sanitized, documentText: document.text) {
            sanitized.warnings.append(
                "Apple Foundation generated placeholder metadata that was not present in source text; it was removed before validation."
            )
        }
        sanitized.warnings = uniqueWarnings(sanitized.warnings)

        return sanitized
    }

    static func sanitizeObservations(
        _ observations: [AppleFoundationObservation],
        documentText: String
    ) -> [AppleFoundationObservation] {
        let traceableObservations = observations
            .map { AppleFoundationSourceEvidenceResolver.repair($0, documentText: documentText) }
            .filter { observation in
                isSourceTraceable(observation, documentText: documentText)
            }
        return unique(traceableObservations)
    }

    private static func isSourceTraceable(_ observation: AppleFoundationObservation, documentText: String) -> Bool {
        guard let value = nonEmpty(observation.value),
              AppleFoundationSourceEvidenceResolver.isMeasurementName(observation.name),
              AppleFoundationSourceEvidenceResolver.valueLooksQuantitative(value),
              let sourceText = nonEmpty(observation.sourceText),
              normalizedContains(documentText, sourceText),
              AppleFoundationSourceEvidenceResolver.sourceTextSupportsObservationName(
                observation.name,
                sourceText: sourceText
              ),
              normalizedContains(sourceText, value) else {
            return false
        }

        if let unit = nonEmpty(observation.unit), !unitIsTraceable(unit, in: sourceText) {
            return false
        }

        return true
    }

    private static func sanitizePatient(
        _ patient: AppleFoundationPatient,
        documentText: String
    ) -> (patient: AppleFoundationPatient, clearedFields: Bool) {
        var patient = patient
        var clearedFields = false

        patient.name = traceablePatientValue(patient.name, documentText: documentText, cleared: &clearedFields)
        patient.age = traceablePatientValue(patient.age, documentText: documentText, cleared: &clearedFields)
        patient.dateOfBirth = traceablePatientValue(
            patient.dateOfBirth,
            documentText: documentText,
            cleared: &clearedFields
        )
        patient.sex = traceablePatientValue(patient.sex, documentText: documentText, cleared: &clearedFields)

        if let sourceText = nonEmpty(patient.sourceText),
           evidenceContains(documentText, sourceText),
           !containsUntraceablePlaceholder(sourceText, documentText: documentText) {
            patient.sourceText = sourceText
        } else if patient.sourceText != nil {
            patient.sourceText = nil
            clearedFields = true
        }

        let originalIdentifierCount = patient.identifiers.count
        patient.identifiers = patient.identifiers.filter { identifier in
            guard let type = nonEmpty(identifier.type),
                  let value = nonEmpty(identifier.value),
                  evidenceContains(documentText, value),
                  !containsUntraceablePlaceholder(type, documentText: documentText),
                  !containsUntraceablePlaceholder(value, documentText: documentText) else {
                return false
            }

            let trustedSource: String?
            if let sourceText = nonEmpty(identifier.sourceText),
               evidenceContains(documentText, sourceText),
               !containsUntraceablePlaceholder(sourceText, documentText: documentText) {
                trustedSource = sourceText
            } else {
                trustedSource = nil
            }
            return evidenceContains(documentText, type)
                || trustedSource.map { evidenceContains($0, type) } == true
        }
        if patient.identifiers.count != originalIdentifierCount {
            clearedFields = true
        }

        return (patient, clearedFields)
    }

    private static func traceablePatientValue(
        _ value: String?,
        documentText: String,
        cleared: inout Bool
    ) -> String? {
        guard let value = nonEmpty(value) else {
            return nil
        }
        guard evidenceContains(documentText, value),
              !containsUntraceablePlaceholder(value, documentText: documentText) else {
            cleared = true
            return nil
        }
        return value
    }

    private static func scrubUntraceablePlaceholders(
        _ extraction: inout AppleFoundationHealthExtraction,
        documentText: String
    ) -> Bool {
        var removed = false

        func scrub(_ value: inout String?) {
            guard let current = value,
                  containsUntraceablePlaceholder(current, documentText: documentText) else {
                return
            }
            value = nil
            removed = true
        }

        func scrubList(_ values: inout [String]) {
            let originalCount = values.count
            values.removeAll { containsUntraceablePlaceholder($0, documentText: documentText) }
            removed = removed || values.count != originalCount
        }

        scrub(&extraction.sourceSummary.inferredPrimaryDate)
        if containsUntraceablePlaceholder(extraction.sourceSummary.primaryDateBasis, documentText: documentText) {
            extraction.sourceSummary.primaryDateBasis = "unknown"
            removed = true
        }
        scrub(&extraction.clinician.name)
        scrub(&extraction.clinician.role)
        scrub(&extraction.clinician.specialty)
        scrub(&extraction.clinician.identifier)
        scrub(&extraction.clinician.sourceText)
        scrub(&extraction.organization.name)
        scrub(&extraction.organization.address)
        scrub(&extraction.organization.phone)
        scrub(&extraction.organization.sourceText)
        scrub(&extraction.encounter.date)
        scrub(&extraction.encounter.type)
        scrub(&extraction.encounter.reason)
        scrub(&extraction.encounter.sourceText)
        scrubList(&extraction.medications)
        scrubList(&extraction.conditions)
        scrubList(&extraction.allergies)
        scrubList(&extraction.immunizations)
        scrubList(&extraction.procedures)
        scrubList(&extraction.appointments)
        scrubList(&extraction.warnings)
        return removed
    }

    private static func containsUntraceablePlaceholder(
        _ value: String,
        documentText: String
    ) -> Bool {
        guard let regex = try? NSRegularExpression(
            pattern: #"(?<![A-Z0-9_])TOKEN_[A-Z][A-Z0-9_]*(?![A-Z0-9_])"#
        ) else {
            return false
        }
        return regex.matches(
            in: value,
            range: NSRange(value.startIndex..., in: value)
        ).contains { match in
            guard let range = Range(match.range, in: value) else {
                return true
            }
            return !documentText.contains(String(value[range]))
        }
    }

    private static func evidenceContains(_ haystack: String, _ needle: String) -> Bool {
        let normalizedNeedle = normalizeEvidenceText(needle)
        guard !normalizedNeedle.isEmpty else {
            return false
        }
        return normalizeEvidenceText(haystack).contains(normalizedNeedle)
    }

    private static func normalizeEvidenceText(_ value: String) -> String {
        value.lowercased()
            .replacingOccurrences(of: #"[^a-z0-9_]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func unique(_ observations: [AppleFoundationObservation]) -> [AppleFoundationObservation] {
        var seen = Set<String>()
        var uniqueObservations: [AppleFoundationObservation] = []

        for observation in observations {
            let key = [
                normalizeText(observation.name),
                normalizeText(observation.value ?? ""),
                normalizeText(observation.unit ?? "")
            ].joined(separator: "|")

            guard !seen.contains(key) else {
                continue
            }

            seen.insert(key)
            uniqueObservations.append(observation)
        }

        return uniqueObservations
    }

    private static func uniqueWarnings(_ warnings: [String]) -> [String] {
        var seen = Set<String>()
        return warnings.filter { warning in
            guard !seen.contains(warning) else {
                return false
            }

            seen.insert(warning)
            return true
        }
    }

    private static func unitIsTraceable(_ unit: String, in sourceText: String) -> Bool {
        AppleFoundationSourceEvidenceResolver.unitIsTraceable(unit, in: sourceText)
    }

    static func normalizedContains(_ haystack: String, _ needle: String) -> Bool {
        let normalizedNeedle = normalizeText(needle)
        guard !normalizedNeedle.isEmpty else {
            return true
        }

        return normalizeText(haystack).contains(normalizedNeedle)
    }

    static func normalizeText(_ value: String) -> String {
        value.lowercased()
            .replacingOccurrences(of: #"[\s\u{00A0}]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }

        return trimmed
    }
}
#endif
