import Foundation
import Testing
import HealthDataImporterCore
@testable import HealthDataImporterAppSupport

private func reanalysisFile(receipt: HealthKitImportReceipt?) -> StoredImportedFile {
    StoredImportedFile(id: UUID(), fileName: "report.pdf", documentDate: "2026-07-05",
                       uploadedAt: Date(timeIntervalSince1970: 100), storedFileName: "original",
                       processedOutput: makeValidatedImport().output, healthKitImportReceipt: receipt)
}

private let oldObject = HealthKitImportedObjectReference(externalUUID: UUID(), typeIdentifier: "HKQuantityTypeIdentifier.height")

private actor ReanalysisDirectoryProbe {
    var directory: URL?
    func set(_ value: URL) { directory = value }
}

@MainActor
@Test func reanalysisCancellationCleansLateRetrievalWithoutStartingAnalysis() async throws {
    let started = AsyncSignal()
    let release = AsyncSignal()
    let returned = AsyncSignal()
    let directories = ReanalysisDirectoryProbe()
    let processes = LockedCounter()
    let model = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: .init(
        process: { _, _, _ in processes.increment(); return makeValidatedImport() },
        archive: { result, _, _ in .init(processedImport: result, storedFile: nil, archiveWarning: nil) },
        scanStoredFiles: { .init(files: [], issues: []) },
        startSecurityScopedAccess: { _ in false }, stopSecurityScopedAccess: { _ in },
        retrieveForReanalysis: { _, directory in
            await directories.set(directory)
            await started.signal()
            await release.wait()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("report.pdf")
            try Data("private temporary copy".utf8).write(to: url)
            await returned.signal()
            return url
        }
    ))
    let file = reanalysisFile(receipt: .init(objects: [oldObject]))
    model.reanalyse(file)
    do {
        try #require(await started.wait(timeout: 5), "Re-analysis retrieval never started.")
        model.reanalyse(file) // A second tap cannot start another active retrieval.
        model.cancelImport()
        await release.signal()
        try #require(await returned.wait(timeout: 5), "Cancelled retrieval never returned.")
        await model.waitForCurrentImport()
        let directory = try #require(await directories.directory)
        for _ in 0..<100 where FileManager.default.fileExists(atPath: directory.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        #expect(processes.value == 0)
        #expect(model.state == .cancelled)
    } catch {
        model.cancelImport()
        await release.signal()
        throw error
    }
}

@MainActor
@Test func reanalysisFailsSafelyForMissingOriginalHistoryAndRetrievalFailure() async {
    let retrieves = LockedCounter()
    let model = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: .init(
        process: { _, _, _ in makeValidatedImport() },
        archive: { result, _, _ in .init(processedImport: result, storedFile: nil, archiveWarning: nil) },
        scanStoredFiles: { .init(files: [], issues: []) },
        startSecurityScopedAccess: { _ in false }, stopSecurityScopedAccess: { _ in },
        retrieveForReanalysis: { _, _ in retrieves.increment(); throw ReanalysisError.missingOriginal }
    ))
    let removed = StoredImportedFile(id: UUID(), fileName: "report.pdf", documentDate: nil,
                                     uploadedAt: Date(), storedFileName: "removed", originalRemovedAt: Date())
    model.reanalyse(removed)
    #expect(model.state.failure?.title == "Re-analysis unavailable")
    #expect(retrieves.value == 0)
    model.dismissFailure()
    model.reanalyse(reanalysisFile(receipt: nil))
    await model.waitForCurrentImport()
    #expect(model.state.failure != nil)
    #expect(retrieves.value == 0)
    model.dismissFailure()
    model.reanalyse(reanalysisFile(receipt: .init(objects: [oldObject])))
    await model.waitForCurrentImport()
    #expect(model.state.failure != nil)
    #expect(retrieves.value == 1)
}

