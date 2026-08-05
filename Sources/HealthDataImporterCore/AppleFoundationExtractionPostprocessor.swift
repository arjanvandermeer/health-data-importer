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
        sanitized.patient = AppleFoundationPatientEvidenceResolver.repair(
            sanitized.patient,
            documentText: document.text
        )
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

    private static func isTraceable(_ value: String, in documentText: String, sourceText: String?) -> Bool {
        normalizedContains(documentText, value) || sourceText.map { normalizedContains($0, value) } == true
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
