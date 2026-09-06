import Foundation

public enum MeasurementDatePresentation {
    public static func description(
        for source: String?,
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> String {
        let unavailable = "Measurement date unavailable"
        guard let source = source?.trimmingCharacters(in: .whitespacesAndNewlines), !source.isEmpty else {
            return unavailable
        }
        let utc = TimeZone(secondsFromGMT: 0)!
        let output = DateFormatter()
        output.locale = locale
        output.calendar = Calendar(identifier: .gregorian)
        output.dateStyle = .medium

        // Date-only evidence is a calendar day, not midnight in a different time zone.
        for format in ["yyyy-MM-dd", "dd MMM yyyy", "d MMM yyyy", "dd MMMM yyyy", "d MMMM yyyy"] {
            let parser = DateFormatter()
            parser.locale = Locale(identifier: "en_US_POSIX")
            parser.calendar = Calendar(identifier: .gregorian)
            parser.timeZone = utc
            parser.dateFormat = format
            parser.isLenient = false
            if let date = parser.date(from: source), parser.string(from: date) == source {
                output.timeZone = utc
                output.timeStyle = .none
                return output.string(from: date)
            }
        }

        // Only offset-qualified instants can be safely converted to the user's time zone.
        guard source.range(of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})$"#, options: .regularExpression) != nil else {
            return unavailable
        }
        let calendarParser = DateFormatter()
        calendarParser.locale = Locale(identifier: "en_US_POSIX")
        calendarParser.calendar = Calendar(identifier: .gregorian)
        calendarParser.timeZone = utc
        calendarParser.dateFormat = "yyyy-MM-dd"
        calendarParser.isLenient = false
        let calendarDay = String(source.prefix(10))
        guard let day = calendarParser.date(from: calendarDay), calendarParser.string(from: day) == calendarDay else {
            return unavailable
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = source.contains(".") ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
        guard let date = iso.date(from: source) else { return unavailable }
        output.timeZone = timeZone
        output.timeStyle = .short
        return output.string(from: date)
    }
}
