import HealthDataImporterAppSupport
import HealthDataImporterCore
import QuickLook
import Sentry
import SentrySwiftUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

private enum ImportRoute: Hashable {
    case beforeAnalysis
    case processing
    case review
    case documents
    case settings
    case summary(UUID)
}

struct ImportHomeView: View {
    // Shared across all Home instances so navigation or scene changes never advance the headline.
    private static let launchHeadline = HomeTimeline.headlineForLaunch(defaults: .standard)

    @Environment(\.scenePhase) private var scenePhase
    @State private var viewModel: ImportViewModel
    @State private var path: [ImportRoute] = []
    @State private var originalPreviewURL: URL?
    @State private var originalPreviewFailed = false
    @State private var previewAccess: DocumentPreviewAccess
    @State private var settings: ImportSettingsStore
    @State private var ownModel: OwnModelSelectionStore
    @State private var faceIDLockController: FaceIDLockController

    @MainActor
    init() {
        self.init(
            faceIDAuthenticator: LocalFaceIDAuthenticator(),
            dependencies: .live
        )
    }

    @MainActor
    init(
        faceIDAuthenticator: any FaceIDAuthenticating,
        dependencies: ImportViewModelDependencies = .live,
        previewAccess: DocumentPreviewAccess? = nil
    ) {
        let settings = ImportSettingsStore()
        let faceIDLockController = FaceIDLockController(
            settings: settings,
            authenticator: faceIDAuthenticator
        )
        let ownModel = OwnModelSelectionStore()
        let resolution = Self.configuration(for: settings.snapshot, ownModel: ownModel)
        let dependencies = dependencies.recordingTelemetry(
            with: SentryImportTelemetry.recorder
        )
        _viewModel = State(
            initialValue: ImportViewModel(
                configuration: resolution.configuration,
                configurationFailure: resolution.failure,
                workflowOptions: .automaticReview,
                dependencies: dependencies
            )
        )
        _settings = State(initialValue: settings)
        _ownModel = State(initialValue: ownModel)
        _faceIDLockController = State(initialValue: faceIDLockController)
        _previewAccess = State(initialValue: previewAccess ?? DocumentPreviewAccess())
    }

