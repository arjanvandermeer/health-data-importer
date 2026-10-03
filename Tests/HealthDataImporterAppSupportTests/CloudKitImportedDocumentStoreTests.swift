import CryptoKit
import Foundation
import HealthDataImporterCore
import Testing
@testable import HealthDataImporterAppSupport

#if canImport(CloudKit)
import CloudKit

@Test func cloudKitAnalysisDeletionKeepsOriginalAndClearsHistoryWithoutNewSchema() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let asset = root.appendingPathComponent("original.pdf")
    let bytes = Data("fictional original document".utf8)
    try bytes.write(to: asset)
    let id = UUID()
    let uploaded = Date(timeIntervalSince1970: 1)
    let record = cloudKitListingRecord(id: id, documentType: "pdf", documentDate: "2026-07-05", uploadedAt: uploaded)
    record["documentAsset"] = CKAsset(fileURL: asset)
    record.encryptedValues["fileName"] = "report.pdf" as NSString
    let previousReceipt = HealthKitImportReceipt(
        objects: [.init(externalUUID: UUID(), typeIdentifier: "type.test")],
        measurementKeys: ["saved-measurement"], measurementHistory: Data("[]".utf8)
    )
    record.encryptedValues["healthKitReceiptJSON"] = String(decoding: try JSONEncoder().encode(previousReceipt), as: UTF8.self) as NSString
    let database = RecordingCloudKitDocumentDatabase(recordToFetch: record, recordsToReturn: [record])
    let store = cloudKitTestStore(database: database)
    let file = try #require(try await store.scan().files.first)
    let fields = Set(record.encryptedValues.allKeys())
    let updated = try await store.removeAnalysis(of: file)
    #expect(updated.id == id)
    #expect(updated.fileName == "report.pdf")
    #expect(updated.documentDate == file.documentDate)
    #expect(updated.uploadedAt == uploaded)
    #expect(updated.contentSHA256 == file.contentSHA256)
    #expect(updated.hasOriginal)
    #expect(updated.processedOutput == "{}")
    #expect(updated.healthKitImportReceipt?.objects == [])
    #expect(updated.healthKitImportReceipt?.measurementKeys == [])
    #expect(updated.healthKitImportReceipt?.measurementHistory == nil)
    #expect(try ReanalysisPolicy.savedKeys(in: updated).isEmpty)
    #expect(try Data(contentsOf: asset) == bytes)
    #expect(await database.deletedRecordNames().isEmpty)
    #expect(Set(record.encryptedValues.allKeys()) == fields)
    #expect(try await store.scan().files.first == updated)
    // Safe retry is idempotent, but an old snapshot must not overwrite changed analysis.
    #expect(try await store.removeAnalysis(of: updated) == updated)
    await #expect(throws: ImportedDocumentDeletionError.self) { try await store.removeAnalysis(of: file) }
    #expect(ImportedDocumentDeletionError.analysisChanged.localizedDescription.contains("Reopen the document"))
    let removed = try await store.removeOriginal(id: id)
    #expect(!removed.hasOriginal)
    #expect(try await store.removeAnalysis(of: removed).originalRemovedAt == removed.originalRemovedAt)
}

@Test func cloudKitReanalysisUpdatesOnlyAnalysisAndReceiptOnExistingRecord() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let original = root.appendingPathComponent("original.pdf")
    let bytes = Data("unchanged original".utf8)
    try bytes.write(to: original)
    let id = UUID()
    let uploaded = Date(timeIntervalSince1970: 100)
    let record = CKRecord(recordType: "HealthDocument", recordID: .init(recordName: id.uuidString))
    record["documentAsset"] = CKAsset(fileURL: original)
    record.encryptedValues["fileName"] = "report.pdf" as NSString
    record.encryptedValues["documentType"] = "pdf" as NSString
    record.encryptedValues["uploadedAt"] = uploaded as NSDate
    record.encryptedValues["contentSHA256"] = "digest" as NSString
    record.encryptedValues["extractionJSON"] = "old" as NSString
    let database = RecordingCloudKitDocumentDatabase(recordToFetch: record)
    let store = cloudKitTestStore(database: database)
    let file = StoredImportedFile(id: id, fileName: "report.pdf", documentDate: nil, uploadedAt: uploaded,
                                  storedFileName: id.uuidString, contentSHA256: "digest", processedOutput: "old")
    let receipt = HealthKitImportReceipt(objects: [], measurementKeys: ["saved-key"])
    let updated = try await store.updateAnalysis(of: file, processedImport: makeValidatedImport(), receipt: receipt)
    #expect(updated.id == id)
    #expect(updated.uploadedAt == uploaded)
    #expect(updated.hasOriginal)
    #expect(updated.healthKitImportReceipt == receipt)
    #expect(updated.processedOutput == makeValidatedImport().output)
    let snapshot = try #require(await database.snapshot())
    #expect(snapshot.recordName == id.uuidString)
    #expect(snapshot.assetData == bytes)
    #expect(snapshot.assetPath == original.path)
    #expect(try Data(contentsOf: original) == bytes)
    #expect(await database.deletedRecordNames().isEmpty)
    // A stale record cannot overwrite another completed analysis.
    await #expect(throws: ReanalysisError.self) {
        try await store.updateAnalysis(of: file, processedImport: makeValidatedImport(), receipt: receipt)
    }
    let noDate = try await store.updateAnalysis(of: updated, processedImport: makeValidatedImport(documentDate: nil), receipt: receipt)
    #expect(noDate.documentDate == nil)
    let removed = try await store.removeOriginal(id: id)
    await #expect(throws: ReanalysisError.self) {
        try await store.updateAnalysis(of: removed, processedImport: makeValidatedImport(), receipt: receipt)
    }
}

@Test func cloudKitRecentSaveRemainsVisibleUntilIndexedWithoutRevivingDeletedRecords() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("synthetic.pdf")
    try Data("synthetic document".utf8).write(to: source)
    let database = DelayedIndexDatabase()
    let store = CloudKitImportedDocumentStore(
        database: database, stagingRootURL: root.appendingPathComponent("staging"),
        startSecurityScopedAccess: { _ in false }, stopSecurityScopedAccess: { _ in },
        fileCopier: { try FileManager.default.copyItem(at: $0, to: $1) },
        applyCompleteFileProtection: { _ in }
    )
    let saved = try await store.store(fileAt: source, processedImport: makeValidatedImport())
    #expect(try await store.scan().files == [saved])
    #expect(await database.fetchCount == 1)
    await database.setFetchFailure(true)
    await #expect(throws: CKError.self) { try await store.scan() }
    await database.setFetchFailure(false)
    #expect(try await store.scan().files == [saved])
    await database.setIndexed(true)
    #expect(try await store.scan().files == [saved])
    let countAfterIndex = await database.fetchCount
    #expect(try await store.scan().files == [saved])
    #expect(await database.fetchCount == countAfterIndex)
    try await store.delete(id: saved.id)
    #expect(try await store.scan().files.isEmpty)

    await database.setIndexed(false)
    let second = try await store.store(fileAt: source, processedImport: makeValidatedImport())
    // Simulate a deletion outside this store while the query still omits the record.
    try await database.deleteRecord(withID: CKRecord.ID(recordName: second.id.uuidString))
    #expect(try await store.scan().files.isEmpty)
    let countAfterDeletion = await database.fetchCount
    #expect(try await store.scan().files.isEmpty)
    #expect(await database.fetchCount == countAfterDeletion)
}

