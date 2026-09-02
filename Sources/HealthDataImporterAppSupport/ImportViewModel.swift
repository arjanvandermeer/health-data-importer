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

public struct ImportWorkflowOptions: Equatable, Sendable {
    public var requireReview: Bool

    public init(requireReview: Bool = true) {
        self.requireReview = requireReview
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

public struct PendingHealthImport: Hashable, Sendable {
    public let documentDate: String?
    public let observations: [ImportObservationPresentation]
    public let sourceDocumentReference: String

    public init(
        documentDate: String?,
        observations: [ImportObservationPresentation],
        sourceDocumentReference: String
    ) {
        self.documentDate = documentDate
        self.observations = observations
        self.sourceDocumentReference = sourceDocumentReference
    }
}

public enum ImportReviewAcceptanceError: LocalizedError, Sendable {
    case capabilityUnavailable

    public var errorDescription: String? {
        switch self {
        case .capabilityUnavailable:
            "Apple Health import is not available yet. Your reviewed results are still here."
        }
    }
}

public enum ImportWorkflowState: Hashable, Sendable {
    case idle
    case selecting
    case reading(fileName: String)
    case validatingInput(fileName: String)
    case extracting(fileName: String)
    case validatingResults(fileName: String)
    case reviewing(ImportResultPresentation)
    case importing(ImportResultPresentation)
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

    public var reviewResult: ImportResultPresentation? {
        switch self {
        case .reviewing(let result), .importing(let result):
            result
        default:
            nil
        }
    }

    public var isImportingReviewedMetrics: Bool {
        if case .importing = self { true } else { false }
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
    public typealias Archiver = @Sendable (
        ProcessedImport,
        URL,
        HealthKitImportReceipt
    ) async throws -> ArchivedImportResult
    public typealias DuplicateChecker = @Sendable (URL) async throws -> Void
    public typealias ReadyMetricImporter = @Sendable (
        PendingHealthImport
    ) async throws -> HealthKitImportReceipt
    public typealias StoredFileScanner = @Sendable () async throws -> ImportedFileListing
    public typealias SecurityScopeStarter = @Sendable (URL) -> Bool
    public typealias SecurityScopeStopper = @Sendable (URL) -> Void
    public typealias TimeoutSleeper = @Sendable (Duration) async throws -> Void
    public typealias UptimeProvider = @Sendable () -> TimeInterval
    public typealias TelemetryRecorder = @Sendable (ImportTelemetryEvent) -> Void

    let process: Processor
    let archive: Archiver
    let checkForDuplicate: DuplicateChecker
    let importReadyMetrics: ReadyMetricImporter
    let scanStoredFiles: StoredFileScanner
    let startSecurityScopedAccess: SecurityScopeStarter
    let stopSecurityScopedAccess: SecurityScopeStopper
    let importTimeout: Duration
    let sleep: TimeoutSleeper
    let uptime: UptimeProvider
    let recordTelemetry: TelemetryRecorder

    public init(
        process: @escaping Processor,
        archive: @escaping Archiver,
        checkForDuplicate: @escaping DuplicateChecker = { _ in },
        importReadyMetrics: @escaping ReadyMetricImporter = { _ in
            throw ImportReviewAcceptanceError.capabilityUnavailable
        },
        scanStoredFiles: @escaping StoredFileScanner,
        startSecurityScopedAccess: @escaping SecurityScopeStarter,
        stopSecurityScopedAccess: @escaping SecurityScopeStopper,
        importTimeout: Duration = .seconds(300),
        sleep: @escaping TimeoutSleeper = { try await Task.sleep(for: $0) },
        uptime: @escaping UptimeProvider = { ProcessInfo.processInfo.systemUptime },
        recordTelemetry: @escaping TelemetryRecorder = { _ in }
    ) {
        self.process = process
        self.archive = archive
        self.checkForDuplicate = checkForDuplicate
        self.importReadyMetrics = importReadyMetrics
        self.scanStoredFiles = scanStoredFiles
        self.startSecurityScopedAccess = startSecurityScopedAccess
        self.stopSecurityScopedAccess = stopSecurityScopedAccess
        self.importTimeout = importTimeout
        self.sleep = sleep
        self.uptime = uptime
        self.recordTelemetry = recordTelemetry
    }

    public func recordingTelemetry(with recorder: @escaping TelemetryRecorder) -> Self {
        ImportViewModelDependencies(
            process: process,
            archive: archive,
            checkForDuplicate: checkForDuplicate,
            importReadyMetrics: importReadyMetrics,
            scanStoredFiles: scanStoredFiles,
            startSecurityScopedAccess: startSecurityScopedAccess,
            stopSecurityScopedAccess: stopSecurityScopedAccess,
            importTimeout: importTimeout,
            sleep: sleep,
            uptime: uptime,
            recordTelemetry: recorder
        )
    }

    private static let liveDocumentStore = CloudKitImportedDocumentStore()

    public static let live = ImportViewModelDependencies(
        process: { url, configuration, progress in
            try await HealthDataImporterEngine.processImport(
                at: url,
                configuration: configuration,
                identityProvider: IOSActiveUserIdentityProvider(),
                progress: progress
            )
        },
        archive: { processedImport, url, receipt in
            try await CloudKitImportArchiveCoordinator.archive(
                processedImport,
                originalFileURL: url,
                healthKitImportReceipt: receipt,
                store: liveDocumentStore
            )
        },
        checkForDuplicate: { url in
            try await liveDocumentStore.assertNotDuplicate(fileAt: url)
        },
        importReadyMetrics: { pendingImport in try await HealthKitReadyMetricImporter.live.importMetrics(pendingImport) },
        scanStoredFiles: {
            try await liveDocumentStore.scan()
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
    public private(set) var reviewFailure: ImportWorkflowFailure?
    public private(set) var providerCapability: ImportProviderCapability
    public let supportedFileExtensions: Set<String>

    @ObservationIgnored private var configuration: LLMConfiguration
    @ObservationIgnored private var workflowOptions: ImportWorkflowOptions
    @ObservationIgnored private let dependencies: ImportViewModelDependencies
    @ObservationIgnored private var activeOperationID: UUID?
    @ObservationIgnored private var importTask: Task<Void, Never>?
    @ObservationIgnored private var importStartedAt: TimeInterval?
    @ObservationIgnored private var currentStageStartedAt: TimeInterval?
    @ObservationIgnored private var lastProcessingStage = ImportProcessingStage.reading.rawValue
    @ObservationIgnored private var stageMeasurements: [ImportStageMeasurement] = []
    @ObservationIgnored private var lastSelectedURL: URL?
    @ObservationIgnored private var pendingProcessedImport: ProcessedImport?
    @ObservationIgnored private var pendingSourceURL: URL?
    @ObservationIgnored private var queuedExternalDocumentURL: URL?

    public var canRetry: Bool {
        state.failure != nil && lastSelectedURL != nil
    }

    public init(
        configuration: LLMConfiguration,
        workflowOptions: ImportWorkflowOptions = ImportWorkflowOptions(),
        dependencies: ImportViewModelDependencies = .live
    ) {
        self.configuration = configuration
        self.workflowOptions = workflowOptions
        self.dependencies = dependencies
        self.providerCapability = ImportProviderCapability(configuration: configuration)
        self.supportedFileExtensions = DocumentImportCapabilities.iOSFileExtensions
    }

    public func apply(
        configuration: LLMConfiguration,
        workflowOptions: ImportWorkflowOptions
    ) {
        guard !state.isProcessing, state.reviewResult == nil else {
            return
        }
        self.configuration = configuration
        self.workflowOptions = workflowOptions
        providerCapability = ImportProviderCapability(configuration: configuration)
    }

    deinit {
        importTask?.cancel()
    }

    public func beginSelection() {
        guard !state.isProcessing, state.reviewResult == nil else {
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

    public func handleExternalDocument(_ url: URL) {
        // Opening a document is an explicit user request. It replaces any import or
        // review already on screen while retaining the normal validation pipeline.
        // An accepted HealthKit write must finish before replacement so partially
        // persisted samples cannot be separated from their archive metadata.
        if state.isImportingReviewedMetrics {
            queuedExternalDocumentURL = url
            return
        }
        queuedExternalDocumentURL = nil
        replaceCurrentWorkflow()
        startImport(at: url)
    }

    public func startImport(at url: URL) {
        guard !state.isProcessing, state.reviewResult == nil else {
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

        lastSelectedURL = url
        let operationID = UUID()
        activeOperationID = operationID
        let startedAt = dependencies.uptime()
        importStartedAt = startedAt
        currentStageStartedAt = startedAt
        lastProcessingStage = ImportProcessingStage.reading.rawValue
        stageMeasurements = []
        dependencies.recordTelemetry(
            ImportTelemetryEvent(
                kind: .started,
                durationMilliseconds: 0,
                lastStage: lastProcessingStage,
                provider: configuration.provider.rawValue
            )
        )
        state = .reading(fileName: url.lastPathComponent)
        importTask = Task { [weak self] in
            await self?.performImport(at: url, operationID: operationID)
        }
    }

    public func cancelImport() {
        guard state.isProcessing else {
            return
        }
        recordTerminalOutcome(.cancelled)
        activeOperationID = nil
        importTask?.cancel()
        lastSelectedURL = nil
        state = .cancelled
    }

    public func retryImport() {
        guard canRetry, let lastSelectedURL else {
            return
        }
        startImport(at: lastSelectedURL)
    }

    public func dismissFailure() {
        guard state.failure != nil else {
            return
        }
        lastSelectedURL = nil
        state = .idle
    }

    public func dismissResult() {
        if case .completed = state {
            clearPendingReview()
            state = .idle
        }
    }

    public func acceptReview() {
        guard case .reviewing(let presentation) = state else {
            return
        }
        let readyObservations = presentation.readyObservations
        guard !readyObservations.isEmpty else {
            reviewFailure = ImportWorkflowFailure(
                title: "No metrics are ready",
                message: "Reject this import or review the validation results before continuing."
            )
            return
        }
        guard let processedImport = pendingProcessedImport,
              let sourceURL = pendingSourceURL else {
            reviewFailure = ImportWorkflowFailure(
                title: "Import review expired",
                message: "Upload the document again to recreate the pending review."
            )
            return
        }

        reviewFailure = nil
        let operationID = UUID()
        activeOperationID = operationID
        state = .importing(presentation)
        let pendingImport = PendingHealthImport(
            documentDate: presentation.documentDate,
            observations: readyObservations,
            sourceDocumentReference: HealthKitImportPlanner.sourceDocumentReference(
                for: processedImport
            )
        )
        importTask = Task { [weak self] in
            await self?.performReviewAcceptance(
                pendingImport,
                processedImport: processedImport,
                sourceURL: sourceURL,
                presentation: presentation
            )
        }
    }

    public func rejectReview() {
        guard case .reviewing = state else {
            return
        }
        recordTerminalOutcome(.cancelled)
        clearPendingReview()
        lastSelectedURL = nil
        state = .cancelled
        startQueuedExternalDocumentIfNeeded()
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
        do {
            let processed = try await processWithDeadline(at: url, operationID: operationID)
            guard activeOperationID == operationID else {
                return
            }

            let presentation = try ImportResultPresentation(
                processedImport: processed,
                sourceFileName: url.lastPathComponent
            )
            try Task.checkCancellation()
            guard activeOperationID == operationID else {
                return
            }

            pendingProcessedImport = processed
            pendingSourceURL = url
            reviewFailure = nil
            lastSelectedURL = nil
            if workflowOptions.requireReview {
                state = .reviewing(presentation)
                activeOperationID = nil
                importTask = nil
            } else if presentation.readyObservations.isEmpty {
                state = .reviewing(presentation)
                reviewFailure = ImportWorkflowFailure(
                    title: "No metrics are ready",
                    message: "Review the validation results before continuing."
                )
                activeOperationID = nil
                importTask = nil
            } else {
                state = .importing(presentation)
                let pendingImport = PendingHealthImport(
                    documentDate: presentation.documentDate,
                    observations: presentation.readyObservations,
                    sourceDocumentReference: HealthKitImportPlanner.sourceDocumentReference(
                        for: processed
                    )
                )
                await performReviewAcceptance(
                    pendingImport,
                    processedImport: processed,
                    sourceURL: url,
                    presentation: presentation
                )
            }
        } catch let error as ImportDeadlineExceeded {
            guard activeOperationID == operationID else {
                return
            }
            state = .failed(
                ImportWorkflowFailure(
                    title: "Import timed out",
                    message: error.localizedDescription
                )
            )
            recordTerminalOutcome(.timedOut)
            activeOperationID = nil
            importTask = nil
        } catch is CancellationError {
            guard activeOperationID == operationID else {
                return
            }
            state = .cancelled
            recordTerminalOutcome(.cancelled)
            activeOperationID = nil
            importTask = nil
        } catch let error as DuplicateDocumentError {
            guard activeOperationID == operationID else {
                return
            }
            state = .failed(
                ImportWorkflowFailure(
                    title: "Document already imported",
                    message: error.localizedDescription
                )
            )
            recordTerminalOutcome(.duplicate)
            lastSelectedURL = nil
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
            recordTerminalOutcome(.failed)
            activeOperationID = nil
            importTask = nil
        }
    }

    private func performReviewAcceptance(
        _ pendingImport: PendingHealthImport,
        processedImport: ProcessedImport,
        sourceURL: URL,
        presentation: ImportResultPresentation
    ) async {
        do {
            try await dependencies.checkForDuplicate(sourceURL)
            try Task.checkCancellation()
            let receipt = try await dependencies.importReadyMetrics(pendingImport)
            try Task.checkCancellation()

            let archived = try await dependencies.archive(processedImport, sourceURL, receipt)
            let completedPresentation = try ImportResultPresentation(
                processedImport: archived.processedImport,
                archiveWarning: archived.archiveWarning,
                sourceFileName: sourceURL.lastPathComponent
            )
            try Task.checkCancellation()

            state = .completed(completedPresentation)
            recordTerminalOutcome(.succeeded)
            clearPendingReview()
            activeOperationID = nil
            importTask = nil
            await refreshStoredFiles()
            startQueuedExternalDocumentIfNeeded()
        } catch is CancellationError {
            state = .reviewing(presentation)
            reviewFailure = ImportWorkflowFailure(
                title: "Apple Health import was cancelled",
                message: "No completion was recorded. You can safely try again."
            )
            activeOperationID = nil
            importTask = nil
        } catch let error as DuplicateDocumentError {
            state = .reviewing(presentation)
            reviewFailure = ImportWorkflowFailure(
                title: "Document already imported",
                message: error.localizedDescription
            )
            recordTerminalOutcome(.duplicate)
            activeOperationID = nil
            importTask = nil
        } catch {
            state = .reviewing(presentation)
            reviewFailure = ImportWorkflowFailure(
                title: "Apple Health import could not be completed",
                message: error.localizedDescription
            )
            activeOperationID = nil
            importTask = nil
        }
    }

    private func startQueuedExternalDocumentIfNeeded() {
        guard let url = queuedExternalDocumentURL else {
            return
        }
        queuedExternalDocumentURL = nil
        replaceCurrentWorkflow()
        startImport(at: url)
    }

    private func replaceCurrentWorkflow() {
        if state.isProcessing || state.reviewResult != nil {
            recordTerminalOutcome(.cancelled)
        }
        activeOperationID = nil
        importTask?.cancel()
        importTask = nil
        importStartedAt = nil
        lastSelectedURL = nil
        clearPendingReview()
        state = .idle
    }

    private func clearPendingReview() {
        pendingProcessedImport = nil
        pendingSourceURL = nil
        reviewFailure = nil
    }

    private func apply(
        _ stage: ImportProcessingStage,
        fileName: String,
        operationID: UUID
    ) {
        guard activeOperationID == operationID else {
            return
        }
        if lastProcessingStage != stage.rawValue {
            let transitionedAt = dependencies.uptime()
            if let importStartedAt, let currentStageStartedAt {
                recordCompletedStage(
                    at: transitionedAt,
                    importStartedAt: importStartedAt,
                    stageStartedAt: currentStageStartedAt
                )
            }
            lastProcessingStage = stage.rawValue
            currentStageStartedAt = transitionedAt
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

    private func processWithDeadline(at url: URL, operationID: UUID) async throws -> ProcessedImport {
        let race = ImportDeadlineRace()
        let process = dependencies.process
        let checkForDuplicate = dependencies.checkForDuplicate
        let startSecurityScopedAccess = dependencies.startSecurityScopedAccess
        let stopSecurityScopedAccess = dependencies.stopSecurityScopedAccess
        let configuration = configuration
        let fileName = url.lastPathComponent
        let viewModel = self
        let processingTask = Task.detached(priority: .userInitiated) {
            let accessGranted = startSecurityScopedAccess(url)
            defer {
                if accessGranted {
                    stopSecurityScopedAccess(url)
                }
            }
            do {
                try await checkForDuplicate(url)
                try Task.checkCancellation()
                let processed = try await process(url, configuration) { stage in
                    await viewModel.apply(stage, fileName: fileName, operationID: operationID)
                }
                await race.resolve(.processed(processed))
            } catch is CancellationError {
                await race.resolve(.cancelled)
            } catch {
                await race.resolve(.failed(error))
            }
        }
        let timeout = dependencies.importTimeout
        let sleep = dependencies.sleep
        let timeoutTask = Task.detached {
            do {
                try await sleep(timeout)
                await race.resolve(.timedOut)
            } catch {
                // Cancellation means processing completed before the deadline.
            }
        }

        let outcome = await withTaskCancellationHandler {
            await race.wait()
        } onCancel: {
            processingTask.cancel()
            timeoutTask.cancel()
            Task {
                await race.resolve(.cancelled)
            }
        }
        processingTask.cancel()
        timeoutTask.cancel()

        switch outcome {
        case .processed(let processed):
            return processed
        case .failed(let error):
            throw error
        case .cancelled:
            throw CancellationError()
        case .timedOut:
            throw ImportDeadlineExceeded(timeoutSeconds: Int(timeout.components.seconds))
        }
    }

    private func recordTerminalOutcome(_ outcome: ImportTerminalOutcome) {
        guard let importStartedAt else {
            return
        }
        let finishedAt = dependencies.uptime()
        recordCompletedStage(
            at: finishedAt,
            importStartedAt: importStartedAt,
            stageStartedAt: currentStageStartedAt ?? importStartedAt
        )
        let elapsed = max(0, finishedAt - importStartedAt)
        dependencies.recordTelemetry(
            ImportTelemetryEvent(
                kind: .finished,
                outcome: outcome,
                durationMilliseconds: Int64((elapsed * 1_000).rounded()),
                lastStage: lastProcessingStage,
                provider: configuration.provider.rawValue,
                stageMeasurements: stageMeasurements
            )
        )
        self.importStartedAt = nil
        currentStageStartedAt = nil
        stageMeasurements = []
    }

    private func recordCompletedStage(
        at finishedAt: TimeInterval,
        importStartedAt: TimeInterval,
        stageStartedAt: TimeInterval
    ) {
        let duration = Int64((max(0, finishedAt - stageStartedAt) * 1_000).rounded())
        let measurement = ImportStageMeasurement(
            stage: lastProcessingStage,
            durationMilliseconds: duration
        )
        stageMeasurements.append(measurement)
        let totalDuration = Int64((max(0, finishedAt - importStartedAt) * 1_000).rounded())
        dependencies.recordTelemetry(
            ImportTelemetryEvent(
                kind: .stageCompleted,
                durationMilliseconds: totalDuration,
                lastStage: lastProcessingStage,
                provider: configuration.provider.rawValue,
                stageMeasurements: [measurement]
            )
        )
    }
}