    var body: some View {
        ZStack {
            NavigationStack(path: $path) {
                UploadScreen(
                    headline: Self.launchHeadline,
                    record: HomeRecordSummary(files: viewModel.storedFiles),
                    storageWarning: viewModel.storageWarning,
                    openSettings: {
                        SentryImportTelemetry.recordAction("open_settings_from_home")
                        path.append(.settings)
                    },
                    selectDocument: {
                        SentryImportTelemetry.recordAction("select_health_document")
                        refreshModelConfiguration()
                        viewModel.beginSelection()
                    },
                    viewDocuments: {
                        SentryImportTelemetry.recordAction("open_imported_files")
                        path.append(.documents)
                    }
                )
                .navigationDestination(for: ImportRoute.self) { route in
                    destination(for: route)
                        .privacySensitive()
                }
            }
            .allowsHitTesting(!isContentObscured)
            .accessibilityHidden(isContentObscured)

            if faceIDLockController.isLocked {
                FaceIDLockScreen(
                    isAuthenticating: faceIDLockController.isAuthenticating,
                    failureMessage: faceIDLockController.failureMessage,
                    unlock: unlockWithFaceID
                )
            } else if scenePhase != .active {
                LifecyclePrivacyScreen()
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
        .onChange(of: path) { _, routes in
            if routes.isEmpty {
                viewModel.handleNavigationReturnedToHome()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            SentryImportTelemetry.recordAppState(telemetryName(for: phase))
            switch phase {
            case .active:
                refreshModelConfiguration()
                Task { await faceIDLockController.unlockIfNeeded() }
            case .inactive:
                faceIDLockController.lockForPrivacy()
            case .background:
                faceIDLockController.enterBackground()
            @unknown default:
                faceIDLockController.lockForPrivacy()
            }
        }
        .onChange(of: settings.snapshot) { _, _ in
            refreshModelConfiguration()
        }
        .quickLookPreview($originalPreviewURL)
        .alert("Original file unavailable", isPresented: $originalPreviewFailed) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("The original file could not be opened. Your review is unchanged. Make the file available in Files and try again.")
        }
        .onChange(of: originalPreviewURL) { _, newValue in
            if newValue == nil {
                previewAccess.close()
            }
        }
        .onChange(of: isContentObscured) { _, obscured in
            if obscured {
                originalPreviewURL = nil
                previewAccess.close()
            }
        }
        .onDisappear {
            previewAccess.close()
        }
        .fileImporter(
            isPresented: filePickerPresentation,
            allowedContentTypes: [.pdf, .html, UTType(filenameExtension: "xlsx")!],
            allowsMultipleSelection: false
        ) { result in
            SentryImportTelemetry.recordAction("file_picker_completed")
            refreshModelConfiguration()
            viewModel.handleFileSelection(result)
        }
        .alert(
            viewModel.completionNotice?.title ?? "Apple Health notice",
            isPresented: completionNoticePresentation
        ) {
            Button("Continue") {
                viewModel.dismissCompletionNotice()
            }
        } message: {
            Text(viewModel.completionNotice?.message ?? "")
        }
        .onOpenURL { url in
            SentryImportTelemetry.recordAction("external_document_opened")
            path = []
            refreshModelConfiguration()
            viewModel.handleExternalDocument(url)
            updateNavigation(for: viewModel.state)
        }
        .sentryTrace("Import Home", waitForFullDisplay: true)
    }

    @ViewBuilder
    private func destination(for route: ImportRoute) -> some View {
        switch route {
        case .beforeAnalysis:
            if let context = viewModel.activePreparationContext {
                BeforeAnalysisScreen(
                    context: context,
                    showProcessingDebugButtons: settings.snapshot.processingDebugButtonsEnabled,
                    openSettings: {
                        SentryImportTelemetry.recordAction("open_settings_from_before_analysis")
                        path.append(.settings)
                    },
                    analyze: {
                        SentryImportTelemetry.recordAction("analyze_prepared_document")
                        refreshModelConfiguration(pending: true)
                        viewModel.continueAnalysis()
                    },
                    cancel: cancelProcessing,
                    chooseAnother: chooseAnotherDocument,
                    viewOriginal: previewOriginalDocument
                )
            } else {
                ContentUnavailableView(
                    "Preparation unavailable",
                    systemImage: "doc.questionmark",
                    description: Text("Upload the document again to prepare it for analysis.")
                )
            }
        case .processing:
            ProcessingScreen(
                state: viewModel.state,
                context: viewModel.activePreparationContext,
                selectedFileName: viewModel.selectedFileName,
                reviewOriginalOnly: viewModel.canReviewOriginalOnly ? { viewModel.reviewOriginalOnly() } : nil,
                providerCapability: viewModel.providerCapability,
                showProcessingDebugButtons: settings.snapshot.processingDebugButtonsEnabled,
                processingData: viewModel.state.reviewResult?.processingData,
                canRetry: viewModel.canRetry,
                chooseAnother: chooseAnotherDocument,
                viewOriginal: previewOriginalDocument,
                retry: {
                    SentryImportTelemetry.recordAction("retry_import")
                    refreshModelConfiguration()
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
                    providerCapability: viewModel.providerCapability,
                    showProcessingDebugButtons: settings.snapshot.processingDebugButtonsEnabled,
                    viewOriginal: previewOriginalDocument,
                    accept: {
                        SentryImportTelemetry.recordAction("accept_import_review")
                        viewModel.acceptReview()
                    },
                    reject: {
                        SentryImportTelemetry.recordAction("reject_import_review")
                        viewModel.rejectReview()
                    },
                    acceptSelection: { indices in
                        viewModel.acceptReview(selectedIndices: indices)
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
                }
            )
        case .settings:
            SettingsScreen(
                settings: settings,
                faceIDLockController: faceIDLockController,
                ownModel: ownModel
            )
                .onDisappear {
                    refreshModelConfiguration(pending: true)
                }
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
                    },
                    reanalyse: { file in
                        viewModel.dismissResult()
                        refreshModelConfiguration(pending: true)
                        path = []
                        viewModel.reanalyse(file)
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

    private static func configuration(for settings: ImportSettingsSnapshot, ownModel: OwnModelSelectionStore) -> OwnModelSelectionStore.Resolution {
        #if HDI_HOSTED_MODEL
        let allowManagedHostedModel = true
        #else
        let allowManagedHostedModel = false
        #endif
        return ownModel.resolve(tokenizeModelData: settings.tokenizeModelData, allowManagedHostedModel: allowManagedHostedModel) {
            settings.configuration(environment: EnvLoader.loadLLMConfiguration())
        }
    }

    private func refreshModelConfiguration(pending: Bool = false) {
        let resolution = Self.configuration(for: settings.snapshot, ownModel: ownModel)
        if pending {
            viewModel.applyPendingPreparationSettings(configuration: resolution.configuration,
                configurationFailure: resolution.failure, workflowOptions: .automaticReview)
        } else {
            viewModel.apply(configuration: resolution.configuration,
                configurationFailure: resolution.failure, workflowOptions: .automaticReview)
        }
    }

    private func updateNavigation(for state: ImportWorkflowState) {
        if state.isAwaitingAnalysis {
            path = [.beforeAnalysis]
        } else if state.isProcessing || state.failure != nil {
            if path.last != .processing {
                path.append(.processing)
            }
        } else if state.reviewResult != nil {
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

    private func chooseAnotherDocument() {
        viewModel.cancelImport()
        viewModel.dismissFailure()
        path = []
        refreshModelConfiguration()
        viewModel.beginSelection()
    }

    private func previewOriginalDocument() {
        guard let url = viewModel.originalDocumentURL, previewAccess.open(url) else {
            originalPreviewFailed = true
            return
        }
        originalPreviewURL = url
    }

    private func cancelProcessing() {
        SentryImportTelemetry.recordAction("cancel_import")
        if viewModel.state.isProcessing || viewModel.state.isAwaitingAnalysis {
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

    private var isContentObscured: Bool {
        faceIDLockController.isLocked || scenePhase != .active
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

    private var completionNoticePresentation: Binding<Bool> {
        Binding(
            get: { viewModel.completionNotice != nil },
            set: { isPresented in
                if !isPresented {
                    viewModel.dismissCompletionNotice()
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
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .largeTitle) private var headlineSize: CGFloat = 48
    @State private var headlineColumnWidth: CGFloat = 0
    @State private var unwrappedHeadlineWordWidth: CGFloat = 0

    let headline: String
    let record: HomeRecordSummary
    let storageWarning: String?
    let openSettings: () -> Void
    let selectDocument: () -> Void
    let viewDocuments: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Health Report Importer")
                            .textCase(.uppercase)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(secondary)
                        Spacer(minLength: 8)
                        Button(action: openSettings) {
                            Label("Settings", systemImage: "gearshape")
                                .labelStyle(.iconOnly)
                                .font(.system(size: 22))
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("home-settings")
                    }

                    Text(headline.replacingOccurrences(of: ". ", with: ".\n"))
                        .font(.system(size: fittingHeadlineSize, weight: .bold).width(.condensed))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { headlineColumnWidth = $0 }
                        .background(alignment: .topLeading) {
                            headlineWordProbe
                        }
                        .accessibilityLabel(headline)
                        .accessibilityIdentifier("home-headline")
                        .accessibilityAddTraits(.isHeader)
                }

                timelineSection("01 / START HERE", title: "Add a health document") {
                    Text("Turn a report into measurements\nyou can keep in Apple Health.")
                        .font(.subheadline)
                        .foregroundStyle(secondary)
                    Button(action: selectDocument) {
                        Text("Upload Health Document")
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity, minHeight: 58)
                            .foregroundStyle(.white)
                            .background(actionFill)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("upload-health-document")
                }

                if let latestImport = record.latestImport {
                    timelineSection("02 / KEEP THE STORY", title: "Your growing record") {
                        let count = record.count == 1 ? "1 report" : "\(record.count) reports"
                        Text("\(count) · Last imported \(latestImport, format: .dateTime.day().month(.abbreviated).year())")
                            .font(.footnote)
                            .foregroundStyle(secondary)
                            .accessibilityIdentifier("home-record-summary")
                        Button(action: viewDocuments) {
                            Text("View Uploaded Documents")
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity, minHeight: 46)
                                .foregroundStyle(primary)
                                .background(panel)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("view-uploaded-documents")
                    }
                }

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
                    .foregroundStyle(secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .accessibilityLabel("Application \(AppBuildIdentity.displayName)")
            }
            .foregroundStyle(primary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
        }
        .accessibilityIdentifier("upload-screen")
        .background(canvas.ignoresSafeArea())
        .toolbarVisibility(.hidden, for: .navigationBar)
    }

    private var fittingHeadlineSize: CGFloat {
        // Keep words intact only when the scaled display face cannot fit them at full size.
        guard headlineColumnWidth > 4,
              unwrappedHeadlineWordWidth > headlineColumnWidth - 4 else { return headlineSize }
        return headlineSize * (headlineColumnWidth - 4) / unwrappedHeadlineWordWidth
    }

    private var headlineWordProbe: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(headline.split(separator: " ").enumerated()), id: \.offset) { _, word in
                Text(String(word))
            }
        }
        .font(.system(size: headlineSize, weight: .bold).width(.condensed))
        .fixedSize()
        .hidden()
        .accessibilityHidden(true)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { unwrappedHeadlineWordWidth = $0 }
    }

    private func timelineSection<Content: View>(
        _ step: String, title: String, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(step)
                .font(.caption.weight(.semibold))
                .foregroundStyle(accent)
            Text(title)
                .font(.title2.weight(.medium))
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 24)
        .overlay(alignment: .leading) {
            Rectangle().fill(accent).frame(width: 2).accessibilityHidden(true)
        }
    }

    private var canvas: Color { colorScheme == .dark ? Color(uiColor: .systemBackground) : Color(red: 247/255, green: 247/255, blue: 250/255) }
    private var primary: Color { colorScheme == .dark ? Color.primary : Color(red: 36/255, green: 43/255, blue: 66/255) }
    private var secondary: Color { colorScheme == .dark ? Color.secondary : Color(red: 86/255, green: 93/255, blue: 113/255) }
    private var accent: Color { colorScheme == .dark ? Color(red: 0.68, green: 0.74, blue: 0.96) : actionFill }
    private var actionFill: Color { Color(red: 89/255, green: 101/255, blue: 168/255) }
    private var panel: Color { colorScheme == .dark ? Color(uiColor: .secondarySystemGroupedBackground) : Color(red: 231/255, green: 233/255, blue: 244/255) }
}

struct BeforeAnalysisScreen: View {
    @State private var presentedData: ProcessingDataSheet?

    let context: ImportPreparationContext
    let showProcessingDebugButtons: Bool
    let openSettings: () -> Void
    let analyze: () -> Void
    let cancel: () -> Void
    var chooseAnother: () -> Void = {}
    var viewOriginal: () -> Void = {}

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(context.completeness.isPartial ? "Check the missing pages before continuing." : "Confirm what will be used before the model analyzes your document.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                documentDisclosure
                if !context.completeness.isPartial { modelDisclosure }
                if context.providerCapability.isHosted {
                    HostedModelDisclosure(selectedModelDisplayName: context.providerCapability.modelName, tokenizeModelData: context.providerCapability.tokenizeModelData, message: context.providerCapability.privacyDisclosure)
                } else if !context.providerCapability.tokenizeModelData {
                    TokenizationOffDisclosure()
                }
                if context.completeness.isPartial {
                    DocumentCoverageCard(completeness: context.completeness, title: "Some pages couldn’t be read", viewOriginal: viewOriginal)
                }

                if showProcessingDebugButtons {
                    debugPreviews
                }

                if context.completeness.isPartial && !context.prefersAnalysisAction {
                    chooseAnotherButton
                }
                analyzeButton
                if context.completeness.isPartial && context.prefersAnalysisAction {
                    chooseAnotherButton
                }

                Button(role: .cancel, action: cancel) {
                    Text("Cancel")
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .accessibilityIdentifier("cancel-before-analysis")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .accessibilityIdentifier("before-analysis-screen")
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Before Analysis")
        .navigationBarTitleDisplayMode(.large)
        .sheet(item: $presentedData) { sheet in
            ProcessingDataSheetView(
                sheet: sheet,
                content: preparationContent(for: sheet),
                isCopyAvailable: preparationContentIsAvailable(for: sheet)
            )
        }
    }

    private var analyzeButton: some View {
        Button(action: analyze) {
            Text(analysisActionTitle)
                .frame(maxWidth: .infinity, minHeight: 50)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .tint(context.prefersAnalysisAction ? .accentColor : Color(uiColor: .tertiarySystemFill))
        .foregroundStyle(context.prefersAnalysisAction ? Color.white : Color.primary)
        .accessibilityIdentifier("analyze-document")
    }

    private var analysisActionTitle: String {
        guard context.completeness.isPartial else { return "Analyze Document" }
        let count = context.completeness.pages.count - context.completeness.unreadablePages.count
        return "Analyze \(count) Readable \(count == 1 ? "Page" : "Pages")"
    }

    private var chooseAnotherButton: some View {
        Button(action: chooseAnother) {
            Text("Choose Another Copy").frame(maxWidth: .infinity, minHeight: 50)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .tint(context.prefersAnalysisAction ? Color(uiColor: .tertiarySystemFill) : .accentColor)
        .foregroundStyle(context.prefersAnalysisAction ? Color.primary : Color.white)
        .accessibilityIdentifier("choose-readable-copy")
    }

    private var documentDisclosure: some View {
        WorkflowStageContext(
            title: context.fileName,
            detail: documentMetadata,
            supplementaryDetail: context.completeness.isPartial ? modelName + " · " + modelDetail : "Filename and document content will be processed.",
            badge: context.completeness.isPartial ? "Partial" : "Ready",
            accessibilityIdentifier: "before-analysis-document-context"
        )
    }

    private var modelDisclosure: some View {
        Button(action: openSettings) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("MODEL SELECTED IN SETTINGS")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(modelName)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text(modelDetail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Label("Settings", systemImage: "chevron.right")
                    .labelStyle(.titleAndIcon)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(.background, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("before-analysis-settings")
    }

    private var debugPreviews: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(ProcessingDataSheet.diagnosticHeading)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
            ProcessingDataRows(
                identifierPrefix: "before-analysis-data",
                detail: preparationStatus,
                isAvailable: preparationContentIsAvailable
            ) { sheet in
                SentryImportTelemetry.recordAction(sheet.telemetryAction)
                presentedData = sheet
            }
        }
    }

    private func preparationStatus(for sheet: ProcessingDataSheet) -> String {
        switch sheet {
        case .originalOCR: "Recognized text from the document · Ready"
        case .modelInput: context.providerCapability.tokenizeModelData ? "Tokenized preview · Ready" : "Original data preview · Ready"
        case .modelResponse: "Not available before analysis"
        case .untokenized: "Not available before analysis"
        }
    }

    private var modelName: String {
        context.providerCapability.modelName
    }

    private var modelDetail: String {
        context.providerCapability.processingDetail
    }

    private var documentMetadata: String {
        var parts = [context.documentType.uppercased()]
        if let pageCount = context.pageCount {
            parts.append("\(pageCount) \(pageCount == 1 ? "page" : "pages")")
        }
        if let bytes = context.fileSizeBytes {
            parts.append(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }

    private func preparationContent(for sheet: ProcessingDataSheet) -> String {
        switch sheet {
        case .originalOCR: context.originalOCRData
        case .modelInput: context.modelInput
        case .modelResponse, .untokenized: "This processing representation is not available before analysis."
        }
    }

    private func preparationContentIsAvailable(for sheet: ProcessingDataSheet) -> Bool {
        switch sheet {
        case .originalOCR:
            !context.originalOCRData.isEmpty
        case .modelInput:
            !context.modelInput.isEmpty
        case .modelResponse, .untokenized:
            false
        }
    }
}

struct ProcessingScreen: View {
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    @State private var presentedData: ProcessingDataSheet?

    let state: ImportWorkflowState
    let context: ImportPreparationContext?
    var selectedFileName: String? = nil
    var backToPreparation: (() -> Void)? = nil
    var reviewOriginalOnly: (() -> Void)? = nil
    let providerCapability: ImportProviderCapability
    let showProcessingDebugButtons: Bool
    let processingData: ProcessingDataRepresentations?
    let canRetry: Bool
    var chooseAnother: () -> Void = {}
    var viewOriginal: () -> Void = {}
    let retry: () -> Void
    let cancel: () -> Void
    let continueToReview: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                processingContext
                if let completeness = context?.completeness, completeness.isPartial {
                    DocumentCoverageCard(completeness: completeness, title: "Partial document", viewOriginal: viewOriginal)
                }

                if providerCapability.isHosted {
                    HostedModelDisclosure(
                        selectedModelDisplayName: providerCapability.modelName,
                        tokenizeModelData: providerCapability.tokenizeModelData,
                        message: providerCapability.privacyDisclosure
                    )
                } else if !providerCapability.tokenizeModelData {
                    TokenizationOffDisclosure()
                }

                if let failure = state.failure {
                    failureCard(failure)
                } else {
                    progressCard
                    stages

                    if showProcessingDebugButtons {
                        diagnosticActions
                    }

                    if state.reviewResult != nil {
                        Button(action: continueToReview) {
                            Text("Review Results")
                                .frame(maxWidth: .infinity, minHeight: 50)
                        }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("continue-to-import-review")
                    } else if state.isProcessing {
                        Button(role: .cancel, action: cancel) {
                            Text("Cancel Analysis")
                                .frame(maxWidth: .infinity, minHeight: 50)
                        }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .controlSize(.large)
                            .accessibilityIdentifier("cancel-analysis")
                    }

                    Text("Next: Import Review")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .accessibilityIdentifier("processing-screen")
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(state.failure?.documentRecovery == nil ? "Analyzing" : "Before Analysis")
        .navigationBarTitleDisplayMode(.large)
        .navigationBarBackButtonHidden(state.isProcessing || state.failure != nil)
        .toolbar {
            if state.failure != nil {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: backToPreparation ?? cancel) {
                        Label(backToPreparation == nil ? "Upload" : "Before analysis", systemImage: "chevron.left")
                    }
                    .accessibilityIdentifier("failure-back")
                }
            }
        }
        .interactiveDismissDisabled(state.isProcessing)
        .sheet(item: $presentedData) { sheet in
            ProcessingDataSheetView(
                sheet: sheet,
                content: processingContent(for: sheet),
                isCopyAvailable: isAvailable(sheet)
            )
        }
    }

    @ViewBuilder
    private var processingContext: some View {
        WorkflowStageContext(
            title: context?.fileName ?? state.fileName ?? selectedFileName ?? "Health document",
            detail: providerCapability.isAvailable
                ? "\(providerCapability.modelName) · \(providerCapability.processingDetail)"
                : providerCapability.processingDetail,
            badge: processingBadge,
            accessibilityIdentifier: "processing-model-metadata"
        )
    }

    private var progressCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "waveform.path.ecg")
                    .font(.title2)
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(.blue, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(progressHeading).font(.title3.weight(.semibold))
                    Text(progressDetail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            ProgressView(value: progressValue)
                .accessibilityLabel("Analysis progress")
                .accessibilityValue(progressDescription)
            Text(progressDescription)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var stages: some View {
        VStack(spacing: 0) {
            ProcessingStepRow(
                title: readingStatus == .complete ? "OCR complete" : "Reading source",
                status: readingStatus,
                reduceMotion: accessibilityReduceMotion
            )
            .accessibilityIdentifier("processing-reading-step")
            ProcessingStepRow(title: "Model analysis", status: modelStatus, reduceMotion: accessibilityReduceMotion)
                .accessibilityIdentifier("processing-model-step")
            ProcessingStepRow(title: "Apple Health compatibility check", status: validationStatus, reduceMotion: accessibilityReduceMotion)
        }
        .background(.background, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var diagnosticActions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(ProcessingDataSheet.diagnosticHeading)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ProcessingDataRows(
                identifierPrefix: "processing-live-data",
                detail: processingStatus,
                isAvailable: isAvailable
            ) { sheet in
                SentryImportTelemetry.recordAction(sheet.telemetryAction)
                presentedData = sheet
            }
        }
    }

    private var processingBadge: String {
        if state.failure?.documentRecovery != nil { return "Not analyzed" }
        switch state {
        case .reading: return "Reading"
        case .validatingInput: return "Checking safety"
        default: return "Analyzing"
        }
    }

    private var progressHeading: String {
        switch state {
        case .reading: "Reading document"
        case .validatingInput: "Checking document safety"
        default: "Analyzing health data"
        }
    }

    private var progressDetail: String {
        switch state {
        case .reading: "Looking for readable source text."
        case .validatingInput: "Checking the source text before model analysis."
        default: "Extracting metrics and checking Apple Health support."
        }
    }

    private var readingStatus: ProcessingStepStatus {
        switch state {
        case .reading: .active
        case .idle, .selecting, .cancelled: .pending
        default: .complete
        }
    }

    private var modelStatus: ProcessingStepStatus {
        switch state {
        case .extracting: .active
        case .validatingResults, .reviewing, .importing, .completed: .complete
        case .failed: .failed
        default: .pending
        }
    }

    private var validationStatus: ProcessingStepStatus {
        switch state {
        case .validatingResults: .active
        case .reviewing, .importing, .completed: .complete
        case .failed: .failed
        default: .pending
        }
    }

    private var progressValue: Double {
        switch state {
        case .reading, .validatingInput: 0.2
        case .extracting: 0.62
        case .validatingResults: 0.86
        case .reviewing, .importing, .completed: 1
        default: 0
        }
    }

    private var progressDescription: String {
        switch state {
        case .reading: "Reading source text"
        case .validatingInput: "Checking source text"
        case .validatingResults: "Validating Apple Health compatibility"
        case .reviewing, .importing, .completed: "Analysis complete"
        default: "Model analysis in progress"
        }
    }

    private func isAvailable(_ sheet: ProcessingDataSheet) -> Bool {
        switch sheet {
        case .originalOCR: context != nil || processingData != nil
        case .modelInput: context != nil || processingData != nil
        case .modelResponse, .untokenized: processingData != nil
        }
    }

    private func processingStatus(for sheet: ProcessingDataSheet) -> String {
        switch sheet {
        case .originalOCR: isAvailable(sheet) ? "Ready" : "Unavailable"
        case .modelInput: isAvailable(sheet) ? "Sent" : "Unavailable"
        case .modelResponse: processingData == nil ? "Waiting…" : "Ready"
        case .untokenized: processingData == nil ? "Waiting…" : "Local only"
        }
    }

    private func processingContent(for sheet: ProcessingDataSheet) -> String {
        if let processingData { return sheet.content(from: processingData) }
        switch sheet {
        case .originalOCR: return context?.originalOCRData ?? "Unavailable"
        case .modelInput: return context?.modelInput ?? "Unavailable"
        case .modelResponse, .untokenized: return "This processing representation is not available yet."
        }
    }

    private func failureCard(_ failure: ImportWorkflowFailure) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.title2)
                    .foregroundStyle(.red)
                    .accessibilityHidden(true)
                Text(failure.title)
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(failure.message)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if failure.isPreImportFailure {
                    Text("No data was imported into Apple Health.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))

            VStack(spacing: 12) {
                if let recovery = failure.documentRecovery {
                    Button(action: chooseAnother) {
                        Text(recovery == .smallerFile ? "Choose a Smaller File" : "Select Another File")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .accessibilityIdentifier("choose-replacement-document")
                    if recovery == .readableCopy, let reviewOriginalOnly {
                        Button("Continue", action: reviewOriginalOnly)
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                            .accessibilityIdentifier("continue-document-only")
                    }
                } else if canRetry {
                    Button(action: retry) {
                        Text("Try Again").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .accessibilityIdentifier("retry-analysis")
                }
                Button(role: .cancel, action: cancel) {
                    Text("Cancel").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .tint(.primary)
                .accessibilityIdentifier("cancel-failed-analysis")
            }
            if failure.documentRecovery != nil {
                Button("View Original Document", action: viewOriginal)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            if showProcessingDebugButtons, let details = failure.technicalDetails {
                DisclosureGroup {
                    Text(details)
                        .font(.footnote.monospaced())
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("analysis-error-details")
                    diagnosticActions
                } label: {
                    Text("Technical details")
                        .font(.subheadline)
                        .frame(minHeight: 44)
                }
            }
        }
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
    @State private var deselectedIndices: Set<Int> = []
    @State private var presentedData: ProcessingDataSheet?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var selectedFilter: ImportReviewFilter = .ready
    @State private var showMeasurements = false

    private var documentOnly: Bool { !result.isReanalysis && ready.isEmpty }

    let result: ImportResultPresentation
    let isSubmitting: Bool
    let failure: ImportWorkflowFailure?
    let providerCapability: ImportProviderCapability
    let showProcessingDebugButtons: Bool
    var viewOriginal: () -> Void = {}
    let accept: () -> Void
    let reject: () -> Void
    var acceptSelection: ((Set<Int>) -> Void)? = nil

    private var selectedIndices: Set<Int> {
        Set(result.readyObservations.map(\.index)).subtracting(deselectedIndices)
    }

    private var ready: [ImportObservationPresentation] {
        result.observations(for: .accepted)
    }

    private var rejected: [ImportObservationPresentation] {
        result.observations(for: .rejected)
    }

    private var unsupported: [ImportObservationPresentation] {
        result.observations(for: .unsupported)
    }

    private var filteredObservations: [ImportObservationPresentation] {
        selectedFilter.observations(in: result)
    }

    var body: some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    documentContext
                        .id("review-document-context")
                    Button(action: viewOriginal) {
                        Text("View Original File")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .accessibilityIdentifier("review-view-original-file")
                    if result.completeness.isPartial {
                        DocumentCoverageCard(completeness: result.completeness, title: "Partial document", viewOriginal: viewOriginal)
                    }
                    if documentOnly {
                        Text("No measurements ready for Apple Health")
                            .font(.headline)
                            .accessibilityIdentifier("review-no-measurements")
                        Button(showMeasurements ? "Hide Measurements" : "Show Measurements") {
                            if !showMeasurements {
                                selectedFilter = !rejected.isEmpty ? .rejected : !unsupported.isEmpty ? .unsupported : .ready
                            }
                            showMeasurements.toggle()
                        }
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("review-show-measurements")
                    }
                    if !documentOnly || showMeasurements {
                        outcomeCounts
                        validationResults
                    }

                    if showProcessingDebugButtons {
                        processingDataActions
                    }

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

                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            .accessibilityIdentifier("import-review-screen")
            .safeAreaInset(edge: .bottom, spacing: 0) {
                decisionActions
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color(uiColor: .systemGroupedBackground))
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Import Review")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color(uiColor: .systemGroupedBackground), for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .onChange(of: selectedFilter) {
                // A shorter result list can retain an offset beneath the navigation bar.
                scrollProxy.scrollTo("review-document-context", anchor: .top)
            }
            .sheet(item: $presentedData) { sheet in
                ProcessingDataSheetView(
                    sheet: sheet,
                    content: sheet.content(from: result.processingData),
                    isCopyAvailable: result.processingData != nil
                )
            }
        }
    }

    private var documentContext: some View {
        Text(result.documentTitle)
            .font(.headline)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .accessibilityIdentifier("review-document-context")
    }

    private var outcomeCounts: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            ImportOutcomeCount(
                count: ready.count,
                title: result.isReanalysis ? "Validated" : "Ready",
                color: .green,
                isSelected: selectedFilter == .ready,
                accessibilityIdentifier: "review-filter-ready"
            ) {
                selectedFilter = .ready
            }
            ImportOutcomeCount(
                count: rejected.count,
                title: "Rejected",
                color: .red,
                isSelected: selectedFilter == .rejected,
                accessibilityIdentifier: "review-filter-rejected"
            ) {
                selectedFilter = .rejected
            }
            ImportOutcomeCount(
                count: unsupported.count,
                title: "Unsupported",
                color: .orange,
                isSelected: selectedFilter == .unsupported,
                accessibilityIdentifier: "review-filter-unsupported"
            ) {
                selectedFilter = .unsupported
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var validationResults: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(filteredObservations) { observation in
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        if observation.decision == .accepted,
                           !result.alreadySavedIndices.contains(observation.index) {
                            Button {
                                if deselectedIndices.contains(observation.index) { deselectedIndices.remove(observation.index) }
                                else { deselectedIndices.insert(observation.index) }
                            } label: {
                                Image(systemName: selectedIndices.contains(observation.index) ? "checkmark.square.fill" : "square")
                                    .frame(minWidth: 44, minHeight: 44)
                            }
                            .buttonStyle(.borderless)
                            .tint(.green)
                            .disabled(isSubmitting)
                            .accessibilityLabel("Select \(observation.name)")
                            .accessibilityValue(selectedIndices.contains(observation.index) ? "Selected" : "Not selected")
                            .accessibilityIdentifier("select-measurement-\(observation.index)")
                        }
                        ImportObservationRow(
                            observation: observation,
                            outcomeTitle: result.alreadySavedIndices.contains(observation.index) ? "Already saved" : selectedFilter.title,
                            color: selectedFilter.color,
                            systemImage: selectedFilter.systemImage,
                            alreadySaved: result.alreadySavedIndices.contains(observation.index),
                            showsStatusIcon: observation.decision != .accepted || result.alreadySavedIndices.contains(observation.index)
                        )
                    }
                    DisclosureGroup("Source for \(observation.name)") {
                        VStack(alignment: .leading, spacing: 6) {
                            if let text = observation.sourceText, !text.isEmpty {
                                Text(verbatim: text)
                            } else {
                                Text("No source excerpt available.")
                            }
                            Text("Measurement date: \(observation.measurementDateDescription)")
                            if let value = observation.canonicalValue, let unit = observation.canonicalUnit {
                                Text("Normalized: \(value) \(unit)")
                            }
                            Text("Exact position unavailable. Compare this result with the original file.")
                            Button("View Original File", action: viewOriginal)
                                .frame(minHeight: 44)
                                .accessibilityIdentifier("source-file-\(observation.index)")
                        }
                        .font(.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("source-detail-\(observation.index)")
                    }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("source-toggle-\(observation.index)")
                }
            }

            if filteredObservations.isEmpty {
                ContentUnavailableView(
                    selectedFilter.emptyTitle,
                    systemImage: selectedFilter.systemImage,
                    description: Text(selectedFilter.emptyDescription)
                )
                .frame(maxWidth: .infinity, minHeight: 160)
                .accessibilityIdentifier("empty-review-filter")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var decisionActions: some View {
        VStack(spacing: 10) {
            Button {
                if let acceptSelection { acceptSelection(selectedIndices) }
                else { accept() }
            } label: {
                if isSubmitting {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 50)
                } else {
                    Text(result.isReanalysis ? reanalysisAcceptButtonTitle : acceptButtonTitle)
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .disabled(isSubmitting)
            .accessibilityIdentifier("accept-ready-metrics")

            if selectedIndices.isEmpty && !result.isReanalysis {
                Text("The original will be saved in Documents. No measurements will be added to Apple Health.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("document-only-import-detail")
            }

            Button(role: .destructive, action: reject) {
                Text(documentOnly ? "Cancel" : "Reject Import")
                    .frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .disabled(isSubmitting)
            .accessibilityIdentifier("reject-import")
        }
        .frame(maxWidth: .infinity)
    }

    private var processingDataActions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(ProcessingDataSheet.diagnosticHeading)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)

            ProcessingDataRows(
                identifierPrefix: "processing-data",
                detail: { $0.rowDetail },
                isAvailable: { _ in result.processingData != nil }
            ) { sheet in
                SentryImportTelemetry.recordAction(sheet.telemetryAction)
                presentedData = sheet
            }
        }
    }

    private var acceptButtonTitle: String {
        if documentOnly { return "Store Document" }
        if selectedIndices.isEmpty { return "Import Document Only" }
        return "Import \(selectedIndices.count) \(selectedIndices.count == 1 ? "Metric" : "Metrics")"
    }

    private var reanalysisAcceptButtonTitle: String {
        if selectedIndices.isEmpty { return "Save Analysis" }
        return "Save \(selectedIndices.count) New \(selectedIndices.count == 1 ? "Measurement" : "Measurements")"
    }
}

private struct ImportOutcomeCount: View {
    let count: Int
    let title: String
    let color: Color
    let isSelected: Bool
    let accessibilityIdentifier: String
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            VStack(spacing: 2) {
                Text(count, format: .number)
                    .font(.title3.weight(.bold))
                HStack(spacing: 3) {
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.caption2.weight(.bold))
                    }
                    Text(title.uppercased())
                        .font(.caption2.weight(.semibold))
                }
            }
            .foregroundStyle(isSelected ? Color.white : color)
            .frame(maxWidth: .infinity, minHeight: 62)
            .background(
                isSelected ? color : Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay {
                if !isSelected {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color(uiColor: .separator), lineWidth: 0.5)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(count) metrics")
        .accessibilityValue(isSelected ? "Selected filter" : "Not selected")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}

private extension ImportReviewFilter {
    var color: Color {
        switch self {
        case .ready: .green
        case .rejected: .red
        case .unsupported: .orange
        }
    }

    var systemImage: String {
        switch self {
        case .ready: "checkmark.circle.fill"
        case .rejected: "xmark.circle.fill"
        case .unsupported: "exclamationmark.circle.fill"
        }
    }
}

private struct ImportObservationRow: View {
    let observation: ImportObservationPresentation
    let outcomeTitle: String
    let color: Color
    let systemImage: String
    var alreadySaved = false
    var showsStatusIcon = true

    private var reason: String? {
        observation.decision == .accepted ? nil : observation.reasons.first
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if showsStatusIcon {
                Image(systemName: systemImage)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(color)
                    .frame(width: 20, height: 20)
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(observation.name)
                    .font(observation.decision == .accepted ? .subheadline : .subheadline.weight(.semibold))
                if alreadySaved {
                    Text("Already saved")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                Text(observation.measurementDateDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let value = observation.displayValue {
                    Text(value)
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                }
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
        .accessibilityIdentifier("review-observation-\(observation.index)")
    }

    private var accessibilityDescription: String {
        [outcomeTitle, observation.name, observation.measurementDateDescription, observation.displayValue, reason]
            .compactMap { $0 }
            .joined(separator: ", ")
    }
}

private struct WorkflowStageContext: View {
    let title: String
    let detail: String
    var supplementaryDetail: String? = nil
    let badge: String
    let accessibilityIdentifier: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    titleText
                    Spacer(minLength: 4)
                    statusBadge
                }
                VStack(alignment: .leading, spacing: 8) {
                    titleText
                    statusBadge
                }
            }

            Text(detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let supplementaryDetail {
                Text(supplementaryDetail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(badge)")
        .accessibilityValue([detail, supplementaryDetail].compactMap { $0 }.joined(separator: ", "))
        .accessibilityIdentifier(accessibilityIdentifier)
    }

    private var titleText: some View {
        Text(title)
            .font(.headline)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(1)
    }

    private var statusBadge: some View {
        Text(badge)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.blue)
            .padding(.horizontal, 12)
            .frame(minHeight: 28)
            .background(Color.blue.opacity(0.08), in: Capsule())
            .accessibilityLabel("Status: \(badge)")
    }
}

private struct ProcessingDataRows: View {
    let identifierPrefix: String
    let detail: (ProcessingDataSheet) -> String
    let isAvailable: (ProcessingDataSheet) -> Bool
    let action: (ProcessingDataSheet) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(ProcessingDataSheet.allCases) { sheet in
                row(for: sheet)
                if sheet != ProcessingDataSheet.allCases.last {
                    Divider().padding(.leading, 16)
                }
            }
        }
        .background(.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func row(for sheet: ProcessingDataSheet) -> some View {
        let available = isAvailable(sheet)
        return Button {
            action(sheet)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(sheet.buttonTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(detail(sheet))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if available {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 45)
            .padding(.horizontal, 16)
            .contentShape(Rectangle())
            .opacity(available ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .disabled(!available)
        .accessibilityValue("\(detail(sheet)), \(available ? "Available" : "Unavailable")")
        .accessibilityIdentifier("\(identifierPrefix)-\(sheet.rawValue)")
    }
}

private enum ProcessingDataSheet: String, CaseIterable, Identifiable {
    case originalOCR
    case modelInput
    case modelResponse
    case untokenized

    var id: String { rawValue }

    static let diagnosticHeading = "PROCESSING DATA · DEBUG ENABLED"

    var buttonTitle: String {
        return switch self {
        case .originalOCR: "OCR text"
        case .modelInput: "Model input"
        case .modelResponse: "Model response"
        case .untokenized: "Untokenized data"
        }
    }

    var rowDetail: String {
        switch self {
        case .originalOCR: "Recognized document text"
        case .modelInput: "Prepared model request"
        case .modelResponse: "Structured extraction"
        case .untokenized: "Local traceability source"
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
    @State private var didCopy = false
    @State private var resetCopyConfirmationTask: Task<Void, Never>?

    let sheet: ProcessingDataSheet
    let content: String
    let isCopyAvailable: Bool

    private var copyableContent: String? {
        ProcessingDataCopyPolicy.copyableContent(
            content,
            isAvailable: isCopyAvailable
        )
    }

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
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 10) {
                    Button(action: copyContent) {
                        Label(
                            didCopy ? "Copied" : "Copy",
                            systemImage: didCopy ? "checkmark" : "doc.on.doc"
                        )
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .transaction { transaction in
                            transaction.animation = nil
                        }
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .tint(didCopy ? .green : .blue)
                    .disabled(copyableContent == nil)
                    .accessibilityHint("Copies the complete displayed representation without changes")
                    .accessibilityValue(copyableContent == nil ? "Unavailable" : (didCopy ? "Copied" : "Available"))
                    .accessibilityIdentifier("copy-processing-data-\(sheet.rawValue)")

                    Button(action: { dismiss() }) {
                        Text("Done")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .accessibilityIdentifier("done-processing-data-\(sheet.rawValue)")
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(.bar)
            }
        }
        .accessibilityIdentifier("processing-data-sheet-\(sheet.rawValue)")
        .onDisappear {
            resetCopyConfirmationTask?.cancel()
        }
    }

    private func copyContent() {
        guard let copyableContent else {
            return
        }

        UIPasteboard.general.string = copyableContent
        resetCopyConfirmationTask?.cancel()
        didCopy = true
        UIAccessibility.post(notification: .announcement, argument: "Copied to clipboard")
        resetCopyConfirmationTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else {
                return
            }
            didCopy = false
        }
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
    let retrieveOriginal: (StoredImportedFile, URL) async throws -> URL
    let deleteDocument: (StoredImportedFile) async throws -> Void

    init(
        files: [StoredImportedFile],
        storageWarning: String?,
        refresh: @escaping () async -> Void,
        selectDocument: @escaping (StoredImportedFile) -> Void,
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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var file: StoredImportedFile
    @State private var previewURL: URL?
    @State private var errorMessage: String?
    @State private var confirmation: RemovalConfirmation?
    @State private var isPerformingDocumentAction = false

    private let store = CloudKitImportedDocumentStore()
    private let deletionCoordinator = ImportedDocumentDeletionCoordinator.live

    let recordChanged: () -> Void
    let recordDeleted: () -> Void
    let reanalyse: ((StoredImportedFile) -> Void)?

    init(
        file: StoredImportedFile,
        recordChanged: @escaping () -> Void,
        recordDeleted: @escaping () -> Void,
        reanalyse: ((StoredImportedFile) -> Void)? = nil
    ) {
        _file = State(initialValue: file)
        self.recordChanged = recordChanged
        self.recordDeleted = recordDeleted
        self.reanalyse = reanalyse
    }

    private var presentation: ImportResultPresentation? {
        ImportResultPresentation(storedFile: file)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                documentOverview
                importDetails
                sectionHeading("Health Values", identifier: "summary-health-values")

                if let presentation, !presentation.observationsForHealthSummary.isEmpty {
                    LazyVGrid(
                        columns: dynamicTypeSize.isAccessibilitySize
                            ? [GridItem(.flexible())]
                            : [GridItem(.flexible(), spacing: 12), GridItem(.flexible())],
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

                manageData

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
        .alert(
            confirmation?.title ?? "",
            isPresented: Binding(
                get: { confirmation != nil },
                set: { if !$0 { confirmation = nil } }
            )
        ) {
            if confirmation == .original {
                Button("Delete Original Document", role: .destructive, action: removeOriginal)
                    .accessibilityHint("Removes the archived original file. Imported health data is kept.")
            } else if confirmation == .analysis {
                Button("Delete Analyzed Values", role: .destructive, action: removeAnalysis)
            } else if confirmation == .healthData {
                Button("Delete Document and Values", role: .destructive, action: removeHealthData)
                    .accessibilityHint(
                        "Removes the archived original file, extracted data, and health samples added to Apple Health."
                    )
            }
            Button("Cancel", role: .cancel) { confirmation = nil }
        } message: {
            Text(confirmation?.message ?? "")
        }
    }

    private var documentOverview: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeading("Health Check", identifier: "summary-health-check")
            Text(presentation?.documentTitle ?? file.displayTitle)
                .font(.title3.bold())
            Text(ImportedDocumentsPresentation.displayDocumentDate(for: file))
                .font(.subheadline)
                .accessibilityIdentifier("summary-document-date")
            if let clinician = presentation?.clinicianName {
                Text(clinician)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            if file.hasOriginal {
                ViewThatFits {
                    HStack(spacing: 20) { documentActionButtons }
                    VStack(alignment: .leading, spacing: 10) { documentActionButtons }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func sectionHeading(_ title: String, identifier: String) -> some View {
        Text(title.uppercased())
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(identifier)
    }

    private var importDetails: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeading("Import Details", identifier: "summary-import-details")
            Text(ImportedDocumentsPresentation.importModel(for: file))
                .font(.body.weight(.medium))
                .accessibilityIdentifier("summary-import-model")
            if let processing = ImportedDocumentsPresentation.importProcessing(for: file) {
                Text(processing)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("Imported \(ImportedDocumentsPresentation.displayImportedDate(for: file))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("summary-import-date")
            if let coverage = presentation?.completeness, coverage.isPartial {
                DocumentCoverageCard(completeness: coverage, title: "Partial document")
            }
            if let reanalyse {
                Button { reanalyse(file) } label: {
                    Label("Re-analyse document", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(.tint))
                .disabled(!file.hasOriginal || isPerformingDocumentAction)
                .accessibilityIdentifier("reanalyse-document")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var manageData: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeading("Manage Data", identifier: "summary-manage-data")
            VStack(spacing: 0) {
                ForEach(RemovalConfirmation.allCases, id: \.self) { action in
                    if action != .original { Divider() }
                    Button(role: .destructive) { confirmation = action } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(action.buttonTitle).foregroundStyle(.red)
                                Text(action.consequence)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.right")
                                .foregroundStyle(.red)
                                .accessibilityHidden(true)
                        }
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isPerformingDocumentAction || (action == .original && !file.hasOriginal))
                    .accessibilityLabel(action.buttonTitle)
                    .accessibilityHint(action.message)
                    .accessibilityIdentifier(action.identifier)
                }
            }
            .padding(.horizontal, 16)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    @ViewBuilder
    private var documentActionButtons: some View {
        Button(action: viewOriginal) {
            if isPerformingDocumentAction {
                ProgressView()
            } else {
                Label("View original document", systemImage: "text.page.badge.magnifyingglass")
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.blue)
        .frame(minHeight: 44)
        .disabled(isPerformingDocumentAction)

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
        guard !isPerformingDocumentAction else { return }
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
        guard !isPerformingDocumentAction else { return }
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

    private func removeAnalysis() {
        guard !isPerformingDocumentAction else { return }
        isPerformingDocumentAction = true
        errorMessage = nil
        confirmation = nil
        Task {
            defer { isPerformingDocumentAction = false }
            do {
                file = try await deletionCoordinator.deleteAnalysis(file)
                recordChanged()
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
                .fixedSize(horizontal: false, vertical: true)
            Text(observation.measurementDateDescription)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(observation.value ?? observation.canonicalValue ?? "—")
                .font(.title.bold())
                .minimumScaleFactor(0.65)
                .lineLimit(1)
            Text(unitAndStatus)
                .font(.caption)
                .foregroundStyle(.green)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityValue(observation.displayValue ?? "Validated")
        .accessibilityIdentifier("summary-measurement-\(observation.index)")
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

private enum RemovalConfirmation: Hashable, CaseIterable {
    case original
    case analysis
    case healthData

    var consequence: String {
        switch self {
        case .original: "Keep analysed values and Apple Health data"
        case .analysis: "Keep the original document"
        case .healthData: "Remove the original, values, and Apple Health data"
        }
    }

    var buttonTitle: String {
        switch self {
        case .original: "Delete Original Document"
        case .analysis: "Delete Analyzed Values"
        case .healthData: "Delete Document and Values"
        }
    }

    var identifier: String {
        switch self {
        case .original: "remove-original"
        case .analysis: "remove-analyzed-values"
        case .healthData: "remove-imported-health-data"
        }
    }

    var title: String {
        switch self {
        case .original: "Delete original document?"
        case .analysis: "Delete analyzed values?"
        case .healthData: "Delete both?"
        }
    }

    var message: String {
        switch self {
        case .original:
            "This removes the archived original file. Imported health data is kept, and the validated summary remains available."
        case .analysis:
            "Analyzed values and Apple Health samples will be deleted. The original document will remain available."
        case .healthData:
            "This permanently removes the archived original file, extracted data, and health samples this import added to Apple Health. The document stays available if any part cannot be removed."
        }
    }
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

private struct DocumentCoverageCard: View {
    let completeness: DocumentCompleteness
    let title: String
    var viewOriginal: (() -> Void)? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(title).foregroundStyle(.primary)
            } icon: {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.red)
            }
            .font(.headline)
            if !completeness.pages.isEmpty {
                Text("\(completeness.pages.count - completeness.unreadablePages.count) of \(completeness.pages.count) pages readable")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Text(completeness.warning ?? "").font(.body).foregroundStyle(.secondary)
            if let viewOriginal {
                Button("View Original Document", action: viewOriginal)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityIdentifier("document-completeness-warning")
    }
}
