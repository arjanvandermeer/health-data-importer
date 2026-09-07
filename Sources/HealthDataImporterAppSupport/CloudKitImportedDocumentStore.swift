import Foundation
import HealthDataImporterCore

#if canImport(CloudKit)
import CloudKit

protocol CloudKitDocumentDatabase: Sendable {
    func save(_ record: CKRecord) async throws -> CKRecord
    func records(matching query: CKQuery, desiredKeys: [CKRecord.FieldKey]) async throws -> [CKRecord]
    func record(for id: CKRecord.ID) async throws -> CKRecord
    func deleteRecord(withID id: CKRecord.ID) async throws
}

struct CloudKitQueryPage<Cursor>: @unchecked Sendable {
    let records: [CKRecord]
    let cursor: Cursor?
}

enum CloudKitQueryPager {
    static func collect<Cursor: Sendable>(
        first: @Sendable () async throws -> CloudKitQueryPage<Cursor>,
        next: @Sendable (Cursor) async throws -> CloudKitQueryPage<Cursor>
    ) async throws -> [CKRecord] {
        var records: [CKRecord] = []
        var page = try await first()
        records.append(contentsOf: page.records)
        while let cursor = page.cursor {
            page = try await next(cursor)
            records.append(contentsOf: page.records)
        }
        return records
    }
}

struct CloudKitPrivateDatabaseClient: CloudKitDocumentDatabase {
    typealias SaveOperation = @Sendable (CKRecord) async throws -> CKRecord
    typealias RecordsOperation = @Sendable (CKQuery, [CKRecord.FieldKey]) async throws -> [CKRecord]
    typealias RecordOperation = @Sendable (CKRecord.ID) async throws -> CKRecord
    typealias DeleteOperation = @Sendable (CKRecord.ID) async throws -> Void

    private let saveOperation: SaveOperation
    private let recordsOperation: RecordsOperation
    private let recordOperation: RecordOperation
    private let deleteOperation: DeleteOperation

    init(containerIdentifier: String) {
        let databaseProvider: @Sendable () -> CKDatabase = {
            let container = CKContainer(identifier: containerIdentifier)
            return container.privateCloudDatabase
        }
        self.saveOperation = { try await databaseProvider().save($0) }
        self.recordsOperation = { query, desiredKeys in
            let database = databaseProvider()
            return try await CloudKitQueryPager.collect {
                let page = try await database.records(
                    matching: query,
                    desiredKeys: desiredKeys,
                    resultsLimit: CKQueryOperation.maximumResults
                )
                return CloudKitQueryPage<CKQueryOperation.Cursor>(
                    records: Self.successfulRecords(page.matchResults),
                    cursor: page.queryCursor
                )
            } next: { (cursor: CKQueryOperation.Cursor) in
                let page = try await database.records(
                    continuingMatchFrom: cursor,
                    desiredKeys: desiredKeys,
                    resultsLimit: CKQueryOperation.maximumResults
                )
                return CloudKitQueryPage<CKQueryOperation.Cursor>(
                    records: Self.successfulRecords(page.matchResults),
                    cursor: page.queryCursor
                )
            }
        }
        self.recordOperation = { try await databaseProvider().record(for: $0) }
        self.deleteOperation = { _ = try await databaseProvider().deleteRecord(withID: $0) }
    }

    init(
        save: @escaping SaveOperation,
        records: @escaping RecordsOperation,
        record: @escaping RecordOperation,
        delete: @escaping DeleteOperation
    ) {
        self.saveOperation = save
        self.recordsOperation = records
        self.recordOperation = record
        self.deleteOperation = delete
    }

    func save(_ record: CKRecord) async throws -> CKRecord {
        try await saveOperation(record)
    }

    func records(matching query: CKQuery, desiredKeys: [CKRecord.FieldKey]) async throws -> [CKRecord] {
        try await recordsOperation(query, desiredKeys)
    }

    func record(for id: CKRecord.ID) async throws -> CKRecord {
        try await recordOperation(id)
    }

    func deleteRecord(withID id: CKRecord.ID) async throws {
        try await deleteOperation(id)
    }

    static func successfulRecords(
        _ matches: [(CKRecord.ID, Result<CKRecord, any Error>)]
    ) -> [CKRecord] {
        matches.compactMap { try? $0.1.get() }
    }
}

