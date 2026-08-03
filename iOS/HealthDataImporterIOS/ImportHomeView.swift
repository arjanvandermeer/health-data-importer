import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct ImportHomeView: View {
    @StateObject private var model: ImportHomeViewModel

    init() {
        _model = StateObject(wrappedValue: ImportHomeViewModel())
    }

    init(model: ImportHomeViewModel) {
        _model = StateObject(wrappedValue: model)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Button {
                    model.selectDocument()
                } label: {
                    Label("Select Health Document", systemImage: "doc.badge.plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(model.isProcessing)
                .accessibilityIdentifier("select-health-document")

                if !model.storedFiles.isEmpty {
                    NavigationLink {
                        StoredFilesView(model: model)
                    } label: {
                        Label("Imported Files (\(model.storedFiles.count))", systemImage: "icloud.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .accessibilityIdentifier("imported-files-button")
                }

                if model.isProcessing {
                    ProgressView("Processing document...")
                }

                if let errorMessage = model.errorMessage {
                    Text(errorMessage)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding()
            .navigationTitle("Health Importer")
            .task { model.refreshStoredFiles() }
            .navigationDestination(item: $model.result) { result in
                ResultView(resultText: result.text, archiveWarning: result.archiveWarning)
            }
            .fileImporter(
                isPresented: $model.isFilePickerPresented,
                allowedContentTypes: supportedTypes,
                allowsMultipleSelection: false
            ) { result in
                model.handleFileSelection(result)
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

@MainActor
struct StoredFilesView: View {
    @ObservedObject var model: ImportHomeViewModel

    var body: some View {
        List {
            if let errorMessage = model.errorMessage {
                Text(errorMessage).foregroundStyle(.red)
            }
            ForEach(model.storedFiles) { file in
                VStack(alignment: .leading, spacing: 6) {
                    Text(file.fileName).font(.headline)
                    HStack {
                        Text("Document date")
                        Spacer()
                        Text(file.documentDate ?? "Not found")
                            .accessibilityIdentifier("document-date-\(file.id.uuidString)")
                    }
                    HStack {
                        Text("Uploaded")
                        Spacer()
                        Text(file.uploadedAt.formatted(date: .abbreviated, time: .shortened))
                            .accessibilityIdentifier("uploaded-at-\(file.id.uuidString)")
                    }
                    if let url = model.fileURL(for: file) {
                        ShareLink(item: url) {
                            Label("Open or Share File", systemImage: "square.and.arrow.up")
                        }
                        .accessibilityIdentifier("share-file-\(file.id.uuidString)")
                    }
                }
                .padding(.vertical, 4)
            }
            .onDelete(perform: model.delete)
        }
        .accessibilityIdentifier("stored-files-list")
        .navigationTitle("Imported Files")
        .overlay {
            if model.storedFiles.isEmpty {
                ContentUnavailableView("No Imported Files", systemImage: "doc")
            }
        }
    }

}
