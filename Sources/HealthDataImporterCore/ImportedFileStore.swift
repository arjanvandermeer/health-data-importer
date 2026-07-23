import Foundation

public struct StoredImportedFile: Codable, Hashable, Identifiable, Sendable {
    public let id: UUID
    public let fileName: String
    public let documentDate: String?
    public let uploadedAt: Date
    public let storedFileName: String

    public init(id: UUID, fileName: String, documentDate: String?, uploadedAt: Date, storedFileName: String) {
        self.id = id
        self.fileName = fileName
        self.documentDate = documentDate
        self.uploadedAt = uploadedAt
        self.storedFileName = storedFileName
    }
}

public struct ImportedFileStore {
    public static let iCloudContainerIdentifier = "iCloud.com.arjanvandermeer.health-data-importer"

    private let rootURL: URL
    private let fileManager: FileManager

    public init(rootURL: URL? = nil, fileManager: FileManager = .default) throws {
        self.fileManager = fileManager
        self.rootURL = try rootURL ?? Self.defaultRootURL(fileManager: fileManager)
        try fileManager.createDirectory(at: self.rootURL, withIntermediateDirectories: true)
    }

    public func store(fileAt sourceURL: URL, documentDate: String?, uploadedAt: Date = Date()) throws -> StoredImportedFile {
        let id = UUID()
        let safeName = Self.sanitizedFileName(sourceURL.lastPathComponent)
        let storedFileName = "\(id.uuidString)-\(safeName)"
        let record = StoredImportedFile(
            id: id,
            fileName: sourceURL.lastPathComponent,
            documentDate: documentDate,
            uploadedAt: uploadedAt,
            storedFileName: storedFileName
        )
        let destination = rootURL.appendingPathComponent(storedFileName, isDirectory: false)

        do {
            try fileManager.copyItem(at: sourceURL, to: destination)
            try writeMetadata(record)
            return record
        } catch {
            try? fileManager.removeItem(at: destination)
            try? fileManager.removeItem(at: metadataURL(for: id))
            throw error
        }
    }

    public func list() throws -> [StoredImportedFile] {
        let urls = try fileManager.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )

        return try urls
            .filter { $0.pathExtension == "json" && $0.lastPathComponent.hasSuffix(".metadata.json") }
            .map { try JSONDecoder.importedFileStore.decode(StoredImportedFile.self, from: Data(contentsOf: $0)) }
            .sorted { $0.uploadedAt > $1.uploadedAt }
    }

    public func fileURL(for id: UUID) throws -> URL {
        let record = try record(for: id)
        let url = rootURL.appendingPathComponent(record.storedFileName, isDirectory: false)
        guard fileManager.fileExists(atPath: url.path) else {
            throw ImportedFileStoreError.fileMissing(record.fileName)
        }
        return url
    }

    @discardableResult
    public func retrieve(id: UUID, to destinationURL: URL) throws -> URL {
        let record = try record(for: id)
        let finalURL = destinationURL.hasDirectoryPath
            ? destinationURL.appendingPathComponent(record.fileName)
            : destinationURL
        guard !fileManager.fileExists(atPath: finalURL.path) else {
            throw ImportedFileStoreError.destinationExists(finalURL.path)
        }
        try fileManager.copyItem(at: try fileURL(for: id), to: finalURL)
        return finalURL
    }

    public func delete(id: UUID) throws {
        let record = try record(for: id)
        let fileURL = rootURL.appendingPathComponent(record.storedFileName, isDirectory: false)
        if fileManager.fileExists(atPath: fileURL.path) {
            try fileManager.removeItem(at: fileURL)
        }
        try fileManager.removeItem(at: metadataURL(for: id))
    }

    private func record(for id: UUID) throws -> StoredImportedFile {
        guard let record = try list().first(where: { $0.id == id }) else {
            throw ImportedFileStoreError.notFound(id.uuidString)
        }
        return record
    }

    private func writeMetadata(_ record: StoredImportedFile) throws {
        let data = try JSONEncoder.importedFileStore.encode(record)
        try data.write(to: metadataURL(for: record.id), options: .atomic)
    }

    private func metadataURL(for id: UUID) -> URL {
        rootURL.appendingPathComponent("\(id.uuidString).metadata.json", isDirectory: false)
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

public enum ImportedFileStoreError: LocalizedError {
    case destinationExists(String)
    case fileMissing(String)
    case iCloudUnavailable
    case notFound(String)

    public var errorDescription: String? {
        switch self {
        case .destinationExists(let path): "A file already exists at: \(path)"
        case .fileMissing(let name): "The stored file is missing from iCloud: \(name)"
        case .iCloudUnavailable: "iCloud Drive is unavailable. Sign in to iCloud Drive and try again."
        case .notFound(let id): "No stored file has ID \(id)."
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
