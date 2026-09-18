import Foundation

public enum MeasurementDatePresentation {
    public static func description(
        for source: String?,
        time: String? = nil,
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> String {
        let unavailable = "Measurement date unavailable"
        guard let source = source?.trimmingCharacters(in: .whitespacesAndNewlines), !source.isEmpty else {
            return unavailable
        }
        let utc = TimeZone(secondsFromGMT: 0)!
        if let time {
            guard let date = sampleDate(for: source, time: time, timeZone: timeZone) else { return unavailable }
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.timeZone = timeZone
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            return formatter.string(from: date)
        }
        let output = DateFormatter()
        output.locale = locale
        output.calendar = Calendar(identifier: .gregorian)
        output.dateStyle = .medium

        // Date-only evidence is a calendar day, not midnight in a different time zone.
        for format in ["yyyy-MM-dd", "dd MMM yyyy", "d MMM yyyy", "dd MMMM yyyy", "d MMMM yyyy", "yyyy/MM/dd"] {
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

    static func sampleDate(for source: String, time: String?, timeZone: TimeZone = .current) -> Date? {
        let parser = DateFormatter()
        parser.calendar = Calendar(identifier: .gregorian)
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = timeZone
        parser.isLenient = false
        for format in ["yyyy-MM-dd", "dd MMM yyyy", "d MMM yyyy", "dd MMMM yyyy", "d MMMM yyyy", "yyyy/MM/dd"] {
            parser.dateFormat = format
            guard let day = parser.date(from: source), parser.string(from: day) == source else { continue }
            guard let time else {
                // HealthKit requires an instant even for date-only evidence. Keep the existing noon convention.
                var calendar = parser.calendar!
                calendar.timeZone = timeZone
                return calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day)
            }
            guard time.range(of: #"^(?:[01]\d|2[0-3]):[0-5]\d(?::[0-5]\d)?(?:Z|[+-](?:0\d|1[0-4]):[0-5]\d)?$"#, options: .regularExpression) != nil else { return nil }
            parser.dateFormat = "yyyy-MM-dd"
            let dayText = parser.string(from: day)
            let hasOffset = time.hasSuffix("Z") || time.contains("+") || time.contains("-")
            let clock = String(time.prefix(8))
            let hasSeconds = clock.count >= 8 && clock[clock.index(clock.startIndex, offsetBy: 5)] == ":"
            if hasOffset {
                let normalized = hasSeconds ? time : String(time.prefix(5)) + ":00" + time.dropFirst(5)
                return ISO8601DateFormatter().date(from: dayText + "T" + normalized)
            }
            parser.dateFormat = "yyyy-MM-dd HH:mm" + (hasSeconds ? ":ss" : "")
            let text = dayText + " " + time
            guard let instant = parser.date(from: text), parser.string(from: instant) == text else { return nil }
            return instant
        }
        guard time == nil, description(for: source) != "Measurement date unavailable" else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = source.contains(".") ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
        return iso.date(from: source)
    }
}
