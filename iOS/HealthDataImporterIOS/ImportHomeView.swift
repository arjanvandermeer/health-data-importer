import HealthDataImporterAppSupport
import HealthDataImporterCore
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

struct ImportHomeView: View {
    @State private var viewModel: ImportViewModel

    init() {
        let configuration = LLMConfiguration(
            provider: .appleFoundation,
            apiKey: "",
            model: "apple-foundation",
            apiKeySource: "on-device"
        )
        let dependencies = ImportViewModelDependencies.live.recordingTelemetry { event in
            SentryImportTelemetry.record(event)
        }
        _viewModel = State(
            initialValue: ImportViewModel(configuration: configuration, dependencies: dependencies)
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    providerStatus

                    Button {
                        viewModel.beginSelection()
                    } label: {
                        Label("Select Health Document", systemImage: "doc.badge.plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(viewModel.state.isProcessing)

                    if !viewModel.storedFiles.isEmpty {
                        NavigationLink {
                            StoredFilesView(files: viewModel.storedFiles)
                        } label: {
                            Label(
                                "Imported Files (\(viewModel.storedFiles.count))",
                                systemImage: "icloud.and.arrow.up"
                            )
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    }

                    workflowStatus

                    if let storageWarning = viewModel.storageWarning {
                        StatusMessageView(
                            title: "Archive notice",
                            message: storageWarning,
                            systemImage: "exclamationmark.icloud",
                            color: .orange
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .navigationTitle("Health Importer")
            .task { await viewModel.refreshStoredFiles() }
            .navigationDestination(isPresented: resultDestination) {
                if let result = viewModel.state.completedResult {
                    ImportResultView(result: result)
                }
            }
            .fileImporter(
                isPresented: filePickerPresentation,
                allowedContentTypes: [.pdf, .html],
                allowsMultipleSelection: false
            ) { result in
                viewModel.handleFileSelection(result)
            }
        }
    }

    private var providerStatus: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(
                viewModel.providerCapability.name,
                systemImage: viewModel.providerCapability.name == "OpenRouter" ? "network" : "apple.logo"
            )
            .font(.headline)
            Text(viewModel.providerCapability.detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var workflowStatus: some View {
        if let progressTitle = viewModel.state.progressTitle {
            VStack(alignment: .leading, spacing: 12) {
                ProgressView(progressTitle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(role: .cancel) {
                    viewModel.cancelImport()
                } label: {
                    Label("Cancel", systemImage: "xmark.circle")
                }
                .buttonStyle(.bordered)
            }
        } else if let failure = viewModel.state.failure {
            StatusMessageView(
                title: failure.title,
                message: failure.message,
                systemImage: "exclamationmark.triangle",
                color: .red
            )
        } else if viewModel.state == .cancelled {
            StatusMessageView(
                title: "Import cancelled",
                message: "No extracted result was archived.",
                systemImage: "xmark.circle",
                color: .secondary
            )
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

    private var resultDestination: Binding<Bool> {
        Binding(
            get: { viewModel.state.completedResult != nil },
            set: { isPresented in
                if !isPresented {
                    viewModel.dismissResult()
                }
            }
        )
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

private struct ImportResultView: View {
    let result: ImportResultPresentation

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                if !result.warnings.isEmpty {
                    resultSection(title: "Warnings", systemImage: "exclamationmark.triangle", color: .orange) {
                        ForEach(result.warnings, id: \.self) { warning in
                            Label(warning, systemImage: "exclamationmark.circle")
                                .font(.callout)
                        }
                    }
                }

                resultSection(title: "Validation", systemImage: "checkmark.shield", color: .green) {
                    Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
                        validationRow("Total", result.summary.total)
                        validationRow("Accepted", result.summary.accepted)
                        validationRow("Rejected", result.summary.rejected)
                        validationRow("Unsupported", result.summary.unsupported)
                    }
                    LabeledContent("Identity", value: result.identityDecision)
                }

                ForEach(result.metadataSections) { section in
                    resultSection(title: section.title, systemImage: section.systemImage, color: .blue) {
                        ForEach(section.fields) { field in
                            LabeledContent(field.label, value: field.value)
                        }
                    }
                }

                ForEach(ImportObservationDecision.allCases, id: \.self) { decision in
                    let observations = result.observations(for: decision)
                    if !observations.isEmpty {
                        ObservationGroupView(decision: decision, observations: observations)
                    }
                }

                DisclosureGroup("Raw JSON") {
                    Text(result.rawJSON)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 8)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle("Extracted Data")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func validationRow(_ title: String, _ value: Int) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value.formatted()).fontWeight(.semibold)
        }
    }

    private func resultSection<Content: View>(
        title: String,
        systemImage: String,
        color: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: systemImage)
                .font(.title3.weight(.semibold))
                .foregroundStyle(color)
            Divider()
            content()
        }
    }
}

private struct ObservationGroupView: View {
    let decision: ImportObservationDecision
    let observations: [ImportObservationPresentation]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("\(decision.title) (\(observations.count))", systemImage: decision.systemImage)
                .font(.title3.weight(.semibold))
                .foregroundStyle(decision.color)
            Divider()
            ForEach(observations) { observation in
                ObservationRowView(observation: observation)
                if observation.id != observations.last?.id {
                    Divider()
                }
            }
        }
    }
}

private struct ObservationRowView: View {
    let observation: ImportObservationPresentation

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(observation.name)
                    .font(.headline)
                Spacer(minLength: 12)
                if let displayValue = observation.displayValue {
                    Text(displayValue)
                        .font(.headline)
                        .multilineTextAlignment(.trailing)
                }
            }
            if let date = observation.date {
                LabeledContent("Date", value: date)
            }
            if let category = observation.category {
                LabeledContent("Category", value: category)
            }
            if let canonicalValue = observation.canonicalValue {
                LabeledContent(
                    "Canonical value",
                    value: [canonicalValue, observation.canonicalUnit].compactMap { $0 }.joined(separator: " ")
                )
            }
            if let appleHealthKey = observation.appleHealthKey {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Apple Health key")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(appleHealthKey)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
            if let sourceText = observation.sourceText {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Source")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(sourceText)
                        .font(.callout)
                        .textSelection(.enabled)
                }
            }
            ForEach(observation.reasons, id: \.self) { reason in
                Label(reason, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private extension ImportMetadataSection {
    var systemImage: String {
        switch title {
        case "Patient": "person.text.rectangle"
        case "Clinician": "stethoscope"
        case "Organization": "building.2"
        case "Encounter": "calendar"
        default: "doc.text"
        }
    }
}

private extension ImportObservationDecision {
    var systemImage: String {
        switch self {
        case .accepted: "checkmark.circle"
        case .rejected: "xmark.circle"
        case .unsupported: "questionmark.circle"
        }
    }

    var color: Color {
        switch self {
        case .accepted: .green
        case .rejected: .red
        case .unsupported: .orange
        }
    }
}

struct StoredFilesView: View {
    @State private var files: [StoredImportedFile]
    @State private var errorMessage: String?
    @State private var previewURL: URL?
    @State private var busyFileIDs: Set<UUID> = []
    private let store = CloudKitImportedDocumentStore()

    init(files: [StoredImportedFile]) {
        _files = State(initialValue: files)
    }

    var body: some View {
        List {
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red)
            }
            ForEach(files) { file in
                VStack(alignment: .leading, spacing: 6) {
                    Text(file.fileName).font(.headline)
                    LabeledContent("Document date", value: file.documentDate ?? "Not found")
                    LabeledContent("Uploaded", value: file.uploadedAt.formatted(date: .abbreviated, time: .shortened))
                    Button {
                        open(file)
                    } label: {
                        if busyFileIDs.contains(file.id) {
                            ProgressView()
                        } else {
                            Label("Open Original", systemImage: "doc.text.magnifyingglass")
                        }
                    }
                    .disabled(busyFileIDs.contains(file.id))
                }
                .padding(.vertical, 4)
            }
            .onDelete(perform: delete)
        }
        .navigationTitle("Imported Files")
        .overlay {
            if files.isEmpty {
                ContentUnavailableView("No Imported Files", systemImage: "doc")
            }
        }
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
    }

    private func delete(at offsets: IndexSet) {
        let filesToDelete = offsets.map { files[$0] }
        Task {
            do {
                for file in filesToDelete {
                    try await store.delete(id: file.id)
                }
                files.removeAll { file in filesToDelete.contains(where: { $0.id == file.id }) }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func open(_ file: StoredImportedFile) {
        busyFileIDs.insert(file.id)
        errorMessage = nil
        Task {
            defer { busyFileIDs.remove(file.id) }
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

    private func removePreview(at url: URL?) {
        guard let url else {
            return
        }
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}
