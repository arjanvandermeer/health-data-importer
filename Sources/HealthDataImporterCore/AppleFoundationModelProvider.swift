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
            var extraction: AppleFoundationHealthExtraction
            do {
                let response = try await session.respond(
                    to: AppleFoundationPromptBuilder.userPrompt(for: document),
                    generating: AppleFoundationMetadataExtraction.self,
                    includeSchemaInPrompt: true,
                    options: GenerationOptions(sampling: .greedy, temperature: 0)
                )
                extraction = response.content.healthExtraction
            } catch let error as LanguageModelSession.GenerationError {
                throw LLMClientError.appleFoundationGenerationFailed(
                    error.errorDescription ?? error.localizedDescription
                )
            } catch {
                throw LLMClientError.appleFoundationGenerationFailed(error.localizedDescription)
            }

            extraction = AppleFoundationExtractionPostprocessor.sanitize(
                extraction,
                document: document
            )

            do {
                let supplemental = try await supplementalObservationExtraction(
                    from: document,
                    configuration: configuration,
                    model: model
                )
                extraction.observations.append(contentsOf: supplemental.observations)
                extraction.warnings.append(contentsOf: supplemental.warnings)
            } catch {
                extraction.warnings.append(
                    "Apple Foundation supplemental observation pass failed: \(error.localizedDescription)"
                )
            }

            let sanitized = AppleFoundationExtractionPostprocessor.sanitize(
                extraction,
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

#if canImport(FoundationModels)
    @available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
    private func supplementalObservationExtraction(
        from document: ImportedDocument,
        configuration: LLMConfiguration,
        model: SystemLanguageModel
    ) async throws -> AppleFoundationObservationBackfill {
        let evidenceBlocks = AppleFoundationObservationEvidenceExtractor.evidenceBlocks(for: document.text)
        guard !evidenceBlocks.isEmpty else {
            return AppleFoundationObservationBackfill(observations: [], warnings: [])
        }

        var combined = AppleFoundationObservationBackfill(observations: [], warnings: [])
        for (index, evidenceBlock) in evidenceBlocks.enumerated() {
            do {
                var observations = try await generateObservationBatch(
                    prompt: AppleFoundationPromptBuilder.observationBackfillPrompt(evidenceBlock: evidenceBlock),
                    evidenceBlock: evidenceBlock,
                    configuration: configuration,
                    model: model
                )
                if observations.isEmpty {
                    observations = try await generateObservationBatch(
                        prompt: AppleFoundationPromptBuilder.observationRetryPrompt(evidenceBlock: evidenceBlock),
                        evidenceBlock: evidenceBlock,
                        configuration: configuration,
                        model: model
                    )
                }
                if observations.isEmpty {
                    observations = AppleFoundationSemanticTokenObservationResolver.observations(
                        in: evidenceBlock
                    )
                }
                combined.observations.append(contentsOf: observations)
            } catch {
                combined.warnings.append(
                    "Apple Foundation observation batch \(index + 1) failed: \(error.localizedDescription)"
                )
            }
        }

        return combined
    }

    @available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
    private func generateObservationBatch(
        prompt: String,
        evidenceBlock: String,
        configuration: LLMConfiguration,
        model: SystemLanguageModel
    ) async throws -> [AppleFoundationObservation] {
        let session = LanguageModelSession(
            model: model,
            instructions: PromptResolver.systemPrompt(for: configuration)
        )
        let response = try await session.respond(
            to: prompt,
            generating: AppleFoundationObservationBackfill.self,
            includeSchemaInPrompt: true,
            options: GenerationOptions(sampling: .greedy, temperature: 0)
        )

        return AppleFoundationExtractionPostprocessor.sanitizeObservations(
            response.content.observations,
            documentText: evidenceBlock
        )
    }
#endif
}

