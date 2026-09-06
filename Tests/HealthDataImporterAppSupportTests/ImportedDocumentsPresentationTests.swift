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

@Test func importedDateOmitsTimeButPreservesLocalDayAndTimestampSorting() {
    let timestamp = Date(timeIntervalSince1970: 1_704_069_000) // 1 Jan 2024, 00:30 UTC.
    let first = makeStoredFile(id: UUID(), uploadedAt: timestamp)
    let later = makeStoredFile(id: UUID(), uploadedAt: timestamp.addingTimeInterval(60))
    let utc = TimeZone(secondsFromGMT: 0)!
    for (locale, zone, expected) in [
        ("en_GB", utc, "1 Jan 2024"),
        ("en_US", utc, "Jan 1, 2024"),
        ("en_GB", TimeZone(secondsFromGMT: -3_600)!, "31 Dec 2023")
    ] {
        #expect(ImportedDocumentsPresentation.displayImportedDate(
            for: first, locale: Locale(identifier: locale), timeZone: zone
        ) == expected)
        #expect(ImportedDocumentsPresentation.displayImportedDate(
            for: later, locale: Locale(identifier: locale), timeZone: zone
        ) == expected)
    }
    #expect(first.uploadedAt == timestamp)
    #expect(later.uploadedAt.timeIntervalSince(first.uploadedAt) == 60)
    #expect(ImportedDocumentsPresentation.sorted([first, later], by: .newestFirst).map(\.id) == [later.id, first.id])
    #expect(ImportedDocumentsPresentation.sorted([later, first], by: .oldestFirst).map(\.id) == [first.id, later.id])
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
