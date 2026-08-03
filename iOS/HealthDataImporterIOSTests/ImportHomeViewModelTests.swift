import XCTest
@testable import HealthDataImporterIOS

@MainActor
final class ImportHomeViewModelTests: XCTestCase {
    func testSelectionAndSelectionErrorUpdateState() {
        let model = ImportHomeViewModel(dependencies: testDependencies())

        model.selectDocument()
        XCTAssertTrue(model.isFilePickerPresented)

        model.handleFileSelection(.failure(ViewModelTestError.selectionFailed))
        XCTAssertEqual(model.errorMessage, "Selection failed")
    }

    func testSuccessfulProcessingPublishesResultRefreshesFilesAndReleasesSecurityScope() async {
        let scope = SecurityScopeSpy(accessGranted: true)
        let stored = storedFile()
        let processed = ProcessedImport(output: "validated output", documentDate: "2026-07-05")
        let dependencies = testDependencies(
            processImport: { _, _ in processed },
            archiveImport: { value, _ in
                ArchivedImportResult(
                    processedImport: value,
                    storedFile: stored,
                    archiveWarning: "archive warning"
                )
            },
            scanFiles: { ImportedFileListing(files: [stored], issues: []) },
            scope: scope
        )
        let model = ImportHomeViewModel(dependencies: dependencies)

        await model.process(URL(fileURLWithPath: "/tmp/report.pdf"))

        XCTAssertFalse(model.isProcessing)
        XCTAssertEqual(model.result?.text, "validated output")
        XCTAssertEqual(model.result?.archiveWarning, "archive warning")
        XCTAssertEqual(model.storedFiles, [stored])
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(scope.startCount, 1)
        XCTAssertEqual(scope.stopCount, 1)
    }

    func testProcessingFailurePublishesErrorAndReleasesSecurityScope() async {
        let scope = SecurityScopeSpy(accessGranted: true)
        let dependencies = testDependencies(
            processImport: { _, _ in throw ViewModelTestError.processingFailed },
            scope: scope
        )
        let model = ImportHomeViewModel(dependencies: dependencies)

        await model.process(URL(fileURLWithPath: "/tmp/report.pdf"))

        XCTAssertFalse(model.isProcessing)
        XCTAssertNil(model.result)
        XCTAssertEqual(model.errorMessage, "Processing failed")
        XCTAssertEqual(scope.startCount, 1)
        XCTAssertEqual(scope.stopCount, 1)
    }

    func testSecurityScopeIsNotStoppedWhenAccessWasNotGranted() async {
        let scope = SecurityScopeSpy(accessGranted: false)
        let model = ImportHomeViewModel(dependencies: testDependencies(scope: scope))

        await model.process(URL(fileURLWithPath: "/tmp/report.pdf"))

        XCTAssertEqual(scope.startCount, 1)
        XCTAssertEqual(scope.stopCount, 0)
    }

    func testRefreshPublishesFilesAndNonFatalMetadataIssues() {
        let stored = storedFile()
        let listing = ImportedFileListing(
            files: [stored],
            issues: [ImportedFileStoreIssue(metadataFileName: "bad.metadata.json", message: "Metadata unreadable")]
        )
        let model = ImportHomeViewModel(
            dependencies: testDependencies(scanFiles: { listing })
        )

        model.refreshStoredFiles()

        XCTAssertEqual(model.storedFiles, [stored])
        XCTAssertEqual(model.errorMessage, "Metadata unreadable")
    }

    func testRefreshTreatsUnavailableICloudAsAnEmptyNonErrorState() {
        let model = ImportHomeViewModel(
            dependencies: testDependencies(scanFiles: { throw ImportedFileStoreError.iCloudUnavailable })
        )

        model.refreshStoredFiles()

        XCTAssertTrue(model.storedFiles.isEmpty)
        XCTAssertNil(model.errorMessage)
    }

    func testRefreshReportsUnexpectedStoreError() {
        let model = ImportHomeViewModel(
            dependencies: testDependencies(scanFiles: { throw ViewModelTestError.scanFailed })
        )

        model.refreshStoredFiles()

        XCTAssertEqual(model.errorMessage, "Refresh failed")
    }