@MainActor
@Test func choosingANewUploadAfterFailedReanalysisRestoresDuplicateChecks() async throws {
    let processes = LockedCounter()
    let duplicateChecks = LockedCounter()
    let directories = ReanalysisDirectoryProbe()
    let model = ImportViewModel(configuration: appSupportTestConfiguration, dependencies: .init(
        process: { _, _, _ in
            processes.increment()
            if processes.value == 1 { throw AppSupportTestError.processingFailed }
            return makeValidatedImport()
        },
        archive: { result, _, _ in .init(processedImport: result, storedFile: nil, archiveWarning: nil) },
        checkForDuplicate: { _ in duplicateChecks.increment() },
        scanStoredFiles: { .init(files: [], issues: []) },
        startSecurityScopedAccess: { _ in false }, stopSecurityScopedAccess: { _ in },
        retrieveForReanalysis: { _, directory in
            await directories.set(directory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("report.pdf")
            try Data("original".utf8).write(to: url)
            return url
        }
    ))
    model.reanalyse(reanalysisFile(receipt: .init(objects: [oldObject])))
    for _ in 0..<200 where model.state.failure == nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(model.state.failure != nil)
    #expect(duplicateChecks.value == 0)
    model.beginSelection()
    model.handleFileSelection(.success([URL(fileURLWithPath: "/tmp/new-report.pdf")]))
    await model.waitForCurrentImport()
    #expect(model.state.reviewResult?.isReanalysis == false)
    #expect(duplicateChecks.value == 1)
    let directory = try #require(await directories.directory)
    #expect(!FileManager.default.fileExists(atPath: directory.path))
}

@Test func reanalysisReceiptHistoryMigratesLegacyAndPreservesAllSavedKeys() throws {
    let observation = try ImportResultPresentation(processedImport: makeValidatedImport()).readyObservations[0]
    let key = try ReanalysisPolicy.key(for: observation)
    let legacy = reanalysisFile(receipt: .init(objects: [oldObject]))
    #expect(try ReanalysisPolicy.savedKeys(in: legacy) == [key])
    #expect(try ReanalysisPolicy.savedKeys(in: reanalysisFile(receipt: .init(objects: []))).isEmpty)
    #expect(throws: ReanalysisError.self) { try ReanalysisPolicy.savedKeys(in: reanalysisFile(receipt: nil)) }
    #expect(throws: ReanalysisError.self) {
        try ReanalysisPolicy.savedKeys(in: reanalysisFile(receipt: .init(objects: [oldObject, oldObject])))
    }
    let merged = try ReanalysisPolicy.merging(.init(objects: [oldObject], measurementKeys: ["new"]), with: legacy)
    #expect(merged.objects == [oldObject])
    #expect(Set(merged.measurementKeys ?? []) == [key, "new"])
    let migrated = reanalysisFile(receipt: merged)
    #expect(try ReanalysisPolicy.savedKeys(in: migrated) == [key, "new"])
    let data = try JSONEncoder().encode(merged)
    #expect(try JSONDecoder().decode(HealthKitImportReceipt.self, from: data) == merged)
    #expect(try JSONDecoder().decode(HealthKitImportReceipt.self, from: Data("{\"version\":1,\"objects\":[]}".utf8)).measurementKeys == nil)
}

@Test func reanalysisKeysIgnoreModelLabelsOrderAndEquivalentNumericFormatting() throws {
    func observation(value: String? = "1.78", date: String? = "2026-07-05", decision: ImportObservationDecision = .accepted) -> ImportObservationPresentation {
        .init(index: 99, name: "Different model label", value: "178", unit: "cm", date: date,
              category: "vital", appleHealthKey: "HKQuantityTypeIdentifier.height", canonicalValue: value,
              canonicalUnit: "m", sourceText: "another quote", decision: decision, reasons: [])
    }
    let old = try ImportResultPresentation(processedImport: makeValidatedImport()).readyObservations[0]
    #expect(try ReanalysisPolicy.key(for: old) == ReanalysisPolicy.key(for: observation(value: "1.780", date: "05 Jul 2026")))
    #expect(try ReanalysisPolicy.key(for: old) != ReanalysisPolicy.key(for: observation(date: "2026-07-06")))
    #expect(try ReanalysisPolicy.key(for: observation(value: "120/80")) == ReanalysisPolicy.key(for: observation(value: "120.0/80.00")))
    for invalid in [observation(value: nil), observation(value: "NaN"), observation(value: "1/"), observation(value: ""), observation(date: nil), observation(date: "not a date"), observation(decision: .rejected)] {
        #expect(throws: ReanalysisError.self) { try ReanalysisPolicy.key(for: invalid) }
    }
    #expect(ReanalysisError.missingOriginal.errorDescription != nil)
    #expect(ReanalysisError.incompleteHistory.errorDescription != nil)
    #expect(ReanalysisError.unavailable.errorDescription != nil)
}

