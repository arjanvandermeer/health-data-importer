import Foundation

/// Evidence is an occurrence in the original document, never a provider-supplied identifier.
struct ObservationSourceEvidence: Encodable, Equatable, Sendable {
    let sourceOffset: Int
    let sourceLength: Int
    let originalValue: String
    let originalUnit: String?

    let occurrenceID: String
    var dateEvidence: ObservationDateEvidence? = nil
    var timeEvidence: ObservationTimeEvidence? = nil

    init(sourceOffset: Int, sourceLength: Int, originalValue: String, originalUnit: String?) {
        self.sourceOffset = sourceOffset
        self.sourceLength = sourceLength
        self.originalValue = originalValue
        self.originalUnit = originalUnit
        occurrenceID = "source:\(sourceOffset):\(sourceLength)"
    }
}

struct SourceEvidenceVerifier {
    let catalog: HealthKitMetricCatalog

    func verify(_ observation: [String: Any], in source: String) -> ObservationSourceEvidence? {
        evidenceCandidates(observation, in: source).first
    }

    func evidenceCandidates(_ observation: [String: Any], in source: String) -> [ObservationSourceEvidence] {
        guard let name = observation["name"] as? String,
              let value = observation["value"] as? String,
              let quote = observation["sourceText"] as? String,
              !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }
        let unit = observation["unit"] as? String
        let quotePattern = whitespacePattern(quote)
        guard let quoteRegex = try? NSRegularExpression(pattern: quotePattern) else { return [] }
        let sourceRange = NSRange(source.startIndex..., in: source)
        let quotes = quoteRegex.matches(in: source, range: sourceRange)
        guard !quotes.isEmpty else { return [] }

