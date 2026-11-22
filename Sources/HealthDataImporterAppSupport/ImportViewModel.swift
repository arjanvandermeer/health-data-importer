import Foundation
import HealthDataImporterCore
import Observation

public struct ImportProviderCapability: Hashable, Sendable {
    public let name: String
    public let detail: String
    public let modelName: String
    public let isHosted: Bool
    public let tokenizeModelData: Bool
    public let isAvailable: Bool
    private let isUserOwned: Bool

    public var privacyDisclosure: String {
        guard isAvailable else { return "Model unavailable. Open Settings to configure a model." }
        guard isUserOwned else {
            if !isHosted { return "\(modelName) processes this document on-device. No document data is sent to a remote provider." }
            return HostedModelPrivacyCopy(selectedModelDisplayName: modelName, tokenizeModelData: tokenizeModelData).disclosureMessage
        }
        return detail + ". " + (tokenizeModelData
            ? "Tokenization is limited and does not guarantee anonymity. Your provider account pays for usage."
            : "Original document text, filenames, and health values are sent without tokenization. Your provider account pays for usage.")
    }

    public var processingDetail: String {
        guard isAvailable else { return "Model unavailable" }
        if isUserOwned {
            return "Remote · Your provider · \(tokenizeModelData ? "Tokenized" : "Not tokenized")"
        }
        if isHosted, !tokenizeModelData { return "Remote · OpenRouter · Not tokenized" }
        return (isHosted ? ImportModelSelection.hosted : .appleFoundation).processingDetail
    }

    public init(configuration: LLMConfiguration?) {
        guard let configuration else {
            name = "Model unavailable"
            modelName = name
            detail = "Open Settings to configure a model"
            isHosted = false
            tokenizeModelData = true
            isUserOwned = false
            isAvailable = false
            return
        }
        isAvailable = true
        tokenizeModelData = configuration.tokenizeModelData
        isUserOwned = configuration.provider == .openRouter && configuration.hostedAuthentication == .directAPIKey
        switch configuration.provider {
        case .appleVision:
            name = "Apple Vision"
            modelName = name
            isHosted = false
            detail = "On-device document extraction"
        case .appleFoundation:
            name = "Apple Foundation Models"
            modelName = name
            isHosted = false
            detail = "On-device extraction"
        case .openRouter:
            modelName = HostedImportModel.find(modelID: configuration.model)?.displayName ?? configuration.model
            isHosted = true
            let host = configuration.endpoint.host?.lowercased()
            if isUserOwned {
                name = host == "openrouter.ai" ? "OpenRouter (your account)" : "User-owned model"
                // Show the authority, never URL credentials, paths, query parameters or fragments.
                let destination = host.map { host in
                    host + (configuration.endpoint.port.map { ":\($0)" } ?? "")
                } ?? "the configured server"
                detail = "Direct extraction to \(destination) using your provider account"
            } else if host == "openrouter.ai" {
                name = "OpenRouter"
                detail = "Remote extraction through OpenRouter"
            } else {
                name = "OpenRouter"
                detail = "Remote extraction through the configured proxy"
            }
        }
    }
}

public struct ImportWorkflowOptions: Equatable, Sendable {
    public var enableIntermediateScreen: Bool
    public var requireReview: Bool

    public init(enableIntermediateScreen: Bool = false, requireReview: Bool = true) {
        self.enableIntermediateScreen = enableIntermediateScreen
        self.requireReview = requireReview
    }
}

public struct ImportPreparationContext: Hashable, Sendable {
    public let completeness: DocumentCompleteness
    public let fileName: String
    public let documentType: String
    public let pageCount: Int?
    public let fileSizeBytes: Int64?
    public let providerCapability: ImportProviderCapability
    public let originalOCRData: String
    public let modelInput: String

    public var prefersAnalysisAction: Bool {
        guard completeness.isPartial else { return true }
        guard completeness.omissions.isEmpty, !completeness.pages.isEmpty else { return false }
        let readableCount = completeness.pages.filter { $0.status == .readable }.count
        return Double(readableCount) / Double(completeness.pages.count) > 0.25
    }