private actor DelayedIndexDatabase: CloudKitDocumentDatabase {
    private var saved: CKRecord?
    private var indexed = false
    private var failFetch = false
    private(set) var fetchCount = 0

    func setIndexed(_ value: Bool) { indexed = value }
    func setFetchFailure(_ value: Bool) { failFetch = value }
    func save(_ record: CKRecord) async throws -> CKRecord { saved = record; return record }
    func records(matching query: CKQuery, desiredKeys: [CKRecord.FieldKey]) async throws -> [CKRecord] {
        indexed ? saved.map { [$0] } ?? [] : []
    }
    func record(for id: CKRecord.ID) async throws -> CKRecord {
        fetchCount += 1
        if failFetch { throw CKError(.networkFailure) }
        guard let saved, saved.recordID == id else { throw CKError(.unknownItem) }
        return saved
    }
    func deleteRecord(withID id: CKRecord.ID) async throws { saved = nil }
}

@MainActor
@Test(arguments: [true, false])
func archiveReacquiresSourceAccessAfterPreparationEnds(requireReview: Bool) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("synthetic.pdf")
    let data = Data("synthetic document".utf8)
    try data.write(to: source)
    let database = RecordingCloudKitDocumentDatabase()
    let probe = SecurityScopeProbe()
    let store = CloudKitImportedDocumentStore(
        database: database, stagingRootURL: root.appendingPathComponent("staging"),
        startSecurityScopedAccess: { probe.start($0) },
        stopSecurityScopedAccess: { probe.stop($0) },
        fileCopier: { source, destination in
            probe.recordCopy()
            #expect(probe.scopeWasActiveDuringCopy)
            try FileManager.default.copyItem(at: source, to: destination)
        },
        applyCompleteFileProtection: { probe.recordProtection($0) }
    )
    let dependencies = ImportViewModelDependencies(
        process: { _, _, _ in makeValidatedImport() },
        archive: { processed, url, receipt in
            try await CloudKitImportArchiveCoordinator.archive(
                processed, originalFileURL: url, healthKitImportReceipt: receipt, store: store
            )
        },
        checkForDuplicate: { try await store.assertNotDuplicate(fileAt: $0) },
        importReadyMetrics: { _ in HealthKitImportReceipt(objects: []) },
        scanStoredFiles: { try await store.scan() },
        startSecurityScopedAccess: { probe.start($0) },
        stopSecurityScopedAccess: { probe.stop($0) }
    )
    let model = ImportViewModel(configuration: appSupportTestConfiguration,
        workflowOptions: .init(requireReview: requireReview), dependencies: dependencies)
    model.startImport(at: source)
    await model.waitForCurrentImport()
    if requireReview {
        #expect(model.state.reviewResult != nil)
        #expect(probe.starts == 2)
        #expect(probe.stops == 2)
        model.acceptReview()
        await model.waitForCurrentImport()
    }
    #expect(model.state.completedResult != nil)
    // Query indexing is deliberately empty in this database even after a successful save.
    #expect(model.storedFiles.count == 1)
    #expect(model.storedFiles.first?.fileName == "synthetic.pdf")
    await model.refreshStoredFiles()
    #expect(model.storedFiles.count == 1)
    #expect(probe.starts == 4)
    #expect(probe.stops == 4)
    let snapshot = try #require(await database.snapshot())
    #expect(snapshot.assetData == data)
}

@Test func cloudKitArchiveUsesProtectedStagingAndEncryptedPrivateRecordFields() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let source = root.appendingPathComponent("Geoffrey's Résumé 2026.pdf")
    let sourceData = Data("private document".utf8)
    try sourceData.write(to: source)

    let database = RecordingCloudKitDocumentDatabase()
    let probe = SecurityScopeProbe()
    let store = CloudKitImportedDocumentStore(
        database: database,
        stagingRootURL: root.appendingPathComponent("staging", isDirectory: true),
        startSecurityScopedAccess: { url in probe.start(url) },
        stopSecurityScopedAccess: { url in probe.stop(url) },
        fileCopier: { source, destination in
            probe.recordCopy()
            try FileManager.default.copyItem(at: source, to: destination)
        },
        applyCompleteFileProtection: { url in probe.recordProtection(url) }
    )
    let processed = ProcessedImport(
        output: #"{"sourceSummary":{"fileName":"TOKEN_FILENAME"}}"#,
        documentDate: "2026-07-05"
    )
    let receipt = HealthKitImportReceipt(
        objects: [
            HealthKitImportedObjectReference(
                externalUUID: UUID(uuidString: "84A4772E-6B98-4D51-BB94-F86CB51668DA")!,
                typeIdentifier: "HKQuantityTypeIdentifier.height"
            )
        ]
    )

    let stored = try await store.store(
        fileAt: source,
        processedImport: processed,
        healthKitImportReceipt: receipt,
        uploadedAt: Date(timeIntervalSince1970: 1_000)
    )
    let snapshot = try #require(await database.snapshot())

    #expect(probe.starts == 1)
    #expect(probe.stops == 1)
    #expect(probe.scopeWasActiveDuringCopy)
    #expect(probe.protectedPaths.contains(snapshot.assetPath))
    #expect(!snapshot.assetPath.contains("report"))
    #expect(snapshot.assetData == sourceData)
    #expect(!FileManager.default.fileExists(atPath: snapshot.assetPath))
    #expect(snapshot.recordType == "HealthDocument")
    #expect(snapshot.normalFieldKeys == ["documentAsset"])
    #expect(Set(snapshot.encryptedFieldKeys) == [
        "contentLength", "contentSHA256", "documentDate", "documentType", "extractionJSON", "fileName",
        "healthKitReceiptJSON", "uploadedAt"
    ])
    #expect(snapshot.contentLength == Int64(sourceData.count))
    #expect(snapshot.fileName == "Geoffrey's Résumé 2026.pdf")
    #expect(snapshot.documentDate == "2026-07-05")
    #expect(snapshot.extractionJSON == processed.output)
    #expect(snapshot.healthKitReceiptJSON?.contains("HKQuantityTypeIdentifier.height") == true)
    #expect(stored.id.uuidString == snapshot.recordName)
    #expect(stored.fileName == "Geoffrey's Résumé 2026.pdf")
    #expect(stored.processedOutput == processed.output)
    #expect(stored.healthKitImportReceipt == receipt)
}

