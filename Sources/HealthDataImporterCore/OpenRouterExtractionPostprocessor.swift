import Foundation

enum OpenRouterExtractionPostprocessor {
    static func sanitize(_ content: String, document: ImportedDocument) throws -> String {
        let catalog = try HealthKitMetricCatalog.load()
        let cleaned = JSONResultFormatter.cleanedJSONCandidate(content)
        let repaired = JSONRepair.repairCommonModelJSONIssues(cleaned)
        guard let data = repaired.data(using: .utf8),
              var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return content
        }

        var observations = (root["observations"] as? [[String: Any]] ?? []).filter(hasConcreteValue)
        restoreSemanticTokenNames(in: &observations, documentText: document.text)
        separateUnitsFromValues(in: &observations)
        restoreAdjacentUnitEvidence(in: &observations, documentText: document.text)
        applyCatalogMappings(in: &observations, catalog: catalog)
        if let bmiEvidence = bmiObservation(in: document.text, catalog: catalog) {
            if let index = observations.firstIndex(where: isBMIObservation) {
                observations[index]["value"] = bmiEvidence["value"]
                observations[index]["unit"] = bmiEvidence["unit"]
                observations[index]["sourceText"] = bmiEvidence["sourceText"]
                observations[index]["appleHealthCategory"] = bmiEvidence["appleHealthCategory"]
            } else {
                observations.append(bmiEvidence)
            }
        }
        root["observations"] = observations

        guard JSONSerialization.isValidJSONObject(root),
              let sanitizedData = try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys]),
              let sanitized = String(data: sanitizedData, encoding: .utf8) else {
            return content
        }

        return sanitized
    }

    private static func restoreSemanticTokenNames(
        in observations: inout [[String: Any]],
        documentText: String
    ) {
        guard let registry = try? DigitBearingTermRegistry.loadBundled() else {
            return
        }

        for index in observations.indices {
            guard let name = observations[index]["name"] as? String else {
                continue
            }
            let sourceText = observations[index]["sourceText"] as? String ?? ""
            guard let semanticMatch = registry.semanticObservation(in: sourceText, matchingModelName: name)
                ?? registry.semanticObservation(
                    in: documentText,
                    matchingModelName: name,
                    allowSoleEvidenceFallback: false
                ) else {
                continue
            }

            observations[index]["name"] = semanticMatch.token
            if let category = semanticMatch.entry.category {
                observations[index]["appleHealthCategory"] = category
            }
        }
    }

    private static func separateUnitsFromValues(in observations: inout [[String: Any]]) {
        for index in observations.indices {
            guard let value = observations[index]["value"] as? String,
                  let unit = observations[index]["unit"] as? String else {
                continue
            }

            let trimmedValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedUnit = unit.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedUnit.isEmpty,
                  let unitRange = trimmedValue.range(
                    of: trimmedUnit,
                    options: [.caseInsensitive, .anchored, .backwards]
                  ) else {
                continue
            }

            let numericValue = trimmedValue[..<unitRange.lowerBound]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !numericValue.isEmpty else {
                continue
            }

            observations[index]["value"] = numericValue
        }
    }

    private static func restoreAdjacentUnitEvidence(
        in observations: inout [[String: Any]],
        documentText: String
    ) {
        let source = documentText as NSString
        let fullRange = NSRange(location: 0, length: source.length)
        for index in observations.indices {
            guard let quote = observations[index]["sourceText"] as? String,
                  let value = observations[index]["value"] as? String,
                  let unit = observations[index]["unit"] as? String,
                  !quote.isEmpty, !value.isEmpty, !unit.isEmpty,
                  quote.hasSuffix(value), !quote.contains(unit),
                  !quote.contains("\n"), !unit.contains("\n") else { continue }
            let escapedQuote = NSRegularExpression.escapedPattern(for: quote)
            let escapedUnit = NSRegularExpression.escapedPattern(for: unit)
            guard let quotePattern = try? NSRegularExpression(pattern: escapedQuote),
                  quotePattern.numberOfMatches(in: documentText, range: fullRange) == 1,
                  let pattern = try? NSRegularExpression(
                    pattern: escapedQuote + "[ \\t]*" + escapedUnit + #"(?=$|[\s,;<>\)\]])"#
                  ),
                  let match = pattern.firstMatch(in: documentText, range: fullRange) else { continue }
            // Extend only into an immediately adjacent, exact unit. Never infer or replace a value.
            observations[index]["sourceText"] = source.substring(with: match.range)
        }
    }

    private static func applyCatalogMappings(
        in observations: inout [[String: Any]],
        catalog: HealthKitMetricCatalog
    ) {
        for index in observations.indices {
            guard let name = observations[index]["name"] as? String else {
                continue
            }

            if let mapping = catalog.mapping(for: name) {
                observations[index]["appleHealthCategory"] = mapping.appleHealthCategory
            } else if let mapping = catalog.mappingForCompositeAliases(for: name) {
                observations[index]["name"] = mapping.promptNames[0]
                observations[index]["appleHealthCategory"] = mapping.appleHealthCategory
            }
        }
    }

    private static func hasConcreteValue(_ observation: [String: Any]) -> Bool {
        guard let value = observation["value"] as? String else {
            return false
        }

        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func isBMIObservation(_ observation: [String: Any]) -> Bool {
        guard let name = observation["name"] as? String else {
            return false
        }

        return normalize(name) == "bmi" || normalize(name) == "body mass index"
    }

    private static func bmiObservation(
        in documentText: String,
        catalog: HealthKitMetricCatalog
    ) -> [String: Any]? {
        guard let mapping = catalog.mapping(for: "BMI") else {
            return nil
        }

        for line in documentText.components(separatedBy: .newlines) {
            guard line.range(of: "BMI", options: [.caseInsensitive, .diacriticInsensitive]) != nil,
                  let match = line.range(
                    of: #"(?i)\bBMI\s+(TOKEN_[A-Z]{4})\s+(TOKEN_[A-Z]{4}|kg\s*/\s*m(?:2|²|\^2)|count)"#,
                    options: .regularExpression
                  ) else {
                continue
            }

            let fields = String(line[match])
                .split(whereSeparator: \.isWhitespace)
                .map(String.init)
            guard fields.count >= 3 else {
                continue
            }

            return [
                "appleHealthCategory": mapping.appleHealthCategory,
                "name": "BMI",
                "value": fields[1],
                "unit": fields[2],
                "referenceRange": NSNull(),
                "status": NSNull(),
                "date": NSNull(),
                "time": NSNull(),
                "endDateOrTime": NSNull(),
                "sourceText": line.trimmingCharacters(in: .whitespacesAndNewlines)
            ]
        }

        return nil
    }

    private static func normalize(_ value: String) -> String {
        value.lowercased()
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
