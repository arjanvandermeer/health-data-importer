import Foundation
import HealthDataImporterCore
import Testing
@testable import HealthDataImporterAppSupport

@Test func healthKitDeletionTreatsAlreadyAbsentObjectsAsSuccessful() async throws {
    let first = HealthKitImportedObjectReference(externalUUID: UUID(), typeIdentifier: "type.first")
    let second = HealthKitImportedObjectReference(externalUUID: UUID(), typeIdentifier: "type.second")
    let store = DeletionHealthKitStore(counts: [first.externalUUID: 1, second.externalUUID: 0])

    try await HealthKitImportedDataDeleter(store: store).delete(
        HealthKitImportReceipt(objects: [first, second])
    )

    #expect(await store.deletedReferences() == [first, second])
}

@Test func healthKitDeletionRejectsUnsupportedReceiptVersionsWithAnActionableError() async {
    let deleter = HealthKitImportedDataDeleter(store: DeletionHealthKitStore())

    do {
        try await deleter.delete(HealthKitImportReceipt(version: 2, objects: []))
        Issue.record("Expected an unsupported receipt version error")
    } catch let error as ImportedHealthDataDeletionError {
        #expect(error.localizedDescription.contains("unsupported Apple Health receipt version (2)"))
        #expect(error.localizedDescription.contains("document was kept"))
    } catch {
        Issue.record("Unexpected error: \(error)")
    }
}

@Test func healthKitDeletionReportsCompletedAndFailedObjectsForSafeRetry() async {
    let first = HealthKitImportedObjectReference(externalUUID: UUID(), typeIdentifier: "type.first")
    let second = HealthKitImportedObjectReference(externalUUID: UUID(), typeIdentifier: "type.second")
    let store = DeletionHealthKitStore(
        counts: [first.externalUUID: 1],
        failingIDs: [second.externalUUID]
    )

    do {
        try await HealthKitImportedDataDeleter(store: store).delete(
            HealthKitImportReceipt(objects: [first, second])
        )
        Issue.record("Expected a partial deletion error")
    } catch let error as ImportedHealthDataDeletionError {
        #expect(error.localizedDescription.contains("removed 1 imported item(s)"))
        #expect(error.localizedDescription.contains("1 could not be removed"))
        #expect(error.localizedDescription.contains("Simulated HealthKit deletion failure"))
    } catch {
        Issue.record("Unexpected error: \(error)")
    }
}

#if !os(iOS)
@Test func liveHealthKitDeletionFailsBeforeCloudDeletionOutsideIOS() async {
    let file = storedFile(
        receipt: HealthKitImportReceipt(
            objects: [HealthKitImportedObjectReference(externalUUID: UUID(), typeIdentifier: "type")]
        )
    )

    await #expect(throws: ImportedHealthDataDeletionError.self) {
        try await ImportedDocumentDeletionCoordinator.live.delete(file)
    }
}
#endif

@Test func partialHealthKitDeletionKeepsCloudRecordAndRetryCompletes() async throws {
    let first = HealthKitImportedObjectReference(externalUUID: UUID(), typeIdentifier: "type.first")
    let second = HealthKitImportedObjectReference(externalUUID: UUID(), typeIdentifier: "type.second")
    let receipt = HealthKitImportReceipt(objects: [first, second])
    let file = storedFile(receipt: receipt)
    let probe = DeletionSequenceProbe(failingReference: second)
    let coordinator = ImportedDocumentDeletionCoordinator(
        deleteHealthData: { try await probe.deleteHealthData($0) },
        deleteDocument: { await probe.deleteDocument($0) }
    )

    await #expect(throws: ImportedHealthDataDeletionError.self) {
        try await coordinator.delete(file)
    }
    #expect(await probe.cloudDeletions() == [])

    await probe.allowRetry()
    try await coordinator.delete(file)
    #expect(await probe.cloudDeletions() == [file.id])
}

@Test func cancellationBeforeHealthKitCompletionNeverDeletesCloudRecord() async throws {
    let receipt = HealthKitImportReceipt(
        objects: [HealthKitImportedObjectReference(externalUUID: UUID(), typeIdentifier: "type")]
    )
    let file = storedFile(receipt: receipt)
    let probe = DeletionSequenceProbe()
    let coordinator = ImportedDocumentDeletionCoordinator(
        deleteHealthData: { _ in throw CancellationError() },
        deleteDocument: { await probe.deleteDocument($0) }
    )

    await #expect(throws: CancellationError.self) {
        try await coordinator.delete(file)
    }
    #expect(await probe.cloudDeletions().isEmpty)
}

@Test func legacyDocumentWithoutHealthKitReceiptDeletesOnlyItsCloudRecord() async throws {
    let file = storedFile(receipt: nil)
    let probe = DeletionSequenceProbe()
    let coordinator = ImportedDocumentDeletionCoordinator(
        deleteHealthData: { _ in Issue.record("Legacy record must not invent HealthKit references") },
        deleteDocument: { await probe.deleteDocument($0) }
    )

    try await coordinator.delete(file)
    #expect(await probe.cloudDeletions() == [file.id])
}

private actor DeletionHealthKitStore: HealthKitImportStore {
    private let counts: [UUID: Int]
    private let failingIDs: Set<UUID>
    private var deleted: [HealthKitImportedObjectReference] = []

    init(counts: [UUID: Int] = [:], failingIDs: Set<UUID> = []) {
        self.counts = counts
        self.failingIDs = failingIDs
    }

    func isHealthDataAvailable() async -> Bool { true }
    func authorizationStatus(for typeIdentifier: String) async throws -> HealthKitWriteAuthorization { .authorized }
    func requestAuthorization(toShare typeIdentifiers: Set<String>) async throws {}
    func containsSample(externalUUID: UUID, typeIdentifier: String) async throws -> Bool { false }
    func save(_ request: HealthKitWriteRequest) async throws {}

    func deleteSample(externalUUID: UUID, typeIdentifier: String) async throws -> Int {
        if failingIDs.contains(externalUUID) {
            throw DeletionTestError.simulatedFailure
        }
        deleted.append(HealthKitImportedObjectReference(externalUUID: externalUUID, typeIdentifier: typeIdentifier))
        return counts[externalUUID] ?? 0
    }

    func deletedReferences() -> [HealthKitImportedObjectReference] { deleted }
}

private enum DeletionTestError: LocalizedError {
    case simulatedFailure

    var errorDescription: String? { "Simulated HealthKit deletion failure" }
}

private actor DeletionSequenceProbe {
    private let failingReference: HealthKitImportedObjectReference?
    private var shouldFail = true
    private var deletedCloudIDs: [UUID] = []

    init(failingReference: HealthKitImportedObjectReference? = nil) {
        self.failingReference = failingReference
    }

    func deleteHealthData(_ receipt: HealthKitImportReceipt) throws {
        if shouldFail, let failingReference {
            throw ImportedHealthDataDeletionError.partial(
                completed: max(0, receipt.objects.count - 1),
                failures: [HealthKitDeletionFailure(reference: failingReference, reason: "Test failure")]
            )
        }
    }

    func deleteDocument(_ id: UUID) { deletedCloudIDs.append(id) }
    func allowRetry() { shouldFail = false }
    func cloudDeletions() -> [UUID] { deletedCloudIDs }
}

private func storedFile(receipt: HealthKitImportReceipt?) -> StoredImportedFile {
    StoredImportedFile(
        id: UUID(),
        fileName: "report.pdf",
        documentDate: "2026-07-05",
        uploadedAt: Date(timeIntervalSince1970: 1),
        storedFileName: "stored",
        healthKitImportReceipt: receipt
    )
}