@Test func cloudKitArchiveBalancesSecurityScopeAndRemovesStagingWhenSaveFails() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let source = root.appendingPathComponent("report.html")
    try Data("private document".utf8).write(to: source)
    let probe = SecurityScopeProbe()
    let database = RecordingCloudKitDocumentDatabase(saveError: StoreTestError.saveFailed)
    let store = CloudKitImportedDocumentStore(
        database: database,
        stagingRootURL: root.appendingPathComponent("staging", isDirectory: true),
        startSecurityScopedAccess: { url in probe.start(url) },
        stopSecurityScopedAccess: { url in probe.stop(url) },
        fileCopier: { source, destination in
            probe.recordCopy()
            try FileManager.default.copyItem(at: source, to: destination)
        },
        applyCompleteFileProtection: { url in probe.recordProtection(url) }
    )

    await #expect(throws: StoreTestError.saveFailed) {
        try await store.store(
            fileAt: source,
            processedImport: ProcessedImport(output: "{}", documentDate: nil)
        )
    }

    #expect(probe.starts == 1)
    #expect(probe.stops == 1)
    #expect(probe.scopeWasActiveDuringCopy)
    let protectedPath = try #require(probe.protectedPaths.last)
    #expect(!FileManager.default.fileExists(atPath: protectedPath))
}

@Test func cloudKitDuplicateCheckRejectsIdenticalBytesBeforeSavingAndRemovesStaging() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let data = Data("same private document".utf8)
    let source = root.appendingPathComponent("renamed-copy.pdf")
    try data.write(to: source)
    let existing = duplicateRecord(fileName: "original.pdf", data: data)
    let database = RecordingCloudKitDocumentDatabase(recordsToReturn: [existing])
    let probe = SecurityScopeProbe()
    let store = CloudKitImportedDocumentStore(
        database: database,
        stagingRootURL: root.appendingPathComponent("staging", isDirectory: true),
        startSecurityScopedAccess: { url in probe.start(url) },
        stopSecurityScopedAccess: { url in probe.stop(url) },
        fileCopier: { source, destination in
            probe.recordCopy()
            try FileManager.default.copyItem(at: source, to: destination)
        },
        applyCompleteFileProtection: { url in probe.recordProtection(url) }
    )

    await #expect(throws: DuplicateDocumentError(existingFileName: "original.pdf")) {
        try await store.assertNotDuplicate(fileAt: source)
    }

    #expect(await database.snapshot() == nil)
    #expect(probe.starts == 1)
    #expect(probe.stops == 1)
    let stagedPath = try #require(probe.protectedPaths.last)
    #expect(!FileManager.default.fileExists(atPath: stagedPath))
}

@Test func cloudKitDuplicateCheckRequiresMatchingDigestAndSupportsLegacyLengthMetadata() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let sourceData = Data("AAAA".utf8)
    let source = root.appendingPathComponent("report.pdf")
    try sourceData.write(to: source)
    let sameLengthDifferentDigest = duplicateRecord(
        fileName: "different.pdf",
        data: Data("BBBB".utf8)
    )
    let nonDuplicateStore = cloudKitTestStore(
        database: RecordingCloudKitDocumentDatabase(recordsToReturn: [sameLengthDifferentDigest])
    )
    try await nonDuplicateStore.assertNotDuplicate(fileAt: source)

    let mismatchedLength = duplicateRecord(fileName: "wrong-length.pdf", data: sourceData)
    mismatchedLength.encryptedValues["contentLength"] = NSNumber(value: Int64(sourceData.count + 1))
    let mismatchedLengthStore = cloudKitTestStore(
        database: RecordingCloudKitDocumentDatabase(recordsToReturn: [mismatchedLength])
    )
    try await mismatchedLengthStore.assertNotDuplicate(fileAt: source)

    let legacy = duplicateRecord(fileName: "legacy.pdf", data: sourceData, includeLength: false)
    let legacyStore = cloudKitTestStore(
        database: RecordingCloudKitDocumentDatabase(recordsToReturn: [legacy])
    )
    await #expect(throws: DuplicateDocumentError(existingFileName: "legacy.pdf")) {
        try await legacyStore.assertNotDuplicate(fileAt: source)
    }

    let malformedLegacy = duplicateRecord(fileName: "malformed.pdf", data: sourceData, includeLength: false)
    malformedLegacy.encryptedValues["contentLength"] = "not-a-number" as NSString
    let malformedStore = cloudKitTestStore(
        database: RecordingCloudKitDocumentDatabase(recordsToReturn: [malformedLegacy])
    )
    await #expect(throws: DuplicateDocumentError(existingFileName: "malformed.pdf")) {
        try await malformedStore.assertNotDuplicate(fileAt: source)
    }
}

@Test func cloudKitDuplicateCheckPropagatesQueryFailureAndRemovesStaging() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let source = root.appendingPathComponent("report.pdf")
    try Data("private document".utf8).write(to: source)
    let probe = SecurityScopeProbe()
    let store = CloudKitImportedDocumentStore(
        database: RecordingCloudKitDocumentDatabase(recordsError: .recordMissing),
        stagingRootURL: root.appendingPathComponent("staging", isDirectory: true),
        startSecurityScopedAccess: { url in probe.start(url) },
        stopSecurityScopedAccess: { url in probe.stop(url) },
        fileCopier: { source, destination in
            probe.recordCopy()
            try FileManager.default.copyItem(at: source, to: destination)
        },
        applyCompleteFileProtection: { url in probe.recordProtection(url) }
    )

    await #expect(throws: StoreTestError.recordMissing) {
        try await store.assertNotDuplicate(fileAt: source)
    }

    #expect(probe.starts == 1)
    #expect(probe.stops == 1)
    let stagedPath = try #require(probe.protectedPaths.last)
    #expect(!FileManager.default.fileExists(atPath: stagedPath))
}

@Test func cloudKitStoreSerializesConcurrentIdenticalArchiveAttempts() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("report.pdf")
    try Data("same private document".utf8).write(to: source)

    let saveStarted = AsyncSignal()
    let releaseSave = AsyncSignal()
    let database = DuplicateSaveRaceCloudKitDocumentDatabase(
        saveStarted: saveStarted,
        releaseSave: releaseSave
    )
    let store = CloudKitImportedDocumentStore(
        database: database,
        stagingRootURL: root.appendingPathComponent("staging", isDirectory: true),
        startSecurityScopedAccess: { _ in false },
        stopSecurityScopedAccess: { _ in },
        fileCopier: { source, destination in
            try FileManager.default.copyItem(at: source, to: destination)
        },
        applyCompleteFileProtection: { _ in }
    )
    let first = Task {
        try await store.store(
            fileAt: source,
            processedImport: ProcessedImport(output: "{}", documentDate: nil)
        )
    }
    await saveStarted.wait()
    let second = Task {
        try await store.store(
            fileAt: source,
            processedImport: ProcessedImport(output: "{}", documentDate: nil)
        )
    }

    await #expect(throws: DuplicateDocumentError(existingFileName: nil)) {
        try await second.value
    }
    await releaseSave.signal()
    _ = try await first.value
    #expect(await database.saveCount() == 1)
}

