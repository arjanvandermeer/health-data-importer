import Foundation
import HealthDataImporterCore
import Testing
@testable import HealthDataImporterAppSupport

@Test func unavailableAnalysisDeletionFailsBeforeTouchingHealthKit() async {
    let coordinator = ImportedDocumentDeletionCoordinator(
        deleteHealthData: { _ in Issue.record("Unavailable operation must not delete HealthKit data") },
        deleteDocument: { _ in Issue.record("Unavailable operation must not delete the archive") }
    )
    do {
        _ = try await coordinator.deleteAnalysis(storedFile(receipt: .init(objects: [])))
        Issue.record("Expected unavailable deletion")
    } catch {
        #expect(error.localizedDescription == "Deleting analyzed values is unavailable. Nothing was deleted.")
    }
}

@Test func analysisOnlyDeletionNeverDeletesTheDocumentAndPreservesIdentity() async throws {
    let file = storedFile(receipt: HealthKitImportReceipt(objects: []))
    let coordinator = ImportedDocumentDeletionCoordinator(
        deleteHealthData: { #expect($0 == file.healthKitImportReceipt) },
        deleteDocument: { _ in Issue.record("Analysis-only deletion must not delete the original") },
        clearAnalysis: { original in
            #expect(original == file)
            return StoredImportedFile(id: original.id, fileName: original.fileName,
                documentDate: original.documentDate, uploadedAt: original.uploadedAt,
                storedFileName: original.storedFileName, processedOutput: "{}",
                healthKitImportReceipt: HealthKitImportReceipt(objects: [], measurementKeys: []))
        }
    )
    let updated = try await coordinator.deleteAnalysis(file)
    #expect(updated.id == file.id)
    #expect(updated.hasOriginal)
    #expect(updated.healthKitImportReceipt?.objects.isEmpty == true)
    #expect(try ReanalysisPolicy.savedKeys(in: updated).isEmpty)
}

@Test func analysisOnlyDeletionKeepsAnalysisOnHealthFailureOrCancellation() async throws {
    let file = storedFile(receipt: HealthKitImportReceipt(objects: []))
    for cancelled in [false, true] {
        let coordinator = ImportedDocumentDeletionCoordinator(
            deleteHealthData: { _ in
                if cancelled { throw CancellationError() }
                throw DeletionTestError.simulatedFailure
            },
            deleteDocument: { _ in Issue.record("Must keep the document") },
            clearAnalysis: { _ in Issue.record("Must keep analysis and receipt on failure"); return file }
        )
        await #expect(throws: (any Error).self) { try await coordinator.deleteAnalysis(file) }
    }
}

@Test func analysisOnlyCloudFailureCanBeRetriedAndLegacyReceiptIsNotInvented() async throws {
    let file = storedFile(receipt: nil)
    let coordinator = ImportedDocumentDeletionCoordinator(
        deleteHealthData: { _ in Issue.record("No HealthKit receipt exists") },
        deleteDocument: { _ in Issue.record("Must keep original") },
        clearAnalysis: { _ in throw DeletionTestError.simulatedFailure }
    )
    for _ in 0..<2 {
        await #expect(throws: DeletionTestError.self) { try await coordinator.deleteAnalysis(file) }
    }
}

@Test func analysisDeletionRetriesCloudFailureAfterHealthDeletion() async throws {
    let file = storedFile(receipt: HealthKitImportReceipt(objects: []))
    let probe = AnalysisClearProbe()
    let coordinator = ImportedDocumentDeletionCoordinator(
        deleteHealthData: { _ in await probe.recordHealthDeletion() },
        deleteDocument: { _ in Issue.record("Must not delete the original") },
        clearAnalysis: { try await probe.clear($0) }
    )
    await #expect(throws: DeletionTestError.self) { try await coordinator.deleteAnalysis(file) }
    _ = try await coordinator.deleteAnalysis(file)
    #expect(await probe.events == ["health", "cloud", "health", "cloud"])
}

@Test func cancelledDeletionNeverStartsEitherDestructiveScope() async throws {
    let file = storedFile(receipt: nil)
    let coordinator = ImportedDocumentDeletionCoordinator(
        deleteHealthData: { _ in Issue.record("Must not touch HealthKit") },
        deleteDocument: { _ in Issue.record("Must not delete a record") },
        clearAnalysis: { _ in Issue.record("Must not clear analysis"); return file }
    )
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        await #expect(throws: CancellationError.self) { try await coordinator.deleteAnalysis(file) }
        await #expect(throws: CancellationError.self) { try await coordinator.delete(file) }
    }
    await task.value
}

private actor AnalysisClearProbe {
    var events: [String] = []
    private var firstAttempt = true
    func recordHealthDeletion() { events.append("health") }
    func clear(_ file: StoredImportedFile) throws -> StoredImportedFile {
        events.append("cloud")
        if firstAttempt { firstAttempt = false; throw DeletionTestError.simulatedFailure }
        return file
    }
}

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
