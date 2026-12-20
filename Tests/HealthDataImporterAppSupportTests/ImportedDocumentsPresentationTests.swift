import Foundation
import HealthDataImporterCore
import Testing
@testable import HealthDataImporterAppSupport

@Test func importedDocumentsSortUsesStableUUIDTieBreakersInBothDirections() {
    let date = Date(timeIntervalSince1970: 1_000)
    let first = makeStoredFile(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, uploadedAt: date)
    let second = makeStoredFile(id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!, uploadedAt: date)
    let later = makeStoredFile(id: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!, uploadedAt: date.addingTimeInterval(1))

    #expect(ImportedDocumentsPresentation.sorted([first, later, second], by: .newestFirst).map(\.id) == [later.id, second.id, first.id])
    #expect(ImportedDocumentsPresentation.sorted([later, second, first], by: .oldestFirst).map(\.id) == [first.id, second.id, later.id])
}

@Test func importedDocumentsSortOptionsExposeStablePickerValues() {
    #expect(ImportedDocumentsSortOrder.newestFirst.id == .newestFirst)
    #expect(ImportedDocumentsSortOrder.newestFirst.label == "Newest first")
    #expect(ImportedDocumentsSortOrder.oldestFirst.id == .oldestFirst)
    #expect(ImportedDocumentsSortOrder.oldestFirst.label == "Oldest first")
}

@Test func importedDateIncludesNativeTimeAndPreservesLocalDayAndTimestampSorting() {
    let timestamp = Date(timeIntervalSince1970: 1_704_069_000) // 1 Jan 2024, 00:30 UTC.
    let first = makeStoredFile(id: UUID(), uploadedAt: timestamp)
    let later = makeStoredFile(id: UUID(), uploadedAt: timestamp.addingTimeInterval(60))
    let utc = TimeZone(secondsFromGMT: 0)!
    for (locale, zone) in [
        ("en_GB", utc),
        ("en_US", utc),
        ("en_GB", TimeZone(secondsFromGMT: -3_600)!)
    ] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: locale)
        formatter.timeZone = zone
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        #expect(ImportedDocumentsPresentation.displayImportedDate(
            for: first, locale: Locale(identifier: locale), timeZone: zone
        ) == formatter.string(from: timestamp))
        #expect(ImportedDocumentsPresentation.displayImportedDate(
            for: later, locale: Locale(identifier: locale), timeZone: zone
        ) == formatter.string(from: later.uploadedAt))
        #expect(ImportedDocumentsPresentation.displayImportedDate(
            for: first, locale: Locale(identifier: locale), timeZone: zone
        ) != ImportedDocumentsPresentation.displayImportedDate(
            for: later, locale: Locale(identifier: locale), timeZone: zone
        ))
    }
    #expect(first.uploadedAt == timestamp)
    #expect(later.uploadedAt.timeIntervalSince(first.uploadedAt) == 60)
    #expect(ImportedDocumentsPresentation.sorted([first, later], by: .newestFirst).map(\.id) == [later.id, first.id])
    #expect(ImportedDocumentsPresentation.sorted([later, first], by: .oldestFirst).map(\.id) == [first.id, later.id])
}

@Test func importProvenancePersistsSelectedConfigurationWithoutCredentials() throws {
    for provider in [LLMProvider.openRouter, .appleFoundation, .appleVision] {
        for tokenized in [true, false] {
            let configuration = LLMConfiguration(provider: provider, apiKey: "secret-key",
                proxyAuthToken: "secret-proxy", model: "vendor/model-version", apiKeySource: "private-path",
                tokenizeModelData: tokenized)
            let provenance = ImportProvenance(configuration: configuration)
            #expect(provenance.onDevice == (provider != .openRouter))
            #expect(provenance.model == (provider == .openRouter ? "vendor/model-version" : nil))
            let encoded = try JSONEncoder().encode(provenance)
            let object = try JSONSerialization.jsonObject(with: encoded)
            let output = try JSONSerialization.data(withJSONObject: ["importProvenance": object])
            let file = StoredImportedFile(id: UUID(), fileName: "report.pdf", documentDate: nil,
                uploadedAt: Date(), storedFileName: "stored", processedOutput: String(decoding: output, as: UTF8.self))
            let roundTrip = try JSONDecoder().decode(StoredImportedFile.self, from: JSONEncoder().encode(file))
            #expect(roundTrip.importProvenance == provenance)
            #expect(ImportedDocumentsPresentation.importModel(for: roundTrip) ==
                (provider == .appleVision ? "Apple Vision" : provider == .appleFoundation ? "Apple Foundation Models" : "vendor/model-version"))
            #expect(ImportedDocumentsPresentation.importProcessing(for: roundTrip) ==
                "\(provider != .openRouter ? "On-device" : "Hosted") · \(tokenized ? "Tokenized" : "Not tokenized")")
            let serialized = String(decoding: output, as: UTF8.self)
            for secret in ["secret-key", "secret-proxy", "private-path", "endpoint"] {
                #expect(!serialized.contains(secret))
            }
        }
    }
}

@Test func legacyAndUnknownImportProvenanceNeverGuessesFromCurrentSettings() {
    for output in [nil, "{}", "invalid", "{\"importProvenance\":null}",
        "{\"importProvenance\":{\"version\":2,\"provider\":\"openrouter\",\"model\":\"future\",\"onDevice\":false,\"tokenized\":true}}"] as [String?] {
        let file = StoredImportedFile(id: UUID(), fileName: "report.pdf", documentDate: nil,
            uploadedAt: Date(), storedFileName: "stored", processedOutput: output)
        #expect(file.importProvenance == nil)
        #expect(ImportedDocumentsPresentation.importModel(for: file) == "Analysis details not recorded")
        #expect(ImportedDocumentsPresentation.importProcessing(for: file) == nil)
    }
}