@Test func cloudKitArchiveRollsBackARecordWhenCancellationArrivesDuringSave() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let source = root.appendingPathComponent("private.pdf")
    try Data("private document".utf8).write(to: source)
    let saveStarted = AsyncSignal()
    let releaseSave = AsyncSignal()
    let database = CancellationRaceCloudKitDocumentDatabase(
        saveStarted: saveStarted,
        releaseSave: releaseSave
    )
    let store = CloudKitImportedDocumentStore(
        database: database,
        stagingRootURL: root.appendingPathComponent("staging", isDirectory: true),
        startSecurityScopedAccess: { _ in true },
        stopSecurityScopedAccess: { _ in },
        fileCopier: { source, destination in
            try FileManager.default.copyItem(at: source, to: destination)
        },
        applyCompleteFileProtection: { _ in }
    )
    let task = Task {
        try await store.store(
            fileAt: source,
            processedImport: ProcessedImport(output: "{}", documentDate: nil)
        )
    }

    await saveStarted.wait()
    task.cancel()
    await releaseSave.signal()

    await #expect(throws: CancellationError.self) {
        try await task.value
    }
    let snapshot = await database.snapshot()
    #expect(snapshot.savedRecordName != nil)
    #expect(snapshot.deletedRecordNames == [snapshot.savedRecordName].compactMap { $0 })
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("staging").path).isEmpty)
    #expect(FileManager.default.fileExists(atPath: source.path))
}

@Test func cloudKitArchiveCoordinatorDoesNotStartStorageForAnAlreadyCancelledImport() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let source = root.appendingPathComponent("private.pdf")
    try Data("private document".utf8).write(to: source)
    let database = RecordingCloudKitDocumentDatabase()
    let store = CloudKitImportedDocumentStore(
        database: database,
        stagingRootURL: root.appendingPathComponent("staging", isDirectory: true),
        startSecurityScopedAccess: { _ in true },
        stopSecurityScopedAccess: { _ in },
        fileCopier: { source, destination in
            try FileManager.default.copyItem(at: source, to: destination)
        },
        applyCompleteFileProtection: { _ in }
    )
    let ready = AsyncSignal()
    let proceed = AsyncSignal()
    let task = Task {
        await ready.signal()
        await proceed.wait()
        return try await CloudKitImportArchiveCoordinator.archive(
            ProcessedImport(output: "{}", documentDate: nil),
            originalFileURL: source,
            store: store
        )
    }

    await ready.wait()
    task.cancel()
    await proceed.signal()

    await #expect(throws: CancellationError.self) {
        try await task.value
    }
    #expect(await database.snapshot() == nil)
}

@Test func cloudKitRetrievalVerifiesIntegrityAndProtectsTheLocalPreview() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let assetURL = root.appendingPathComponent("cloud-asset")
    let assetData = Data("verified private document".utf8)
    try assetData.write(to: assetURL)
    let id = UUID()
    let record = CKRecord(
        recordType: CloudKitImportedDocumentStore.recordType,
        recordID: CKRecord.ID(recordName: id.uuidString)
    )
    record["documentAsset"] = CKAsset(fileURL: assetURL)
    record.encryptedValues["fileName"] = "Geoffrey's Résumé 2026.pdf" as NSString
    record.encryptedValues["documentType"] = "pdf" as NSString
    record.encryptedValues["contentSHA256"] = sha256(assetData) as NSString
    let probe = SecurityScopeProbe()
    let store = CloudKitImportedDocumentStore(
        database: RecordingCloudKitDocumentDatabase(recordToFetch: record),
        stagingRootURL: root.appendingPathComponent("staging", isDirectory: true),
        startSecurityScopedAccess: { _ in false },
        stopSecurityScopedAccess: { _ in },
        fileCopier: { source, destination in
            try FileManager.default.copyItem(at: source, to: destination)
        },
        applyCompleteFileProtection: { url in probe.recordProtection(url) }
    )

    let retrieved = try await store.retrieve(
        id: id,
        to: root.appendingPathComponent("preview", isDirectory: true)
    )

    #expect(retrieved.lastPathComponent == "Geoffrey's Résumé 2026.pdf")
    #expect(try Data(contentsOf: retrieved) == assetData)
    #expect(probe.protectedPaths == [retrieved.path])
}

@Test func cloudKitRetrievalDeletesAFileThatFailsIntegrityValidation() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let assetURL = root.appendingPathComponent("cloud-asset")
    try Data("changed document".utf8).write(to: assetURL)
    let id = UUID()
    let record = CKRecord(
        recordType: CloudKitImportedDocumentStore.recordType,
        recordID: CKRecord.ID(recordName: id.uuidString)
    )
    record["documentAsset"] = CKAsset(fileURL: assetURL)
    record.encryptedValues["documentType"] = "pdf" as NSString
    record.encryptedValues["contentSHA256"] = String(repeating: "0", count: 64) as NSString
    let destinationDirectory = root.appendingPathComponent("preview", isDirectory: true)
    let store = CloudKitImportedDocumentStore(
        database: RecordingCloudKitDocumentDatabase(recordToFetch: record),
        stagingRootURL: root.appendingPathComponent("staging", isDirectory: true),
        startSecurityScopedAccess: { _ in false },
        stopSecurityScopedAccess: { _ in },
        fileCopier: { source, destination in
            try FileManager.default.copyItem(at: source, to: destination)
        },
        applyCompleteFileProtection: { _ in }
    )

    await #expect(
        throws: CloudKitImportedDocumentStoreError.contentDigestMismatch
    ) {
        try await store.retrieve(id: id, to: destinationDirectory)
    }
    #expect(
        !FileManager.default.fileExists(
            atPath: destinationDirectory.appendingPathComponent("Health document.pdf").path
        )
    )
}

