import HealthDataImporterAppSupport
import HealthDataImporterCore
import QuickLook
import Sentry
import SentrySwiftUI
import SwiftUI
import UniformTypeIdentifiers

private enum ImportRoute: Hashable {
    case processing
    case review
    case documents
    case settings
    case summary(UUID)
}

struct ImportHomeView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var viewModel: ImportViewModel
    @State private var path: [ImportRoute] = []
    @State private var portraitAssetName: String
    @State private var settings: ImportSettingsStore
    @State private var faceIDLockController: FaceIDLockController

    @MainActor
    init() {
        self.init(faceIDAuthenticator: LocalFaceIDAuthenticator())
    }

    @MainActor
    init(faceIDAuthenticator: any FaceIDAuthenticating) {
        let settings = ImportSettingsStore()
        let faceIDLockController = FaceIDLockController(
            settings: settings,
            authenticator: faceIDAuthenticator
        )
        let configuration = Self.configuration(for: settings.snapshot)
        let dependencies = ImportViewModelDependencies.live.recordingTelemetry(
            with: SentryImportTelemetry.recorder
        )
        _viewModel = State(
            initialValue: ImportViewModel(
                configuration: configuration,
                workflowOptions: Self.workflowOptions(for: settings.snapshot),
                dependencies: dependencies
            )
        )
        _settings = State(initialValue: settings)
        _faceIDLockController = State(initialValue: faceIDLockController)
        _portraitAssetName = State(
            initialValue: DoctorPortrait.assetNames.randomElement() ?? DoctorPortrait.assetNames[0]
        )
    }

    var body: some View {
        ZStack {
            NavigationStack(path: $path) {
                UploadScreen(
                    providerCapability: viewModel.providerCapability,
                    portraitAssetName: portraitAssetName,
                    storageWarning: viewModel.storageWarning,
                    selectDocument: {
                        SentryImportTelemetry.recordAction("select_health_document")
                        viewModel.beginSelection()
                    },
                    viewDocuments: {
                        SentryImportTelemetry.recordAction("open_imported_files")
                        path.append(.documents)
                    }
                )
                .navigationDestination(for: ImportRoute.self) { route in
                    destination(for: route)
                }
            }
            .allowsHitTesting(!faceIDLockController.isLocked)
            .accessibilityHidden(faceIDLockController.isLocked)
            .privacySensitive()

            if faceIDLockController.isLocked {
                FaceIDLockScreen(
                    isAuthenticating: faceIDLockController.isAuthenticating,
                    failureMessage: faceIDLockController.failureMessage,
                    unlock: unlockWithFaceID
                )
            }
        }
        .task {
            await faceIDLockController.unlockIfNeeded()
            await viewModel.refreshStoredFiles()
            SentrySDK.reportFullyDisplayed()
        }
        .onChange(of: viewModel.state) { _, state in
            updateNavigation(for: state)
        }
        .onChange(of: scenePhase) { _, phase in
            SentryImportTelemetry.recordAppState(telemetryName(for: phase))
            switch phase {
            case .active:
                Task { await faceIDLockController.unlockIfNeeded() }
            case .inactive:
                faceIDLockController.lockForPrivacy()
            case .background:
                faceIDLockController.enterBackground()
            @unknown default:
                faceIDLockController.lockForPrivacy()
            }
        }
        .onChange(of: settings.snapshot) { _, snapshot in
            viewModel.apply(
                configuration: Self.configuration(for: snapshot),
                workflowOptions: Self.workflowOptions(for: snapshot)
            )
        }
        .fileImporter(
            isPresented: filePickerPresentation,
            allowedContentTypes: [.pdf, .html],
            allowsMultipleSelection: false
        ) { result in
            SentryImportTelemetry.recordAction("file_picker_completed")
            viewModel.handleFileSelection(result)
        }
        .onOpenURL { url in
            SentryImportTelemetry.recordAction("external_document_opened")
            path = []
            viewModel.handleExternalDocument(url)
            updateNavigation(for: viewModel.state)
        }
        .sentryTrace("Import Home", waitForFullDisplay: true)
    }

    @ViewBuilder
    private func destination(for route: ImportRoute) -> some View {
        switch route {
        case .processing:
                ProcessingScreen(
                    state: viewModel.state,
                    usesHostedModel: settings.modelSelection == .hosted,
                    requiresImportReview: settings.requireImportReview,
                    canRetry: viewModel.canRetry,
                retry: {
                    SentryImportTelemetry.recordAction("retry_import")
                    viewModel.retryImport()
                },
                cancel: cancelProcessing,
                continueToReview: {
                    if viewModel.state.reviewResult != nil, path.last != .review {
                        path.append(.review)
                    }
                }
            )
        case .review:
            if let result = viewModel.state.reviewResult {
                ImportReviewScreen(
                    result: result,
                    isSubmitting: viewModel.state.isImportingReviewedMetrics,
                    failure: viewModel.reviewFailure,
                    showProcessingDebugButtons: settings.showProcessingDebugButtons,
                    accept: {
                        SentryImportTelemetry.recordAction("accept_import_review")
                        viewModel.acceptReview()
                    },
                    reject: {
                        SentryImportTelemetry.recordAction("reject_import_review")
                        viewModel.rejectReview()
                    }
                )
            } else {
                ContentUnavailableView(
                    "Review unavailable",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text("Upload the document again to recreate the review.")
                )
            }
        case .documents:
            DocumentsScreen(
                files: viewModel.storedFiles,
                storageWarning: viewModel.storageWarning,
                refresh: viewModel.refreshStoredFiles,
                selectDocument: {
                    SentryImportTelemetry.recordAction("open_imported_summary")
                    path.append(.summary($0.id))
                },
                openSettings: {
                    SentryImportTelemetry.recordAction("open_settings")
                    path.append(.settings)
                }
            )
        case .settings:
            SettingsScreen(
                settings: settings,
                faceIDLockController: faceIDLockController
            )
        case .summary(let id):
            if let file = viewModel.storedFiles.first(where: { $0.id == id }) {
                SummaryScreen(
                    file: file,
                    recordChanged: {
                        Task { await viewModel.refreshStoredFiles() }
                    },
                    recordDeleted: {
                        if path.last == .summary(id) {
                            path.removeLast()
                        }
                        Task { await viewModel.refreshStoredFiles() }
                    }
                )
            } else {
                ContentUnavailableView(
                    "Document unavailable",
                    systemImage: "doc.questionmark",
                    description: Text("This imported document is no longer available.")
                )
            }
        }
    }

    private static func configuration(for settings: ImportSettingsSnapshot) -> LLMConfiguration {
        guard settings.modelSelection == .hosted else {
            return LLMConfiguration(
                provider: .appleFoundation,
                apiKey: "",
                model: "apple-foundation",
                apiKeySource: "on-device"
            )
        }
        let environment = EnvLoader.loadLLMConfiguration()
        return LLMConfiguration(
            provider: .openRouter,
            apiKey: environment.apiKey,
            proxyAuthToken: environment.proxyAuthToken,
            model: "google/gemini-2.5-flash-lite",
            apiKeySource: environment.apiKeySource,
            endpoint: environment.endpoint,
            promptOverridePath: environment.promptOverridePath
        )
    }

    private static func workflowOptions(for settings: ImportSettingsSnapshot) -> ImportWorkflowOptions {
        ImportWorkflowOptions(requireReview: settings.requireImportReview)
    }

    private func updateNavigation(for state: ImportWorkflowState) {
        if state.isProcessing {
            if path.last != .processing {
                path.append(.processing)
            }
        } else if state.reviewResult != nil {
            if state.isImportingReviewedMetrics, !settings.requireImportReview {
                return
            }
            if path.last != .review {
                if !path.contains(.processing) {
                    path = [.processing]
                }
                path.append(.review)
            }
        } else if state.completedResult != nil {
            path = [.documents]
        } else if state == .cancelled {
            path = []
        }
    }

    private func cancelProcessing() {
        SentryImportTelemetry.recordAction("cancel_import")
        if viewModel.state.isProcessing {
            viewModel.cancelImport()
        } else {
            viewModel.dismissFailure()
            path = []
        }
    }

    private func unlockWithFaceID() {
        Task {
            await faceIDLockController.unlockIfNeeded()
        }
    }

    private var filePickerPresentation: Binding<Bool> {
        Binding(
            get: { viewModel.state.isSelecting },
            set: { isPresented in
                if !isPresented {
                    viewModel.cancelSelection()
                }
            }
        )
    }

    private func telemetryName(for phase: ScenePhase) -> String {
        switch phase {
        case .active:
            "active"
        case .inactive:
            "inactive"
        case .background:
            "background"
        @unknown default:
            "unknown"
        }
    }
}