        // Bind the metric, value and unit as a single measurement. Finding each somewhere
        // in a large quote would allow values from another row or a reference range.
        let names = catalog.aliases(for: name)
        let tables = StructuredTableText.analyze(source)
        var results = tables.measurements.compactMap { measurement -> ObservationSourceEvidence? in
            let rowText = measurement.sourceText.trimmingCharacters(in: .whitespaces)
            let contentRange = (measurement.sourceText as NSString).range(of: rowText)
            let rowRange = NSRange(
                location: measurement.sourceOffset + contentRange.location, length: contentRange.length
            )
            guard quotes.contains(where: { NSIntersectionRange($0.range, rowRange) == rowRange }),
                  names.contains(where: { sameField($0, measurement.label) }),
                  sameValue(value, measurement.value),
                  sameUnit(unit, measurement.unit) else { return nil }
            return ObservationSourceEvidence(
                sourceOffset: measurement.sourceOffset, sourceLength: measurement.sourceLength,
                originalValue: measurement.value, originalUnit: measurement.unit
            )
        }
        guard value.range(of: #"^[-+]?\d+(?:[.,]\d+)?(?:\s*/\s*\d+(?:[.,]\d+)?)?$"#,
                          options: .regularExpression) != nil else { return results }
        let tableRanges = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .enumerated().compactMap { index, line -> NSRange? in
                tables.tableLineIndices.contains(index) ? NSRange(line.startIndex..<line.endIndex, in: source) : nil
            }
        let label = names.map { whitespacePattern($0) }.joined(separator: "|")
        let valuePattern = value.components(separatedBy: "/")
            .map { whitespacePattern($0.trimmingCharacters(in: .whitespaces)) }
            .joined(separator: #"\s*/\s*"#)
        let unitPattern = unit.map { "[ \\t]*(" + whitespacePattern($0) + ")" } ?? ""
        let pattern = "(?<![\\p{L}\\p{N}_])(?:" + label + ")"
            + #"[ \t]*(?:(?:was|is|measured|at|of)[ \t]+)*[:=]?[ \t]*("#
            + valuePattern + ")" + unitPattern + #"(?![\p{L}\p{N}_.,/])"#
        guard let measurement = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else {
            return results
        }
        var layouts = [(regex: measurement, valueGroup: 1, unitGroup: 2)]
        if let unit, unit.hasPrefix("("), unit.hasSuffix(")") {
            let prefixPattern = "(?<![\\p{L}\\p{N}_])(?:" + label + ")"
                + "[ \\t]*(" + whitespacePattern(unit) + ")"
                + #"[ \t]*[:=]?[ \t]*("# + valuePattern + #")(?![\p{L}\p{N}_.,/])"#
            if let prefix = try? NSRegularExpression(pattern: prefixPattern, options: .caseInsensitive) {
                layouts.append((regex: prefix, valueGroup: 2, unitGroup: 1))
            }
        }
        let nsSource = source as NSString
        var seen = Set(results.map(\.occurrenceID))
        for quoteMatch in quotes {
            for layout in layouts {
                for match in layout.regex.matches(in: source, range: quoteMatch.range) {
                    guard !tableRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) else { continue }
                    let evidence = ObservationSourceEvidence(
                        sourceOffset: match.range.location,
                        sourceLength: match.range.length,
                        originalValue: nsSource.substring(with: match.range(at: layout.valueGroup)),
                        originalUnit: unit == nil ? nil : nsSource.substring(with: match.range(at: layout.unitGroup))
                    )
                    if seen.insert(evidence.occurrenceID).inserted { results.append(evidence) }
                }
            }
        }
        return results.sorted { $0.sourceOffset < $1.sourceOffset }
    }

    func validate(_ output: ValidationOutput, source: String) throws -> ValidationOutput {
        guard case .object(let root) = output.extraction,
              case .array(let extracted) = root["observations"] else { return output }
        let dates = try SourceDateResolver(source: source)
        let observations = output.validation.observations.map { result in
            guard extracted.indices.contains(result.index),
                  case .object(let fields) = extracted[result.index] else { return result }
            let suppliedEvidence = fields["sourceEvidence"]?.foundationValue as? [String: Any]
            let occurrenceID = suppliedEvidence?["occurrenceID"] as? String
            let candidates = evidenceCandidates(fields.mapValues(\.foundationValue), in: source)
            guard var evidence = candidates.first(where: { occurrenceID == nil || $0.occurrenceID == occurrenceID }) else {
                return ObservationValidation(
                    index: result.index, name: result.name, value: result.value, unit: result.unit,
                    date: result.date, appleHealthCategory: result.appleHealthCategory,
                    decision: .reject, appleHealthKey: nil, canonicalValue: nil, canonicalUnit: nil,
                    reasons: ["The measurement value, unit and name could not be verified together in the cited source text."]
                )
            }
            evidence.dateEvidence = dates.date(at: evidence.sourceOffset)
            guard let date = evidence.dateEvidence, date.date == result.date else {
                return ObservationValidation(
                    index: result.index, name: result.name, value: result.value, unit: result.unit,
                    date: result.date, appleHealthCategory: result.appleHealthCategory,
                    decision: .reject, appleHealthKey: nil, canonicalValue: nil, canonicalUnit: nil,
                    reasons: ["The measurement date is missing, ambiguous, or not supported by its source context."]
                )
            }
            var verified = result
            evidence.timeEvidence = SourceTimeResolver.time(in: source, at: evidence.sourceOffset, date: date)
            verified.time = evidence.timeEvidence?.originalText
            verified.sourceEvidence = evidence
            return verified
        }
        return ValidationOutput(
            extraction: output.extraction,
            identityValidation: output.identityValidation,
            validation: HealthKitValidationReportBuilder().build(
                totalObservationCount: extracted.count, observations: observations
            )
        )
    }

    private func whitespacePattern(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace)
            .map { NSRegularExpression.escapedPattern(for: String($0)) }
            .joined(separator: #"\s+"#)
    }

    private func sameField(_ lhs: String, _ rhs: String) -> Bool {
        lhs.split(whereSeparator: \.isWhitespace).joined(separator: " ").compare(
            rhs.split(whereSeparator: \.isWhitespace).joined(separator: " "), options: .caseInsensitive
        ) == .orderedSame
    }

    private func sameValue(_ lhs: String, _ rhs: String) -> Bool {
        func compact(_ value: String) -> String {
            value.components(separatedBy: "/").map {
                $0.trimmingCharacters(in: .whitespaces)
            }.joined(separator: "/")
        }
        return compact(lhs) == compact(rhs)
    }

    private func sameUnit(_ lhs: String?, _ rhs: String?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): return true
        case let (.some(lhs), .some(rhs)):
            return lhs.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                == rhs.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        default: return false
        }
    }
}