@Test func cloudKitScanSortsPrivateRecordsAndReportsIncompleteEncryptedMetadata() async throws {
    let newerID = UUID()
    let olderID = UUID()
    let newer = cloudKitListingRecord(
        id: newerID,
        documentType: "pdf",
        documentDate: "2026-07-05",
        uploadedAt: Date(timeIntervalSince1970: 2)
    )
    let receipt = HealthKitImportReceipt(
        objects: [
            HealthKitImportedObjectReference(
                externalUUID: UUID(),
                typeIdentifier: "HKQuantityTypeIdentifier.height"
            )
        ]
    )
    newer.encryptedValues["healthKitReceiptJSON"] = String(
        data: try JSONEncoder().encode(receipt),
        encoding: .utf8
    )! as NSString
    let older = cloudKitListingRecord(
        id: olderID,
        documentType: "html",
        documentDate: nil,
        uploadedAt: Date(timeIntervalSince1970: 1)
    )
    let incomplete = CKRecord(
        recordType: CloudKitImportedDocumentStore.recordType,
        recordID: CKRecord.ID(recordName: UUID().uuidString)
    )
    let database = RecordingCloudKitDocumentDatabase(recordsToReturn: [older, incomplete, newer])
    let store = cloudKitTestStore(database: database)

    let listing = try await store.scan()

    #expect(listing.files.map(\.id) == [newerID, olderID])
    #expect(listing.files.map(\.fileName) == ["Health document.pdf", "Health document.html"])
    #expect(listing.files.allSatisfy { $0.contentLength == 1 })
    #expect(listing.files.allSatisfy { $0.processedOutput == #"{"validation":{"summary":{}}}"# })
    #expect(listing.files.first?.healthKitImportReceipt == receipt)
    #expect(listing.files.last?.healthKitImportReceipt == nil)
    #expect(listing.issues.count == 1)
    #expect(listing.issues.first?.message.contains("missing required metadata") == true)
}

@Test func cloudKitScanPreservesDuplicateCanonicalNamesAndFallsBackForLegacyMetadata() async throws {
    let canonicalName = "Annual check – José.pdf"
    let canonicalOne = cloudKitListingRecord(
        id: UUID(),
        fileName: canonicalName,
        documentType: "pdf",
        documentDate: nil,
        uploadedAt: Date(timeIntervalSince1970: 4)
    )
    let canonicalTwo = cloudKitListingRecord(
        id: UUID(),
        fileName: canonicalName,
        documentType: "pdf",
        documentDate: nil,
        uploadedAt: Date(timeIntervalSince1970: 3)
    )
    let tokenized = cloudKitListingRecord(
        id: UUID(),
        fileName: "TOKEN_FILENAME_AAAA",
        documentType: "html",
        documentDate: nil,
        uploadedAt: Date(timeIntervalSince1970: 2)
    )
    let generic = cloudKitListingRecord(
        id: UUID(),
        fileName: "Health document.pdf",
        documentType: "pdf",
        documentDate: nil,
        uploadedAt: Date(timeIntervalSince1970: 1)
    )
    let emptyLegacy = cloudKitListingRecord(
        id: UUID(),
        fileName: "",
        documentType: "",
        documentDate: nil,
        uploadedAt: Date(timeIntervalSince1970: 0)
    )
    let store = cloudKitTestStore(
        database: RecordingCloudKitDocumentDatabase(
            recordsToReturn: [emptyLegacy, generic, tokenized, canonicalTwo, canonicalOne]
        )
    )

    let firstListing = try await store.scan()
    let secondListing = try await store.scan()

    #expect(firstListing.files.map(\.fileName) == [
        canonicalName,
        canonicalName,
        "Health document.html",
        "Health document.pdf",
        "Health document"
    ])
    #expect(secondListing.files.map(\.fileName) == firstListing.files.map(\.fileName))
}

@Test func cloudKitScanQuarantinesMalformedHealthKitReceiptsWithoutHidingOtherRecords() async throws {
    let valid = cloudKitListingRecord(
        id: UUID(),
        fileName: "valid.pdf",
        documentType: "pdf",
        documentDate: nil,
        uploadedAt: Date(timeIntervalSince1970: 2)
    )
    let malformed = cloudKitListingRecord(
        id: UUID(),
        fileName: "malformed.pdf",
        documentType: "pdf",
        documentDate: nil,
        uploadedAt: Date(timeIntervalSince1970: 1)
    )
    malformed.encryptedValues["healthKitReceiptJSON"] = "not-json" as NSString
    let store = cloudKitTestStore(
        database: RecordingCloudKitDocumentDatabase(recordsToReturn: [malformed, valid])
    )

    let listing = try await store.scan()

    #expect(listing.files.map(\.id) == [UUID(uuidString: valid.recordID.recordName)!])
    #expect(listing.issues.count == 1)
    #expect(listing.issues[0].message.contains("receipt") == true)
}

@Test func cloudKitDestinationContainmentRejectsTraversalBeforeFileAccess() throws {
    let destinationDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)

    #expect(throws: CloudKitImportedDocumentStoreError.self) {
        try CloudKitImportedDocumentStore.containedDestinationURL(
            named: "../outside.pdf",
            in: destinationDirectory
        )
    }
}

@Test func cloudKitRetrievalSanitizesUntrustedArchivedLeafNamesAndKeepsContainment() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let assetURL = root.appendingPathComponent("cloud-asset")
    let assetData = Data("private document".utf8)
    try assetData.write(to: assetURL)
    let id = UUID()
    let record = CKRecord(
        recordType: CloudKitImportedDocumentStore.recordType,
        recordID: CKRecord.ID(recordName: id.uuidString)
    )
    record["documentAsset"] = CKAsset(fileURL: assetURL)
    record.encryptedValues["fileName"] = "../../Patient:\nReport.pdf" as NSString
    record.encryptedValues["documentType"] = "pdf" as NSString
    record.encryptedValues["contentSHA256"] = sha256(assetData) as NSString
    let destinationDirectory = root.appendingPathComponent("preview", isDirectory: true)
    let store = cloudKitTestStore(
        database: RecordingCloudKitDocumentDatabase(recordToFetch: record)
    )

    let retrieved = try await store.retrieve(id: id, to: destinationDirectory)

    #expect(retrieved.deletingLastPathComponent().standardizedFileURL == destinationDirectory.standardizedFileURL)
    #expect(retrieved.lastPathComponent == ".._.._Patient__Report.pdf")
    #expect(try Data(contentsOf: retrieved) == assetData)
}

@Test func cloudKitDeleteUsesThePrivateRecordIdentifier() async throws {
    let database = RecordingCloudKitDocumentDatabase()
    let store = cloudKitTestStore(database: database)
    let id = UUID()

    try await store.delete(id: id)

    #expect(await database.deletedRecordNames() == [id.uuidString])
}