struct UploadScreen: View {
    let providerCapability: ImportProviderCapability
    let portraitAssetName: String
    let storageWarning: String?
    let selectDocument: () -> Void
    let viewDocuments: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("Health Report Importer")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)

                Image(portraitAssetName)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 260, height: 260)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .frame(maxWidth: .infinity)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 8) {
                    Text("Bring your health data together")
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("Upload a health document to securely extract the test date, clinician, and key results.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                }

                Button(action: selectDocument) {
                    Label("Upload Health Document", systemImage: "doc.badge.plus")
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("upload-health-document")

                Button(action: viewDocuments) {
                    Label("View Uploaded Documents", systemImage: "doc.on.doc")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityIdentifier("view-uploaded-documents")

                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: providerCapability.name == "OpenRouter" ? "network" : "apple.logo")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(providerCapability.name).font(.headline)
                        Text(providerCapability.detail)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)

                if let storageWarning {
                    StatusMessageView(
                        title: "Archive notice",
                        message: storageWarning,
                        systemImage: "exclamationmark.icloud",
                        color: .orange
                    )
                }

                Text(AppBuildIdentity.displayName)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .accessibilityLabel("Application \(AppBuildIdentity.displayName)")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .accessibilityIdentifier("upload-screen")
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ProcessingScreen: View {
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion

    let state: ImportWorkflowState
    let usesHostedModel: Bool
    let requiresImportReview: Bool
    let canRetry: Bool
    let retry: () -> Void
    let cancel: () -> Void
    let continueToReview: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                VStack(spacing: 12) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 42))
                        .foregroundStyle(.blue)
                    Text("Reading your health document")
                        .font(.title2.bold())
                    Text("We are finding supported health data and preparing a validated summary.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(24)
                .background(.background, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .shadow(color: .black.opacity(0.08), radius: 12, y: 2)

                if let failure = state.failure {
                    failureCard(failure)
                } else {
                    if usesHostedModel {
                        HostedModelDisclosure()
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.background, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }

                    if !requiresImportReview {
                        AutomaticImportDisclosure()
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.background, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }

                    VStack(spacing: 0) {
                        ProcessingStepRow(
                            title: "File received",
                            status: .complete,
                            reduceMotion: accessibilityReduceMotion
                        )
                        Divider().padding(.leading, 52)
                        ProcessingStepRow(
                            title: "Finding supported health data",
                            status: supportedDataStatus,
                            reduceMotion: accessibilityReduceMotion
                        )
                        Divider().padding(.leading, 52)
                        ProcessingStepRow(
                            title: "Preparing summary",
                            status: summaryStatus,
                            reduceMotion: accessibilityReduceMotion
                        )
                    }
                    .background(.background, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                    Label("Processed securely. Your document stays private.", systemImage: "lock.shield")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                }

                if state.reviewResult != nil {
                    Button(action: continueToReview) {
                        Label("Review Results", systemImage: "checklist")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("continue-to-import-review")
                } else if state.failure == nil {
                    Button(role: .cancel, action: cancel) {
                        Text("Cancel")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(16)
        }
        .accessibilityIdentifier("processing-screen")
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Processing")
        .navigationBarBackButtonHidden(state.isProcessing)
        .interactiveDismissDisabled(state.isProcessing)
    }

    private var supportedDataStatus: ProcessingStepStatus {
        switch state {
        case .validatingResults, .reviewing, .importing, .completed:
            .complete
        case .failed:
            .failed
        default:
            .active
        }
    }

    private var summaryStatus: ProcessingStepStatus {
        switch state {
        case .validatingResults:
            .active
        case .reviewing, .importing, .completed:
            .complete
        case .failed:
            .failed
        default:
            .pending
        }
    }

    private func failureCard(_ failure: ImportWorkflowFailure) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            StatusMessageView(
                title: failure.title,
                message: failure.message,
                systemImage: "exclamationmark.triangle",
                color: .red
            )
            if canRetry {
                Button(action: retry) {
                    Label("Try Again", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
            }
            Button(role: .cancel, action: cancel) {
                Text("Cancel")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.bordered)
        }
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

private enum ProcessingStepStatus {
    case pending
    case active
    case complete
    case failed
}

private struct ProcessingStepRow: View {
    let title: String
    let status: ProcessingStepStatus
    let reduceMotion: Bool

    var body: some View {
        HStack(spacing: 14) {
            statusIcon
                .frame(width: 24, height: 24)
            Text(title)
                .font(.body.weight(status == .active ? .semibold : .regular))
            Spacer(minLength: 12)
        }
        .frame(minHeight: 58)
        .padding(.horizontal, 16)
        .accessibilityElement(children: .combine)
        .accessibilityValue(accessibilityValue)
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch status {
        case .pending:
            Image(systemName: "circle")
                .foregroundStyle(.tertiary)
        case .active:
            ProgressView()
                .controlSize(reduceMotion ? .small : .regular)
        case .complete:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.red)
        }
    }

    private var accessibilityValue: String {
        switch status {
        case .pending: "Pending"
        case .active: "In progress"
        case .complete: "Complete"
        case .failed: "Failed"
        }
    }
}

struct ImportReviewScreen: View {
    @State private var presentedData: ProcessingDataSheet?

    let result: ImportResultPresentation
    let isSubmitting: Bool
    let failure: ImportWorkflowFailure?
    let showProcessingDebugButtons: Bool
    let accept: () -> Void
    let reject: () -> Void

    private var ready: [ImportObservationPresentation] {
        result.observations(for: .accepted)
    }

    private var rejected: [ImportObservationPresentation] {
        result.observations(for: .rejected)
    }

    private var unsupported: [ImportObservationPresentation] {
        result.observations(for: .unsupported)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                documentContext
                outcomeCounts
                validationResults
                decisionActions

                if let failure {
                    StatusMessageView(
                        title: failure.title,
                        message: failure.message,
                        systemImage: "exclamationmark.triangle",
                        color: .red
                    )
                    .padding()
                    .background(.background, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }

                if showProcessingDebugButtons {
                    processingDataActions
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .accessibilityIdentifier("import-review-screen")
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Review Import")
        .sheet(item: $presentedData) { sheet in
            ProcessingDataSheetView(
                sheet: sheet,
                content: sheet.content(from: result.processingData)
            )
        }
    }

    private var documentContext: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(result.documentTitle)
                .font(.headline)
            Text("\(result.observations.count) metrics found · Nothing has been written to Apple Health yet")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.background, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(0.08), radius: 12, y: 2)
        .accessibilityElement(children: .combine)
    }

    private var outcomeCounts: some View {
        HStack(spacing: 8) {
            ImportOutcomeCount(
                count: ready.count,
                title: "Ready",
                color: .green
            )
            ImportOutcomeCount(
                count: rejected.count,
                title: "Rejected",
                color: .red
            )
            ImportOutcomeCount(
                count: unsupported.count,
                title: "Unsupported",
                color: .orange
            )
        }
        .accessibilityElement(children: .contain)
    }

    private var validationResults: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ImportOutcomeSection(
                title: "READY TO IMPORT",
                color: .green,
                systemImage: "checkmark.circle.fill",
                observations: ready
            )
            ImportOutcomeSection(
                title: "REJECTED",
                color: .red,
                systemImage: "xmark.circle.fill",
                observations: rejected
            )
            ImportOutcomeSection(
                title: "NOT SUPPORTED BY APPLE HEALTH",
                color: .orange,
                systemImage: "exclamationmark.circle.fill",
                observations: unsupported
            )

            if result.observations.isEmpty {
                ContentUnavailableView(
                    "No Extracted Metrics",
                    systemImage: "heart.text.square",
                    description: Text("Reject this import or inspect the processing data.")
                )
                .frame(maxWidth: .infinity, minHeight: 160)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.background, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(0.08), radius: 12, y: 2)
    }

    private var decisionActions: some View {
        ViewThatFits {
            HStack(spacing: 8) { decisionButtons }
            VStack(spacing: 8) { decisionButtons }
        }
    }

    @ViewBuilder
    private var decisionButtons: some View {
        Button(action: accept) {
            if isSubmitting {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 48)
            } else {
                Text(acceptButtonTitle)
                    .frame(maxWidth: .infinity, minHeight: 48)
            }
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .disabled(ready.isEmpty || isSubmitting)
        .accessibilityIdentifier("accept-ready-metrics")

        Button(role: .destructive, action: reject) {
            Text("Reject Import")
                .frame(maxWidth: .infinity, minHeight: 48)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .disabled(isSubmitting)
        .accessibilityIdentifier("reject-import")
    }

    private var processingDataActions: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Processing data")
                    .font(.headline)
                Text("Sensitive source and model data for verification")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 8),
                    GridItem(.flexible(), spacing: 8)
                ],
                spacing: 8
            ) {
                ForEach(ProcessingDataSheet.allCases) { sheet in
                    Button(sheet.buttonTitle) {
                        SentryImportTelemetry.recordAction(sheet.telemetryAction)
                        presentedData = sheet
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .accessibilityIdentifier(sheet.accessibilityIdentifier)
                }
            }
        }
    }

    private var acceptButtonTitle: String {
        if ready.isEmpty {
            return "No Ready Metrics"
        }
        return "Accept \(ready.count) \(ready.count == 1 ? "Metric" : "Metrics")"
    }
}

private struct ImportOutcomeCount: View {
    let count: Int
    let title: String
    let color: Color

    var body: some View {
        VStack(spacing: 1) {
            Text(count, format: .number)
                .font(.title3.weight(.semibold))
            Text(title)
                .font(.caption)
        }
        .foregroundStyle(color)
        .frame(maxWidth: .infinity, minHeight: 58)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(count) \(title)")
    }
}

private struct ImportOutcomeSection: View {
    let title: String
    let color: Color
    let systemImage: String
    let observations: [ImportObservationPresentation]

    var body: some View {
        if !observations.isEmpty {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(color)
                .padding(.top, 4)
                .padding(.bottom, 2)

            ForEach(observations) { observation in
                ImportObservationRow(
                    observation: observation,
                    outcomeTitle: title,
                    color: color,
                    systemImage: systemImage
                )
            }
        }
    }
}

private struct ImportObservationRow: View {
    let observation: ImportObservationPresentation
    let outcomeTitle: String
    let color: Color
    let systemImage: String

    private var reason: String? {
        observation.decision == .accepted ? nil : observation.reasons.first
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(color)
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(metricDescription)
                    .font(observation.decision == .accepted ? .subheadline : .subheadline.weight(.semibold))
                if let reason {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 7)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityDescription)
    }

    private var metricDescription: String {
        [observation.name, observation.displayValue]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    private var accessibilityDescription: String {
        [outcomeTitle, observation.name, observation.displayValue, reason]
            .compactMap { $0 }
            .joined(separator: ", ")
    }
}

private enum ProcessingDataSheet: String, CaseIterable, Identifiable {
    case originalOCR
    case modelInput
    case modelResponse
    case untokenized

    var id: String { rawValue }

    var buttonTitle: String {
        return switch self {
        case .originalOCR: "Original OCR data"
        case .modelInput: "Sent to model"
        case .modelResponse: "Received from model"
        case .untokenized: "Untokenized data"
        }
    }

    var title: String {
        switch self {
        case .originalOCR: "Original OCR data"
        case .modelInput: "Data sent to model"
        case .modelResponse: "Data received from model"
        case .untokenized: "Untokenized data"
        }
    }

    var detail: String {
        switch self {
        case .originalOCR:
            "Raw text recognized from the uploaded document before tokenization."
        case .modelInput:
            "Sensitive values are represented by reversible local tokens."
        case .modelResponse:
            "Unmodified model output before local detokenization and validation."
        case .untokenized:
            "Human-readable model output after local tokens have been restored."
        }
    }

    var telemetryAction: String {
        switch self {
        case .originalOCR: "view_processing_data_ocr"
        case .modelInput: "view_processing_data_model_input"
        case .modelResponse: "view_processing_data_model_response"
        case .untokenized: "view_processing_data_untokenized"
        }
    }

    var accessibilityIdentifier: String {
        "processing-data-\(rawValue)"
    }

    func content(from data: ProcessingDataRepresentations?) -> String {
        guard let data else {
            return "This processing representation is unavailable for this import."
        }
        return switch self {
        case .originalOCR: data.originalOCRData
        case .modelInput: data.modelInput
        case .modelResponse: data.modelResponse
        case .untokenized: data.untokenizedData
        }
    }
}

private struct ProcessingDataSheetView: View {
    @Environment(\.dismiss) private var dismiss

    let sheet: ProcessingDataSheet
    let content: String

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(sheet.detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    Text(content)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(
                            Color(uiColor: .secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                }
                .padding(20)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(sheet.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .accessibilityIdentifier("processing-data-sheet-\(sheet.rawValue)")
    }
}

struct DocumentsScreen: View {
    @State private var sortOrder: ImportedDocumentsSortOrder = .newestFirst
    @State private var previewURL: URL?
    @State private var deletionTarget: StoredImportedFile?
    @State private var actionError: String?
    @State private var isPerformingAction = false

    let files: [StoredImportedFile]
    let storageWarning: String?
    let refresh: () async -> Void
    let selectDocument: (StoredImportedFile) -> Void
    let openSettings: () -> Void
    let retrieveOriginal: (StoredImportedFile, URL) async throws -> URL
    let deleteDocument: (StoredImportedFile) async throws -> Void

    init(
        files: [StoredImportedFile],
        storageWarning: String?,
        refresh: @escaping () async -> Void,
        selectDocument: @escaping (StoredImportedFile) -> Void,
        openSettings: @escaping () -> Void = {},
        retrieveOriginal: @escaping (StoredImportedFile, URL) async throws -> URL = { file, directory in
            try await CloudKitImportedDocumentStore().retrieve(id: file.id, to: directory)
        },
        deleteDocument: @escaping (StoredImportedFile) async throws -> Void = { file in
            try await ImportedDocumentDeletionCoordinator.live.delete(file)
        }
    ) {
        self.files = files
        self.storageWarning = storageWarning
        self.refresh = refresh
        self.selectDocument = selectDocument
        self.openSettings = openSettings
        self.retrieveOriginal = retrieveOriginal
        self.deleteDocument = deleteDocument
    }

    private var sortedFiles: [StoredImportedFile] {
        ImportedDocumentsPresentation.sorted(files, by: sortOrder)
    }

    var body: some View {
        List {
            if let storageWarning {
                Section {
                    StatusMessageView(
                        title: "Archive notice",
                        message: storageWarning,
                        systemImage: "exclamationmark.icloud",
                        color: .orange
                    )
                }
            }

            if let actionError {
                Section {
                    StatusMessageView(
                        title: "Action could not be completed",
                        message: actionError,
                        systemImage: "exclamationmark.triangle",
                        color: .red
                    )
                }
            }

            Section {
                ForEach(sortedFiles) { file in
                    Button {
                        selectDocument(file)
                    } label: {
                        DocumentRow(file: file)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("document-\(file.id.uuidString)")
                    .disabled(isPerformingAction)
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        if file.hasOriginal {
                            Button {
                                viewOriginal(file)
                            } label: {
                                Label("View Original", systemImage: "doc.text.magnifyingglass")
                            }
                            .tint(.blue)
                            .accessibilityIdentifier("view-original-\(file.id.uuidString)")
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            deletionTarget = file
                        } label: {
                            Label("Delete Document & Data", systemImage: "trash")
                        }
                        .accessibilityIdentifier("delete-document-data-\(file.id.uuidString)")
                    }
                    .accessibilityActions {
                        if file.hasOriginal {
                            Button("View Original") { viewOriginal(file) }
                        }
                        Button("Delete Document & Data") { deletionTarget = file }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .accessibilityIdentifier("documents-screen")
        .scrollContentBackground(.hidden)
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Documents")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(action: openSettings) {
                    Label("Settings", systemImage: "gearshape")
                }
                .accessibilityIdentifier("open-settings")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Sort order", selection: $sortOrder) {
                        ForEach(ImportedDocumentsSortOrder.allCases) { order in
                            Text(order.label).tag(order)
                        }
                    }
                } label: {
                    Label(sortOrder.label, systemImage: "arrow.up.arrow.down")
                }
                .accessibilityIdentifier("documents-sort-order")
            }
        }
        .overlay {
            if files.isEmpty {
                ContentUnavailableView(
                    "No Uploaded Documents",
                    systemImage: "doc",
                    description: Text("Uploaded health documents will appear here.")
                )
            }
        }
        .task { await refresh() }
        .quickLookPreview($previewURL)
        .onChange(of: previewURL) { oldValue, newValue in
            if newValue == nil {
                removePreview(at: oldValue)
            }
        }
        .onDisappear {
            removePreview(at: previewURL)
            previewURL = nil
        }
        .confirmationDialog(
            "Delete this document and its imported data?",
            isPresented: Binding(
                get: { deletionTarget != nil },
                set: { if !$0 { deletionTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Document & Data", role: .destructive) {
                confirmDeletion()
            }
            Button("Cancel", role: .cancel) { deletionTarget = nil }
        } message: {
            Text("This permanently removes the archived document, its extracted data, and the health samples this import added to Apple Health. The document stays available if any part cannot be removed.")
        }
    }

    private func viewOriginal(_ file: StoredImportedFile) {
        SentryImportTelemetry.recordAction("view_original_document")
        actionError = nil
        isPerformingAction = true
        Task {
            defer { isPerformingAction = false }
            do {
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("HealthDataImporterPreview", isDirectory: true)
                    .appendingPathComponent(UUID().uuidString, isDirectory: true)
                previewURL = try await retrieveOriginal(file, directory)
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    private func confirmDeletion() {
        guard let file = deletionTarget else { return }
        SentryImportTelemetry.recordAction("delete_imported_file")
        actionError = nil
        isPerformingAction = true
        Task {
            defer { isPerformingAction = false }
            do {
                try await deleteDocument(file)
                deletionTarget = nil
                await refresh()
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    private func removePreview(at url: URL?) {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}

private struct DocumentRow: View {
    let file: StoredImportedFile

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(ImportedDocumentsPresentation.displayFileName(for: file))
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text("Document date: \(ImportedDocumentsPresentation.displayDocumentDate(for: file))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text("Imported: \(ImportedDocumentsPresentation.displayImportedDate(for: file))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Label(
                    file.hasOriginal ? "Original available" : "Extracted data only",
                    systemImage: file.hasOriginal ? "checkmark.icloud" : "doc.text"
                )
                .font(.caption)
                .foregroundStyle(file.hasOriginal ? .green : .secondary)
            }
            Spacer(minLength: 12)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(ImportedDocumentsPresentation.displayFileName(for: file))
        .accessibilityValue(
            "Document date \(ImportedDocumentsPresentation.displayDocumentDate(for: file)); imported \(ImportedDocumentsPresentation.displayImportedDate(for: file)); \(file.hasOriginal ? "original available" : "extracted data only")"
        )
    }
}

struct SummaryScreen: View {
    @State private var file: StoredImportedFile
    @State private var previewURL: URL?
    @State private var errorMessage: String?
    @State private var confirmation: RemovalConfirmation?
    @State private var isPerformingDocumentAction = false

    private let store = CloudKitImportedDocumentStore()
    private let deletionCoordinator = ImportedDocumentDeletionCoordinator.live

    let recordChanged: () -> Void
    let recordDeleted: () -> Void

    init(
        file: StoredImportedFile,
        recordChanged: @escaping () -> Void,
        recordDeleted: @escaping () -> Void
    ) {
        _file = State(initialValue: file)
        self.recordChanged = recordChanged
        self.recordDeleted = recordDeleted
    }

    private var presentation: ImportResultPresentation? {
        ImportResultPresentation(storedFile: file)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                documentOverview

                if let presentation, !presentation.observationsForHealthSummary.isEmpty {
                    LazyVGrid(
                        columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())],
                        spacing: 12
                    ) {
                        ForEach(presentation.observationsForHealthSummary) { observation in
                            HealthMetricCard(observation: observation)
                        }
                    }
                } else {
                    ContentUnavailableView(
                        "No Validated Health Data",
                        systemImage: "heart.text.square",
                        description: Text("This document has no supported values that passed validation.")
                    )
                    .frame(minHeight: 220)
                }

                Button(role: .destructive) {
                    confirmation = .healthData
                } label: {
                    Text("Remove All Health Data")
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .accessibilityIdentifier("remove-all-health-data")

                if let errorMessage {
                    StatusMessageView(
                        title: "Action could not be completed",
                        message: errorMessage,
                        systemImage: "exclamationmark.triangle",
                        color: .red
                    )
                }
            }
            .padding(16)
        }
        .accessibilityIdentifier("summary-screen")
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Summary")
        .quickLookPreview($previewURL)
        .onChange(of: previewURL) { oldValue, newValue in
            if newValue == nil {
                removePreview(at: oldValue)
            }
        }
        .onDisappear {
            removePreview(at: previewURL)
            previewURL = nil
        }
        .confirmationDialog(
            confirmation?.title ?? "",
            isPresented: Binding(
                get: { confirmation != nil },
                set: { if !$0 { confirmation = nil } }
            ),
            titleVisibility: .visible
        ) {
            if confirmation == .original {
                Button("Remove Original Document", role: .destructive, action: removeOriginal)
            } else if confirmation == .healthData {
                Button("Remove All Health Data", role: .destructive, action: removeHealthData)
            }
            Button("Cancel", role: .cancel) { confirmation = nil }
        } message: {
            Text(confirmation?.message ?? "")
        }
    }

    private var documentOverview: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(presentation?.documentTitle ?? file.displayTitle)
                .font(.title3.bold())
            Text(documentDetails)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            if file.hasOriginal {
                ViewThatFits {
                    HStack(spacing: 20) { documentActionButtons }
                    VStack(alignment: .leading, spacing: 10) { documentActionButtons }
                }
                Text("Removing this document also removes access to the original file.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder
    private var documentActionButtons: some View {
        Button(action: viewOriginal) {
            if isPerformingDocumentAction {
                ProgressView()
            } else {
                Label("View original", systemImage: "text.page.badge.magnifyingglass")
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.blue)
        .frame(minHeight: 44)
        .disabled(isPerformingDocumentAction)

        Button(role: .destructive) {
            confirmation = .original
        } label: {
            Label("Remove document", systemImage: "trash")
        }
        .buttonStyle(.plain)
        .frame(minHeight: 44)
        .disabled(isPerformingDocumentAction)
    }

    private var documentDetails: String {
        [
            file.documentDate ?? file.uploadedAt.formatted(date: .abbreviated, time: .omitted),
            presentation?.clinicianName
        ]
        .compactMap { $0 }
        .joined(separator: " · ")
    }

    private func viewOriginal() {
        SentryImportTelemetry.recordAction("view_original_document")
        isPerformingDocumentAction = true
        errorMessage = nil
        Task {
            defer { isPerformingDocumentAction = false }
            do {
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("HealthDataImporterPreview", isDirectory: true)
                    .appendingPathComponent(UUID().uuidString, isDirectory: true)
                previewURL = try await store.retrieve(id: file.id, to: directory)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func removeOriginal() {
        SentryImportTelemetry.recordAction("remove_original_document")
        isPerformingDocumentAction = true
        errorMessage = nil
        Task {
            defer { isPerformingDocumentAction = false }
            do {
                file = try await store.removeOriginal(id: file.id)
                confirmation = nil
                recordChanged()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func removeHealthData() {
        SentryImportTelemetry.recordAction("delete_imported_file")
        isPerformingDocumentAction = true
        errorMessage = nil
        Task {
            defer { isPerformingDocumentAction = false }
            do {
                try await deletionCoordinator.delete(file)
                confirmation = nil
                recordDeleted()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func removePreview(at url: URL?) {
        guard let url else {
            return
        }
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}

private struct HealthMetricCard: View {
    let observation: ImportObservationPresentation

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(observation.name)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Text(observation.value ?? observation.canonicalValue ?? "—")
                .font(.title.bold())
                .minimumScaleFactor(0.65)
                .lineLimit(1)
            Text(unitAndStatus)
                .font(.caption)
                .foregroundStyle(.green)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityValue(observation.displayValue ?? "Validated")
    }

    private var unitAndStatus: String {
        let unit = observation.unit ?? observation.canonicalUnit
        return [unit, "Validated"].compactMap { $0 }.joined(separator: " · ")
    }
}

private struct StatusMessageView: View {
    let title: String
    let message: String
    let systemImage: String
    let color: Color

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private enum RemovalConfirmation: Hashable {
    case original
    case healthData

    var title: String {
        switch self {
        case .original: "Remove the original document?"
        case .healthData: "Remove all imported health data?"
        }
    }

    var message: String {
        switch self {
        case .original:
            "The validated summary will remain, but the original file cannot be viewed again."
        case .healthData:
            "This permanently removes the archived document, its extracted data, and the health samples this import added to Apple Health. The document stays available if any part cannot be removed."
        }
    }
}

private enum DoctorPortrait {
    static let assetNames = [
        "DoctorFemaleSoutheastAsian",
        "DoctorFemaleVietnamese",
        "DoctorFemaleLatina",
        "DoctorMaleBlack",
        "DoctorMaleSouthAsian",
        "DoctorMaleWhite",
        "DoctorMaleMiddleEastern"
    ]
}

private extension StoredImportedFile {
    var displayTitle: String {
        URL(fileURLWithPath: fileName)
            .deletingPathExtension()
            .lastPathComponent
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .localizedCapitalized
    }
}
