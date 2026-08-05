import Foundation
import HealthDataImporterCore
import Observation

public struct ImportProviderCapability: Hashable, Sendable {
    public let name: String
    public let detail: String

    public init(configuration: LLMConfiguration) {
        switch configuration.provider {
        case .appleFoundation:
            name = "Apple Foundation Models"
            detail = "On-device extraction"
        case .openRouter:
            name = "OpenRouter"
            if configuration.endpoint.host?.lowercased() == "openrouter.ai" {
                detail = "Remote extraction through OpenRouter"
            } else {
                detail = "Remote extraction through the configured proxy"
            }
        }
    }
}

public struct ImportWorkflowFailure: Hashable, Sendable {
    public let title: String
    public let message: String

    public init(title: String, message: String) {
        self.title = title
        self.message = message
    }
}

public enum ImportWorkflowState: Hashable, Sendable {
    case idle
    case selecting
    case reading(fileName: String)
    case validatingInput(fileName: String)
    case extracting(fileName: String)
    case validatingResults(fileName: String)
    case completed(ImportResultPresentation)
    case failed(ImportWorkflowFailure)
    case cancelled

    public var isSelecting: Bool {
        if case .selecting = self { true } else { false }
    }

    public var isProcessing: Bool {
        switch self {
        case .reading, .validatingInput, .extracting, .validatingResults:
            true
        default:
            false
        }
    }

    public var progressTitle: String? {
        switch self {
        case .reading:
            "Reading document"
        case .validatingInput:
            "Checking document safety"
        case .extracting:
            "Extracting health data"
        case .validatingResults:
            "Validating extracted values"
        default:
            nil
        }
    }

    public var completedResult: ImportResultPresentation? {
        if case .completed(let result) = self { result } else { nil }
    }

    public var failure: ImportWorkflowFailure? {
        if case .failed(let failure) = self { failure } else { nil }
    }
}

public struct ImportViewModelDependencies: Sendable {
    public typealias Processor = @Sendable (
        URL,
        LLMConfiguration,
        @escaping ImportProgressHandler
    ) async throws -> ProcessedImport
    public typealias Archiver = @Sendable (ProcessedImport, URL) -> ArchivedImportResult
    public typealias StoredFileScanner = @Sendable () async throws -> ImportedFileListing
    public typealias SecurityScopeStarter = @Sendable (URL) -> Bool
    public typealias SecurityScopeStopper = @Sendable (URL) -> Void

    let process: Processor
    let archive: Archiver
    let scanStoredFiles: StoredFileScanner
    let startSecurityScopedAccess: SecurityScopeStarter
    let stopSecurityScopedAccess: SecurityScopeStopper

    public init(
        process: @escaping Processor,
        archive: @escaping Archiver,
        scanStoredFiles: @escaping StoredFileScanner,
        startSecurityScopedAccess: @escaping SecurityScopeStarter,
        stopSecurityScopedAccess: @escaping SecurityScopeStopper
    ) {
        self.process = process
        self.archive = archive
        self.scanStoredFiles = scanStoredFiles
        self.startSecurityScopedAccess = startSecurityScopedAccess
        self.stopSecurityScopedAccess = stopSecurityScopedAccess
    }

    public static let live = ImportViewModelDependencies(
        process: { url, configuration, progress in
            try await HealthDataImporterEngine.processImport(
                at: url,
                configuration: configuration,
                identityProvider: IOSActiveUserIdentityProvider(),
                progress: progress
            )
        },
        archive: { processedImport, url in
            ImportArchiveCoordinator.archive(processedImport, originalFileURL: url)
        },
        scanStoredFiles: {
            try ImportedFileStore().scan()
        },
        startSecurityScopedAccess: { url in
            url.startAccessingSecurityScopedResource()
        },
        stopSecurityScopedAccess: { url in
            url.stopAccessingSecurityScopedResource()
        }
    )
}

@MainActor
@Observable
public final class ImportViewModel {
    public private(set) var state: ImportWorkflowState = .idle
    public private(set) var storedFiles: [StoredImportedFile] = []
    public private(set) var storageWarning: String?
    public let providerCapability: ImportProviderCapability
    public let supportedFileExtensions: Set<String>

    @ObservationIgnored private let configuration: LLMConfiguration
    @ObservationIgnored private let dependencies: ImportViewModelDependencies
    @ObservationIgnored private var activeOperationID: UUID?
    @ObservationIgnored private var importTask: Task<Void, Never>?