@Test func cloudKitRemoveOriginalKeepsEncryptedExtractionAndMakesTheAssetUnavailable() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let id = UUID()
    let assetURL = root.appendingPathComponent("asset")
    try Data("private document".utf8).write(to: assetURL)
    let record = cloudKitListingRecord(
        id: id,
        documentType: "pdf",
        documentDate: "2026-07-05",
        uploadedAt: Date(timeIntervalSince1970: 1)
    )
    record["documentAsset"] = CKAsset(fileURL: assetURL)
    let database = RecordingCloudKitDocumentDatabase(recordToFetch: record)
    let store = cloudKitTestStore(database: database)
    let removedAt = Date(timeIntervalSince1970: 2)

    let updated = try await store.removeOriginal(id: id, removedAt: removedAt)

    #expect(!updated.hasOriginal)
    #expect(updated.originalRemovedAt == removedAt)
    #expect(updated.processedOutput == #"{"validation":{"summary":{}}}"#)
    let savedRecord = try await database.record(for: CKRecord.ID(recordName: id.uuidString))
    #expect(savedRecord["documentAsset"] == nil)
    #expect(savedRecord.encryptedValues["originalRemovedAt"] as? Date == removedAt)
    #expect(savedRecord.encryptedValues["extractionJSON"] as? String == updated.processedOutput)
    do {
        _ = try await store.retrieve(id: id, to: root.appendingPathComponent("preview"))
        Issue.record("Retrieving a removed original should fail.")
    } catch let error as CloudKitImportedDocumentStoreError {
        #expect(error == .originalRemoved)
    }
}

@Test func cloudKitRemoveOriginalRejectsARecordWithoutEncryptedExtraction() async throws {
    let id = UUID()
    let record = cloudKitListingRecord(
        id: id,
        documentType: "pdf",
        documentDate: "2026-07-05",
        uploadedAt: Date(timeIntervalSince1970: 1)
    )
    record.encryptedValues["extractionJSON"] = nil
    let store = cloudKitTestStore(
        database: RecordingCloudKitDocumentDatabase(recordToFetch: record)
    )

    await #expect(throws: CloudKitImportedDocumentStoreError.invalidRecord(id.uuidString)) {
        try await store.removeOriginal(id: id)
    }
}

@Test func cloudKitArchiveCoordinatorPreservesExtractionWhenPrivateSaveFails() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("private.pdf")
    try Data("private".utf8).write(to: source)
    let processed = ProcessedImport(output: "{}", documentDate: nil)
    let store = CloudKitImportedDocumentStore(
        database: RecordingCloudKitDocumentDatabase(saveError: StoreTestError.saveFailed),
        stagingRootURL: root.appendingPathComponent("staging", isDirectory: true),
        startSecurityScopedAccess: { _ in true },
        stopSecurityScopedAccess: { _ in },
        fileCopier: { source, destination in
            try FileManager.default.copyItem(at: source, to: destination)
        },
        applyCompleteFileProtection: { _ in }
    )

    let result = try await CloudKitImportArchiveCoordinator.archive(
        processed,
        originalFileURL: source,
        store: store
    )

    #expect(result.processedImport.output == processed.output)
    #expect(result.storedFile == nil)
    #expect(result.archiveWarning?.contains("private iCloud database") == true)
}

@Test func cloudKitArchiveCoordinatorDoesNotDowngradeDuplicateRejectionToAWarning() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let data = Data("duplicate".utf8)
    let source = root.appendingPathComponent("copy.pdf")
    try data.write(to: source)
    let store = CloudKitImportedDocumentStore(
        database: RecordingCloudKitDocumentDatabase(
            recordsToReturn: [duplicateRecord(fileName: "original.pdf", data: data)]
        ),
        stagingRootURL: root.appendingPathComponent("staging", isDirectory: true),
        startSecurityScopedAccess: { _ in false },
        stopSecurityScopedAccess: { _ in },
        fileCopier: { source, destination in
            try FileManager.default.copyItem(at: source, to: destination)
        },
        applyCompleteFileProtection: { _ in }
    )

    await #expect(throws: DuplicateDocumentError(existingFileName: "original.pdf")) {
        try await CloudKitImportArchiveCoordinator.archive(
            ProcessedImport(output: "{}", documentDate: nil),
            originalFileURL: source,
            store: store
        )
    }
}

@Test func cloudKitArchiveRequiresAStoredDeletionReceiptAfterHealthKitWrites() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("private.pdf")
    try Data("private".utf8).write(to: source)
    let store = CloudKitImportedDocumentStore(
        database: RecordingCloudKitDocumentDatabase(saveError: StoreTestError.saveFailed),
        stagingRootURL: root.appendingPathComponent("staging", isDirectory: true),
        startSecurityScopedAccess: { _ in true },
        stopSecurityScopedAccess: { _ in },
        fileCopier: { source, destination in
            try FileManager.default.copyItem(at: source, to: destination)
        },
        applyCompleteFileProtection: { _ in }
    )
    let receipt = HealthKitImportReceipt(
        objects: [
            HealthKitImportedObjectReference(
                externalUUID: UUID(),
                typeIdentifier: "HKQuantityTypeIdentifier.height"
            )
        ]
    )

    do {
        _ = try await CloudKitImportArchiveCoordinator.archive(
            ProcessedImport(output: "{}", documentDate: nil),
            originalFileURL: source,
            healthKitImportReceipt: receipt,
            store: store
        )
        Issue.record("Expected a required receipt archive failure")
    } catch let error as CloudKitImportedDocumentStoreError {
        guard case .healthKitReceiptNotArchived = error else {
            Issue.record("Expected healthKitReceiptNotArchived, got \(error)")
            return
        }
        #expect(error.localizedDescription.contains("retry") == true)
    }
}

@Test func cloudKitStoreErrorsHavePrivateUserFacingDescriptions() {
    let errors: [CloudKitImportedDocumentStoreError] = [
        .invalidRecord("record"),
        .originalRemoved,
        .destinationExists("/private/path"),
        .contentDigestMismatch,
        .invalidHealthKitReceipt,
        .healthKitReceiptNotArchived("save failed")
    ]

    #expect(errors.allSatisfy { $0.errorDescription?.isEmpty == false })
}

@Test func cloudKitRetrievalRejectsIncompleteRecordsAndExistingDestinations() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let id = UUID()
    let incomplete = CKRecord(
        recordType: CloudKitImportedDocumentStore.recordType,
        recordID: CKRecord.ID(recordName: id.uuidString)
    )
    let incompleteStore = CloudKitImportedDocumentStore(
        database: RecordingCloudKitDocumentDatabase(recordToFetch: incomplete),
        stagingRootURL: root.appendingPathComponent("staging", isDirectory: true),
        startSecurityScopedAccess: { _ in false },
        stopSecurityScopedAccess: { _ in },
        fileCopier: { source, destination in
            try FileManager.default.copyItem(at: source, to: destination)
        },
        applyCompleteFileProtection: { _ in }
    )
    await #expect(throws: CloudKitImportedDocumentStoreError.invalidRecord(id.uuidString)) {
        try await incompleteStore.retrieve(id: id, to: root.appendingPathComponent("incomplete"))
    }

    let assetURL = root.appendingPathComponent("asset")
    let assetData = Data("document".utf8)
    try assetData.write(to: assetURL)
    let complete = CKRecord(
        recordType: CloudKitImportedDocumentStore.recordType,
        recordID: CKRecord.ID(recordName: id.uuidString)
    )
    complete["documentAsset"] = CKAsset(fileURL: assetURL)
    complete.encryptedValues["documentType"] = "pdf" as NSString
    complete.encryptedValues["contentSHA256"] = sha256(assetData) as NSString
    let destinationDirectory = root.appendingPathComponent("existing", isDirectory: true)
    try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
    let existing = destinationDirectory.appendingPathComponent("Health document.pdf")
    try Data().write(to: existing)
    let completeStore = CloudKitImportedDocumentStore(
        database: RecordingCloudKitDocumentDatabase(recordToFetch: complete),
        stagingRootURL: root.appendingPathComponent("staging", isDirectory: true),
        startSecurityScopedAccess: { _ in false },
        stopSecurityScopedAccess: { _ in },
        fileCopier: { source, destination in
            try FileManager.default.copyItem(at: source, to: destination)
        },
        applyCompleteFileProtection: { _ in }
    )
    await #expect(throws: CloudKitImportedDocumentStoreError.destinationExists(existing.path)) {
        try await completeStore.retrieve(id: id, to: destinationDirectory)
    }
}

