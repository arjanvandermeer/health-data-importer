import HealthDataImporterAppSupport
import HealthDataImporterCore
import QuickLook
import Sentry
import SentrySwiftUI
import SwiftUI
import UniformTypeIdentifiers

private enum ImportRoute: Hashable {
    case processing
    case documents
    case summary(UUID)
}

struct ImportHomeView: View {
    @State private var viewModel: ImportViewModel
    @State private var path: [ImportRoute] = []
    @State private var portraitAssetName: String

    init() {
        let configuration = LLMConfiguration(
            provider: .appleFoundation,
            apiKey: "",
            model: "apple-foundation",
            apiKeySource: "on-device"
        )
        let dependencies = ImportViewModelDependencies.live.recordingTelemetry(
            with: SentryImportTelemetry.recorder
        )
        _viewModel = State(
            initialValue: ImportViewModel(configuration: configuration, dependencies: dependencies)
        )
        _portraitAssetName = State(
            initialValue: DoctorPortrait.assetNames.randomElement() ?? DoctorPortrait.assetNames[0]
        )
    }

    var body: some View {
        NavigationStack(path: $path) {
            UploadScreen(
                providerCapability: viewModel.providerCapability,
                portraitAssetName: portraitAssetName,
                hasDocuments: !viewModel.storedFiles.isEmpty,
                storageWarning: viewModel.storageWarning,
                cancel: {
                    SentryImportTelemetry.recordAction("cancel_upload")
                    viewModel.cancelSelection()
                    path = []
                },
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
        .task {
            await viewModel.refreshStoredFiles()
            SentrySDK.reportFullyDisplayed()
        }
        .onChange(of: viewModel.state) { _, state in
            updateNavigation(for: state)
        }
        .fileImporter(
            isPresented: filePickerPresentation,
            allowedContentTypes: [.pdf, .html],
            allowsMultipleSelection: false
        ) { result in
            SentryImportTelemetry.recordAction("file_picker_completed")
            viewModel.handleFileSelection(result)
        }
        .sentryTrace("Import Home", waitForFullDisplay: true)
    }

    @ViewBuilder
    private func destination(for route: ImportRoute) -> some View {
        switch route {
        case .processing:
            ProcessingScreen(
                state: viewModel.state,
                canRetry: viewModel.canRetry,
                retry: {
                    SentryImportTelemetry.recordAction("retry_import")
                    viewModel.retryImport()
                },
                cancel: cancelProcessing
            )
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

    private func updateNavigation(for state: ImportWorkflowState) {
        if state.isProcessing {
            if path.last != .processing {
                path.append(.processing)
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
}

struct UploadScreen: View {
    let providerCapability: ImportProviderCapability
    let portraitAssetName: String
    let hasDocuments: Bool
    let storageWarning: String?
    let cancel: () -> Void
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

                if hasDocuments {
                    Button(action: viewDocuments) {
                        Label("View Uploaded Documents", systemImage: "doc.on.doc")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .accessibilityIdentifier("view-uploaded-documents")
                }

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
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Cancel", action: cancel)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityIdentifier("cancel-upload")
            }
        }
    }
}

struct ProcessingScreen: View {
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion

    let state: ImportWorkflowState
    let canRetry: Bool
    let retry: () -> Void
    let cancel: () -> Void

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

                if state.failure == nil {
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
        case .validatingResults, .completed:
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
        case .completed:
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

struct DocumentsScreen: View {
    let files: [StoredImportedFile]
    let storageWarning: String?
    let refresh: () async -> Void
    let selectDocument: (StoredImportedFile) -> Void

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

            Section {
                ForEach(files) { file in
                    Button {
                        selectDocument(file)
                    } label: {
                        DocumentRow(file: file)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("document-\(file.id.uuidString)")
                }
            }
        }
        .listStyle(.insetGrouped)
        .accessibilityIdentifier("documents-screen")
        .scrollContentBackground(.hidden)
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Documents")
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
    }
}

private struct DocumentRow: View {
    let file: StoredImportedFile

    private var presentation: ImportResultPresentation? {
        ImportResultPresentation(storedFile: file)
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(presentation?.documentTitle ?? file.displayTitle)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(file.documentDate ?? file.uploadedAt.formatted(date: .abbreviated, time: .omitted))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if let clinicianName = presentation?.clinicianName {
                    Text(clinicianName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(file.hasOriginal ? "Original available" : "Extracted data only")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
    }
}

struct SummaryScreen: View {
    @State private var file: StoredImportedFile
    @State private var previewURL: URL?
    @State private var errorMessage: String?
    @State private var confirmation: RemovalConfirmation?
    @State private var isPerformingDocumentAction = false

    private let store = CloudKitImportedDocumentStore()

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
                try await store.delete(id: file.id)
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
            "This removes the extracted values and any stored original from Health Report Importer. Apple Health is not changed."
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