public actor CloudKitImportedDocumentStore {
    public static let containerIdentifier = "iCloud.com.arjanvandermeer.health-data-importer"
    public static let recordType = "HealthDocument"

    private enum Field {
        static let documentAsset = "documentAsset"
        static let fileName = "fileName"
        static let documentType = "documentType"
        static let documentDate = "documentDate"
        static let uploadedAt = "uploadedAt"
        static let contentLength = "contentLength"
        static let contentSHA256 = "contentSHA256"
        static let extractionJSON = "extractionJSON"
        static let originalRemovedAt = "originalRemovedAt"
        static let healthKitReceiptJSON = "healthKitReceiptJSON"

        static let listingKeys = [
            fileName,
            documentType,
            documentDate,
            uploadedAt,
            contentLength,
            contentSHA256,
            extractionJSON,
            originalRemovedAt,
            healthKitReceiptJSON
        ]
    }

    private let database: any CloudKitDocumentDatabase
    private let stagingRootURL: URL
    private let fileManager: FileManager
    private let startSecurityScopedAccess: @Sendable (URL) -> Bool
    private let stopSecurityScopedAccess: @Sendable (URL) -> Void
    private let fileCopier: @Sendable (URL, URL) throws -> Void
    private let applyCompleteFileProtection: @Sendable (URL) throws -> Void
    private var fingerprintsBeingStored: Set<DocumentFingerprint> = []
    private var unindexedRecordIDs: Set<CKRecord.ID> = []

    public init(
        containerIdentifier: String = CloudKitImportedDocumentStore.containerIdentifier,
        fileManager: FileManager = .default
    ) {
        self.database = CloudKitPrivateDatabaseClient(containerIdentifier: containerIdentifier)
        self.fileManager = fileManager
        self.stagingRootURL = Self.defaultStagingRoot(fileManager: fileManager)
        self.startSecurityScopedAccess = { $0.startAccessingSecurityScopedResource() }
        self.stopSecurityScopedAccess = { $0.stopAccessingSecurityScopedResource() }
        self.fileCopier = { source, destination in
            try FileManager.default.copyItem(at: source, to: destination)
        }
        self.applyCompleteFileProtection = { url in
            try FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.complete],
                ofItemAtPath: url.path
            )
        }
    }

    init(
        database: any CloudKitDocumentDatabase,
        stagingRootURL: URL,
        fileManager: FileManager = .default,
        startSecurityScopedAccess: @escaping @Sendable (URL) -> Bool,
        stopSecurityScopedAccess: @escaping @Sendable (URL) -> Void,
        fileCopier: @escaping @Sendable (URL, URL) throws -> Void,
        applyCompleteFileProtection: @escaping @Sendable (URL) throws -> Void
    ) {
        self.database = database
        self.stagingRootURL = stagingRootURL
        self.fileManager = fileManager
        self.startSecurityScopedAccess = startSecurityScopedAccess
        self.stopSecurityScopedAccess = stopSecurityScopedAccess
        self.fileCopier = fileCopier
        self.applyCompleteFileProtection = applyCompleteFileProtection
    }

    public func store(
        fileAt sourceURL: URL,
        processedImport: ProcessedImport,
        healthKitImportReceipt: HealthKitImportReceipt? = nil,
        uploadedAt: Date = Date()
    ) async throws -> StoredImportedFile {
        try Task.checkCancellation()
        let id = UUID()
        let stagedURL = try makeProtectedStagingCopy(of: sourceURL, id: id)
        defer { try? fileManager.removeItem(at: stagedURL) }

        let fingerprint = try DocumentFingerprint.read(from: stagedURL)
        guard fingerprintsBeingStored.insert(fingerprint).inserted else {
            throw DuplicateDocumentError(existingFileName: nil)
        }
        defer { fingerprintsBeingStored.remove(fingerprint) }
        if let duplicate = try await existingDocument(matching: fingerprint) {
            throw DuplicateDocumentError(existingFileName: duplicate.fileName)
        }
        let record = CKRecord(
            recordType: Self.recordType,
            recordID: CKRecord.ID(recordName: id.uuidString)
        )
        record[Field.documentAsset] = CKAsset(fileURL: stagedURL)
        let documentType = sourceURL.pathExtension.lowercased()
        let fileName = Self.canonicalDisplayName(
            sourceURL.lastPathComponent,
            documentType: documentType
        )
        record.encryptedValues[Field.fileName] = fileName as NSString
        record.encryptedValues[Field.documentType] = documentType as NSString
        if let documentDate = processedImport.documentDate {
            record.encryptedValues[Field.documentDate] = documentDate as NSString
        }
        record.encryptedValues[Field.uploadedAt] = uploadedAt as NSDate
        record.encryptedValues[Field.contentLength] = NSNumber(value: fingerprint.contentLength)
        record.encryptedValues[Field.contentSHA256] = fingerprint.sha256 as NSString
        record.encryptedValues[Field.extractionJSON] = processedImport.output as NSString
        if let healthKitImportReceipt {
            record.encryptedValues[Field.healthKitReceiptJSON] = try Self.receiptJSON(
                healthKitImportReceipt
            ) as NSString
        }

        try Task.checkCancellation()
        do {
            _ = try await database.save(record)
            try Task.checkCancellation()
        } catch {
            if error is CancellationError || Task.isCancelled {
                try? await database.deleteRecord(withID: record.recordID)
            }
            throw error
        }
        unindexedRecordIDs.insert(record.recordID)
        return StoredImportedFile(
            id: id,
            fileName: fileName,
            documentDate: processedImport.documentDate,
            uploadedAt: uploadedAt,
            storedFileName: id.uuidString,
            contentLength: fingerprint.contentLength,
            contentSHA256: fingerprint.sha256,
            processedOutput: processedImport.output,
            healthKitImportReceipt: healthKitImportReceipt
        )
    }

    public func assertNotDuplicate(fileAt sourceURL: URL) async throws {
        try Task.checkCancellation()
        let stagedURL = try makeProtectedStagingCopy(of: sourceURL, id: UUID())
        defer { try? fileManager.removeItem(at: stagedURL) }
        let fingerprint = try DocumentFingerprint.read(from: stagedURL)
        try Task.checkCancellation()
        if let duplicate = try await existingDocument(matching: fingerprint) {
            throw DuplicateDocumentError(existingFileName: duplicate.fileName)
        }
    }

    public func scan() async throws -> ImportedFileListing {
        // CloudKit queries may lag successful saves. Keep IDs only and fetch missing
        // records directly until the query index catches up; never cache document data.
        let pendingAtStart = unindexedRecordIDs
        var records = try await database.records(
            matching: CKQuery(recordType: Self.recordType, predicate: NSPredicate(value: true)),
            desiredKeys: Field.listingKeys
        )
        let indexedIDs = Set(records.map(\.recordID))
        for id in pendingAtStart.union(unindexedRecordIDs).subtracting(indexedIDs) {
            do {
                records.append(try await database.record(for: id))
            } catch let error as CKError where error.code == .unknownItem {
                // A deletion from this or another device must not leave a phantom row.
                unindexedRecordIDs.remove(id)
            }
        }
        unindexedRecordIDs.subtract(indexedIDs)
        var files: [StoredImportedFile] = []
        var issues: [ImportedFileStoreIssue] = []

        for record in records {
            guard let id = UUID(uuidString: record.recordID.recordName),
                  let documentType = record.encryptedValues[Field.documentType] as? String,
                  let uploadedAt = record.encryptedValues[Field.uploadedAt] as? Date,
                  let contentSHA256 = record.encryptedValues[Field.contentSHA256] as? String,
                  let extractionJSON = record.encryptedValues[Field.extractionJSON] as? String else {
                issues.append(
                    ImportedFileStoreIssue(
                        metadataFileName: record.recordID.recordName,
                        message: "An encrypted iCloud document record is missing required metadata."
                    )
                )
                continue
            }
            let receipt: HealthKitImportReceipt?
            do {
                receipt = try Self.receipt(from: record)
            } catch {
                issues.append(
                    ImportedFileStoreIssue(
                        metadataFileName: record.recordID.recordName,
                        message: error.localizedDescription
                    )
                )
                continue
            }
            files.append(
                StoredImportedFile(
                    id: id,
                    fileName: Self.archivedDisplayName(record: record, documentType: documentType),
                    documentDate: record.encryptedValues[Field.documentDate] as? String,
                    uploadedAt: uploadedAt,
                    storedFileName: record.recordID.recordName,
                    contentLength: Self.contentLength(in: record),
                    contentSHA256: contentSHA256,
                    processedOutput: extractionJSON,
                    originalRemovedAt: record.encryptedValues[Field.originalRemovedAt] as? Date,
                    healthKitImportReceipt: receipt
                )
            )
        }

        return ImportedFileListing(
            files: files.sorted {
                if $0.uploadedAt == $1.uploadedAt {
                    return $0.id.uuidString > $1.id.uuidString
                }
                return $0.uploadedAt > $1.uploadedAt
            },
            issues: issues
        )
    }

    public func retrieve(id: UUID, to destinationDirectory: URL) async throws -> URL {
        let record = try await database.record(for: CKRecord.ID(recordName: id.uuidString))
        guard let documentType = record.encryptedValues[Field.documentType] as? String,
              let expectedDigest = record.encryptedValues[Field.contentSHA256] as? String else {
            throw CloudKitImportedDocumentStoreError.invalidRecord(id.uuidString)
        }
        guard let asset = record[Field.documentAsset] as? CKAsset,
              let assetURL = asset.fileURL else {
            if record.encryptedValues[Field.originalRemovedAt] as? Date != nil {
                throw CloudKitImportedDocumentStoreError.originalRemoved
            }
            throw CloudKitImportedDocumentStoreError.invalidRecord(id.uuidString)
        }

        try fileManager.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        let displayName = Self.archivedDisplayName(record: record, documentType: documentType)
        let destination = try Self.containedDestinationURL(
            named: displayName,
            in: destinationDirectory
        )
        guard !fileManager.fileExists(atPath: destination.path) else {
            throw CloudKitImportedDocumentStoreError.destinationExists(destination.path)
        }
        do {
            try fileCopier(assetURL, destination)
            try applyCompleteFileProtection(destination)
            guard try DocumentFingerprint.read(from: destination).sha256 == expectedDigest else {
                throw CloudKitImportedDocumentStoreError.contentDigestMismatch
            }
            return destination
        } catch {
            try? fileManager.removeItem(at: destination)
            throw error
        }
    }

    public func delete(id: UUID) async throws {
        let recordID = CKRecord.ID(recordName: id.uuidString)
        try await database.deleteRecord(withID: recordID)
        unindexedRecordIDs.remove(recordID)
    }

    public func updateAnalysis(
        of file: StoredImportedFile, processedImport: ProcessedImport, receipt: HealthKitImportReceipt
    ) async throws -> StoredImportedFile {
        let record = try await database.record(for: CKRecord.ID(recordName: file.id.uuidString))
        guard record.encryptedValues[Field.originalRemovedAt] == nil,
              let documentType = record.encryptedValues[Field.documentType] as? String,
              let uploadedAt = record.encryptedValues[Field.uploadedAt] as? Date,
              let digest = record.encryptedValues[Field.contentSHA256] as? String,
              digest == file.contentSHA256,
              record.encryptedValues[Field.extractionJSON] as? String == file.processedOutput else {
            throw ReanalysisError.incompleteHistory
        }
        record.encryptedValues[Field.extractionJSON] = processedImport.output as NSString
        record.encryptedValues[Field.documentDate] = processedImport.documentDate.map { $0 as NSString }
        record.encryptedValues[Field.healthKitReceiptJSON] = try Self.receiptJSON(receipt) as NSString
        try Task.checkCancellation()
        _ = try await database.save(record)
        unindexedRecordIDs.insert(record.recordID)
        return StoredImportedFile(
            id: file.id, fileName: Self.archivedDisplayName(record: record, documentType: documentType),
            documentDate: processedImport.documentDate, uploadedAt: uploadedAt,
            storedFileName: file.storedFileName, contentLength: Self.contentLength(in: record),
            contentSHA256: digest, processedOutput: processedImport.output, healthKitImportReceipt: receipt
        )
    }

    public func removeAnalysis(of file: StoredImportedFile) async throws -> StoredImportedFile {
        let record = try await database.record(for: CKRecord.ID(recordName: file.id.uuidString))
        guard let documentType = record.encryptedValues[Field.documentType] as? String,
              let uploadedAt = record.encryptedValues[Field.uploadedAt] as? Date,
              let digest = record.encryptedValues[Field.contentSHA256] as? String,
              digest == file.contentSHA256,
              record.encryptedValues[Field.extractionJSON] as? String == file.processedOutput,
              try Self.receipt(from: record) == file.healthKitImportReceipt else {
            throw ImportedDocumentDeletionError.analysisChanged
        }
        // An empty JSON object keeps the existing archive schema readable without retaining analysis.
        // Clear the history only after the coordinator has successfully deleted its HealthKit objects.
        let receipt = HealthKitImportReceipt(objects: [], measurementKeys: [])
        record.encryptedValues[Field.extractionJSON] = "{}" as NSString
        record.encryptedValues[Field.healthKitReceiptJSON] = try Self.receiptJSON(receipt) as NSString
        try Task.checkCancellation()
        _ = try await database.save(record)
        unindexedRecordIDs.insert(record.recordID)
        return StoredImportedFile(
            id: file.id, fileName: Self.archivedDisplayName(record: record, documentType: documentType),
            documentDate: record.encryptedValues[Field.documentDate] as? String,
            uploadedAt: uploadedAt, storedFileName: record.recordID.recordName,
            contentLength: Self.contentLength(in: record), contentSHA256: digest,
            processedOutput: "{}", originalRemovedAt: record.encryptedValues[Field.originalRemovedAt] as? Date,
            healthKitImportReceipt: receipt
        )
    }

    public func removeOriginal(id: UUID, removedAt: Date = Date()) async throws -> StoredImportedFile {
        let record = try await database.record(for: CKRecord.ID(recordName: id.uuidString))
        guard let documentType = record.encryptedValues[Field.documentType] as? String,
              let uploadedAt = record.encryptedValues[Field.uploadedAt] as? Date,
              let contentSHA256 = record.encryptedValues[Field.contentSHA256] as? String,
              let extractionJSON = record.encryptedValues[Field.extractionJSON] as? String else {
            throw CloudKitImportedDocumentStoreError.invalidRecord(id.uuidString)
        }

        record[Field.documentAsset] = nil
        record.encryptedValues[Field.originalRemovedAt] = removedAt as NSDate
        _ = try await database.save(record)

        return StoredImportedFile(
            id: id,
            fileName: Self.archivedDisplayName(record: record, documentType: documentType),
            documentDate: record.encryptedValues[Field.documentDate] as? String,
            uploadedAt: uploadedAt,
            storedFileName: record.recordID.recordName,
            contentLength: Self.contentLength(in: record),
            contentSHA256: contentSHA256,
            processedOutput: extractionJSON,
            originalRemovedAt: removedAt,
            healthKitImportReceipt: try Self.receipt(from: record)
        )
    }

    private func makeProtectedStagingCopy(of sourceURL: URL, id: UUID) throws -> URL {
        try fileManager.createDirectory(at: stagingRootURL, withIntermediateDirectories: true)
        try applyCompleteFileProtection(stagingRootURL)
        let fileExtension = sourceURL.pathExtension.lowercased()
        let stagedFileName = fileExtension.isEmpty ? id.uuidString : "\(id.uuidString).\(fileExtension)"
        let destination = stagingRootURL.appendingPathComponent(stagedFileName, isDirectory: false)

        let accessGranted = startSecurityScopedAccess(sourceURL)
        defer {
            if accessGranted {
                stopSecurityScopedAccess(sourceURL)
            }
        }
        try fileCopier(sourceURL, destination)
        try applyCompleteFileProtection(destination)
        return destination
    }

    private func existingDocument(matching fingerprint: DocumentFingerprint) async throws -> DuplicateDocumentMatch? {
        let records = try await database.records(
            matching: CKQuery(recordType: Self.recordType, predicate: NSPredicate(value: true)),
            desiredKeys: [
                Field.fileName,
                Field.documentType,
                Field.contentLength,
                Field.contentSHA256
            ]
        )
        for record in records {
            try Task.checkCancellation()
            guard let digest = record.encryptedValues[Field.contentSHA256] as? String,
                  digest == fingerprint.sha256 else {
                continue
            }
            if let length = Self.contentLength(in: record), length != fingerprint.contentLength {
                continue
            }
            let documentType = record.encryptedValues[Field.documentType] as? String ?? ""
            return DuplicateDocumentMatch(
                fileName: Self.archivedDisplayName(record: record, documentType: documentType)
            )
        }
        return nil
    }

    private static func contentLength(in record: CKRecord) -> Int64? {
        guard let number = record.encryptedValues[Field.contentLength] as? NSNumber else {
            return nil
        }
        let value = number.int64Value
        return value >= 0 ? value : nil
    }

    private static func defaultStagingRoot(fileManager: FileManager) -> URL {
        let root = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return root.appendingPathComponent("HealthDataImporter/CloudKitStaging", isDirectory: true)
    }

    private static func sanitizedFileName(_ value: String) -> String? {
        let invalid = CharacterSet(charactersIn: "/\\:").union(.controlCharacters)
        let scalars = value.unicodeScalars.map { invalid.contains($0) ? "_" : String($0) }
        let sanitized = scalars.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sanitized.isEmpty, sanitized != ".", sanitized != ".." else {
            return nil
        }
        return sanitized
    }

    private static func archivedDisplayName(record: CKRecord, documentType: String) -> String {
        canonicalDisplayName(
            record.encryptedValues[Field.fileName] as? String ?? "",
            documentType: documentType
        )
    }

    private static func canonicalDisplayName(_ value: String, documentType: String) -> String {
        guard let candidate = sanitizedFileName(value),
              !isLegacyPrivateDisplayName(candidate, documentType: documentType) else {
            return privateDisplayName(documentType: documentType)
        }
        return candidate
    }

    static func containedDestinationURL(named fileName: String, in directory: URL) throws -> URL {
        let root = directory.standardizedFileURL
        let destination = root
            .appendingPathComponent(fileName, isDirectory: false)
            .standardizedFileURL
        guard destination.deletingLastPathComponent() == root else {
            throw CloudKitImportedDocumentStoreError.invalidRecord(fileName)
        }
        return destination
    }

    private static func isLegacyPrivateDisplayName(_ value: String, documentType: String) -> Bool {
        let normalized = value.lowercased()
        return normalized.hasPrefix("token_filename")
            || normalized == "health document"
            || normalized == privateDisplayName(documentType: documentType).lowercased()
    }

    private static func privateDisplayName(documentType: String) -> String {
        guard let safeType = sanitizedFileName(documentType.lowercased()) else {
            return "Health document"
        }
        return "Health document.\(safeType)"
    }

    private static func receiptJSON(_ receipt: HealthKitImportReceipt) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(receipt)
        return String(decoding: data, as: UTF8.self)
    }

    private static func receipt(from record: CKRecord) throws -> HealthKitImportReceipt? {
        guard let value = record.encryptedValues[Field.healthKitReceiptJSON] as? String else {
            return nil
        }
        do {
            return try JSONDecoder().decode(HealthKitImportReceipt.self, from: Data(value.utf8))
        } catch {
            throw CloudKitImportedDocumentStoreError.invalidHealthKitReceipt
        }
    }
}