@Test func measurementDisplayHonorsNativeCalendarWithoutChangingSourceDay() {
    let locale = Locale(identifier: "th_TH@calendar=buddhist")
    let zone = TimeZone(secondsFromGMT: 0)!
    let formatter = DateFormatter()
    formatter.locale = locale
    formatter.timeZone = zone
    formatter.dateStyle = .medium
    formatter.timeStyle = .none
    let date = Date(timeIntervalSince1970: 1_704_067_200)
    #expect(MeasurementDatePresentation.description(for: "2024-01-01", locale: locale,
        timeZone: TimeZone(secondsFromGMT: -43_200)!) == formatter.string(from: date))
    #expect(MeasurementDatePresentation.description(for: "2024-01-01", locale: locale).contains("2567"))
}

@Test func importedDocumentPresentationLabelsLocaleDatesAndMissingValues() {
    let locale = Locale(identifier: "en_GB")
    let zone = TimeZone(secondsFromGMT: 0)!
    let file = StoredImportedFile(
        id: UUID(),
        fileName: "  report.pdf  ",
        documentDate: "2026-07-05",
        uploadedAt: Date(timeIntervalSince1970: 1_783_273_500),
        storedFileName: "stored"
    )
    let missing = StoredImportedFile(
        id: UUID(),
        fileName: "   ",
        documentDate: nil,
        uploadedAt: file.uploadedAt,
        storedFileName: "missing"
    )

    #expect(ImportedDocumentsPresentation.displayFileName(for: file) == "report.pdf")
    #expect(ImportedDocumentsPresentation.displayDocumentDate(for: file, locale: locale, timeZone: zone) == "5 Jul 2026")
    #expect(ImportedDocumentsPresentation.displayImportedDate(for: file, locale: locale, timeZone: zone).contains("2026"))
    #expect(ImportedDocumentsPresentation.displayFileName(for: missing) == "Health document")
    #expect(ImportedDocumentsPresentation.displayDocumentDate(for: missing, locale: locale, timeZone: zone) == "Not available")
}

@Test func importedDocumentPresentationParsesTextualDatesAndRejectsMalformedDates() {
    let locale = Locale(identifier: "en_GB")
    let zone = TimeZone(secondsFromGMT: 0)!
    let textual = makeStoredFile(id: UUID(), uploadedAt: Date(timeIntervalSince1970: 1_000), documentDate: "5 July 2026")
    let malformed = makeStoredFile(id: UUID(), uploadedAt: Date(timeIntervalSince1970: 1_000), documentDate: "not a date")

    #expect(ImportedDocumentsPresentation.displayDocumentDate(for: textual, locale: locale, timeZone: zone) == "5 Jul 2026")
    #expect(ImportedDocumentsPresentation.displayDocumentDate(for: malformed, locale: locale, timeZone: zone) == "Not available")
}

private func makeStoredFile(
    id: UUID,
    uploadedAt: Date,
    documentDate: String? = "2026-07-05"
) -> StoredImportedFile {
    StoredImportedFile(
        id: id,
        fileName: "report.pdf",
        documentDate: documentDate,
        uploadedAt: uploadedAt,
        storedFileName: id.uuidString
    )
}

@Test func missingDocumentDateUsesOnlyVerifiedMeasurementDates() throws {
    func observation(_ date: String, evidence: String? = nil) -> [String: Any] {
        var value: [String: Any] = ["date": date]
        if let evidence { value["sourceEvidence"] = ["dateEvidence": ["date": evidence]] }
        return value
    }
    let early = observation("2024-12-31", evidence: "2024-12-31")
    let late = observation("2025-01-02", evidence: "2025-01-02")
    func file(_ observations: [[String: Any]], documentDate: String? = nil) throws -> StoredImportedFile {
        let data = try JSONSerialization.data(withJSONObject: ["validation": ["observations": observations]])
        return StoredImportedFile(id: UUID(), fileName: "report.pdf", documentDate: documentDate,
                                  uploadedAt: Date(), storedFileName: "stored", processedOutput: String(decoding: data, as: UTF8.self))
    }
    let locale = Locale(identifier: "en_GB")
    let zone = TimeZone(secondsFromGMT: -3_600)!
    func label(_ file: StoredImportedFile) -> String {
        ImportedDocumentsPresentation.displayDocumentDate(for: file, locale: locale, timeZone: zone)
    }
    #expect(try label(file([late, early, late])) == "31 Dec 2024 - 2 Jan 2025")
    #expect(try label(file([early, early])) == "31 Dec 2024")
    #expect(try label(file([late, early], documentDate: "2025-01-05")) == "5 Jan 2025")
    #expect(try label(file([early], documentDate: "not a date")) == "31 Dec 2024")
    let invalid = [
        observation("1985-01-01"), // Unverified dates (including DOB) never become report dates.
        observation("2024-12-30", evidence: "2024-12-31"),
        observation("2025-02-30", evidence: "2025-02-30"),
        observation("TOKEN_DATE", evidence: "TOKEN_DATE"),
        observation("2025-1-2", evidence: "2025-1-2")
    ]
    #expect(try label(file(invalid)) == "Not available")
    #expect(try label(file(invalid + [early])) == "31 Dec 2024")
    #expect(try label(file([])) == "Not available")
    for output in ["not JSON", "{}", "{\"validation\":{\"observations\":null}}"] {
        let stored = StoredImportedFile(id: UUID(), fileName: "report.pdf", documentDate: nil,
                                        uploadedAt: Date(), storedFileName: "stored", processedOutput: output)
        #expect(label(stored) == "Not available")
    }
}
