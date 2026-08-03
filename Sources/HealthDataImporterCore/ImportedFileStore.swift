import CryptoKit
import Foundation

public struct StoredImportedFile: Codable, Hashable, Identifiable, Sendable {
    public let id: UUID
    public let fileName: String
    public let documentDate: String?
    public let uploadedAt: Date
    public let storedFileName: String
    public let contentSHA256: String?

    public init(
        id: UUID,
        fileName: String,
        documentDate: String?,
        uploadedAt: Date,
        storedFileName: String,
        contentSHA256: String? = nil
    ) {
        self.id = id
        self.fileName = fileName
        self.documentDate = documentDate
        self.uploadedAt = uploadedAt
        self.storedFileName = storedFileName
        self.contentSHA256 = contentSHA256
    }
}

public struct ImportedFileStoreIssue: Hashable, Sendable {
    public let metadataFileName: String
    public let message: String

    public init(metadataFileName: String, message: String) {
        self.metadataFileName = metadataFileName
        self.message = message
    }
}

public struct ImportedFileListing: Hashable, Sendable {
    public let files: [StoredImportedFile]
    public let issues: [ImportedFileStoreIssue]

    public init(files: [StoredImportedFile], issues: [ImportedFileStoreIssue]) {
        self.files = files
        self.issues = issues
    }
}

public struct ArchivedImportResult: Sendable {
    public let processedImport: ProcessedImport
    public let storedFile: StoredImportedFile?
    public let archiveWarning: String?

    public init(processedImport: ProcessedImport, storedFile: StoredImportedFile?, archiveWarning: String?) {
        self.processedImport = processedImport
        self.storedFile = storedFile
        self.archiveWarning = archiveWarning
    }
}

public enum ImportArchiveCoordinator {
    public static func archive(
        _ processedImport: ProcessedImport,
        originalFileURL: URL
    ) -> ArchivedImportResult {
        archive(processedImport, originalFileURL: originalFileURL) { fileURL, documentDate in
            try ImportedFileStore().store(fileAt: fileURL, documentDate: documentDate)
        }
    }

    public static func archive(
        _ processedImport: ProcessedImport,
        originalFileURL: URL,
        using store: (URL, String?) throws -> StoredImportedFile
    ) -> ArchivedImportResult {
        do {
            return ArchivedImportResult(
                processedImport: processedImport,
                storedFile: try store(originalFileURL, processedImport.documentDate),
                archiveWarning: nil
            )
        } catch {
            return ArchivedImportResult(
                processedImport: processedImport,
                storedFile: nil,
                archiveWarning: "The health data was extracted, but the original file could not be archived: \(error.localizedDescription)"
            )
        }
    }
}

public struct ImportedFileStore {
    public static let iCloudContainerIdentifier = "iCloud.com.arjanvandermeer.health-data-importer"

    private let rootURL: URL
    private let fileManager: FileManager
    private let metadataWriter: (Data, URL) throws -> Void
    private let operationLock: NSLock

    public init(rootURL: URL? = nil, fileManager: FileManager = .default) throws {
        try self.init(rootURL: rootURL, fileManager: fileManager) { data, url in
            try data.write(to: url, options: .atomic)
        }
    }

    init(
        rootURL: URL? = nil,
        fileManager: FileManager = .default,
        metadataWriter: @escaping (Data, URL) throws -> Void
    ) throws {
        self.fileManager = fileManager
        self.rootURL = try rootURL ?? Self.defaultRootURL(fileManager: fileManager)
        self.metadataWriter = metadataWriter
        self.operationLock = NSLock()
        try fileManager.createDirectory(at: self.rootURL, withIntermediateDirectories: true)
    }

    public func store(fileAt sourceURL: URL, documentDate: String?, uploadedAt: Date = Date()) throws -> StoredImportedFile {
        operationLock.lock()
        defer { operationLock.unlock() }

        let id = UUID()
        let safeName = Self.sanitizedFileName(sourceURL.lastPathComponent)
        let storedFileName = "\(id.uuidString)-\(safeName)"
        let destination = try containedFileURL(named: storedFileName, within: rootURL)

        do {
            try fileManager.copyItem(at: sourceURL, to: destination)
            let record = StoredImportedFile(
                id: id,
                fileName: sourceURL.lastPathComponent,
                documentDate: documentDate,
                uploadedAt: uploadedAt,
                storedFileName: storedFileName,
                contentSHA256: try digest(at: destination)
            )
            try writeMetadata(record)
            return record
        } catch {
            try? fileManager.removeItem(at: destination)
            try? fileManager.removeItem(at: metadataURL(for: id))
            throw error
        }
    }

