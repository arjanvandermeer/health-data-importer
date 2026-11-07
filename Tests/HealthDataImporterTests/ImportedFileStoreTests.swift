import Foundation
import Testing
@testable import HealthDataImporterCore

struct ImportedFileStoreTests {
    @Test(arguments: [nil, Date(timeIntervalSince1970: 1_700_000_000)] as [Date?])
    func originalPresenceReflectsOnlyTheRemovalTimestamp(removedAt: Date?) {
        let record = StoredImportedFile(
            id: UUID(), fileName: "fictional.pdf", documentDate: nil,
            uploadedAt: Date(timeIntervalSince1970: 1_700_000_001),
            storedFileName: "fictional.pdf", originalRemovedAt: removedAt
        )
        #expect(record.hasOriginal == (removedAt == nil))
    }

    @Test func scanOrdersRecordsAndIssuesAndIgnoresUnrelatedJSON() throws {
        let temporaryRoot = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }
        let archive = temporaryRoot.appendingPathComponent("archive", isDirectory: true)
        let store = try ImportedFileStore(rootURL: archive)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let timestamps: [TimeInterval] = [10, 30, 20, 30]
        var records: [StoredImportedFile] = []
        for (index, timestamp) in timestamps.enumerated() {
            let id = try #require(UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index + 1)))
            let record = StoredImportedFile(
                id: id, fileName: "fictional.pdf", documentDate: nil,
                uploadedAt: Date(timeIntervalSince1970: timestamp),
                storedFileName: "\(id.uuidString)-fictional.pdf"
            )
            try Data("fictional original".utf8).write(to: archive.appendingPathComponent(record.storedFileName))
            try encoder.encode(record).write(to: archive.appendingPathComponent("\(id.uuidString).metadata.json"))
            records.append(record)
        }
        let invalidNames = [5, 6].map { String(format: "00000000-0000-0000-0000-%012d.metadata.json", $0) }
        for name in invalidNames.reversed() {
            try Data("invalid metadata".utf8).write(to: archive.appendingPathComponent(name))
        }
        try Data("{}".utf8).write(to: archive.appendingPathComponent("unrelated.json"))

