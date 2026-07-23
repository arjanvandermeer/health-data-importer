import Foundation
import Testing
@testable import HealthDataImporterCore

struct ImportedFileStoreTests {
    @Test func storesListsRetrievesAndDeletesOriginalWithMetadata() throws {
        let temporaryRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }
        try FileManager.default.createDirectory(at: temporaryRoot, withIntermediateDirectories: true)

        let input = temporaryRoot.appendingPathComponent("source-report.pdf")
        let contents = Data("original bytes".utf8)
        try contents.write(to: input)
        let archive = temporaryRoot.appendingPathComponent("archive", isDirectory: true)
        let store = try ImportedFileStore(rootURL: archive)
        let uploadDate = Date(timeIntervalSince1970: 1_700_000_000)

        let stored = try store.store(fileAt: input, documentDate: "2024-03-18", uploadedAt: uploadDate)
        #expect(try store.list() == [stored])
        #expect(stored.fileName == "source-report.pdf")
        #expect(stored.documentDate == "2024-03-18")
        #expect(stored.uploadedAt == uploadDate)
        #expect(try Data(contentsOf: store.fileURL(for: stored.id)) == contents)

        let output = temporaryRoot.appendingPathComponent("retrieved.pdf")
        #expect(try store.retrieve(id: stored.id, to: output) == output)
        #expect(try Data(contentsOf: output) == contents)

        try store.delete(id: stored.id)
        #expect(try store.list().isEmpty)
    }
}