    public func list() throws -> [StoredImportedFile] {
        try scan().files
    }

    public func scan() throws -> ImportedFileListing {
        let urls = try fileManager.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )

        let metadataURLs = urls
            .filter { $0.pathExtension == "json" && $0.lastPathComponent.hasSuffix(".metadata.json") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var files: [StoredImportedFile] = []
        var issues: [ImportedFileStoreIssue] = []

        for metadataURL in metadataURLs {
            do {
                let expectedID = try Self.metadataID(from: metadataURL)
                let record = try decodedRecord(at: metadataURL, expectedID: expectedID)
                files.append(record)

                let storedURL = try containedFileURL(named: record.storedFileName, within: rootURL)
                if !fileManager.fileExists(atPath: storedURL.path) {
                    issues.append(
                        ImportedFileStoreIssue(
                            metadataFileName: metadataURL.lastPathComponent,
                            message: "The archived original is missing or has not finished syncing: \(record.fileName)"
                        )
                    )
                }
            } catch {
                issues.append(
                    ImportedFileStoreIssue(
                        metadataFileName: metadataURL.lastPathComponent,
                        message: error.localizedDescription
                    )
                )
            }
        }

        return ImportedFileListing(
            files: files.sorted {
                $0.uploadedAt == $1.uploadedAt
                    ? $0.id.uuidString < $1.id.uuidString
                    : $0.uploadedAt > $1.uploadedAt
            },
            issues: issues
        )
    }

    public func fileURL(for id: UUID) throws -> URL {
        let record = try record(for: id)
        let url = try containedFileURL(named: record.storedFileName, within: rootURL)
        guard fileManager.fileExists(atPath: url.path) else {
            throw ImportedFileStoreError.fileMissing(record.fileName)
        }
        return url
    }

    @discardableResult
    public func retrieve(id: UUID, to destinationURL: URL) throws -> URL {
        operationLock.lock()
        defer { operationLock.unlock() }

        let record = try record(for: id)
        let finalURL = destinationURL.hasDirectoryPath
            ? try containedFileURL(named: record.fileName, within: destinationURL)
            : destinationURL
        guard !fileManager.fileExists(atPath: finalURL.path) else {
            throw ImportedFileStoreError.destinationExists(finalURL.path)
        }
        let storedURL = try containedFileURL(named: record.storedFileName, within: rootURL)
        guard fileManager.fileExists(atPath: storedURL.path) else {
            throw ImportedFileStoreError.fileMissing(record.fileName)
        }
        try verifyDigest(of: record, at: storedURL)
        try fileManager.copyItem(at: storedURL, to: finalURL)
        return finalURL
    }

    public func delete(id: UUID) throws {
        operationLock.lock()
        defer { operationLock.unlock() }

        let record = try record(for: id)
        let fileURL = try containedFileURL(named: record.storedFileName, within: rootURL)
        if fileManager.fileExists(atPath: fileURL.path) {
            try fileManager.removeItem(at: fileURL)
        }
        try fileManager.removeItem(at: metadataURL(for: id))
    }

    private func record(for id: UUID) throws -> StoredImportedFile {
        let url = metadataURL(for: id)
        guard fileManager.fileExists(atPath: url.path) else {
            throw ImportedFileStoreError.notFound(id.uuidString)
        }
        return try decodedRecord(at: url, expectedID: id)
    }

    private func decodedRecord(at url: URL, expectedID: UUID) throws -> StoredImportedFile {
        let record: StoredImportedFile
        do {
            record = try JSONDecoder.importedFileStore.decode(StoredImportedFile.self, from: Data(contentsOf: url))
        } catch {
            throw ImportedFileStoreError.invalidMetadata(url.lastPathComponent)
        }

        guard record.id == expectedID else {
            throw ImportedFileStoreError.metadataIDMismatch(
                expected: expectedID.uuidString,
                actual: record.id.uuidString
            )
        }
        guard Self.isSafeLeafName(record.fileName),
              Self.isSafeLeafName(record.storedFileName),
              record.storedFileName.hasPrefix("\(record.id.uuidString)-") else {
            throw ImportedFileStoreError.unsafeMetadata(url.lastPathComponent)
        }
        _ = try containedFileURL(named: record.storedFileName, within: rootURL)
        return record
    }

