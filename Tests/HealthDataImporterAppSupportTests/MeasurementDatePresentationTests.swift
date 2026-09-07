import Foundation
@testable import HealthDataImporterAppSupport
import Testing

@Test func verifiedSeparateTimesReachPresentationStorageAndHealthKit() throws {
    let utc = TimeZone(secondsFromGMT: 0)!
    for time in ["08:30", "08:30:00", "08:30Z", "08:30:00Z", "10:30+02:00"] {
        let instant = try #require(MeasurementDatePresentation.sampleDate(for: "2026-07-05", time: time, timeZone: utc))
        #expect(ISO8601DateFormatter().string(from: instant) == "2026-07-05T08:30:00Z")
        #expect(MeasurementDatePresentation.description(for: "2026-07-05", time: time, locale: Locale(identifier: "en_GB"), timeZone: utc).contains("08:30"))
    }
    for time in ["", "25:00", "08:99", "nonsense"] {
        #expect(MeasurementDatePresentation.sampleDate(for: "2026-07-05", time: time) == nil)
        #expect(MeasurementDatePresentation.description(for: "2026-07-05", time: time) == "Measurement date unavailable")
    }
    let base = try ImportResultPresentation(processedImport: makeValidatedImport()).readyObservations[0]
    func timed(_ time: String) -> ImportObservationPresentation {
        .init(index: base.index, name: base.name, value: base.value, unit: base.unit, date: base.date,
              category: base.category, appleHealthKey: base.appleHealthKey, canonicalValue: "178",
              canonicalUnit: "cm", sourceText: base.sourceText, decision: base.decision,
              reasons: base.reasons, sourceOccurrenceID: base.sourceOccurrenceID, time: time)
    }
    let first = timed("08:30Z"), second = timed("09:30Z")
    let decoded = try JSONDecoder().decode([ImportObservationPresentation].self, from: JSONEncoder().encode([first, second]))
    #expect(decoded == [first, second])
    let requests = try HealthKitImportPlanner().makeRequests(for: .init(documentDate: nil, observations: decoded, sourceDocumentReference: String(repeating: "a", count: 64)))
    #expect(requests[1].date.timeIntervalSince(requests[0].date) == 3600)
    #expect(requests[0].externalUUID != requests[1].externalUUID)
    #expect(try ReanalysisPolicy.key(for: first) != ReanalysisPolicy.key(for: second))
    #expect(try ReanalysisPolicy.key(for: first) == ReanalysisPolicy.key(for: timed("10:30+02:00")))
    let legacy = ImportObservationPresentation(index: first.index, name: first.name, value: first.value, unit: first.unit,
        date: first.date, category: first.category, appleHealthKey: first.appleHealthKey, canonicalValue: first.canonicalValue,
        canonicalUnit: first.canonicalUnit, sourceText: first.sourceText, decision: first.decision, reasons: first.reasons)
    var review = try ImportResultPresentation(processedImport: makeValidatedImport())
    review.observations = [first]
    #expect(try ReanalysisPolicy.savedIndices(in: review, keys: [ReanalysisPolicy.key(for: legacy)]) == [first.index])
    #expect(try ReanalysisPolicy.savedIndices(in: review, keys: [ReanalysisPolicy.key(for: second)]).isEmpty)
    #expect(MeasurementDatePresentation.sampleDate(for: "2025-02-29", time: nil) == nil)
    #expect(MeasurementDatePresentation.sampleDate(for: "2026-07-05T08:30:00Z", time: nil) != nil)
    let pressure = ImportObservationPresentation(index: 3, name: "Blood pressure", value: "122 / 78", unit: "mmHg",
        date: "2026-07-05", category: "vital", appleHealthKey: "HKCorrelationTypeIdentifier.bloodPressure", canonicalValue: nil,
        canonicalUnit: "mmHg", sourceText: "Blood pressure 122 / 78 mmHg at 08:30Z", decision: .accepted, reasons: [], time: "08:30Z")
    #expect(!(try ReanalysisPolicy.key(for: pressure)).isEmpty)
    let pressureRequest = try HealthKitImportPlanner().makeRequests(for: .init(documentDate: nil, observations: [pressure], sourceDocumentReference: String(repeating: "a", count: 64)))
    #expect(pressureRequest.first?.date == requests.first?.date)
}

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
