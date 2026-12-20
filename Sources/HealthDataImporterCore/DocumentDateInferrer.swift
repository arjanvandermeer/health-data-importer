import Foundation

struct InferredDocumentDate: Equatable {
    let date: String
    let basis: String
}

struct SourceDateMatch: Sendable {
    let text: String
    let date: String?
    let offset: Int
    let length: Int
}

enum DocumentDateInferrer {
    static func leadingDateLength(in text: String) -> Int? {
        if let date = dateMatches(in: text).first, date.offset == 0,
           (text as NSString).substring(from: date.length).first?.isWhitespace == true {
            return date.length
        }
        // Recognize masked calendar structure without restoring or changing tokens.
        let month = "(?:" + monthNumbers.keys.sorted().map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|") + #")\.?"#
        let token = #"TOKEN_[A-Z]{4}"#
        let pattern = "^(?:" + token + #"[ \t]+"# + month + #"[ \t]+"# + token
            + "|" + month + #"[ \t]+"# + token + #",?[ \t]+"# + token + #")(?=[ \t])"#
        let regex = try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))?.range.length
    }

    static func dateMatches(in text: String) -> [SourceDateMatch] {
        let regex = try! NSRegularExpression(pattern: datePattern)
        let value = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: value.length)).map { match in
            let raw = value.substring(with: match.range)
            return SourceDateMatch(text: raw, date: normalizeDate(raw), offset: match.range.location, length: match.range.length)
        }
    }

    static func dateLabel(in text: String) -> (basis: String, priority: Int)? {
        for (index, candidate) in candidates.enumerated() {
            let pattern = #"(?i)\b(?:"# + candidate.pattern + #")\b[^\n\r]{0,40}$"#
            if text.range(of: pattern, options: .regularExpression) != nil {
                return (candidate.basis, index)
            }
        }
        return nil
    }
    private static let monthNumbers: [String: Int] = [
        "jan": 1, "january": 1,
        "feb": 2, "february": 2,
        "mar": 3, "march": 3,
        "apr": 4, "april": 4,
        "may": 5,
        "jun": 6, "june": 6,
        "jul": 7, "july": 7,
        "aug": 8, "august": 8,
        "sep": 9, "sept": 9, "september": 9,
        "oct": 10, "october": 10,
        "nov": 11, "november": 11,
        "dec": 12, "december": 12
    ]

    static func inferPrimaryDate(from text: String) -> InferredDocumentDate? {
        for candidate in candidates {
            if let date = firstDate(after: candidate.pattern, in: text) {
                return InferredDocumentDate(date: date, basis: candidate.basis)
            }
        }

        return nil
    }

    private static func firstDate(after labelPattern: String, in text: String) -> String? {
        let pattern = #"(?im)\b(?:"# + labelPattern + #")\b[^\n\r]{0,40}?("# + datePattern + #")"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return nil
        }

        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        guard let match = regex.firstMatch(in: text, range: range), match.numberOfRanges > 1 else {
            return nil
        }

        for index in stride(from: match.numberOfRanges - 1, through: 1, by: -1) {
            let captureRange = match.range(at: index)
            guard captureRange.location != NSNotFound else {
                continue
            }

            return normalizeDate(nsText.substring(with: captureRange))
        }

        return nil
    }

    private static func normalizeDate(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if let iso = normalizeISODate(trimmed) {
            return iso
        }

        if let named = normalizeNamedMonthDate(trimmed) {
            return named
        }

        return normalizeNumericDate(trimmed)
    }

    private static func normalizeISODate(_ value: String) -> String? {
        let pattern = #"^(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})$"#
        guard let components = captureGroups(pattern: pattern, in: value),
              let year = Int(components[0]),
              let month = Int(components[1]),
              let day = Int(components[2])
        else {
            return nil
        }

        return isoDate(year: year, month: month, day: day)
    }

    private static func normalizeNamedMonthDate(_ value: String) -> String? {
        let dayMonthYear = #"(?i)^(\d{1,2})(?:st|nd|rd|th)?\s+([A-Za-z]{3,9})\.?,?\s+(\d{4})$"#
        if let components = captureGroups(pattern: dayMonthYear, in: value),
           let day = Int(components[0]),
           let month = monthNumbers[components[1].lowercased()],
           let year = Int(components[2]) {
            return isoDate(year: year, month: month, day: day)
        }

        let monthDayYear = #"(?i)^([A-Za-z]{3,9})\.?\s+(\d{1,2})(?:st|nd|rd|th)?,?\s+(\d{4})$"#
        if let components = captureGroups(pattern: monthDayYear, in: value),
           let month = monthNumbers[components[0].lowercased()],
           let day = Int(components[1]),
           let year = Int(components[2]) {
            return isoDate(year: year, month: month, day: day)
        }

        return nil
    }

    private static func normalizeNumericDate(_ value: String) -> String? {
        let pattern = #"^(\d{1,2})[-/.](\d{1,2})[-/.](\d{4})$"#
        guard let components = captureGroups(pattern: pattern, in: value),
              let first = Int(components[0]),
              let second = Int(components[1]),
              let year = Int(components[2])
        else {
            return nil
        }

        if first > 12 {
            return isoDate(year: year, month: second, day: first)
        }

        if second > 12 {
            return isoDate(year: year, month: first, day: second)
        }

        return nil
    }

    private static func captureGroups(pattern: String, in value: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return nil
        }

        let nsValue = value as NSString
        let range = NSRange(location: 0, length: nsValue.length)
        guard let match = regex.firstMatch(in: value, range: range), match.numberOfRanges > 1 else {
            return nil
        }

        return (1..<match.numberOfRanges).compactMap { index in
            let captureRange = match.range(at: index)
            guard captureRange.location != NSNotFound else {
                return nil
            }

            return nsValue.substring(with: captureRange)
        }
    }

    private static func isoDate(year: Int, month: Int, day: Int) -> String? {
        guard (1...12).contains(month), (1...31).contains(day), (1900...2100).contains(year) else {
            return nil
        }

        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = TimeZone(secondsFromGMT: 0)
        components.year = year
        components.month = month
        components.day = day

        guard let date = components.date,
              components.calendar?.component(.year, from: date) == year,
              components.calendar?.component(.month, from: date) == month,
              components.calendar?.component(.day, from: date) == day
        else {
            return nil
        }

        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    private static let datePattern = #"(?:\d{4}[-/.]\d{1,2}[-/.]\d{1,2}|\d{1,2}(?:st|nd|rd|th)?\s+[A-Za-z]{3,9}\.?,?\s+\d{4}|[A-Za-z]{3,9}\.?\s+\d{1,2}(?:st|nd|rd|th)?,?\s+\d{4}|\d{1,2}[-/.]\d{1,2}[-/.]\d{4})"#

    private static let candidates: [(basis: String, pattern: String)] = [
        ("specimenDate", #"specimen\s+date|sample\s+date|collection\s+date|collected"#),
        ("measurementDate", #"measurement\s+date|measured\s+on|reading\s+date|observation\s+date"#),
        ("reportDate", #"report\s+date|reported\s+on|issued\s+on|date\s+of\s+report"#),
        ("encounterDate", #"encounter\s+date|consultation\s+date"#),
        ("visitDate", #"visit\s+date|appointment\s+date"#),
        ("documentDate", #"document\s+date|created\s+on|generated\s+on|date(?!\s+of\s+birth)"#)
    ]
}
