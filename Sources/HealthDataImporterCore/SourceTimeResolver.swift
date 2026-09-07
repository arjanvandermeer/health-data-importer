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
        let rows = [measurementLine, text.lineRange(for: NSRange(location: date.sourceOffset, length: 0))]
        let pattern = #"(?<![\d:+-])(?:[01]\d|2[0-3]):[0-5]\d(?::[0-5]\d)?(?:Z|[+-](?:0\d|1[0-4]):[0-5]\d)?(?![\d:Z+-])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        for row in rows {
            let matches = regex.matches(in: source, range: row)
            if matches.count > 1 { return nil }
            if let match = matches.first {
                return .init(originalText: text.substring(with: match.range), sourceOffset: match.range.location,
                             sourceLength: match.range.length)
            }
        }
        return nil
    }
}
