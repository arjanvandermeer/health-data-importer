import Foundation
import HealthDataImporterAppSupport
import HealthDataImporterCore
import Testing

@Test func homeHeadlineIsStableAcrossLaunches() {
    #expect(HomeTimeline.headline == "Import a health report")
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
