import Foundation

/// Evidence is an occurrence in the original document, never a provider-supplied identifier.
struct ObservationSourceEvidence: Encodable, Equatable, Sendable {
    let sourceOffset: Int
    let sourceLength: Int
    let originalValue: String
    let originalUnit: String?

    let occurrenceID: String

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
        guard let name = observation["name"] as? String,
              let value = observation["value"] as? String,
              let quote = observation["sourceText"] as? String,
              !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              value.range(of: #"^[-+]?\d+(?:[.,]\d+)?(?:\s*/\s*\d+(?:[.,]\d+)?)?$"#,
                          options: .regularExpression) != nil else {
            return nil
        }
        let unit = observation["unit"] as? String
        let quotePattern = whitespacePattern(quote)
        guard let quoteRegex = try? NSRegularExpression(pattern: quotePattern) else { return nil }
        let sourceRange = NSRange(source.startIndex..., in: source)
        let quotes = quoteRegex.matches(in: source, range: sourceRange)
        guard !quotes.isEmpty else { return nil }

        // Bind the metric, value and unit as a single measurement. Finding each somewhere
        // in a large quote would allow values from another row or a reference range.
        let names = catalog.aliases(for: name)
        let label = names.map { whitespacePattern($0) }.joined(separator: "|")
        let valuePattern = whitespacePattern(value)
        let unitPattern = unit.map { "[ \\t]*(" + whitespacePattern($0) + ")" } ?? ""
        let pattern = "(?<![\\p{L}\\p{N}_])(?:" + label + ")"
            + #"[ \t]*(?:(?:was|is|measured|at|of)[ \t]+)*[:=]?[ \t]*("#
            + valuePattern + ")" + unitPattern + #"(?![\p{L}\p{N}_.,/])"#
        guard let measurement = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else {
            return nil
        }
        let nsSource = source as NSString
        for quoteMatch in quotes {
            guard let match = measurement.firstMatch(in: source, range: quoteMatch.range) else { continue }
            return ObservationSourceEvidence(
                sourceOffset: match.range.location,
                sourceLength: match.range.length,
                originalValue: nsSource.substring(with: match.range(at: 1)),
                originalUnit: unit == nil ? nil : nsSource.substring(with: match.range(at: 2))
            )
        }
        return nil
    }

    func validate(_ output: ValidationOutput, source: String) -> ValidationOutput {
        guard case .object(let root) = output.extraction,
              case .array(let extracted) = root["observations"] else { return output }
        let observations = output.validation.observations.map { result in
            guard extracted.indices.contains(result.index),
                  case .object(let fields) = extracted[result.index],
                  let evidence = verify(fields.mapValues(\.foundationValue), in: source) else {
                return ObservationValidation(
                    index: result.index, name: result.name, value: result.value, unit: result.unit,
                    date: result.date, appleHealthCategory: result.appleHealthCategory,
                    decision: .reject, appleHealthKey: nil, canonicalValue: nil, canonicalUnit: nil,
                    reasons: ["The measurement value, unit and name could not be verified together in the cited source text."]
                )
            }
            var verified = result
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
}
