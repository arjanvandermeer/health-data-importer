import Foundation
import HealthDataImporterCore

public enum ImportedDocumentDeletionError: LocalizedError {
    case analysisChanged
    case analysisDeletionUnavailable

    public var errorDescription: String? {
        switch self {
        case .analysisChanged:
            "The saved analysis changed on another device. Reopen the document to refresh it before trying deletion again. The original document has been kept."
        case .analysisDeletionUnavailable:
            "Deleting analyzed values is unavailable. Nothing was deleted."
        }
    }
}

struct HealthKitDeletionFailure: Hashable, Sendable {
    let reference: HealthKitImportedObjectReference
    let reason: String
}

enum ImportedHealthDataDeletionError: LocalizedError, Sendable {
    case unsupportedReceiptVersion(Int)
    case partial(completed: Int, failures: [HealthKitDeletionFailure])

    var errorDescription: String? {
        switch self {
        case .unsupportedReceiptVersion(let version):
            return "This import uses an unsupported Apple Health receipt version (\(version)). The document was kept so deletion can be retried after updating the app."
        case .partial(let completed, let failures):
            let details = failures.map(\.reason).joined(separator: "; ")
            return "Apple Health removed \(completed) imported item(s), but \(failures.count) could not be removed. The document was kept so it is safe to retry. \(details)"
        }
    }
}

actor HealthKitImportedDataDeleter {
    static let live = HealthKitImportedDataDeleter(store: SystemHealthKitImportStore())

    private let store: any HealthKitImportStore

    init(store: any HealthKitImportStore) {
        self.store = store
    }

    func delete(_ receipt: HealthKitImportReceipt) async throws {
        guard receipt.version == 1 else {
            throw ImportedHealthDataDeletionError.unsupportedReceiptVersion(receipt.version)
        }

        var completed = 0
        var failures: [HealthKitDeletionFailure] = []
        for reference in receipt.objects {
            try Task.checkCancellation()
            do {
                _ = try await store.deleteSample(
                    externalUUID: reference.externalUUID,
                    typeIdentifier: reference.typeIdentifier
                )
                completed += 1
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failures.append(
                    HealthKitDeletionFailure(
                        reference: reference,
                        reason: error.localizedDescription
                    )
                )
            }
        }

        guard failures.isEmpty else {
            throw ImportedHealthDataDeletionError.partial(
                completed: completed,
                failures: failures
            )
        }
    }
}

public struct ImportedDocumentDeletionCoordinator: Sendable {
    public static let live = ImportedDocumentDeletionCoordinator(
        deleteHealthData: { receipt in
            try await HealthKitImportedDataDeleter.live.delete(receipt)
        },
        deleteDocument: { id in
            try await CloudKitImportedDocumentStore().delete(id: id)
        },
        clearAnalysis: { file in
            try await CloudKitImportedDocumentStore().removeAnalysis(of: file)
        }
    )

    private let deleteHealthData: @Sendable (HealthKitImportReceipt) async throws -> Void
    private let deleteDocument: @Sendable (UUID) async throws -> Void
    private let clearAnalysis: (@Sendable (StoredImportedFile) async throws -> StoredImportedFile)?

    init(
        deleteHealthData: @escaping @Sendable (HealthKitImportReceipt) async throws -> Void,
        deleteDocument: @escaping @Sendable (UUID) async throws -> Void,
        clearAnalysis: (@Sendable (StoredImportedFile) async throws -> StoredImportedFile)? = nil
    ) {
        self.deleteHealthData = deleteHealthData
        self.deleteDocument = deleteDocument
        self.clearAnalysis = clearAnalysis
    }

    public func deleteAnalysis(_ file: StoredImportedFile) async throws -> StoredImportedFile {
        try Task.checkCancellation()
        guard let clearAnalysis else { throw ImportedDocumentDeletionError.analysisDeletionUnavailable }
        if let receipt = file.healthKitImportReceipt {
            try await deleteHealthData(receipt)
        }
        try Task.checkCancellation()
        return try await clearAnalysis(file)
    }

    public func delete(_ file: StoredImportedFile) async throws {
        try Task.checkCancellation()
        if let receipt = file.healthKitImportReceipt {
            try await deleteHealthData(receipt)
        }
        try Task.checkCancellation()
        try await deleteDocument(file.id)
    }
}