    func testDeletionRemovesOnlySuccessfullyDeletedRows() {
        let first = storedFile(id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!)
        let second = storedFile(id: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!)
        let deletion = DeletionSpy()
        let model = ImportHomeViewModel(
            dependencies: testDependencies(
                scanFiles: { ImportedFileListing(files: [first, second], issues: []) },
                deleteFile: { deletion.delete($0) }
            )
        )
        model.refreshStoredFiles()

        model.delete(at: IndexSet(integer: 0))

        XCTAssertEqual(deletion.deletedIDs, [first.id])
        XCTAssertEqual(model.storedFiles, [second])
        XCTAssertNil(model.errorMessage)
    }

    func testDeletionFailureKeepsRowsAndReportsError() {
        let stored = storedFile()
        let model = ImportHomeViewModel(
            dependencies: testDependencies(
                scanFiles: { ImportedFileListing(files: [stored], issues: []) },
                deleteFile: { _ in throw ViewModelTestError.deletionFailed }
            )
        )
        model.refreshStoredFiles()

        model.delete(at: IndexSet(integer: 0))

        XCTAssertEqual(model.storedFiles, [stored])
        XCTAssertEqual(model.errorMessage, "Deletion failed")
    }

    func testStoredFileURLUsesInjectedStore() {
        let stored = storedFile()
        let expected = URL(fileURLWithPath: "/tmp/stored.pdf")
        let model = ImportHomeViewModel(
            dependencies: testDependencies(storedFileURL: { _ in expected })
        )

        XCTAssertEqual(model.fileURL(for: stored), expected)
    }
}

private func testDependencies(
    processImport: @escaping @Sendable (URL, LLMConfiguration) async throws -> ProcessedImport = { _, _ in
        ProcessedImport(output: "output", documentDate: nil)
    },
    archiveImport: @escaping @Sendable (ProcessedImport, URL) -> ArchivedImportResult = { processed, _ in
        ArchivedImportResult(processedImport: processed, storedFile: nil, archiveWarning: nil)
    },
    scanFiles: @escaping @Sendable () throws -> ImportedFileListing = {
        ImportedFileListing(files: [], issues: [])
    },
    deleteFile: @escaping @Sendable (UUID) throws -> Void = { _ in },
    storedFileURL: @escaping @Sendable (UUID) throws -> URL = { _ in URL(fileURLWithPath: "/tmp/stored.pdf") },
    scope: SecurityScopeSpy = SecurityScopeSpy(accessGranted: true)
) -> ImportHomeDependencies {
    ImportHomeDependencies(
        configuration: LLMConfiguration(
            provider: .appleFoundation,
            apiKey: "",
            model: "test",
            apiKeySource: "test"
        ),
        processImport: processImport,
        archiveImport: archiveImport,
        scanFiles: scanFiles,
        deleteFile: deleteFile,
        storedFileURL: storedFileURL,
        startSecurityScope: { scope.start($0) },
        stopSecurityScope: { scope.stop($0) }
    )
}

private func storedFile(id: UUID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!) -> StoredImportedFile {
    StoredImportedFile(
        id: id,
        fileName: "Report.pdf",
        documentDate: "2026-07-05",
        uploadedAt: Date(timeIntervalSince1970: 1_700_000_000),
        storedFileName: "\(id.uuidString)-Report.pdf"
    )
}

private final class SecurityScopeSpy: @unchecked Sendable {
    private let lock = NSLock()
    private let accessGranted: Bool
    private var starts = 0
    private var stops = 0

    init(accessGranted: Bool) {
        self.accessGranted = accessGranted
    }

    var startCount: Int { lock.withLock { starts } }
    var stopCount: Int { lock.withLock { stops } }

    func start(_ url: URL) -> Bool {
        lock.withLock { starts += 1 }
        return accessGranted
    }

    func stop(_ url: URL) {
        lock.withLock { stops += 1 }
    }
}

private final class DeletionSpy: @unchecked Sendable {
    private let lock = NSLock()
    private var ids: [UUID] = []

    var deletedIDs: [UUID] { lock.withLock { ids } }

    func delete(_ id: UUID) {
        lock.withLock { ids.append(id) }
    }
}

private enum ViewModelTestError: LocalizedError {
    case deletionFailed, processingFailed, scanFailed, selectionFailed

    var errorDescription: String? {
        switch self {
        case .deletionFailed: "Deletion failed"
        case .processingFailed: "Processing failed"
        case .scanFailed: "Refresh failed"
        case .selectionFailed: "Selection failed"
        }
    }
}