        let listing = try store.scan()
        #expect(listing.files == [records[1], records[3], records[2], records[0]])
        #expect(listing.issues.map(\.metadataFileName) == invalidNames)
        #expect(try store.list() == listing.files)
    }

    @Test(arguments: ["pdf", "xlsx"])
    func storesListsRetrievesAndDeletesOriginalWithMetadata(fileExtension: String) throws {
        let temporaryRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }
        try FileManager.default.createDirectory(at: temporaryRoot, withIntermediateDirectories: true)

        let input = temporaryRoot.appendingPathComponent("source-report.\(fileExtension)")
        let contents = Data("original bytes".utf8)
        try contents.write(to: input)
        let archive = temporaryRoot.appendingPathComponent("archive", isDirectory: true)
        let store = try ImportedFileStore(rootURL: archive)
        let uploadDate = Date(timeIntervalSince1970: 1_700_000_000.123_456)

        let stored = try store.store(fileAt: input, documentDate: "2024-03-18", uploadedAt: uploadDate)
        #expect(try store.list() == [stored])
        #expect(try store.scan().issues.isEmpty)
        #expect(stored.fileName == "source-report.\(fileExtension)")
        #expect(stored.documentDate == "2024-03-18")
        #expect(stored.uploadedAt == uploadDate)
        #expect(stored.contentLength == Int64(contents.count))
        #expect(stored.contentSHA256?.count == 64)
        #expect(try Data(contentsOf: store.fileURL(for: stored.id)) == contents)

        let output = temporaryRoot.appendingPathComponent("retrieved.\(fileExtension)")
        #expect(try store.retrieve(id: stored.id, to: output) == output)
        #expect(try Data(contentsOf: output) == contents)

        try store.delete(id: stored.id)
        #expect(try store.list().isEmpty)
    }

    @Test func removingOriginalPreservesValidatedHealthDataUntilRecordDeletion() throws {
        let temporaryRoot = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }
        let input = temporaryRoot.appendingPathComponent("source-report.pdf")
        try Data("original bytes".utf8).write(to: input)
        let archive = temporaryRoot.appendingPathComponent("archive", isDirectory: true)
        let store = try ImportedFileStore(rootURL: archive)
        let processedOutput = "{\"validation\":{\"summary\":{\"accepted\":1}}}"

        let stored = try store.store(
            fileAt: input,
            documentDate: "2024-03-18",
            processedOutput: processedOutput
        )
        #expect(stored.hasOriginal)
        #expect(stored.processedOutput == processedOutput)

        try store.removeOriginal(id: stored.id)

        let sourceRemoved = try #require(store.list().first)
        #expect(!sourceRemoved.hasOriginal)
        #expect(sourceRemoved.processedOutput == processedOutput)
        #expect(throws: ImportedFileStoreError.fileMissing(stored.fileName)) {
            try store.fileURL(for: stored.id)
        }
        #expect(throws: ImportedFileStoreError.fileMissing(stored.fileName)) {
            try store.retrieve(id: stored.id, to: temporaryRoot.appendingPathComponent("retrieved.pdf"))
        }
        try store.removeOriginal(id: stored.id)

        try store.deleteHealthData(id: stored.id)
        #expect(try store.list().isEmpty)
    }

    @Test func olderMetadataWithoutPresentationFieldsStillDecodesAsAnOriginalOnlyRecord() throws {
        let temporaryRoot = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }
        let archive = temporaryRoot.appendingPathComponent("archive", isDirectory: true)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        let id = UUID()
        let storedFileName = "\(id.uuidString)-source.pdf"
        try Data("original".utf8).write(to: archive.appendingPathComponent(storedFileName))
        let metadata = """
        {
          "id": "\(id.uuidString)",
          "fileName": "source.pdf",
          "documentDate": "2024-03-18",
          "uploadedAt": "2024-03-18T12:00:00Z",
          "storedFileName": "\(storedFileName)"
        }
        """
        try Data(metadata.utf8).write(
            to: archive.appendingPathComponent("\(id.uuidString).metadata.json")
        )

        let stored = try #require(ImportedFileStore(rootURL: archive).list().first)
        #expect(stored.hasOriginal)
        #expect(stored.processedOutput == nil)
    }

    @Test func originalRemovalMetadataFailurePreservesTheOriginalAndRecord() throws {
        let temporaryRoot = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }
        let input = temporaryRoot.appendingPathComponent("source.pdf")
        try Data("original".utf8).write(to: input)
        let archive = temporaryRoot.appendingPathComponent("archive", isDirectory: true)
        let failMetadataWrites = LockedTestFlag()
        let store = try ImportedFileStore(rootURL: archive) { data, url in
            if failMetadataWrites.value {
                throw TestArchiveError.failed
            }
            try data.write(to: url, options: .atomic)
        }
        let stored = try store.store(
            fileAt: input,
            documentDate: nil,
            uploadedAt: Date(timeIntervalSince1970: 1_700_000_000.125),
            processedOutput: "{}"
        )
        failMetadataWrites.set()

        #expect(throws: TestArchiveError.failed) {
            try store.removeOriginal(id: stored.id)
        }

        let files: [StoredImportedFile]
        do {
            files = try store.list()
        } catch {
            Issue.record("Expected preserved metadata to remain readable: \(error)")
            return
        }
        #expect(files == [stored])
        #expect(try Data(contentsOf: store.fileURL(for: stored.id)) == Data("original".utf8))
    }

    @Test func rejectsMissingInputsCollisionsUnknownIDsAndMissingArchivedFiles() throws {
        let temporaryRoot = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }
        let archive = temporaryRoot.appendingPathComponent("archive", isDirectory: true)
        let store = try ImportedFileStore(rootURL: archive)
        let missingSource = temporaryRoot.appendingPathComponent("missing.pdf")

        #expect(throws: CocoaError.self) {
            try store.store(fileAt: missingSource, documentDate: nil)
        }
        #expect(try store.list().isEmpty)

        let input = temporaryRoot.appendingPathComponent("source.pdf")
        try Data("original".utf8).write(to: input)
        let stored = try store.store(fileAt: input, documentDate: nil)
        let existingDestination = temporaryRoot.appendingPathComponent("existing.pdf")
        try Data("existing".utf8).write(to: existingDestination)

        #expect(throws: ImportedFileStoreError.destinationExists(existingDestination.path)) {
            try store.retrieve(id: stored.id, to: existingDestination)
        }

        let unknownID = UUID()
        #expect(throws: ImportedFileStoreError.notFound(unknownID.uuidString)) {
            try store.fileURL(for: unknownID)
        }
        #expect(throws: ImportedFileStoreError.notFound(unknownID.uuidString)) {
            try store.delete(id: unknownID)
        }

        try FileManager.default.removeItem(at: archive.appendingPathComponent(stored.storedFileName))
        #expect(throws: ImportedFileStoreError.fileMissing(stored.fileName)) {
            try store.fileURL(for: stored.id)
        }
        #expect(throws: ImportedFileStoreError.fileMissing(stored.fileName)) {
            try store.retrieve(id: stored.id, to: temporaryRoot.appendingPathComponent("recovered.pdf"))
        }
    }

    @Test func preservesDuplicateFileNamesAndOrdersEqualTimestampsDeterministically() throws {
        let temporaryRoot = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }
        let firstSourceDirectory = temporaryRoot.appendingPathComponent("first", isDirectory: true)
        let secondSourceDirectory = temporaryRoot.appendingPathComponent("second", isDirectory: true)
        try FileManager.default.createDirectory(at: firstSourceDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondSourceDirectory, withIntermediateDirectories: true)
        let firstSource = firstSourceDirectory.appendingPathComponent("report.pdf")
        let secondSource = secondSourceDirectory.appendingPathComponent("report.pdf")
        try Data("first".utf8).write(to: firstSource)
        try Data("second".utf8).write(to: secondSource)
        let store = try ImportedFileStore(rootURL: temporaryRoot.appendingPathComponent("archive", isDirectory: true))
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)

        let first = try store.store(fileAt: firstSource, documentDate: "2024-03-18", uploadedAt: timestamp)
        let second = try store.store(fileAt: secondSource, documentDate: "2024-03-18", uploadedAt: timestamp)

        #expect(first.fileName == second.fileName)
        #expect(first.storedFileName != second.storedFileName)
        #expect(try store.list() == [first, second].sorted { $0.id.uuidString < $1.id.uuidString })
    }

    @Test func metadataWriteFailureRollsBackCopiedOriginalAndMetadata() throws {
        let temporaryRoot = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }
        let archive = temporaryRoot.appendingPathComponent("archive", isDirectory: true)
        let input = temporaryRoot.appendingPathComponent("source.pdf")
        try Data("original".utf8).write(to: input)
        let store = try ImportedFileStore(rootURL: archive) { _, _ in
            throw TestArchiveError.failed
        }

        #expect(throws: TestArchiveError.failed) {
            try store.store(fileAt: input, documentDate: "2024-03-18")
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: archive.path).isEmpty)
    }

    @Test func retrievalRejectsTamperedArchivedBytesUsingStoredDigest() throws {
        let temporaryRoot = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }
        let archive = temporaryRoot.appendingPathComponent("archive", isDirectory: true)
        let input = temporaryRoot.appendingPathComponent("source.pdf")
        try Data("original bytes".utf8).write(to: input)
        let store = try ImportedFileStore(rootURL: archive)
        let stored = try store.store(fileAt: input, documentDate: nil)
        try Data("tampered bytes".utf8).write(to: archive.appendingPathComponent(stored.storedFileName))

        #expect(throws: ImportedFileStoreError.contentDigestMismatch(stored.fileName)) {
            try store.fileURL(for: stored.id)
        }
        #expect(throws: ImportedFileStoreError.contentDigestMismatch(stored.fileName)) {
            try store.retrieve(id: stored.id, to: temporaryRoot.appendingPathComponent("retrieved.pdf"))
        }
        #expect(!FileManager.default.fileExists(atPath: temporaryRoot.appendingPathComponent("retrieved.pdf").path))
    }

    @Test func retrievalVerifiesExportedBytesAfterTheArchivedSourceChanges() throws {
        let temporaryRoot = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }
        let archive = temporaryRoot.appendingPathComponent("archive", isDirectory: true)
        let input = temporaryRoot.appendingPathComponent("source.pdf")
        try Data("original bytes".utf8).write(to: input)
        let fileManager = FileManager.default
        let store = try ImportedFileStore(
            rootURL: archive,
            fileManager: fileManager,
            metadataWriter: { data, url in
                try data.write(to: url, options: .atomic)
            },
            fileCopier: { source, destination in
                if source.deletingLastPathComponent().standardizedFileURL == archive.standardizedFileURL {
                    try Data("changed during export".utf8).write(to: source)
                }
                try fileManager.copyItem(at: source, to: destination)
            }
        )
        let stored = try store.store(fileAt: input, documentDate: nil)
        let output = temporaryRoot.appendingPathComponent("retrieved.pdf")

        #expect(throws: ImportedFileStoreError.contentDigestMismatch(stored.fileName)) {
            try store.retrieve(id: stored.id, to: output)
        }
        #expect(!fileManager.fileExists(atPath: output.path))
        let leftovers = try fileManager.contentsOfDirectory(atPath: temporaryRoot.path)
        #expect(!leftovers.contains { $0.hasSuffix(".partial") })
    }

    @Test func operationLockCoversStoreCopyAndMetadata() throws {
        let temporaryRoot = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }
        let input = temporaryRoot.appendingPathComponent("source.pdf")
        let contents = Data("fictional original bytes".utf8)
        try contents.write(to: input)
        let archive = temporaryRoot.appendingPathComponent("archive", isDirectory: true)
        let lock = NSLock()
        var copies = 0
        var writes = 0
        let store = try ImportedFileStore(
            rootURL: archive,
            metadataWriter: { data, url in
                expectHeldOperationLock(lock)
                writes += 1
                try data.write(to: url, options: .atomic)
            },
            fileCopier: { source, destination in
                expectHeldOperationLock(lock)
                copies += 1
                try FileManager.default.copyItem(at: source, to: destination)
            },
            operationLock: lock
        )
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        let record = try store.store(
            fileAt: input, documentDate: "2024-03-18", uploadedAt: timestamp,
            processedOutput: "{\"observations\":[]}"
        )

        guard expectReleasedOperationLock(lock) else { return }
        #expect(copies == 1)
        #expect(writes == 1)
        #expect(record.documentDate == "2024-03-18")
        #expect(record.uploadedAt == timestamp)
        #expect(record.processedOutput == "{\"observations\":[]}")
        #expect(record.contentLength == Int64(contents.count))
        #expect(try Data(contentsOf: store.fileURL(for: record.id)) == contents)
        #expect(try store.scan().files == [record])
    }

    @Test func operationLockCoversRetrievalCopy() throws {
        let temporaryRoot = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }
        let input = temporaryRoot.appendingPathComponent("source.pdf")
        let contents = Data("fictional original bytes".utf8)
        try contents.write(to: input)
        let archive = temporaryRoot.appendingPathComponent("archive", isDirectory: true)
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000.125)
        let record = try ImportedFileStore(rootURL: archive).store(
            fileAt: input, documentDate: nil, uploadedAt: timestamp
        )
        let lock = NSLock()
        var copies = 0
        let store = try ImportedFileStore(
            rootURL: archive,
            metadataWriter: { data, url in
                Issue.record("Retrieving an original must not rewrite archive metadata.")
                try data.write(to: url, options: .atomic)
            },
            fileCopier: { source, destination in
                expectHeldOperationLock(lock)
                copies += 1
                try FileManager.default.copyItem(at: source, to: destination)
            },
            operationLock: lock
        )
        let output = temporaryRoot.appendingPathComponent("retrieved.pdf")

        #expect(try store.retrieve(id: record.id, to: output) == output)
        guard expectReleasedOperationLock(lock) else { return }
        #expect(copies == 1)
        #expect(record.uploadedAt == timestamp)
        #expect(try Data(contentsOf: output) == contents)
        #expect(try Data(contentsOf: archive.appendingPathComponent(record.storedFileName)) == contents)
        let persisted = try #require(store.list().first)
        #expect(persisted.id == record.id)
        #expect(persisted.contentSHA256 == record.contentSHA256)
        #expect(persisted.uploadedAt.timeIntervalSinceReferenceDate == record.uploadedAt.timeIntervalSinceReferenceDate)
        #expect(try store.list() == [record])
    }

    @Test(arguments: [false, true])
    func operationLockCoversOriginalRemovalMetadataAndReleasesAfterFailure(failingWrite: Bool) throws {
        let temporaryRoot = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }
        let input = temporaryRoot.appendingPathComponent("source.pdf")
        let contents = Data("fictional original bytes".utf8)
        try contents.write(to: input)
        let archive = temporaryRoot.appendingPathComponent("archive", isDirectory: true)
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000.125)
        let record = try ImportedFileStore(rootURL: archive).store(
            fileAt: input, documentDate: "2024-03-18", uploadedAt: timestamp,
            processedOutput: "{\"observations\":[]}"
        )
        let lock = NSLock()
        var writes = 0
        let store = try ImportedFileStore(
            rootURL: archive,
            metadataWriter: { data, url in
                expectHeldOperationLock(lock)
                writes += 1
                if failingWrite { throw TestArchiveError.failed }
                try data.write(to: url, options: .atomic)
            },
            fileCopier: { source, destination in
                Issue.record("Removing an archived original must not copy it.")
                try FileManager.default.copyItem(at: source, to: destination)
            },
            operationLock: lock
        )
        let removalDate = Date(timeIntervalSince1970: 1_700_000_010)

        if failingWrite {
            #expect(throws: TestArchiveError.failed) { try store.removeOriginal(id: record.id, removedAt: removalDate) }
        } else {
            try store.removeOriginal(id: record.id, removedAt: removalDate)
        }
        guard expectReleasedOperationLock(lock) else { return }
        #expect(writes == 1)
        let retained = try #require(store.list().first)
        #expect(retained.id == record.id)
        #expect(record.uploadedAt == timestamp)
        #expect(retained.uploadedAt == record.uploadedAt)
        #expect(retained.documentDate == record.documentDate)
        #expect(retained.processedOutput == record.processedOutput)
        #expect(retained.originalRemovedAt == (failingWrite ? nil : removalDate))
        let original = archive.appendingPathComponent(record.storedFileName)
        #expect(FileManager.default.fileExists(atPath: original.path) == failingWrite)
        if failingWrite { #expect(try Data(contentsOf: original) == contents) }
    }

    @Test(arguments: [false, true])
    func operationLockReleasesAfterFailedStoreAndCleansPartialFiles(failingCopy: Bool) throws {
        let temporaryRoot = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }
        let input = temporaryRoot.appendingPathComponent("source.pdf")
        let contents = Data("fictional original bytes".utf8)
        try contents.write(to: input)
        let archive = temporaryRoot.appendingPathComponent("archive", isDirectory: true)
        let lock = NSLock()
        var copies = 0
        var writes = 0
        let store = try ImportedFileStore(
            rootURL: archive,
            metadataWriter: { data, url in
                expectHeldOperationLock(lock)
                writes += 1
                try data.write(to: url, options: .atomic)
                throw TestArchiveError.failed
            },
            fileCopier: { source, destination in
                expectHeldOperationLock(lock)
                copies += 1
                try FileManager.default.copyItem(at: source, to: destination)
                if failingCopy { throw TestArchiveError.failed }
            },
            operationLock: lock
        )

        #expect(throws: TestArchiveError.failed) {
            try store.store(
                fileAt: input, documentDate: nil,
                uploadedAt: Date(timeIntervalSince1970: 1_700_000_000.125)
            )
        }
        guard expectReleasedOperationLock(lock) else { return }
        #expect(copies == 1)
        #expect(writes == (failingCopy ? 0 : 1))
        #expect(try FileManager.default.contentsOfDirectory(atPath: archive.path).isEmpty)
        #expect(try Data(contentsOf: input) == contents)
        #expect(try store.scan().files.isEmpty)
    }

    @Test func concurrentStoresAndDeletesRemainConsistent() async throws {
        let temporaryRoot = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }
        let archive = temporaryRoot.appendingPathComponent("archive", isDirectory: true)
        let store = try ImportedFileStore(rootURL: archive)
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000.654_321)
        var recordsToDelete: [StoredImportedFile] = []
        var sourcesToStore: [URL] = []

        for index in 0..<8 {
            let existingSource = temporaryRoot.appendingPathComponent("existing-\(index).pdf")
            try Data("existing \(index)".utf8).write(to: existingSource)
            recordsToDelete.append(try store.store(fileAt: existingSource, documentDate: nil))

            let newSource = temporaryRoot.appendingPathComponent("new-\(index).pdf")
            try Data("new \(index)".utf8).write(to: newSource)
            sourcesToStore.append(newSource)
        }

        let newlyStored = try await withThrowingTaskGroup(of: StoredImportedFile?.self) { group in
            for record in recordsToDelete {
                group.addTask {
                    try store.delete(id: record.id)
                    return nil
                }
            }
            for source in sourcesToStore {
                group.addTask {
                    try store.store(
                        fileAt: source,
                        documentDate: "2024-03-18",
                        uploadedAt: timestamp
                    )
                }
            }

            var records: [StoredImportedFile] = []
            for try await record in group {
                if let record {
                    records.append(record)
                }
            }
            return records
        }

        let listing = try store.scan()
        #expect(listing.issues.isEmpty)
        #expect(Set(listing.files) == Set(newlyStored))
        #expect(Set(listing.files.map(\.fileName)) == Set(sourcesToStore.map(\.lastPathComponent)))
    }

    @Test func rejectsCrossPlatformUnsafeSourceFileNames() throws {
        let temporaryRoot = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }
        let input = temporaryRoot.appendingPathComponent("unsafe\\name.pdf")
        try Data("original".utf8).write(to: input)
        let store = try ImportedFileStore(
            rootURL: temporaryRoot.appendingPathComponent("archive", isDirectory: true)
        )

        do {
            _ = try store.store(fileAt: input, documentDate: nil)
            Issue.record("Expected an unsafe cross-platform filename to be rejected.")
        } catch let error as ImportedFileStoreError {
            guard case .unsafePath = error else {
                Issue.record("Unexpected archive error: \(error.localizedDescription)")
                return
            }
        }
        #expect(try store.list().isEmpty)
    }

    @Test func everyArchiveErrorHasAUserFacingDescription() {
        let errors: [ImportedFileStoreError] = [
            .contentDigestMismatch("report.pdf"),
            .destinationExists("/tmp/report.pdf"),
            .fileMissing("report.pdf"),
            .iCloudUnavailable,
            .invalidMetadata("bad.metadata.json"),
            .metadataIDMismatch(expected: "expected", actual: "actual"),
            .notFound("missing-id"),
            .unsafeMetadata("unsafe.metadata.json"),
            .unsafePath("../report.pdf"),
        ]

        for error in errors {
            #expect(error.errorDescription?.isEmpty == false)
        }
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

private func expectHeldOperationLock(_ lock: NSLock) {
    let acquired = lock.try()
    if acquired { lock.unlock() }
    #expect(!acquired, "Archive I/O must execute while the store's operation mutex is held.")
}

private func expectReleasedOperationLock(_ lock: NSLock) -> Bool {
    let acquired = lock.try()
    if acquired { lock.unlock() }
    #expect(acquired, "The store must release its operation mutex after success or failure.")
    return acquired
}

private final class LockedTestFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var isSet = false

    var value: Bool { lock.withLock { isSet } }

    func set() {
        lock.withLock { isSet = true }
    }
}

private enum TestArchiveError: LocalizedError {
    case failed

    var errorDescription: String? { "Simulated archive failure." }
}