    private func writeMetadata(_ record: StoredImportedFile) throws {
        let data = try JSONEncoder.importedFileStore.encode(record)
        try metadataWriter(data, metadataURL(for: record.id))
    }

    private func digest(at url: URL) throws -> String {
        let hash = SHA256.hash(data: try Data(contentsOf: url))
        return hash.map { String(format: "%02x", $0) }.joined()
    }

    private func verifyDigest(of record: StoredImportedFile, at url: URL) throws {
        guard let expected = record.contentSHA256 else {
            return
        }
        guard try digest(at: url) == expected else {
            throw ImportedFileStoreError.contentDigestMismatch(record.fileName)
        }
    }

    private func metadataURL(for id: UUID) -> URL {
        rootURL.appendingPathComponent("\(id.uuidString).metadata.json", isDirectory: false)
    }

    private func containedFileURL(named name: String, within directoryURL: URL) throws -> URL {
        guard Self.isSafeLeafName(name) else {
            throw ImportedFileStoreError.unsafePath(name)
        }

        let directory = directoryURL.standardizedFileURL
        let candidate = directory.appendingPathComponent(name, isDirectory: false).standardizedFileURL
        guard candidate.deletingLastPathComponent().standardizedFileURL == directory else {
            throw ImportedFileStoreError.unsafePath(name)
        }
        return candidate
    }

    private static func metadataID(from url: URL) throws -> UUID {
        let suffix = ".metadata.json"
        let fileName = url.lastPathComponent
        guard fileName.hasSuffix(suffix),
              let id = UUID(uuidString: String(fileName.dropLast(suffix.count))) else {
            throw ImportedFileStoreError.invalidMetadata(fileName)
        }
        return id
    }

    private static func isSafeLeafName(_ value: String) -> Bool {
        !value.isEmpty
            && value != "."
            && value != ".."
            && !value.contains("/")
            && !value.contains("\\")
            && !value.contains("\0")
    }

    private static func defaultRootURL(fileManager: FileManager) throws -> URL {
        if let override = ProcessInfo.processInfo.environment["HEALTH_DATA_IMPORTER_ARCHIVE_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true).standardizedFileURL
        }
        if let container = fileManager.url(forUbiquityContainerIdentifier: iCloudContainerIdentifier) {
            return container
                .appendingPathComponent("Documents", isDirectory: true)
                .appendingPathComponent("Imported Health Documents", isDirectory: true)
        }
#if os(macOS)
        let home = fileManager.homeDirectoryForCurrentUser
        let mobileDocuments = home.appendingPathComponent("Library/Mobile Documents", isDirectory: true)
        let containerName = iCloudContainerIdentifier.replacingOccurrences(of: ".", with: "~")
        let container = mobileDocuments.appendingPathComponent(containerName, isDirectory: true)
        if fileManager.fileExists(atPath: mobileDocuments.path) {
            return container
                .appendingPathComponent("Documents", isDirectory: true)
                .appendingPathComponent("Imported Health Documents", isDirectory: true)
        }
#endif
        throw ImportedFileStoreError.iCloudUnavailable
    }

    private static func sanitizedFileName(_ value: String) -> String {
        let sanitized = value.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        return sanitized.isEmpty ? "imported-document" : sanitized
    }
}

public enum ImportedFileStoreError: LocalizedError, Equatable {
    case contentDigestMismatch(String)
    case destinationExists(String)
    case fileMissing(String)
    case iCloudUnavailable
    case invalidMetadata(String)
    case metadataIDMismatch(expected: String, actual: String)
    case notFound(String)
    case unsafeMetadata(String)
    case unsafePath(String)

    public var errorDescription: String? {
        switch self {
        case .contentDigestMismatch(let name): "The archived original failed its integrity check: \(name)"
        case .destinationExists(let path): "A file already exists at: \(path)"
        case .fileMissing(let name): "The stored file is missing from iCloud: \(name)"
        case .iCloudUnavailable: "iCloud Drive is unavailable. Sign in to iCloud Drive and try again."
        case .invalidMetadata(let name): "The archive metadata is unreadable: \(name)"
        case .metadataIDMismatch(let expected, let actual):
            "Archive metadata ID \(actual) does not match its file ID \(expected)."
        case .notFound(let id): "No stored file has ID \(id)."
        case .unsafeMetadata(let name): "The archive metadata contains an unsafe file name: \(name)"
        case .unsafePath(let name): "The archive path is unsafe: \(name)"
        }
    }
}

private extension JSONEncoder {
    static var importedFileStore: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}

private extension JSONDecoder {
    static var importedFileStore: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