    public init(
        configuration: LLMConfiguration,
        dependencies: ImportViewModelDependencies = .live
    ) {
        self.configuration = configuration
        self.dependencies = dependencies
        self.providerCapability = ImportProviderCapability(configuration: configuration)
        self.supportedFileExtensions = DocumentImportCapabilities.iOSFileExtensions
    }

    deinit {
        importTask?.cancel()
    }

    public func beginSelection() {
        guard !state.isProcessing else {
            return
        }
        state = .selecting
    }

    public func cancelSelection() {
        guard state.isSelecting else {
            return
        }
        state = .idle
    }

    public func handleFileSelection(_ result: Result<[URL], Error>) {
        do {
            guard let url = try result.get().first else {
                state = .idle
                return
            }
            startImport(at: url)
        } catch is CancellationError {
            state = .idle
        } catch let error as CocoaError where error.code == .userCancelled {
            state = .idle
        } catch {
            state = .failed(
                ImportWorkflowFailure(
                    title: "Document selection failed",
                    message: error.localizedDescription
                )
            )
        }
    }

    public func startImport(at url: URL) {
        guard !state.isProcessing else {
            return
        }
        guard DocumentImportCapabilities.supportsOnIOS(fileURL: url) else {
            let fileType = url.pathExtension.isEmpty ? "unknown" : url.pathExtension.uppercased()
            state = .failed(
                ImportWorkflowFailure(
                    title: "Unsupported document",
                    message: "\(fileType) files cannot be extracted on iOS. Select a PDF or HTML document."
                )
            )
            return
        }

        let operationID = UUID()
        activeOperationID = operationID
        state = .reading(fileName: url.lastPathComponent)
        importTask = Task { [weak self] in
            await self?.performImport(at: url, operationID: operationID)
        }
    }

    public func cancelImport() {
        guard state.isProcessing else {
            return
        }
        activeOperationID = nil
        importTask?.cancel()
        state = .cancelled
    }

    public func dismissResult() {
        if case .completed = state {
            state = .idle
        }
    }

    public func refreshStoredFiles() async {
        do {
            let listing = try await dependencies.scanStoredFiles()
            storedFiles = listing.files
            storageWarning = listing.issues.isEmpty
                ? nil
                : listing.issues.map(\.message).joined(separator: "\n")
        } catch ImportedFileStoreError.iCloudUnavailable {
            storedFiles = []
            storageWarning = nil
        } catch {
            storageWarning = error.localizedDescription
        }
    }

    func waitForCurrentImport() async {
        await importTask?.value
    }

    private func performImport(at url: URL, operationID: UUID) async {
        let accessGranted = dependencies.startSecurityScopedAccess(url)
        defer {
            if accessGranted {
                dependencies.stopSecurityScopedAccess(url)
            }
        }

        do {
            let processed = try await dependencies.process(url, configuration) { [weak self] stage in
                await self?.apply(stage, fileName: url.lastPathComponent, operationID: operationID)
            }
            try Task.checkCancellation()
            guard activeOperationID == operationID else {
                return
            }

            let archived = dependencies.archive(processed, url)
            try Task.checkCancellation()
            let presentation = try ImportResultPresentation(
                processedImport: archived.processedImport,
                archiveWarning: archived.archiveWarning
            )
            try Task.checkCancellation()
            guard activeOperationID == operationID else {
                return
            }

            state = .completed(presentation)
            activeOperationID = nil
            importTask = nil
            await refreshStoredFiles()
        } catch is CancellationError {
            guard activeOperationID == operationID else {
                return
            }
            state = .cancelled
            activeOperationID = nil
            importTask = nil
        } catch {
            guard activeOperationID == operationID else {
                return
            }
            state = .failed(
                ImportWorkflowFailure(
                    title: "Import could not be completed",
                    message: error.localizedDescription
                )
            )
            activeOperationID = nil
            importTask = nil
        }
    }

    private func apply(
        _ stage: ImportProcessingStage,
        fileName: String,
        operationID: UUID
    ) {
        guard activeOperationID == operationID else {
            return
        }
        switch stage {
        case .reading:
            state = .reading(fileName: fileName)
        case .validatingInput:
            state = .validatingInput(fileName: fileName)
        case .extracting:
            state = .extracting(fileName: fileName)
        case .validatingResults:
            state = .validatingResults(fileName: fileName)
        }
    }
}