    public init(
        fileName: String,
        documentType: String,
        pageCount: Int? = nil,
        fileSizeBytes: Int64? = nil,
        providerCapability: ImportProviderCapability,
        originalOCRData: String,
        modelInput: String,
        completeness: DocumentCompleteness = .init()
    ) {
        self.fileName = fileName
        self.documentType = documentType
        self.pageCount = pageCount
        self.fileSizeBytes = fileSizeBytes
        self.providerCapability = providerCapability
        self.originalOCRData = originalOCRData
        self.modelInput = modelInput
        self.completeness = completeness
    }
}

public struct PreparedImportWorkflow: Sendable {
    public typealias Continuation = @Sendable (
        @escaping ImportProgressHandler
    ) async throws -> ProcessedImport

    public let context: ImportPreparationContext
    private let continuation: @Sendable (Bool, @escaping ImportProgressHandler) async throws -> ProcessedImport

    public init(
        context: ImportPreparationContext,
        continuation: @escaping Continuation
    ) {
        self.context = context
        self.continuation = { _, progress in try await continuation(progress) }
    }

    public init(context: ImportPreparationContext, acceptingPartialInput: @escaping @Sendable (Bool, @escaping ImportProgressHandler) async throws -> ProcessedImport) {
        self.context = context
        self.continuation = acceptingPartialInput
    }

    func process(acceptingPartialInput: Bool = false, progress: @escaping ImportProgressHandler) async throws -> ProcessedImport {
        guard !context.completeness.isPartial || acceptingPartialInput else {
            throw ImportWorkflowFailureError.partialConsentRequired
        }
        return try await continuation(acceptingPartialInput, progress)
    }
}

private enum ImportWorkflowFailureError: Error { case partialConsentRequired }

public struct ImportWorkflowFailure: Hashable, Sendable {
    public enum Recovery: String, Hashable, Sendable { case smallerFile, readableCopy }
    public let title: String
    public let message: String
    public let technicalDetails: String?
    public let isPreImportFailure: Bool
    public let documentRecovery: Recovery?

    public init(title: String, message: String, documentRecovery: Recovery? = nil) {
        self.title = title
        self.message = message
        self.documentRecovery = documentRecovery
        technicalDetails = nil
        isPreImportFailure = false
    }