@Test func reanalysisRetainsSavedRowsEvenWhenNewModelMissesThem() throws {
    let previous = reanalysisFile(receipt: .init(objects: [oldObject]))
    var current = try ImportResultPresentation(processedImport: makeValidatedImport())
    current.observations.removeAll { $0.index == 0 }
    let review = try ReanalysisPolicy.prepareReview(current, previous: previous)
    let saved = try #require(review.observations.last)
    #expect(saved.name == "Height")
    #expect(saved.value == "178")
    #expect(saved.sourceText == "Height 178 cm Self-reported")
    #expect(review.alreadySavedIndices.contains(saved.index))
    #expect(review.readyObservations.isEmpty)
    #expect(review.observations.count == 3)
    let receipt = try ReanalysisPolicy.merging(.init(objects: [], measurementKeys: []), with: previous)
    let nextArchive = StoredImportedFile(id: previous.id, fileName: previous.fileName, documentDate: previous.documentDate,
                                         uploadedAt: previous.uploadedAt, storedFileName: previous.storedFileName,
                                         processedOutput: "{}", healthKitImportReceipt: receipt)
    let nextReview = try ReanalysisPolicy.prepareReview(current, previous: nextArchive)
    #expect(nextReview.observations.last?.sourceText == saved.sourceText)
    #expect(nextReview.alreadySavedIndices == review.alreadySavedIndices)
}

@MainActor
@Test(arguments: [true, false])
func reanalysisUsesExistingFlowFiltersSavedRowsAndUpdatesOneArchive(saveNew: Bool) async throws {
    let old = reanalysisFile(receipt: .init(objects: [oldObject]))
    var root = try JSONSerialization.jsonObject(with: Data(makeValidatedImport().output.utf8)) as! [String: Any]
    var validation = root["validation"] as! [String: Any]
    var observations = validation["observations"] as! [[String: Any]]
    observations[1]["decision"] = "accept"
    observations[1]["canonicalValue"] = 36.7
    validation["observations"] = observations
    root["validation"] = validation
    let processed = ProcessedImport(output: String(decoding: try JSONSerialization.data(withJSONObject: root), as: UTF8.self), documentDate: old.documentDate)
    let writes = LockedPendingHealthImports()
    let receipts = LockedHealthKitReceipts()
    let duplicateChecks = LockedCounter()
    let archives = LockedCounter()
    let updates = LockedCounter()
    let newObject = HealthKitImportedObjectReference(externalUUID: UUID(), typeIdentifier: "HKQuantityTypeIdentifier.bodyTemperature")
    let model = ImportViewModel(configuration: appSupportTestConfiguration,
                                workflowOptions: .init(enableIntermediateScreen: false, requireReview: false), dependencies: .init(
        process: { _, configuration, _ in
            #expect(configuration == appSupportTestConfiguration)
            return processed
        },
        archive: { result, _, _ in
            archives.increment()
            return ArchivedImportResult(processedImport: result, storedFile: nil, archiveWarning: nil)
        },
        checkForDuplicate: { _ in duplicateChecks.increment() },
        importReadyMetrics: { pending in writes.append(pending); return .init(objects: [newObject]) },
        scanStoredFiles: { .init(files: [], issues: []) },
        startSecurityScopedAccess: { _ in false }, stopSecurityScopedAccess: { _ in },
        retrieveForReanalysis: { file, directory in
            #expect(file.id == old.id)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent(file.fileName)
            try Data("test original".utf8).write(to: url)
            return url
        },
        updateAnalysis: { file, _, receipt in
            #expect(file == old)
            updates.increment(); receipts.append(receipt)
            return file
        }
    ))
    model.reanalyse(old)
    for _ in 0..<200 where model.state.reviewResult == nil && model.state.failure == nil {
        try await Task.sleep(for: .milliseconds(10))
    }
    let review = try #require(model.state.reviewResult)
    #expect(review.isReanalysis)
    #expect(review.alreadySavedIndices == [0])
    #expect(review.observations.count == 3)
    #expect(review.readyObservations.map(\.index) == [1])
    #expect(writes.values.isEmpty) // Re-analysis always pauses, even with automatic processing enabled.
    model.acceptReview(selectedIndices: saveNew ? [0, 1, 2] : [0, 2])
    await model.waitForCurrentImport()
    #expect(model.state.failure == nil)
    #expect(model.reviewFailure == nil)
    #expect(writes.values.count == (saveNew ? 1 : 0))
    if saveNew { #expect(writes.values[0].observations.map(\.index) == [1]) }
    #expect(updates.value == 1)
    #expect(archives.value == 0)
    #expect(duplicateChecks.value == 0)
    #expect(Set(receipts.values[0].objects) == Set(saveNew ? [oldObject, newObject] : [oldObject]))
    #expect(receipts.values[0].measurementKeys?.count == (saveNew ? 2 : 1))
}
