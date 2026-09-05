import Foundation

enum ExtractionResponsePostprocessor {
    static func normalizeMetadata(_ root: inout [String: Any], documentText: String) {
        let normalizedSource = normalizedEvidence(documentText)
        let placeholderPattern = try! NSRegularExpression(pattern: #"TOKEN_[A-Z][A-Z0-9_]*"#)
        var removedUnsupportedMetadata = false
        for (field, key, labels, followingLabels) in [
            ("clinician", "name", "clinician|provider|physician|doctor", "clinic|organization|status|patient|report date"),
            ("organization", "name", "clinic|organization", "status|patient|clinician|provider|report date"),
            ("patient", "name", "patient name", "report id|date of birth|sex|clinician"),
            ("patient", "dateOfBirth", "date of birth", "report date|sex|patient name"),
            ("patient", "sex", "sex", "report date|clinician")
        ] {
            let pattern = #"(?<![\p{L}])(?:"# + fieldLabelPattern(labels) + #")[ \t]*:?[ \t]+(.+?)(?=[ \t]+(?:"#
                + "(?i:" + followingLabels + ")" + #")[ \t]*:?[ \t]+|$)"#
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let candidates = documentText.components(separatedBy: .newlines).compactMap { line -> (String, String)? in
                let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                      let range = Range(match.range(at: 1), in: text) else { return nil }
                return (String(text[range]), text)
            }
            guard Set(candidates.map { $0.0 }).count == 1, let candidate = candidates.first else { continue }
            // A unique labelled source field is authoritative, including when a model
            // copied the field label inside a name token or omitted the field entirely.
            var metadata = root[field] as? [String: Any] ?? [:]
            metadata[key] = candidate.0
            if field != "patient" { metadata["sourceText"] = candidate.1 }
            root[field] = metadata
        }
        for field in ["patient", "clinician", "organization", "encounter"] {
            guard var metadata = root[field] as? [String: Any] else { continue }
            for (key, value) in metadata {
                guard let text = value as? String else { continue }
                let normalized = normalizedEvidence(text)
                if !normalized.isEmpty && !normalizedSource.contains(normalized) {
                    metadata[key] = NSNull()
                    removedUnsupportedMetadata = true
                }
            }
            if field == "patient", let identifiers = metadata["identifiers"] as? [[String: Any]] {
                let verified = identifiers.filter { identifier in
                    guard let type = identifier["type"] as? String, !type.isEmpty,
                          let value = identifier["value"] as? String, !value.isEmpty else { return false }
                    return normalizedSource.contains(normalizedEvidence(type))
                        && normalizedSource.contains(normalizedEvidence(value))
                }
                metadata["identifiers"] = verified
                removedUnsupportedMetadata = removedUnsupportedMetadata || verified.count != identifiers.count
            }
            root[field] = metadata
        }
        for key in ["medications", "conditions", "allergies", "immunizations", "procedures", "appointments", "warnings"] {
            guard let values = root[key] as? [String] else { continue }
            let retained = values.filter { value in
                return placeholderPattern.matches(in: value, range: NSRange(value.startIndex..., in: value)).allSatisfy { match in
                    guard let range = Range(match.range, in: value) else { return false }
                    return documentText.contains(String(value[range]))
                }
            }
            removedUnsupportedMetadata = removedUnsupportedMetadata || retained.count != values.count
            root[key] = retained
        }
        if removedUnsupportedMetadata {
            var warnings = root["warnings"] as? [String] ?? []
            warnings.append("Model metadata unsupported by the source was removed.")
            root["warnings"] = Array(Set(warnings)).sorted()
        }
    }

    private static func normalizedEvidence(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func fieldLabelPattern(_ labels: String) -> String {
        labels.split(separator: "|").flatMap { label in
            [label.prefix(1).uppercased() + label.dropFirst(), label.uppercased(), String(label) + ":"]
        }.joined(separator: "|")
    }

    static func sanitize(_ content: String, document: ImportedDocument) throws -> String {
        let cleaned = JSONResultFormatter.cleanedJSONCandidate(content)
        let repaired = JSONRepair.repairCommonModelJSONIssues(cleaned)
        guard let data = repaired.data(using: .utf8),
              var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return content
        }

        try normalize(&root, document: document)

        guard JSONSerialization.isValidJSONObject(root),
              let sanitizedData = try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys]),
              let sanitized = String(data: sanitizedData, encoding: .utf8) else {
            return content
        }

        return sanitized
    }

    static func normalize(_ root: inout [String: Any], document: ImportedDocument) throws {
        if var summary = root["sourceSummary"] as? [String: Any] {
            summary["fileName"] = document.fileName
            summary["documentType"] = document.documentType
            summary["truncated"] = document.wasTruncated
            root["sourceSummary"] = summary
        }
        if let warnings = root["warnings"] as? [String] {
            var seen = Set<String>()
            root["warnings"] = warnings.filter {
                !($0.hasPrefix("Apple Foundation generated ") && $0.contains("source-traceable values"))
                    && seen.insert($0).inserted
            }
        }
        let catalog = try HealthKitMetricCatalog.load()
        let sourceCandidates = try ObservationCandidateExtractor.extract(from: document.text)
        if let classifications = root["observationClassifications"] as? [[String: Any]] {
            let reconciled = ObservationReconciler.reconcile(
                candidates: sourceCandidates,
                classifications: classifications.compactMap { fields in
                    guard let id = fields["candidateID"] as? String,
                          let name = fields["name"] as? String,
                          let category = fields["appleHealthCategory"] as? String else { return nil }
                    return ObservationClassification(candidateID: id, name: name, appleHealthCategory: category)
                }
            )
            root.removeValue(forKey: "observationClassifications")
            root["observations"] = reconciled.observations.map(\.jsonObject)
        }
        var observations = (root["observations"] as? [[String: Any]] ?? []).filter(hasConcreteValue)
        restoreSemanticTokenNames(in: &observations, documentText: document.text)
        separateUnitsFromValues(in: &observations)
        applyCatalogMappings(in: &observations, catalog: catalog)
        for index in observations.indices where observations[index]["unit"] == nil || observations[index]["unit"] is NSNull {
            guard let name = observations[index]["name"] as? String,
                  let value = observations[index]["value"] as? String,
                  let quote = observations[index]["sourceText"] as? String,
                  document.text.contains(quote) else { continue }
            let matching = sourceCandidates.filter { candidate in
                let sameMetric = candidate.deterministicName == name
                    || (catalog.mapping(for: candidate.deterministicName)?.healthKitIdentifier != nil
                        && catalog.mapping(for: candidate.deterministicName)?.healthKitIdentifier
                            == catalog.mapping(for: name)?.healthKitIdentifier)
                let sameValue = candidate.value == value
                    || candidate.unit.map { candidate.value + " " + $0 == value } == true
                return sameMetric && sameValue && candidate.sourceText == quote
            }
            let units = Set(matching.compactMap(\.unit))
            if units.count == 1, let unit = units.first, let match = matching.first {
                observations[index]["unit"] = unit
                observations[index]["value"] = match.value
            }
        }
        root["observations"] = observations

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

}