#if canImport(FoundationModels)
@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
enum AppleFoundationSemanticTokenObservationResolver {
    static func observations(in evidenceBlock: String) -> [AppleFoundationObservation] {
        let sourceText = evidenceBlock.replacingOccurrences(
            of: #"^\d+\.\s*"#,
            with: "",
            options: .regularExpression
        )
        guard let registry = try? DigitBearingTermRegistry.loadBundled() else {
            return []
        }

        return registry.semanticMatches(in: sourceText).compactMap { semanticMatch in
            guard semanticMatch.entry.observationName != nil else {
                return nil
            }
            let escapedToken = NSRegularExpression.escapedPattern(for: semanticMatch.token)
            let pattern = #"(?i)\#(escapedToken)\s+(TOKEN_[A-Z]{4}|[-+]?\d+(?:[.,]\d+)?)\s+(TOKEN_[A-Z]{4}|%|[A-Za-zµμ]+(?:/[A-Za-z0-9µμ.^]+)*)"#
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(
                      in: sourceText,
                      range: NSRange(sourceText.startIndex..., in: sourceText)
                  ),
                  let valueRange = Range(match.range(at: 1), in: sourceText),
                  let unitRange = Range(match.range(at: 2), in: sourceText) else {
                return nil
            }

            return AppleFoundationObservation(
                appleHealthCategory: semanticMatch.entry.category ?? "other",
                name: semanticMatch.token,
                value: String(sourceText[valueRange]),
                unit: String(sourceText[unitRange]),
                referenceRange: nil,
                status: nil,
                date: nil,
                time: nil,
                endDateOrTime: nil,
                sourceText: sourceText
            )
        }
    }
}
#endif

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
        Generate the structured metadata and clinical-list extraction value for this document.
        Scan the entire document line by line.
        Extract source summary, patient, clinician, organization, encounter, medications,
        conditions, allergies, immunizations, procedures, appointments, and warnings.
        Return observations as an empty list. Dedicated evidence batches extract observations.
        Use only facts present in DOCUMENT TEXT and INPUT METADATA.
        Preserve token placeholders exactly in all extracted fields.
        Leave unknown scalar fields nil and unknown list fields empty.

        DOCUMENT TEXT
        ---

        \(document.text)
        ---
        """
    }

    static func observationBackfillPrompt(evidenceBlock: String) -> String {
        let semanticTokenInstructions = (try? DigitBearingTermRegistry.loadBundled())?
            .promptInstructions(for: evidenceBlock) ?? ""
        return """
        TASK
        Generate only observations from SOURCE OBSERVATION LINES.
        Extract every clinical or laboratory measurement value present in those exact lines.
        Split lines with multiple measurements into multiple observations.
        Do not emit allowed names that are not present in a source line.
        Use nil for unknown observation dates; the main extraction contains the primary date.
        \(semanticTokenInstructions)

        SOURCE OBSERVATION LINES
        \(evidenceBlock)
        """
    }

    static func observationRetryPrompt(evidenceBlock: String) -> String {
        let semanticTokenInstruction = (try? DigitBearingTermRegistry.loadBundled())?
            .promptInstructions(for: evidenceBlock) ?? ""

        return """
        TASK
        The SOURCE LINE contains a named quantitative clinical or laboratory measurement.
        Emit every measurement in that line as an observation. Do not return an empty observation list.
        Copy the measurement name, tokenized value, unit, and exact sourceText from the line.
        Do not validate or interpret the result. Use nil for unknown dates.
        \(semanticTokenInstruction)

        SOURCE LINE
        \(evidenceBlock)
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
            return repairValueAndUnit(in: observation, evidence: sourceText, documentText: documentText)
        }

        guard let evidence = evidenceLine(for: observation, documentText: documentText) else {
            return observation
        }

        var repaired = observation
        repaired.sourceText = evidence
        return repairValueAndUnit(in: repaired, evidence: evidence, documentText: documentText)
    }

    private static func repairValueAndUnit(
        in observation: AppleFoundationObservation,
        evidence: String,
        documentText: String
    ) -> AppleFoundationObservation {
        var repaired = observation
        repaired.appleHealthCategory = AppleFoundationObservationCategoryResolver.category(for: repaired.name)
            ?? laboratoryCategory(for: evidence, in: documentText)
            ?? repaired.appleHealthCategory
        if let semanticMatch = (try? DigitBearingTermRegistry.loadBundled())?
            .semanticObservation(in: evidence, matchingModelName: repaired.name) {
            repaired.name = semanticMatch.token
            repaired.appleHealthCategory = semanticMatch.entry.category ?? repaired.appleHealthCategory
        }
        let evidenceValue = quantitativeValue(for: repaired, in: evidence)
        let evidenceUnit = unitValue(named: repaired.name, in: evidence)

        if let evidenceUnit,
           repaired.unit.map({ normalizeUnit($0) != normalizeUnit(evidenceUnit) }) != false {
            repaired.unit = evidenceUnit
        }

        if let currentValue = AppleFoundationExtractionPostprocessor.nonEmpty(repaired.value),
           shouldReplaceValue(currentValue, with: evidenceValue, unit: repaired.unit) {
            repaired.value = evidenceValue
        } else if AppleFoundationExtractionPostprocessor.nonEmpty(repaired.value) == nil,
                  let evidenceValue {
            repaired.value = evidenceValue
        }
        return repaired
    }

    private static func laboratoryCategory(for evidence: String, in documentText: String) -> String? {
        guard let evidenceRange = documentText.range(of: evidence),
              let sectionStart = documentText.range(of: "Laboratory Results", options: .caseInsensitive),
              evidenceRange.lowerBound > sectionStart.upperBound else {
            return nil
        }

        if let sectionEnd = documentText.range(
            of: "Lifestyle Snapshot",
            options: .caseInsensitive,
            range: sectionStart.upperBound..<documentText.endIndex
        ), evidenceRange.lowerBound >= sectionEnd.lowerBound {
            return nil
        }

        return "lab"
    }

    private static func shouldReplaceValue(_ currentValue: String, with evidenceValue: String?, unit: String?) -> Bool {
        guard let evidenceValue else {
            return false
        }

        if !valueLooksQuantitative(currentValue) {
            return true
        }

        if AppleFoundationExtractionPostprocessor.nonEmpty(unit) == nil {
            return true
        }

        return currentValue != evidenceValue
            && AppleFoundationExtractionPostprocessor.normalizedContains(currentValue, evidenceValue)
            && unit.map { unitIsTraceable($0, in: currentValue) } == true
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

    static func containsObservationEvidence(_ line: String) -> Bool {
        line.range(
            of: #"TOKEN_[A-Z]{4}|[-+]?\d+(?:[.,]\d+)?"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    static func sourceTextSupportsObservationName(_ name: String, sourceText: String) -> Bool {
        sourceText
            .components(separatedBy: .newlines)
            .contains { lineContainsObservationName(name, line: $0) }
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
        guard AppleFoundationExtractionPostprocessor.normalizedContains(line, value)
            || (!valueLooksQuantitative(value) && quantitativeValue(named: observationName, in: line) != nil) else {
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

    private static func quantitativeValue(for observation: AppleFoundationObservation, in line: String) -> String? {
        quantitativeValue(named: observation.name, in: line)
    }

    private static func quantitativeValue(named observationName: String, in line: String) -> String? {
        let searchText = lineTail(afterAnyAliasFor: observationName, in: line) ?? line
        let patterns: [String]

        if AppleFoundationExtractionPostprocessor.normalizeText(observationName) == "blood pressure" {
            patterns = [
                #"TOKEN_[A-Z]{4}\s*/\s*TOKEN_[A-Z]{4}"#,
                #"[-+]?\d+(?:[.,]\d+)?\s*/\s*[-+]?\d+(?:[.,]\d+)?"#
            ]
        } else {
            patterns = [
                #"TOKEN_[A-Z]{4}"#,
                #"[-+]?\d+(?:[.,]\d+)?"#
            ]
        }

        for pattern in patterns {
            if let range = searchText.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
                return String(searchText[range]).replacingOccurrences(of: " ", with: "")
            }
        }

        return nil
    }

    static func valueLooksQuantitative(_ value: String) -> Bool {
        value.range(
            of: #"TOKEN_[A-Z]{4}|[-+]?\d+(?:[.,]\d+)?"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    static func isMeasurementName(_ name: String) -> Bool {
        let normalized = AppleFoundationExtractionPostprocessor.normalizeText(name)
        return ![
            "clinician", "doctor", "provider", "patient", "patient name", "sex", "clinic",
            "organization", "page", "report id", "report date", "date of birth", "status"
        ].contains(normalized)
    }

    private static func lineTail(afterAnyAliasFor observationName: String, in line: String) -> String? {
        for alias in observationAliases(for: observationName) {
            if let range = line.range(of: alias, options: [.caseInsensitive, .diacriticInsensitive]) {
                return String(line[range.upperBound...])
            }
        }

        return nil
    }

    private static func lineContainsObservationName(_ name: String, line: String) -> Bool {
        let normalizedLine = normalizeUnit(line)
        let normalizedName = AppleFoundationExtractionPostprocessor.normalizeText(name)

        if normalizedName == "blood glucose",
           normalizedLine.contains("fastingglucose"),
           !normalizedLine.contains("bloodglucose") {
            return false
        }

        for alias in observationAliases(for: name) where normalizedLine.contains(normalizeUnit(alias)) {
            return true
        }

        return false
    }

    fileprivate static func observationAliases(for name: String) -> [String] {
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
            return ["heart rate", "hr"]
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

    private static func unitValue(named observationName: String, in line: String) -> String? {
        let searchText = lineTail(afterAnyAliasFor: observationName, in: line) ?? line
        let patterns: [String]

        switch AppleFoundationExtractionPostprocessor.normalizeText(observationName) {
        case "height", "waist circumference":
            patterns = [#"\b(?:cm|centimeters?|m|meters?|in|inches|ft|feet)\b"#]
        case "weight", "body mass":
            patterns = [#"\b(?:kg|kilograms?|lb|lbs|pounds?|st|stone)\b"#]
        case "bmi":
            patterns = [#"kg\s*/\s*m(?:2|²|\^2)"#, #"\bcount\b"#]
        case "body fat percentage", "oxygen saturation":
            patterns = [#"%|\bpercent\b"#]
        case "heart rate", "resting heart rate", "resting pulse":
            patterns = [#"\b(?:bpm|beats/min|count/min|/min)\b"#]
        case "hrv":
            patterns = [#"\b(?:ms|milliseconds?)\b"#]
        case "blood pressure":
            patterns = [#"\bmmHg\b"#]
        case "respiratory rate":
            patterns = [#"\b(?:breaths/min|count/min|/min)\b"#]
        case "step count", "steps":
            patterns = [#"\b(?:steps|count)\b"#]
        case "fasting glucose", "blood glucose":
            patterns = [#"\b(?:mg/dL|mmol/L)\b"#]
        case "dietary energy", "calories":
            patterns = [#"\b(?:kcal|calories|calorie|cal|kJ)\b"#]
        case "water":
            patterns = [#"\b(?:mL|L|liters?|milliliters?)\b"#]
        default:
            patterns = []
        }

        for pattern in patterns {
            if let range = searchText.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
                return String(searchText[range])
            }
        }

        return genericUnitValue(after: quantitativeValue(named: observationName, in: line), in: searchText)
    }

    private static func genericUnitValue(after value: String?, in searchText: String) -> String? {
        guard let value,
              let valueRange = searchText.range(of: value, options: [.caseInsensitive, .diacriticInsensitive]) else {
            return nil
        }

        let tail = searchText[valueRange.upperBound...].trimmingCharacters(in: .whitespaces)
        guard let candidate = tail.split(whereSeparator: { $0.isWhitespace }).first else {
            return nil
        }

        let unit = candidate.trimmingCharacters(in: CharacterSet(charactersIn: ",;:()[]"))
        guard unit.range(of: #"^(?:TOKEN_[A-Z]{4}|%|[A-Za-zµμ]+(?:/[A-Za-z0-9µμ.^]+)*)$"#, options: [.regularExpression, .caseInsensitive]) != nil else {
            return nil
        }

        return unit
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
enum AppleFoundationObservationEvidenceExtractor {
    private static let maxLines = 40
    private static let maxCharacters = 6_000
    private static let maxLinesPerBlock = 1

    static func evidenceBlocks(for documentText: String) -> [String] {
        let lines = documentText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && AppleFoundationSourceEvidenceResolver.containsObservationEvidence($0) }

        guard !lines.isEmpty else {
            return []
        }

        var selectedLines: [String] = []
        var characterCount = 0

        for line in lines.prefix(maxLines) {
            let numbered = "\(selectedLines.count + 1). \(line)"
            if characterCount + numbered.count > maxCharacters {
                break
            }

            selectedLines.append(numbered)
            characterCount += numbered.count
        }

        return stride(from: 0, to: selectedLines.count, by: maxLinesPerBlock).map { start in
            let end = min(start + maxLinesPerBlock, selectedLines.count)
            return selectedLines[start..<end].joined(separator: "\n")
        }
    }

    static func hasEvidence(in documentText: String) -> Bool {
        !evidenceBlocks(for: documentText).isEmpty
    }
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
enum AppleFoundationObservationCategoryResolver {
    static func category(for observationName: String) -> String? {
        switch AppleFoundationExtractionPostprocessor.normalizeText(observationName) {
        case "height", "weight", "body mass", "bmi", "body fat percentage", "waist circumference":
            return "bodyMeasurement"
        case "heart rate", "resting heart rate", "resting pulse", "hrv", "blood pressure",
             "respiratory rate", "oxygen saturation", "temperature":
            return "vital"
        case "step count", "steps":
            return "activity"
        case "dietary energy", "calories", "water":
            return "nutrition"
        case "fasting glucose", "blood glucose":
            return "lab"
        default:
            return nil
        }
    }
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
enum AppleFoundationPatientEvidenceResolver {
    static func repair(_ patient: AppleFoundationPatient, documentText: String) -> AppleFoundationPatient {
        var repaired = patient
        if let name = labeledValue(named: "patient name", in: documentText, stopBefore: ["report id"]) {
            repaired.name = name
        }
        if let dateOfBirth = labeledValue(
            named: "date of birth",
            in: documentText,
            stopBefore: ["report date", "sex", "patient name"]
        ) {
            repaired.dateOfBirth = dateOfBirth
        }
        if let sex = labeledValue(named: "sex", in: documentText, stopBefore: ["report date", "clinician"]) {
            repaired.sex = sex
        }

        return repaired
    }

    private static func labeledValue(
        named label: String,
        in documentText: String,
        stopBefore stopLabels: [String] = []
    ) -> String? {
        for line in documentText.components(separatedBy: .newlines) {
            guard let value = labeledValue(named: label, inLine: line, stopBefore: stopLabels) else {
                continue
            }

            return value
        }

        return nil
    }

    private static func labeledValue(
        named label: String,
        inLine line: String,
        stopBefore stopLabels: [String]
    ) -> String? {
        guard let labelRange = line.range(of: label, options: [.caseInsensitive, .diacriticInsensitive]) else {
            return nil
        }

        var value = String(line[labelRange.upperBound...])
        for stopLabel in stopLabels {
            if let stopRange = value.range(of: stopLabel, options: [.caseInsensitive, .diacriticInsensitive]) {
                value = String(value[..<stopRange.lowerBound])
            }
        }

        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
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
@Generable
struct AppleFoundationMetadataExtraction: Sendable {
    var sourceSummary: AppleFoundationSourceSummary
    var patient: AppleFoundationPatient
    var clinician: AppleFoundationClinician
    var organization: AppleFoundationOrganization
    var encounter: AppleFoundationEncounter
    @Guide(.maximumCount(30))
    var medications: [String]
    @Guide(.maximumCount(30))
    var conditions: [String]
    @Guide(.maximumCount(30))
    var allergies: [String]
    @Guide(.maximumCount(30))
    var immunizations: [String]
    @Guide(.maximumCount(30))
    var procedures: [String]
    @Guide(.maximumCount(30))
    var appointments: [String]
    @Guide(.maximumCount(20))
    var warnings: [String]
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
private extension AppleFoundationMetadataExtraction {
    var healthExtraction: AppleFoundationHealthExtraction {
        AppleFoundationHealthExtraction(
            sourceSummary: sourceSummary,
            patient: patient,
            clinician: clinician,
            organization: organization,
            encounter: encounter,
            observations: [],
            medications: medications,
            conditions: conditions,
            allergies: allergies,
            immunizations: immunizations,
            procedures: procedures,
            appointments: appointments,
            warnings: warnings
        )
    }
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
@Generable
struct AppleFoundationHealthExtraction: Sendable {
    var sourceSummary: AppleFoundationSourceSummary
    var patient: AppleFoundationPatient
    var clinician: AppleFoundationClinician
    var organization: AppleFoundationOrganization
    var encounter: AppleFoundationEncounter
    @Guide(.maximumCount(30))
    var observations: [AppleFoundationObservation]
    @Guide(.maximumCount(30))
    var medications: [String]
    @Guide(.maximumCount(30))
    var conditions: [String]
    @Guide(.maximumCount(30))
    var allergies: [String]
    @Guide(.maximumCount(30))
    var immunizations: [String]
    @Guide(.maximumCount(30))
    var procedures: [String]
    @Guide(.maximumCount(30))
    var appointments: [String]
    @Guide(.maximumCount(20))
    var warnings: [String]
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
@Generable
struct AppleFoundationObservationBackfill: Sendable {
    @Guide(.maximumCount(4))
    var observations: [AppleFoundationObservation]
    @Guide(.maximumCount(10))
    var warnings: [String]
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
@Generable
struct AppleFoundationSourceSummary: Sendable {
    var fileName: String?
    var documentType: String?
    var inferredPrimaryDate: String?
    var primaryDateBasis: String
    var dateRangeFound: Bool?
    var truncated: Bool
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
@Generable
struct AppleFoundationPatientIdentifier: Sendable {
    var type: String
    var value: String
    var sourceText: String?
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
@Generable
struct AppleFoundationPatient: Sendable {
    var name: String?
    var age: String?
    var dateOfBirth: String?
    var sex: String?
    @Guide(.maximumCount(12))
    var identifiers: [AppleFoundationPatientIdentifier]
    var sourceText: String?
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
@Generable
struct AppleFoundationClinician: Sendable {
    var name: String?
    var role: String?
    var specialty: String?
    var identifier: String?
    var sourceText: String?
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
@Generable
struct AppleFoundationOrganization: Sendable {
    var name: String?
    var address: String?
    var phone: String?
    var sourceText: String?
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
@Generable
struct AppleFoundationEncounter: Sendable {
    var date: String?
    var type: String?
    var reason: String?
    var sourceText: String?
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
@Generable
struct AppleFoundationObservation: Sendable {
    var appleHealthCategory: String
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
