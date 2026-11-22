import Foundation
import HealthDataImporterAppSupport
import HealthDataImporterCore
import Testing

@Test func homeHeadlineAdvancesInOrderAndWrapsAcrossLaunches() throws {
    let suite = "HomeTimelineTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let expected = [
        "LESS PAPER. MORE YOU.",
        "YOUR HEALTH. MADE CLEARER.",
        "YOUR REPORTS. ONE CLEAR PICTURE.",
        "FROM DOCUMENTS. TO UNDERSTANDING.",
        "MORE CLARITY. LESS SEARCHING.",
        "YOUR HEALTH STORY. COMING TOGETHER.",
        "REPORTS INTO RECORDS.",
        "BRING YOUR HEALTH INTO FOCUS."
    ]

    for headline in expected + [expected[0]] {
        let nextLaunch = try #require(UserDefaults(suiteName: suite))
        #expect(HomeTimeline.headlineForLaunch(defaults: nextLaunch) == headline)
    }
    defaults.set(-1, forKey: "health-data-importer.home.next-headline.v1")
    #expect(HomeTimeline.headlineForLaunch(defaults: defaults) == expected[0])
    #expect(HomeTimeline.headlineForLaunch(defaults: defaults) == expected[1])
}

@Test func homeSummaryUsesStoredReportCountAndLatestUploadRatherThanMeasurementDate() {
    let latest = StoredImportedFile(id: UUID(), fileName: "latest.pdf", documentDate: "2023-01-01",
                                    uploadedAt: Date(timeIntervalSince1970: 10), storedFileName: "latest")
    let older = StoredImportedFile(id: UUID(), fileName: "older.pdf", documentDate: "2024-01-01",
                                   uploadedAt: Date(timeIntervalSince1970: 5), storedFileName: "older")
    let empty = HomeRecordSummary(files: [])
    #expect(empty.count == 0)
    #expect(empty.latestImport == nil)
    let populated = HomeRecordSummary(files: [older, latest])
    #expect(populated.count == 2)
    #expect(populated.latestImport == latest.uploadedAt)
    #expect(HomeRecordSummary(files: [latest, older]) == populated)
    let afterDeletion = HomeRecordSummary(files: [older])
    #expect(afterDeletion.count == 1)
    #expect(afterDeletion.latestImport == older.uploadedAt)
}