    public init(analysisError: any Error) {
        documentRecovery = nil
        if let deadline = analysisError as? ImportDeadlineExceeded {
            title = "Import timed out"
            message = deadline.localizedDescription
            technicalDetails = "Analysis deadline exceeded."
            isPreImportFailure = true
            return
        }
        let description = AnalysisFailureDescription(error: analysisError)
        title = "Analysis couldn’t be completed"
        message = description.message
        technicalDetails = description.technicalDetails
        isPreImportFailure = true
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
    case awaitingAnalysis(ImportPreparationContext)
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

    public var isAwaitingAnalysis: Bool {
        if case .awaitingAnalysis = self { true } else { false }
    }

    public var preparationContext: ImportPreparationContext? {
        if case .awaitingAnalysis(let context) = self { context } else { nil }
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

    public var fileName: String? {
        switch self {
        case .reading(let fileName), .validatingInput(let fileName),
             .extracting(let fileName), .validatingResults(let fileName):
            fileName
        case .awaitingAnalysis(let context):
            context.fileName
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
    public typealias Preparer = @Sendable (
        URL,
        LLMConfiguration,
        @escaping ImportProgressHandler
    ) async throws -> PreparedImportWorkflow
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
    let prepare: Preparer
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
    let retrieveForReanalysis: @Sendable (StoredImportedFile, URL) async throws -> URL
    let updateAnalysis: @Sendable (StoredImportedFile, ProcessedImport, HealthKitImportReceipt) async throws -> StoredImportedFile

    public init(
        process: @escaping Processor,
        prepare: Preparer? = nil,
        archive: @escaping Archiver,
        checkForDuplicate: @escaping DuplicateChecker = { _ in },
        importReadyMetrics: @escaping ReadyMetricImporter = { _ in
            throw ImportReviewAcceptanceError.capabilityUnavailable
        },
        scanStoredFiles: @escaping StoredFileScanner,
        startSecurityScopedAccess: @escaping SecurityScopeStarter,
        stopSecurityScopedAccess: @escaping SecurityScopeStopper,
        importTimeout: Duration = .seconds(300),
        sleep: TimeoutSleeper? = nil,
        uptime: @escaping UptimeProvider = { ProcessInfo.processInfo.systemUptime },
        recordTelemetry: @escaping TelemetryRecorder = { _ in },
        retrieveForReanalysis: @escaping @Sendable (StoredImportedFile, URL) async throws -> URL = { _, _ in throw ReanalysisError.unavailable },
        updateAnalysis: @escaping @Sendable (StoredImportedFile, ProcessedImport, HealthKitImportReceipt) async throws -> StoredImportedFile = { _, _, _ in throw ReanalysisError.unavailable }
    ) {
        self.process = process
        self.retrieveForReanalysis = retrieveForReanalysis
        self.updateAnalysis = updateAnalysis
        self.prepare = prepare ?? { url, configuration, _ in
            PreparedImportWorkflow(
                context: ImportPreparationContext(
                    fileName: url.lastPathComponent,
                    documentType: url.pathExtension.lowercased(),
                    fileSizeBytes: try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init),
                    providerCapability: ImportProviderCapability(configuration: configuration),
                    originalOCRData: "",
                    modelInput: ""
                ),
                continuation: { progress in
                    try await process(url, configuration, progress)
                }
            )
        }
        self.archive = archive
        self.checkForDuplicate = checkForDuplicate
        self.importReadyMetrics = importReadyMetrics
        self.scanStoredFiles = scanStoredFiles
        self.startSecurityScopedAccess = startSecurityScopedAccess
        self.stopSecurityScopedAccess = stopSecurityScopedAccess
        self.importTimeout = importTimeout
        self.sleep = sleep ?? Self.defaultSleeper
        self.uptime = uptime
        self.recordTelemetry = recordTelemetry
    }

    // Keep the async closure in this module, not in cross-module default-argument code.
    private static let defaultSleeper: TimeoutSleeper = { duration in
        let clock = ContinuousClock()
        try await clock.sleep(until: clock.now.advanced(by: duration))
    }

    public func recordingTelemetry(with recorder: @escaping TelemetryRecorder) -> Self {
        ImportViewModelDependencies(
            process: process,
            prepare: prepare,
            archive: archive,
            checkForDuplicate: checkForDuplicate,
            importReadyMetrics: importReadyMetrics,
            scanStoredFiles: scanStoredFiles,
            startSecurityScopedAccess: startSecurityScopedAccess,
            stopSecurityScopedAccess: stopSecurityScopedAccess,
            importTimeout: importTimeout,
            sleep: sleep,
            uptime: uptime,
            recordTelemetry: recorder,
            retrieveForReanalysis: retrieveForReanalysis,
            updateAnalysis: updateAnalysis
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
        prepare: { url, configuration, progress in
            let prepared = try await HealthDataImporterEngine.prepareImport(
                at: url,
                configuration: configuration,
                progress: progress
            )
            return PreparedImportWorkflow(
                context: ImportPreparationContext(
                    fileName: prepared.sourceFileName,
                    documentType: prepared.documentType,
                    pageCount: prepared.pageCount,
                    fileSizeBytes: prepared.fileSizeBytes,
                    providerCapability: ImportProviderCapability(configuration: configuration),
                    originalOCRData: prepared.originalOCRData,
                    modelInput: prepared.modelInput,
                    completeness: prepared.completeness
                ),
                acceptingPartialInput: { accepted, progress in
                    try await HealthDataImporterEngine.continueImport(
                        prepared,
                        configuration: configuration,
                        identityProvider: IOSActiveUserIdentityProvider(),
                        acceptingPartialInput: accepted,
                        progress: progress
                    )
                }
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
        },
        retrieveForReanalysis: { file, directory in
            try await liveDocumentStore.retrieve(id: file.id, to: directory)
        },
        updateAnalysis: { file, processed, receipt in
            try await liveDocumentStore.updateAnalysis(of: file, processedImport: processed, receipt: receipt)
        }
    )
}

@MainActor
@Observable
public final class ImportViewModel {
    @ObservationIgnored private var reanalysisFile: StoredImportedFile?
    @ObservationIgnored private var reanalysisDirectory: URL?

    public func reanalyse(_ file: StoredImportedFile) {
        guard !state.isProcessing, !state.isAwaitingAnalysis, state.reviewResult == nil else { return }
        guard configuration != nil else { state = .failed(configurationFailure); return }
        clearPendingReview()
        guard file.hasOriginal else {
            state = .failed(.init(title: "Re-analysis unavailable", message: ReanalysisError.missingOriginal.localizedDescription))
            return
        }
        let operationID = UUID()
        activeOperationID = operationID
        state = .reading(fileName: file.fileName)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("reanalysis-\(UUID().uuidString)", isDirectory: true)
        let retrieve = dependencies.retrieveForReanalysis
        importTask = Task { [weak self] in
            guard let self else { return }
            do {
                _ = try ReanalysisPolicy.savedKeys(in: file)
                let url = try await ImportDeadline.run(timeout: dependencies.importTimeout, sleep: dependencies.sleep) {
                    do {
                        let url = try await retrieve(file, directory)
                        try Task.checkCancellation()
                        return url
                    } catch {
                        try? FileManager.default.removeItem(at: directory)
                        throw error
                    }
                }
                guard self.activeOperationID == operationID else {
                    try? FileManager.default.removeItem(at: directory)
                    return
                }
                self.reanalysisFile = file
                self.reanalysisDirectory = directory
                self.state = .idle
                self.startImport(at: url)
            } catch {
                try? FileManager.default.removeItem(at: directory)
                self.handleProcessingError(error, operationID: operationID)
            }
        }
    }
    public private(set) var state: ImportWorkflowState = .idle
    public private(set) var storedFiles: [StoredImportedFile] = []
    public private(set) var storageWarning: String?
    public private(set) var reviewFailure: ImportWorkflowFailure?
    public private(set) var completionNotice: ImportWorkflowFailure?
    public private(set) var providerCapability: ImportProviderCapability
    public let supportedFileExtensions: Set<String>

    @ObservationIgnored private var configuration: LLMConfiguration?
    @ObservationIgnored private var configurationFailure: ImportWorkflowFailure
    @ObservationIgnored private var workflowOptions: ImportWorkflowOptions
    @ObservationIgnored private let dependencies: ImportViewModelDependencies
    @ObservationIgnored private var activeOperationID: UUID?
    @ObservationIgnored private var storedFileRefreshID = UUID()
    @ObservationIgnored private var importTask: Task<Void, Never>?
    @ObservationIgnored private var importStartedAt: TimeInterval?
    @ObservationIgnored private var currentStageStartedAt: TimeInterval?
    @ObservationIgnored private var lastProcessingStage = ImportProcessingStage.reading.rawValue
    @ObservationIgnored private var stageMeasurements: [ImportStageMeasurement] = []
    @ObservationIgnored private var lastSelectedURL: URL?
    @ObservationIgnored private var pendingProcessedImport: ProcessedImport?
    @ObservationIgnored private var pendingPreparation: PreparedImportWorkflow?
    @ObservationIgnored private var pendingSourceURL: URL?
    @ObservationIgnored private var queuedExternalDocumentURL: URL?

    public var canRetry: Bool {
        configuration != nil && state.failure != nil && lastSelectedURL != nil
    }

    public var selectedFileName: String? { lastSelectedURL?.lastPathComponent }

    public var activePreparationContext: ImportPreparationContext? {
        pendingPreparation?.context ?? state.preparationContext
    }
    public var originalDocumentURL: URL? { pendingSourceURL ?? lastSelectedURL }

    public init(
        configuration: LLMConfiguration?,
        configurationFailure: ImportWorkflowFailure? = nil,
        workflowOptions: ImportWorkflowOptions = ImportWorkflowOptions(),
        dependencies: ImportViewModelDependencies = .live
    ) {
        self.configuration = configuration
        self.configurationFailure = configurationFailure ?? Self.defaultConfigurationFailure
        self.workflowOptions = workflowOptions
        self.dependencies = dependencies
        self.providerCapability = ImportProviderCapability(configuration: configuration)
        self.supportedFileExtensions = DocumentImportCapabilities.iOSFileExtensions
    }

    public func apply(
        configuration: LLMConfiguration?,
        configurationFailure: ImportWorkflowFailure? = nil,
        workflowOptions: ImportWorkflowOptions
    ) {
        guard !state.isProcessing, !state.isAwaitingAnalysis, state.reviewResult == nil else {
            return
        }
        if state.failure != nil, let current = self.configuration, let configuration {
            // Retry preserves the failed model/input choices, but may refresh its credentials.
            guard current.provider == configuration.provider, current.model == configuration.model,
                  current.endpoint == configuration.endpoint,
                  current.hostedAuthentication == configuration.hostedAuthentication,
                  current.requiresProxy == configuration.requiresProxy,
                  current.promptOverridePath == configuration.promptOverridePath,
                  current.tokenizeModelData == configuration.tokenizeModelData else { return }
        }
        if self.configuration == nil, state.failure != nil { state = .idle }
        self.configuration = configuration
        self.configurationFailure = configurationFailure ?? Self.defaultConfigurationFailure
        self.workflowOptions = workflowOptions
        providerCapability = ImportProviderCapability(configuration: configuration)
        if configuration == nil, state.failure != nil { state = .failed(self.configurationFailure) }
    }

    public func applyPendingPreparationSettings(
        configuration: LLMConfiguration?,
        configurationFailure: ImportWorkflowFailure? = nil,
        workflowOptions: ImportWorkflowOptions
    ) {
        guard state.isAwaitingAnalysis, let sourceURL = pendingSourceURL else {
            apply(configuration: configuration, configurationFailure: configurationFailure, workflowOptions: workflowOptions)
            return
        }
        let configurationChanged = self.configuration != configuration
        self.configuration = configuration
        self.configurationFailure = configurationFailure ?? Self.defaultConfigurationFailure
        self.workflowOptions = workflowOptions
        providerCapability = ImportProviderCapability(configuration: configuration)

        if !configurationChanged {
            if !workflowOptions.enableIntermediateScreen && pendingPreparation?.context.completeness.isPartial != true { continueAnalysis() }
            return
        }

        activeOperationID = nil
        importTask?.cancel()
        clearPreparation()
        let operationID = UUID()
        activeOperationID = operationID
        state = .reading(fileName: sourceURL.lastPathComponent)
        importTask = Task { [weak self] in
            guard let self else { return }
            await self.performPreparation(at: sourceURL, operationID: operationID)
        }
    }

    deinit {
        importTask?.cancel()
    }

    public func beginSelection() {
        guard !state.isProcessing, !state.isAwaitingAnalysis, state.reviewResult == nil else {
            return
        }
        guard configuration != nil else { state = .failed(configurationFailure); return }
        clearPendingReview()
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
        guard !state.isProcessing, !state.isAwaitingAnalysis, state.reviewResult == nil else {
            return
        }
        guard let configuration else { state = .failed(configurationFailure); return }
        guard DocumentImportCapabilities.supportsOnIOS(fileURL: url) else {
            let fileType = url.pathExtension.isEmpty ? "unknown" : url.pathExtension.uppercased()
            state = .failed(
                ImportWorkflowFailure(
                    title: "Unsupported document",
                    message: fileType == "XLSX"
                        ? DocumentImportCapabilities.spreadsheetUnavailableMessage
                        : "\(fileType) files cannot be extracted on iOS. Select a PDF, HTML or XLSX document."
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
            guard let self else { return }
            await self.performPreparation(at: url, operationID: operationID)
        }
    }

    public func continueAnalysis() {
        guard case .awaitingAnalysis = state,
              let pendingPreparation,
              let sourceURL = pendingSourceURL else {
            return
        }
        let operationID = UUID()
        activeOperationID = operationID
        state = .extracting(fileName: sourceURL.lastPathComponent)
        importTask = Task { [weak self] in
            await self?.performPreparedImport(
                pendingPreparation,
                sourceURL: sourceURL,
                operationID: operationID
            )
        }
    }

    public func cancelImport() {
        guard state.isProcessing || state.isAwaitingAnalysis else {
            return
        }
        recordTerminalOutcome(.cancelled)
        activeOperationID = nil
        importTask?.cancel()
        lastSelectedURL = nil
        clearPreparation()
        clearPendingReview()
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
        clearPreparation()
        clearPendingReview()
        state = .idle
    }

    public func dismissResult() {
        if case .completed = state {
            clearPendingReview()
            state = .idle
        }
    }

    public func dismissCompletionNotice() {
        completionNotice = nil
    }

    public func acceptReview() {
        acceptReview(selectedIndices: nil)
    }

    public func acceptReview(selectedIndices: Set<Int>?) {
        guard case .reviewing(let presentation) = state else {
            return
        }
        let readyObservations = presentation.readyObservations.filter { selectedIndices?.contains($0.index) ?? true }
        guard !readyObservations.isEmpty || presentation.isReanalysis else {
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
        discardPendingReview()
    }

    public func handleNavigationReturnedToHome() {
        guard case .reviewing = state else {
            return
        }
        discardPendingReview()
    }

    private func discardPendingReview() {
        recordTerminalOutcome(.cancelled)
        clearPendingReview()
        lastSelectedURL = nil
        state = .cancelled
        startQueuedExternalDocumentIfNeeded()
    }

    public func refreshStoredFiles() async {
        let refreshID = UUID()
        storedFileRefreshID = refreshID
        do {
            let listing = try await dependencies.scanStoredFiles()
            guard storedFileRefreshID == refreshID else { return }
            storedFiles = listing.files
            storageWarning = listing.issues.isEmpty
                ? nil
                : listing.issues.map(\.message).joined(separator: "\n")
        } catch ImportedFileStoreError.iCloudUnavailable {
            guard storedFileRefreshID == refreshID else { return }
            storedFiles = []
            storageWarning = nil
        } catch {
            guard storedFileRefreshID == refreshID else { return }
            storageWarning = error.localizedDescription
        }
    }

    func waitForCurrentImport() async {
        await importTask?.value
    }

    private func performPreparation(at url: URL, operationID: UUID) async {
        do {
            let outcome = try await prepareWithDeadline(at: url, operationID: operationID)
            guard activeOperationID == operationID else { return }
            switch outcome {
            case .awaiting(let preparation):
                pendingPreparation = preparation
                pendingSourceURL = url
                importTask = nil
                state = .awaitingAnalysis(preparation.context)
            case .processed(let processed):
                try await finishProcessing(processed, sourceURL: url, operationID: operationID)
            }
        } catch {
            handleProcessingError(error, operationID: operationID)
        }
    }

    private func performPreparedImport(
        _ preparation: PreparedImportWorkflow,
        sourceURL: URL,
        operationID: UUID
    ) async {
        do {
            let processed = try await preparedProcessWithDeadline(
                preparation,
                fileName: sourceURL.lastPathComponent,
                operationID: operationID
            )
            guard activeOperationID == operationID else { return }
            clearPreparation()
            try await finishProcessing(processed, sourceURL: sourceURL, operationID: operationID)
        } catch {
            handleProcessingError(error, operationID: operationID)
        }
    }

    private func finishProcessing(
        _ processed: ProcessedImport,
        sourceURL: URL,
        operationID: UUID
    ) async throws {
        guard activeOperationID == operationID else { return }
        var presentation = try ImportResultPresentation(
            processedImport: processed,
            sourceFileName: sourceURL.lastPathComponent
        )
        if let reanalysisFile {
            presentation = try ReanalysisPolicy.prepareReview(presentation, previous: reanalysisFile)
        }
        try Task.checkCancellation()
        guard activeOperationID == operationID else { return }

        pendingProcessedImport = processed
        pendingSourceURL = sourceURL
        reviewFailure = nil
        lastSelectedURL = nil
        if workflowOptions.requireReview || presentation.completeness.isPartial || presentation.isReanalysis {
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
                sourceURL: sourceURL,
                presentation: presentation
            )
        }
    }

    private func handleProcessingError(_ error: any Error, operationID: UUID) {
        guard activeOperationID == operationID else { return }
        clearPreparation()
        switch error {
        case is ModelConfigurationUnavailable:
            state = .failed(configurationFailure)
            recordTerminalOutcome(.failed)
        case DocumentCompletenessError.tooLong:
            state = .failed(.init(title: "This document is too long", message: error.localizedDescription, documentRecovery: .smallerFile))
            recordTerminalOutcome(.failed)
        case DocumentCompletenessError.noReadableText:
            state = .failed(.init(title: "We couldn’t read this document", message: error.localizedDescription, documentRecovery: .readableCopy))
            recordTerminalOutcome(.failed)
        case let deadline as ImportDeadlineExceeded:
            state = .failed(
                ImportWorkflowFailure(analysisError: deadline)
            )
            recordTerminalOutcome(.timedOut)
        case is CancellationError:
            state = .cancelled
            recordTerminalOutcome(.cancelled)
        case let duplicate as DuplicateDocumentError:
            state = .failed(
                ImportWorkflowFailure(title: "Document already imported", message: duplicate.localizedDescription)
            )
            recordTerminalOutcome(.duplicate)
            lastSelectedURL = nil
        default:
            state = .failed(
                ImportWorkflowFailure(analysisError: error)
            )
            recordTerminalOutcome(.failed)
        }
        activeOperationID = nil
        importTask = nil
    }

    private func performReviewAcceptance(
        _ pendingImport: PendingHealthImport,
        processedImport: ProcessedImport,
        sourceURL: URL,
        presentation: ImportResultPresentation
    ) async {
        do {
            if reanalysisFile == nil { try await dependencies.checkForDuplicate(sourceURL) }
            try Task.checkCancellation()
            let receipt: HealthKitImportReceipt
            let notice: ImportWorkflowFailure?
            do {
                if pendingImport.observations.isEmpty {
                    receipt = HealthKitImportReceipt(objects: [], measurementKeys: [])
                } else {
                    let keys = try pendingImport.observations.map(ReanalysisPolicy.key)
                    let history = try JSONEncoder().encode(pendingImport.observations)
                    let saved = try await dependencies.importReadyMetrics(pendingImport)
                    receipt = HealthKitImportReceipt(objects: saved.objects,
                                                     measurementKeys: keys, measurementHistory: history)
                }
                notice = nil
            } catch let error as HealthKitMetricImportError {
                guard case .authorizationDenied = error else {
                    throw error
                }
                receipt = HealthKitImportReceipt(objects: [], measurementKeys: [])
                notice = ImportWorkflowFailure(
                    title: "Apple Health access not granted",
                    message: "Your document was saved, but no metrics were added to Apple Health. You can allow access in Settings for future imports."
                )
            }
            try Task.checkCancellation()

            let archived: ArchivedImportResult
            if let reanalysisFile {
                let merged = try ReanalysisPolicy.merging(receipt, with: reanalysisFile)
                let updated = try await dependencies.updateAnalysis(reanalysisFile, processedImport, merged)
                archived = ArchivedImportResult(processedImport: processedImport, storedFile: updated, archiveWarning: nil)
            } else {
                archived = try await dependencies.archive(processedImport, sourceURL, receipt)
            }
            let completedImport = ProcessedImport(
                output: archived.processedImport.output,
                documentDate: archived.processedImport.documentDate,
                inputValidation: archived.processedImport.inputValidation,
                promptSource: archived.processedImport.promptSource,
                processingData: nil
            )
            let completedPresentation = try ImportResultPresentation(
                processedImport: completedImport,
                archiveWarning: archived.archiveWarning,
                sourceFileName: sourceURL.lastPathComponent
            )
            try Task.checkCancellation()

            // Publish the confirmed save before completion navigates to the document list.
            // Invalidate scans begun before this save so they cannot erase the new row.
            storedFileRefreshID = UUID()
            if let savedFile = archived.storedFile {
                storedFiles.removeAll { $0.id == savedFile.id }
                storedFiles.append(savedFile)
                storedFiles.sort {
                    if $0.uploadedAt == $1.uploadedAt {
                        return $0.id.uuidString > $1.id.uuidString
                    }
                    return $0.uploadedAt > $1.uploadedAt
                }
            }
            state = .completed(completedPresentation)
            completionNotice = notice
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
        if state.isProcessing || state.isAwaitingAnalysis || state.reviewResult != nil {
            recordTerminalOutcome(.cancelled)
        }
        activeOperationID = nil
        importTask?.cancel()
        importTask = nil
        importStartedAt = nil
        lastSelectedURL = nil
        clearPreparation()
        clearPendingReview()
        state = .idle
    }

    private func clearPendingReview() {
        if let reanalysisDirectory { try? FileManager.default.removeItem(at: reanalysisDirectory) }
        reanalysisDirectory = nil
        reanalysisFile = nil
        pendingProcessedImport = nil
        pendingSourceURL = nil
        reviewFailure = nil
    }

    private func clearPreparation() {
        pendingPreparation = nil
        pendingSourceURL = nil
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

    private enum PreparationOutcome: Sendable {
        case awaiting(PreparedImportWorkflow)
        case processed(ProcessedImport)
    }

    private func prepareWithDeadline(at url: URL, operationID: UUID) async throws -> PreparationOutcome {
        let prepare = dependencies.prepare
        let checkForDuplicate = dependencies.checkForDuplicate
        let isReanalysis = reanalysisFile != nil
        let startAccess = dependencies.startSecurityScopedAccess
        let stopAccess = dependencies.stopSecurityScopedAccess
        guard let configuration else { throw ModelConfigurationUnavailable() }
        let pause = workflowOptions.enableIntermediateScreen
        let viewModel = self
        return try await ImportDeadline.run(timeout: dependencies.importTimeout, sleep: dependencies.sleep) {
            let accessGranted = startAccess(url)
            defer { if accessGranted { stopAccess(url) } }
            if !isReanalysis { try await checkForDuplicate(url) }
            try Task.checkCancellation()
            let progress: ImportProgressHandler = { stage in
                await viewModel.apply(stage, fileName: url.lastPathComponent, operationID: operationID)
            }
            let prepared = try await prepare(url, configuration, progress)
            try Task.checkCancellation()
            if pause || prepared.context.completeness.isPartial { return .awaiting(prepared) }
            return .processed(try await prepared.process(progress: progress))
        }
    }

    private func preparedProcessWithDeadline(
        _ preparation: PreparedImportWorkflow,
        fileName: String,
        operationID: UUID
    ) async throws -> ProcessedImport {
        let viewModel = self
        return try await ImportDeadline.run(timeout: dependencies.importTimeout, sleep: dependencies.sleep) {
            try await preparation.process(acceptingPartialInput: true) { stage in
                await viewModel.apply(stage, fileName: fileName, operationID: operationID)
            }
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
                provider: configuration?.provider.rawValue ?? "unavailable",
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
                provider: configuration?.provider.rawValue ?? "unavailable",
                stageMeasurements: [measurement]
            )
        )
    }

    private struct ModelConfigurationUnavailable: Error {}
    private static let defaultConfigurationFailure = ImportWorkflowFailure(
        title: "Model unavailable", message: "Open Settings and configure the selected model before importing."
    )
}
