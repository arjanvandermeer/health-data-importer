import Foundation
import HealthDataImporterAppSupport
import Testing

@Test func measurementCalendarDatesNeverShiftOrInventTime() {
    for zone in ["America/Los_Angeles", "Pacific/Kiritimati"] {
        for source in ["2024-02-29", "29 Feb 2024", "29 February 2024"] {
            #expect(MeasurementDatePresentation.description(for: source, locale: Locale(identifier: "en_GB"), timeZone: TimeZone(identifier: zone)!) == "29 Feb 2024")
            #expect(MeasurementDatePresentation.description(for: source, locale: Locale(identifier: "en_US"), timeZone: TimeZone(identifier: zone)!) == "Feb 29, 2024")
        }
    }
    #expect(MeasurementDatePresentation.description(for: "1 Jul 2026", locale: Locale(identifier: "en_GB")) == "1 Jul 2026")
    #expect(MeasurementDatePresentation.description(for: "1 July 2026", locale: Locale(identifier: "en_GB")) == "1 Jul 2026")
}

@Test(arguments: [nil, "", "  ", "June 2025", "06/07/2025", "2025-02-29", "2025-13-01", "2026-07-05T08:30", "2026-07-05T99:00:00Z", "2025-02-29T08:30:00Z", "not a date"] as [String?])
func ambiguousOrInvalidMeasurementDatesRemainUnavailable(_ source: String?) {
    #expect(MeasurementDatePresentation.description(for: source) == "Measurement date unavailable")
}

@Test func explicitMeasurementInstantsUseUserLocaleAndTimeZone() {
    let london = TimeZone(identifier: "Europe/London")!
    let la = TimeZone(identifier: "America/Los_Angeles")!
    let uk = Locale(identifier: "en_GB")
    let first = MeasurementDatePresentation.description(for: "2026-07-05T00:30:00Z", locale: uk, timeZone: la)
    #expect(first.contains("4 Jul 2026"))
    #expect(first.contains("17:30"))
    let second = MeasurementDatePresentation.description(for: "2026-07-05T00:30:00.123Z", locale: uk, timeZone: london)
    #expect(second.contains("5 Jul 2026"))
    #expect(second.contains("01:30"))
    #expect(second != MeasurementDatePresentation.description(for: "2026-07-05T02:30:00+00:00", locale: uk, timeZone: london))
}
