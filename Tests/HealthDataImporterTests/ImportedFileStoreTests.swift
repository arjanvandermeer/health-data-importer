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
        #expect(try store.scan().issues.isEmpty)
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

    @Test func rejectsEscapingStoredFileNameBeforeDeletingAnything() throws {
        let temporaryRoot = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }
        let archive = temporaryRoot.appendingPathComponent("archive", isDirectory: true)
        let store = try ImportedFileStore(rootURL: archive)
        let victim = temporaryRoot.appendingPathComponent("must-not-delete.txt")
        try Data("keep me".utf8).write(to: victim)
        let id = UUID()
        let record = StoredImportedFile(
            id: id,
            fileName: "source.pdf",
            documentDate: "2024-03-18",
            uploadedAt: Date(timeIntervalSince1970: 1_700_000_000),
            storedFileName: "\(id.uuidString)-../../must-not-delete.txt"
        )
        try writeMetadata(record, metadataID: id, to: archive)

        do {
            try store.delete(id: id)
            Issue.record("Expected unsafe archive metadata to be rejected.")
        } catch let error as ImportedFileStoreError {
            guard case .unsafeMetadata = error else {
                Issue.record("Unexpected archive error: \(error.localizedDescription)")
                return
            }
        }

        #expect(FileManager.default.fileExists(atPath: victim.path))
    }

    @Test func rejectsEscapingOriginalFileNameDuringRetrieval() throws {
        let temporaryRoot = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }
        let archive = temporaryRoot.appendingPathComponent("archive", isDirectory: true)
        let destination = temporaryRoot.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let store = try ImportedFileStore(rootURL: archive)
        let id = UUID()
        let storedFileName = "\(id.uuidString)-source.pdf"
        try Data("original".utf8).write(to: archive.appendingPathComponent(storedFileName))
        let record = StoredImportedFile(
            id: id,
            fileName: "../escaped.pdf",
            documentDate: nil,
            uploadedAt: Date(timeIntervalSince1970: 1_700_000_000),
            storedFileName: storedFileName
        )
        try writeMetadata(record, metadataID: id, to: archive)

        do {
            _ = try store.retrieve(id: id, to: destination)
            Issue.record("Expected unsafe original filename metadata to be rejected.")
        } catch let error as ImportedFileStoreError {
            guard case .unsafeMetadata = error else {
                Issue.record("Unexpected archive error: \(error.localizedDescription)")
                return
            }
        }

        #expect(!FileManager.default.fileExists(atPath: temporaryRoot.appendingPathComponent("escaped.pdf").path))
    }

    @Test func rejectsMetadataWhoseIDDoesNotMatchItsFilename() throws {
        let temporaryRoot = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }
        let archive = temporaryRoot.appendingPathComponent("archive", isDirectory: true)
        let store = try ImportedFileStore(rootURL: archive)
        let metadataID = UUID()
        let recordID = UUID()
        let record = StoredImportedFile(
            id: recordID,
            fileName: "source.pdf",
            documentDate: nil,
            uploadedAt: Date(timeIntervalSince1970: 1_700_000_000),
            storedFileName: "\(recordID.uuidString)-source.pdf"
        )
        try writeMetadata(record, metadataID: metadataID, to: archive)

        do {
            _ = try store.fileURL(for: metadataID)
            Issue.record("Expected mismatched metadata ID to be rejected.")
        } catch let error as ImportedFileStoreError {
            guard case .metadataIDMismatch = error else {
                Issue.record("Unexpected archive error: \(error.localizedDescription)")
                return
            }
        }
    }

    @Test func corruptMetadataDoesNotHideValidStoredFiles() throws {
        let temporaryRoot = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }
        let input = temporaryRoot.appendingPathComponent("source.pdf")
        try Data("original".utf8).write(to: input)
        let archive = temporaryRoot.appendingPathComponent("archive", isDirectory: true)
        let store = try ImportedFileStore(rootURL: archive)
        let stored = try store.store(
            fileAt: input,
            documentDate: "2024-03-18",
            uploadedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let corruptID = UUID()
        try Data("{".utf8).write(
            to: archive.appendingPathComponent("\(corruptID.uuidString).metadata.json")
        )

        let listing = try store.scan()

        #expect(listing.files == [stored])
        #expect(listing.issues.count == 1)
        #expect(listing.issues.first?.metadataFileName == "\(corruptID.uuidString).metadata.json")
        #expect(try store.list() == [stored])
    }

    @Test func missingSyncedOriginalIsReportedWithoutHidingItsMetadata() throws {
        let temporaryRoot = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }
        let input = temporaryRoot.appendingPathComponent("source.pdf")
        try Data("original".utf8).write(to: input)
        let archive = temporaryRoot.appendingPathComponent("archive", isDirectory: true)
        let store = try ImportedFileStore(rootURL: archive)
        let stored = try store.store(
            fileAt: input,
            documentDate: "2024-03-18",
            uploadedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        try FileManager.default.removeItem(at: archive.appendingPathComponent(stored.storedFileName))

        let listing = try store.scan()

        #expect(listing.files == [stored])
        #expect(listing.issues.count == 1)
        #expect(listing.issues.first?.message.contains("missing or has not finished syncing") == true)
    }

    @Test func archiveFailurePreservesCompletedExtraction() {
        let processed = ProcessedImport(output: "{\"observations\":[]}", documentDate: "2024-03-18")
        let result = ImportArchiveCoordinator.archive(
            processed,
            originalFileURL: URL(fileURLWithPath: "/does-not-matter.pdf")
        ) { _, _ in
            throw TestArchiveError.failed
        }

        #expect(result.processedImport.output == processed.output)
        #expect(result.processedImport.documentDate == processed.documentDate)
        #expect(result.storedFile == nil)
        #expect(result.archiveWarning?.contains("health data was extracted") == true)
    }

    private func makeTemporaryRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func writeMetadata(_ record: StoredImportedFile, metadataID: UUID, to archive: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(record)
        try data.write(
            to: archive.appendingPathComponent("\(metadataID.uuidString).metadata.json"),
            options: .atomic
        )
    }
}

private enum TestArchiveError: LocalizedError {
    case failed

    var errorDescription: String? { "Simulated archive failure." }
}
