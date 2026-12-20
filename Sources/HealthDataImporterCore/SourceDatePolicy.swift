import Foundation

struct ObservationDateEvidence: Encodable, Equatable, Sendable {
    let date: String
    let originalText: String
    let sourceOffset: Int
    let sourceLength: Int
    let basis: String

    var jsonValue: JSONValue {
        .object([
            "date": .string(date), "originalText": .string(originalText),
            "sourceOffset": .number(Double(sourceOffset)), "sourceLength": .number(Double(sourceLength)),
            "basis": .string(basis)
        ])
    }
}

struct SourceDateResolver {
    private struct Entry {
        let priority: Int
        let evidence: ObservationDateEvidence?
    }
    private struct Line {
        let offset: Int
        let length: Int
        let isMeasurement: Bool
        let entries: [Entry]
        let headerPriority: Int?
        var resetsDateScope = false
    }
    private let lines: [Line]

    init(source: String) throws {
        let measurementLines = Set(try ObservationCandidateExtractor.extract(from: source).map(\.sourceText))
        let tableLines = StructuredTableText.analyze(source).tableLineIndices
        var offset = 0
        lines = source.components(separatedBy: "\n").enumerated().map { lineIndex, text in
            defer { offset += text.utf16.count + 1 }
            let isMeasurement = measurementLines.contains(text.trimmingCharacters(in: .whitespacesAndNewlines))
            // Structured tables have no supported date column. Dates in comments
            // or reference cells must not override the surrounding report date.
            if tableLines.contains(lineIndex) {
                return Line(offset: offset, length: text.utf16.count + 1, isMeasurement: isMeasurement,
                            entries: [], headerPriority: nil,
                            resetsDateScope: !isMeasurement && !DocumentDateInferrer.dateMatches(in: text).isEmpty)
            }
            let value = text as NSString
            var previousEnd = 0
            let entries = DocumentDateInferrer.dateMatches(in: text).compactMap { match -> Entry? in
                let prefix = value.substring(with: NSRange(location: previousEnd, length: match.offset - previousEnd))
                previousEnd = match.offset + match.length
                if prefix.range(of: #"(?i)\b(?:date of birth|birth date|dob|born)\b"#, options: .regularExpression) != nil {
                    return nil
                }
                let label = DocumentDateInferrer.dateLabel(in: prefix)
                let bareHeading = ["", "measurements", "results", "history", "laboratory results", "and", "to", "-"]
                    .contains(prefix.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
                guard isMeasurement || label != nil || bareHeading else { return nil }
                return Entry(priority: label?.priority ?? 1, evidence: match.date.map {
                    ObservationDateEvidence(
                        date: $0, originalText: match.text, sourceOffset: offset + match.offset,
                        sourceLength: match.length, basis: label?.basis ?? "observationDate"
                    )
                })
            }
            return Line(
                offset: offset, length: text.utf16.count + 1, isMeasurement: isMeasurement,
                entries: entries, headerPriority: DocumentDateInferrer.dateLabel(in: text)?.priority
            )
        }
    }

    func date(at sourceOffset: Int) -> ObservationDateEvidence? {
        var active: ObservationDateEvidence?
        var priority = Int.max
        var hasMeasurements = false
        for line in lines {
            if line.resetsDateScope {
                active = nil
                priority = Int.max
                hasMeasurements = false
            }
            if sourceOffset >= line.offset && sourceOffset < line.offset + line.length {
                if !line.entries.isEmpty || line.headerPriority != nil { return Self.choose(line.entries) }
                return active
            }
            if !line.isMeasurement, !line.entries.isEmpty || line.headerPriority != nil {
                let nextPriority = line.entries.map(\.priority).min() ?? line.headerPriority ?? Int.max
                if hasMeasurements || nextPriority <= priority {
                    active = Self.choose(line.entries)
                    priority = nextPriority
                    hasMeasurements = false
                }
            } else if line.isMeasurement {
                hasMeasurements = true
            }
        }
        return nil
    }

    private static func choose(_ entries: [Entry]) -> ObservationDateEvidence? {
        guard let priority = entries.map(\.priority).min() else { return nil }
        let preferred = entries.filter { $0.priority == priority }
        return preferred.count == 1 ? preferred[0].evidence : nil
    }
}

enum SourceDatePolicy {
    static func apply(to response: ParsedHealthKitResponse, source: String) throws -> ParsedHealthKitResponse {
        guard !response.sourceDatesApplied else { return response }
        var root = response.root
        guard case .array(let observations) = root["observations"] else {
            var result = response
            result.sourceDatesApplied = true
            return result
        }
        let verifier = try SourceEvidenceVerifier(catalog: HealthKitMetricCatalog.load())
        let dates = try SourceDateResolver(source: source)
        var usedOccurrences = Set<String>()
        var verifiedDates = Set<String>()
        root["observations"] = .array(observations.map { observation in
            guard case .object(var fields) = observation else { return observation }
            let candidates = verifier.evidenceCandidates(fields.mapValues(\.foundationValue), in: source)
                .filter { !usedOccurrences.contains($0.occurrenceID) }
            let selected = candidates.first
            fields["date"] = .null
            fields["time"] = .null
            fields.removeValue(forKey: "sourceEvidence")
            guard var evidence = selected else {
                fields["sourceDateStatus"] = .string("unverifiedOrDuplicateSource")
                return .object(fields)
            }
            usedOccurrences.insert(evidence.occurrenceID)
            evidence.dateEvidence = dates.date(at: evidence.sourceOffset)
            if let date = evidence.dateEvidence {
                evidence.timeEvidence = SourceTimeResolver.time(in: source, at: evidence.sourceOffset, date: date)
                fields["time"] = evidence.timeEvidence.map { .string($0.originalText) } ?? .null
            }
            fields["value"] = .string(evidence.originalValue)
            fields["unit"] = evidence.originalUnit.map(JSONValue.string) ?? .null
            fields["sourceEvidence"] = evidence.jsonValue
            if let date = evidence.dateEvidence {
                fields["date"] = .string(date.date)
                fields["sourceDateStatus"] = .string("verified")
                verifiedDates.insert(date.date)
            } else {
                fields["sourceDateStatus"] = .string("missingOrAmbiguous")
            }
            return .object(fields)
        })
        if case .object(var summary) = root["sourceSummary"] {
            summary["dateRangeFound"] = .bool(verifiedDates.count > 1)
            root["sourceSummary"] = .object(summary)
        }
        var result = ParsedHealthKitResponse(root: root)
        result.sourceDatesApplied = true
        return result
    }
}

extension ObservationSourceEvidence {
    var jsonValue: JSONValue {
        .object([
            "occurrenceID": .string(occurrenceID), "sourceOffset": .number(Double(sourceOffset)),
            "sourceLength": .number(Double(sourceLength)), "originalValue": .string(originalValue),
            "originalUnit": originalUnit.map(JSONValue.string) ?? .null,
            "dateEvidence": dateEvidence?.jsonValue ?? .null,
            "timeEvidence": timeEvidence?.jsonValue ?? .null
        ])
    }
}
