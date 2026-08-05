import Foundation

#if canImport(FoundationModels)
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
        let catalog = try? HealthKitMetricCatalog.load()
        repaired.appleHealthCategory = catalog?.category(for: repaired.name)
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

        return (try? HealthKitMetricCatalog.load())?
            .sourceContainsEquivalentUnit(unit, in: sourceText) == true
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
        (try? HealthKitMetricCatalog.load())?.aliases(for: name) ?? [name]
    }

    private static func unitValue(named observationName: String, in line: String) -> String? {
        let searchText = lineTail(afterAnyAliasFor: observationName, in: line) ?? line
        if let catalogUnit = (try? HealthKitMetricCatalog.load())?
            .unitValue(for: observationName, in: searchText) {
            return catalogUnit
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
#endif