@Test func cloudKitArchiveCoordinatorReturnsItsSuccessfulPrivateRecord() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("original.pdf")
    try Data("private".utf8).write(to: source)
    let processed = ProcessedImport(output: "{}", documentDate: "2026-07-05")
    let store = CloudKitImportedDocumentStore(
        database: RecordingCloudKitDocumentDatabase(),
        stagingRootURL: root.appendingPathComponent("staging", isDirectory: true),
        startSecurityScopedAccess: { _ in false },
        stopSecurityScopedAccess: { _ in },
        fileCopier: { source, destination in
            try FileManager.default.copyItem(at: source, to: destination)
        },
        applyCompleteFileProtection: { _ in }
    )

    let result = try await CloudKitImportArchiveCoordinator.archive(
        processed,
        originalFileURL: source,
        store: store
    )

    #expect(result.storedFile?.fileName == "original.pdf")
    #expect(result.archiveWarning == nil)
}

@Test func cloudKitQueryPagerCollectsEveryPageInOrder() async throws {
    let firstRecord = CKRecord(recordType: "Test")
    let secondRecord = CKRecord(recordType: "Test")

    let records = try await CloudKitQueryPager.collect {
        CloudKitQueryPage(records: [firstRecord], cursor: 1)
    } next: { cursor in
        #expect(cursor == 1)
        return CloudKitQueryPage(records: [secondRecord], cursor: Optional<Int>.none)
    }

    #expect(records.map(\.recordID) == [firstRecord.recordID, secondRecord.recordID])
}

@Test func cloudKitPrivateDatabaseClientDelegatesItsTestableBoundary() async throws {
    let savedRecord = CKRecord(recordType: "Test")
    let fetchedRecord = CKRecord(recordType: "Test")
    let probe = DatabaseClientOperationProbe()
    let client = CloudKitPrivateDatabaseClient(
        save: { record in
            await probe.recordSave(record.recordID)
            return savedRecord
        },
        records: { _, keys in
            await probe.recordListing(keys)
            return [savedRecord]
        },
        record: { id in
            await probe.recordFetch(id)
            return fetchedRecord
        },
        delete: { id in
            await probe.recordDelete(id)
        }
    )

    #expect(try await client.save(savedRecord).recordID == savedRecord.recordID)
    #expect(
        try await client.records(
            matching: CKQuery(recordType: "Test", predicate: NSPredicate(value: true)),
            desiredKeys: ["documentType"]
        ).map(\.recordID) == [savedRecord.recordID]
    )
    #expect(try await client.record(for: fetchedRecord.recordID).recordID == fetchedRecord.recordID)
    try await client.deleteRecord(withID: fetchedRecord.recordID)
    #expect(await probe.snapshot() == DatabaseClientOperationSnapshot(
        savedID: savedRecord.recordID,
        listingKeys: ["documentType"],
        fetchedID: fetchedRecord.recordID,
        deletedID: fetchedRecord.recordID
    ))

    let failedID = CKRecord.ID(recordName: "failed")
    let successful = CloudKitPrivateDatabaseClient.successfulRecords([
        (savedRecord.recordID, .success(savedRecord)),
        (failedID, .failure(StoreTestError.saveFailed))
    ])
    #expect(successful.map(\.recordID) == [savedRecord.recordID])
}

@Test func cloudKitDefaultStoreConstructionDefersEntitlementBoundContainerAccess() {
    _ = CloudKitImportedDocumentStore()
    #expect(CloudKitImportedDocumentStore.recordType == "HealthDocument")
}

private actor RecordingCloudKitDocumentDatabase: CloudKitDocumentDatabase {
    private let saveError: StoreTestError?
    private let recordsError: StoreTestError?
    private var recordToFetch: CKRecord?
    private let recordsToReturn: [CKRecord]
    private var savedSnapshot: SavedRecordSnapshot?
    private var deletedNames: [String] = []

    init(
        saveError: StoreTestError? = nil,
        recordsError: StoreTestError? = nil,
        recordToFetch: CKRecord? = nil,
        recordsToReturn: [CKRecord] = []
    ) {
        self.saveError = saveError
        self.recordsError = recordsError
        self.recordToFetch = recordToFetch
        self.recordsToReturn = recordsToReturn
    }

    func save(_ record: CKRecord) async throws -> CKRecord {
        if let saveError {
            throw saveError
        }
        if let asset = record["documentAsset"] as? CKAsset,
           let assetURL = asset.fileURL {
            let encryptedFieldKeys = record.encryptedValues.allKeys().sorted()
            savedSnapshot = SavedRecordSnapshot(
                recordType: record.recordType,
                recordName: record.recordID.recordName,
                normalFieldKeys: Array(Set(record.allKeys()).subtracting(encryptedFieldKeys)).sorted(),
                encryptedFieldKeys: encryptedFieldKeys,
                fileName: record.encryptedValues["fileName"] as? String,
                contentLength: (record.encryptedValues["contentLength"] as? NSNumber)?.int64Value,
                documentDate: record.encryptedValues["documentDate"] as? String,
                extractionJSON: record.encryptedValues["extractionJSON"] as? String,
                healthKitReceiptJSON: record.encryptedValues["healthKitReceiptJSON"] as? String,
                assetPath: assetURL.path,
                assetData: try Data(contentsOf: assetURL)
            )
        }
        recordToFetch = record
        return record
    }

    func records(matching query: CKQuery, desiredKeys: [CKRecord.FieldKey]) async throws -> [CKRecord] {
        if let recordsError {
            throw recordsError
        }
        return recordsToReturn
    }

    func record(for id: CKRecord.ID) async throws -> CKRecord {
        guard let recordToFetch else {
            throw StoreTestError.recordMissing
        }
        return recordToFetch
    }

    func deleteRecord(withID id: CKRecord.ID) async throws {
        deletedNames.append(id.recordName)
    }

    func snapshot() -> SavedRecordSnapshot? {
        savedSnapshot
    }

    func deletedRecordNames() -> [String] {
        deletedNames
    }
}

