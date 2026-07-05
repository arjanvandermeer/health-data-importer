import HealthDataImporterCore
import SwiftUI
import UniformTypeIdentifiers

struct ImportHomeView: View {
    @State private var isFilePickerPresented = false
    @State private var isProcessing = false
    @State private var result: ImportResult?
    @State private var errorMessage: String?

    private let configuration: LLMConfiguration = {
        let loadedConfiguration = EnvLoader.loadLLMConfiguration(sourceFilePath: #filePath)
        let endpoint = AppGeneratedConfiguration.endpoint
            .flatMap(URL.init(string:))
            ?? loadedConfiguration.endpoint
        let model = AppGeneratedConfiguration.model ?? loadedConfiguration.model

        return LLMConfiguration(
            apiKey: "",
            model: model,
            apiKeySource: "cloudflare-worker",
            endpoint: endpoint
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
            .navigationDestination(item: $result) { result in
                ResultView(resultText: result.text)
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
                let output = try await HealthDataImporterEngine.processFile(
                    at: url,
                    configuration: configuration
                )
                await MainActor.run {
                    result = ImportResult(text: output)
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
}

struct ImportResult: Hashable, Identifiable {
    let id = UUID()
    let text: String
}

struct ResultView: View {
    let resultText: String

    var body: some View {
        ScrollView {
            Text(resultText)
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle("Extracted Data")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}
