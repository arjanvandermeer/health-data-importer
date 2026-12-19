import Foundation

struct ObservationTimeEvidence: Encodable, Equatable, Sendable {
    let originalText: String
    let sourceOffset: Int
    let sourceLength: Int

    var jsonValue: JSONValue {
        .object(["originalText": .string(originalText), "sourceOffset": .number(Double(sourceOffset)),
                 "sourceLength": .number(Double(sourceLength))])
    }
}

enum SourceTimeResolver {
    static func time(in source: String, at offset: Int, date: ObservationDateEvidence) -> ObservationTimeEvidence? {
        let text = source as NSString
        guard offset >= 0, offset < text.length, date.sourceOffset >= 0, date.sourceOffset < text.length else { return nil }
        let measurementLine = text.lineRange(for: NSRange(location: offset, length: 0))
        // A row's time takes precedence. Otherwise only the associated date heading can supply it.
        let headingLine = text.lineRange(for: NSRange(location: date.sourceOffset, length: 0))
        let isStructuredRow = StructuredTableText.analyze(source).measurements.contains {
            offset >= $0.sourceOffset && offset < $0.sourceOffset + $0.sourceLength
        }
        // No structured time column is supported. Clocks in reference/comment
        // cells cannot supply the measurement time; only its date heading can.
        let rows = isStructuredRow ? [headingLine] : [measurementLine, headingLine]
        let pattern = #"(?<![\d:+-])(?:[01]\d|2[0-3]):[0-5]\d(?::[0-5]\d)?(?:Z|[+-](?:0\d|1[0-4]):[0-5]\d)?(?![\p{L}\d:.+-])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        guard let clockLike = try? NSRegularExpression(pattern: #"(?<![\d:+-])\d{1,2}:\d{2}"#) else { return nil }
        for row in rows {
            let matches = regex.matches(in: source, range: row)
            let clocks = clockLike.numberOfMatches(in: source, range: row)
            if clocks > 1 || (clocks == 1 && matches.count != 1) { return nil }
            if let match = matches.first {
                let suffix = text.substring(with: NSRange(location: NSMaxRange(match.range), length: NSMaxRange(row) - NSMaxRange(match.range)))
                // Never treat the clock portion of an unsupported 12-hour time as a 24-hour time.
                guard suffix.range(of: #"^[ \t]*(?i:[ap]\.?m\.?|utc|gmt|cet|cest|pst|pdt|est|edt|bst)(?!\p{L})"#, options: .regularExpression) == nil else { return nil }
                return .init(originalText: text.substring(with: match.range), sourceOffset: match.range.location,
                             sourceLength: match.range.length)
            }
        }
        return nil
    }
}