private actor CancellationRaceCloudKitDocumentDatabase: CloudKitDocumentDatabase {
    private let saveStarted: AsyncSignal
    private let releaseSave: AsyncSignal
    private var savedRecordName: String?
    private var deletedRecordNames: [String] = []

    init(saveStarted: AsyncSignal, releaseSave: AsyncSignal) {
        self.saveStarted = saveStarted
        self.releaseSave = releaseSave
    }

    func save(_ record: CKRecord) async throws -> CKRecord {
        await saveStarted.signal()
        await releaseSave.wait()
        savedRecordName = record.recordID.recordName
        return record
    }

    func records(matching query: CKQuery, desiredKeys: [CKRecord.FieldKey]) async throws -> [CKRecord] {
        []
    }

    func record(for id: CKRecord.ID) async throws -> CKRecord {
        throw StoreTestError.recordMissing
    }

    func deleteRecord(withID id: CKRecord.ID) async throws {
        deletedRecordNames.append(id.recordName)
    }

    func snapshot() -> CancellationRaceSnapshot {
        CancellationRaceSnapshot(
            savedRecordName: savedRecordName,
            deletedRecordNames: deletedRecordNames
        )
    }
}

private actor DuplicateSaveRaceCloudKitDocumentDatabase: CloudKitDocumentDatabase {
    private let saveStarted: AsyncSignal
    private let releaseSave: AsyncSignal
    private var saves = 0

    init(saveStarted: AsyncSignal, releaseSave: AsyncSignal) {
        self.saveStarted = saveStarted
        self.releaseSave = releaseSave
    }

    func save(_ record: CKRecord) async throws -> CKRecord {
        saves += 1
        await saveStarted.signal()
        await releaseSave.wait()
        return record
    }

    func records(matching query: CKQuery, desiredKeys: [CKRecord.FieldKey]) async throws -> [CKRecord] {
        []
    }

    func record(for id: CKRecord.ID) async throws -> CKRecord {
        throw StoreTestError.recordMissing
    }

    func deleteRecord(withID id: CKRecord.ID) async throws {}

    func saveCount() -> Int { saves }
}

private struct CancellationRaceSnapshot: Sendable {
    let savedRecordName: String?
    let deletedRecordNames: [String]
}

private struct SavedRecordSnapshot: Sendable {
    let recordType: String
    let recordName: String
    let normalFieldKeys: [String]
    let encryptedFieldKeys: [String]
    let fileName: String?
    let contentLength: Int64?
    let documentDate: String?
    let extractionJSON: String?
    let healthKitReceiptJSON: String?
    let assetPath: String
    let assetData: Data
}

private final class SecurityScopeProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var active = false
    private var startCount = 0
    private var stopCount = 0
    private var activeDuringCopy = false
    private var paths: [String] = []

    var starts: Int { lock.withLock { startCount } }
    var stops: Int { lock.withLock { stopCount } }
    var scopeWasActiveDuringCopy: Bool { lock.withLock { activeDuringCopy } }
    var protectedPaths: [String] { lock.withLock { paths } }

    func start(_ url: URL) -> Bool {
        lock.withLock {
            startCount += 1
            active = true
        }
        return true
    }

    func stop(_ url: URL) {
        lock.withLock {
            stopCount += 1
            active = false
        }
    }

    func recordCopy() {
        lock.withLock {
            activeDuringCopy = active
        }
    }

    func recordProtection(_ url: URL) {
        lock.withLock {
            paths.append(url.path)
        }
    }
}

private struct DatabaseClientOperationSnapshot: Equatable {
    let savedID: CKRecord.ID?
    let listingKeys: [CKRecord.FieldKey]
    let fetchedID: CKRecord.ID?
    let deletedID: CKRecord.ID?
}

private actor DatabaseClientOperationProbe {
    private var savedID: CKRecord.ID?
    private var listingKeys: [CKRecord.FieldKey] = []
    private var fetchedID: CKRecord.ID?
    private var deletedID: CKRecord.ID?

    func recordSave(_ id: CKRecord.ID) {
        savedID = id
    }

    func recordListing(_ keys: [CKRecord.FieldKey]) {
        listingKeys = keys
    }

    func recordFetch(_ id: CKRecord.ID) {
        fetchedID = id
    }

    func recordDelete(_ id: CKRecord.ID) {
        deletedID = id
    }

    func snapshot() -> DatabaseClientOperationSnapshot {
        DatabaseClientOperationSnapshot(
            savedID: savedID,
            listingKeys: listingKeys,
            fetchedID: fetchedID,
            deletedID: deletedID
        )
    }
}

private enum StoreTestError: Error, Equatable {
    case saveFailed
    case recordMissing
}

private func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

private func duplicateRecord(
    fileName: String,
    data: Data,
    includeLength: Bool = true
) -> CKRecord {
    let record = CKRecord(
        recordType: CloudKitImportedDocumentStore.recordType,
        recordID: CKRecord.ID(recordName: UUID().uuidString)
    )
    record.encryptedValues["fileName"] = fileName as NSString
    record.encryptedValues["documentType"] = "pdf" as NSString
    record.encryptedValues["contentSHA256"] = sha256(data) as NSString
    if includeLength {
        record.encryptedValues["contentLength"] = NSNumber(value: Int64(data.count))
    }
    return record
}

private func cloudKitListingRecord(
    id: UUID,
    fileName: String? = nil,
    documentType: String,
    documentDate: String?,
    uploadedAt: Date
) -> CKRecord {
    let record = CKRecord(
        recordType: CloudKitImportedDocumentStore.recordType,
        recordID: CKRecord.ID(recordName: id.uuidString)
    )
    if let fileName {
        record.encryptedValues["fileName"] = fileName as NSString
    }
    record.encryptedValues["documentType"] = documentType as NSString
    record.encryptedValues["uploadedAt"] = uploadedAt as NSDate
    record.encryptedValues["contentLength"] = NSNumber(value: Int64(1))
    record.encryptedValues["contentSHA256"] = String(repeating: "a", count: 64) as NSString
    record.encryptedValues["extractionJSON"] = #"{"validation":{"summary":{}}}"# as NSString
    if let documentDate {
        record.encryptedValues["documentDate"] = documentDate as NSString
    }
    return record
}

private func cloudKitTestStore(
    database: RecordingCloudKitDocumentDatabase
) -> CloudKitImportedDocumentStore {
    CloudKitImportedDocumentStore(
        database: database,
        stagingRootURL: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true),
        startSecurityScopedAccess: { _ in false },
        stopSecurityScopedAccess: { _ in },
        fileCopier: { source, destination in
            try FileManager.default.copyItem(at: source, to: destination)
        },
        applyCompleteFileProtection: { _ in }
    )
}
#endif
