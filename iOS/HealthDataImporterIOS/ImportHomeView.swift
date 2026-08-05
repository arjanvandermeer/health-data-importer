import HealthDataImporterCore
import SwiftUI
import UniformTypeIdentifiers

struct ImportHomeView: View {
    @State private var isFilePickerPresented = false
    @State private var isProcessing = false
    @State private var result: ImportResult?
    @State private var errorMessage: String?
    @State private var storedFiles: [StoredImportedFile] = []

    private let configuration: LLMConfiguration = {
        let loadedConfiguration = EnvLoader.loadLLMConfiguration(sourceFilePath: #filePath)
        return LLMConfiguration(
            provider: loadedConfiguration.provider,
            apiKey: "",
            proxyAuthToken: loadedConfiguration.proxyAuthToken,
            model: loadedConfiguration.model,
            apiKeySource: "cloudflare-worker",
            endpoint: loadedConfiguration.endpoint
        )
    }()

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Button {
                    isFilePickerPresented = true
                } label: {
                    Label("Select Health Document", systemImage: "doc.badge.plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(isProcessing)

                if !storedFiles.isEmpty {
                    NavigationLink {
                        StoredFilesView(files: $storedFiles)
                    } label: {
                        Label("Imported Files (\(storedFiles.count))", systemImage: "icloud.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }

                if isProcessing {
                    ProgressView("Processing document...")
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding()
            .navigationTitle("Health Importer")
            .task { refreshStoredFiles() }
            .navigationDestination(item: $result) { result in
                ResultView(resultText: result.text, archiveWarning: result.archiveWarning)
            }
            .fileImporter(
                isPresented: $isFilePickerPresented,
                allowedContentTypes: supportedTypes,
                allowsMultipleSelection: false
            ) { result in
                handleFileSelection(result)
            }
        }
    }

    private var supportedTypes: [UTType] {
        [
            .pdf,
            .html,
            .rtf,
            UTType(filenameExtension: "doc") ?? .data,
            UTType(filenameExtension: "docx") ?? .data,
            UTType(filenameExtension: "odt") ?? .data,
            UTType(filenameExtension: "xlsx") ?? .data,
            UTType(filenameExtension: "pptx") ?? .data
        ]
    }

    private func handleFileSelection(_ result: Result<[URL], Error>) {
        do {
            guard let url = try result.get().first else {
                return
            }

            process(url)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func process(_ url: URL) {
        isProcessing = true
        errorMessage = nil
        result = nil
        let configuration = configuration

        Task {
            let accessGranted = url.startAccessingSecurityScopedResource()
            defer {
                if accessGranted {
                    url.stopAccessingSecurityScopedResource()
                }
            }

            do {
                let processed = try await HealthDataImporterEngine.processImport(
                    at: url,
                    configuration: configuration,
                    identityProvider: IOSActiveUserIdentityProvider()
                )
                let archived = ImportArchiveCoordinator.archive(processed, originalFileURL: url)
                await MainActor.run {
                    result = ImportResult(
                        text: archived.processedImport.output,
                        archiveWarning: archived.archiveWarning
                    )
                    refreshStoredFiles()
                    isProcessing = false
                }
            } catch {
                await MainActor.run {
                    errorMessage = error.localizedDescription
                    isProcessing = false
                }
            }
        }
    }

    private func refreshStoredFiles() {
        do {
            let listing = try ImportedFileStore().scan()
            storedFiles = listing.files
            errorMessage = listing.issues.isEmpty
                ? nil
                : listing.issues.map(\.message).joined(separator: "\n")
        } catch ImportedFileStoreError.iCloudUnavailable {
            storedFiles = []
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct ImportResult: Hashable, Identifiable {
    let id = UUID()
    let text: String
    let archiveWarning: String?
}

struct ResultView: View {
    let resultText: String
    let archiveWarning: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let archiveWarning {
                    Label(archiveWarning, systemImage: "exclamationmark.icloud")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }

                Text(resultText)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle("Extracted Data")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct StoredFilesView: View {
    @Binding var files: [StoredImportedFile]
    @State private var errorMessage: String?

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
                    if let url = try? ImportedFileStore().fileURL(for: file.id) {
                        ShareLink(item: url) {
                            Label("Open or Share File", systemImage: "square.and.arrow.up")
                        }
                    }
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
    }

    private func delete(at offsets: IndexSet) {
        do {
            let store = try ImportedFileStore()
            for index in offsets {
                try store.delete(id: files[index].id)
            }
            files.remove(atOffsets: offsets)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