public enum CloudKitImportArchiveCoordinator {
    public static func archive(
        _ processedImport: ProcessedImport,
        originalFileURL: URL,
        healthKitImportReceipt: HealthKitImportReceipt? = nil,
        store: CloudKitImportedDocumentStore = CloudKitImportedDocumentStore()
    ) async throws -> ArchivedImportResult {
        do {
            try Task.checkCancellation()
            return ArchivedImportResult(
                processedImport: processedImport,
                storedFile: try await store.store(
                    fileAt: originalFileURL,
                    processedImport: processedImport,
                    healthKitImportReceipt: healthKitImportReceipt
                ),
                archiveWarning: nil
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as DuplicateDocumentError {
            throw error
        } catch {
            if healthKitImportReceipt != nil {
                throw CloudKitImportedDocumentStoreError.healthKitReceiptNotArchived(
                    error.localizedDescription
                )
            }
            return ArchivedImportResult(
                processedImport: processedImport,
                storedFile: nil,
                archiveWarning: "The health data was extracted, but the original file could not be stored securely in the private iCloud database: \(error.localizedDescription)"
            )
        }
    }
}

private struct DuplicateDocumentMatch: Sendable {
    let fileName: String
}

public enum CloudKitImportedDocumentStoreError: LocalizedError, Equatable {
    case invalidRecord(String)
    case originalRemoved
    case destinationExists(String)
    case contentDigestMismatch
    case invalidHealthKitReceipt
    case healthKitReceiptNotArchived(String)

    public var errorDescription: String? {
        switch self {
        case .invalidRecord:
            "The encrypted iCloud document record is incomplete."
        case .originalRemoved:
            "The original document has been removed, but its extracted health data is still available."
        case .destinationExists(let path):
            "A file already exists at \(path)."
        case .contentDigestMismatch:
            "The encrypted iCloud document failed its integrity check."
        case .invalidHealthKitReceipt:
            "The encrypted Apple Health import receipt could not be read safely."
        case .healthKitReceiptNotArchived(let reason):
            "Apple Health was updated, but its secure deletion receipt could not be saved to iCloud. Your review was kept; retry to finish without duplicating health data. \(reason)"
        }
    }
}
#endif
