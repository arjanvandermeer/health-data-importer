import Foundation

struct ImportResult: Hashable, Identifiable {
    let id = UUID()
    let text: String
    let archiveWarning: String?
}

struct ImportHomeDependencies: Sendable {
    let configuration: LLMConfiguration
    let processImport: @Sendable (URL, LLMConfiguration) async throws -> ProcessedImport
    let archiveImport: @Sendable (ProcessedImport, URL) -> ArchivedImportResult
    let scanFiles: @Sendable () throws -> ImportedFileListing
    let deleteFile: @Sendable (UUID) throws -> Void
    let storedFileURL: @Sendable (UUID) throws -> URL
    let startSecurityScope: @Sendable (URL) -> Bool
    let stopSecurityScope: @Sendable (URL) -> Void

    static func live() -> ImportHomeDependencies {
        let loaded = EnvLoader.loadLLMConfiguration(sourceFilePath: #filePath)
        let configuration = LLMConfiguration(
            provider: loaded.provider,
            apiKey: "",
            proxyAuthToken: loaded.proxyAuthToken,
            model: loaded.model,
            apiKeySource: "cloudflare-worker",
            endpoint: loaded.endpoint
        )
        return ImportHomeDependencies(
            configuration: configuration,
            processImport: { try await HealthDataImporterEngine.processImport(at: $0, configuration: $1) },
            archiveImport: { ImportArchiveCoordinator.archive($0, originalFileURL: $1) },
            scanFiles: { try ImportedFileStore().scan() },
            deleteFile: { try ImportedFileStore().delete(id: $0) },
            storedFileURL: { try ImportedFileStore().fileURL(for: $0) },
            startSecurityScope: { $0.startAccessingSecurityScopedResource() },
            stopSecurityScope: { $0.stopAccessingSecurityScopedResource() }
        )
    }
}

@MainActor
final class ImportHomeViewModel: ObservableObject {
    @Published var isFilePickerPresented = false
    @Published private(set) var isProcessing = false
    @Published var result: ImportResult?
    @Published private(set) var errorMessage: String?
    @Published private(set) var storedFiles: [StoredImportedFile] = []

    private let dependencies: ImportHomeDependencies

    init(dependencies: ImportHomeDependencies = .live()) {
        self.dependencies = dependencies
    }

    func selectDocument() {
        isFilePickerPresented = true
    }

    func handleFileSelection(_ selection: Result<[URL], Error>) {
        do {
            guard let url = try selection.get().first else {
                return
            }
            Task { await process(url) }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func process(_ url: URL) async {
        isProcessing = true
        errorMessage = nil
        result = nil
        let accessGranted = dependencies.startSecurityScope(url)
        defer {
            if accessGranted {
                dependencies.stopSecurityScope(url)
            }
        }

        do {
            let processed = try await dependencies.processImport(url, dependencies.configuration)
            let archived = dependencies.archiveImport(processed, url)
            result = ImportResult(
                text: archived.processedImport.output,
                archiveWarning: archived.archiveWarning
            )
            refreshStoredFiles()
        } catch {
            errorMessage = error.localizedDescription
        }
        isProcessing = false
    }

    func refreshStoredFiles() {
        do {
            let listing = try dependencies.scanFiles()
            storedFiles = listing.files
            errorMessage = listing.issues.isEmpty
                ? nil
                : listing.issues.map(\.message).joined(separator: "\n")
        } catch ImportedFileStoreError.iCloudUnavailable {
            storedFiles = []
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func delete(at offsets: IndexSet) {
        do {
            for index in offsets {
                try dependencies.deleteFile(storedFiles[index].id)
            }
            storedFiles.remove(atOffsets: offsets)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func fileURL(for file: StoredImportedFile) -> URL? {
        try? dependencies.storedFileURL(file.id)
    }
}

#if DEBUG
extension ImportHomeViewModel {
    static func uiTestModel(scenario: String?) -> ImportHomeViewModel? {
        guard let scenario else {
            return nil
        }
        let id = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        let file = StoredImportedFile(
            id: id,
            fileName: "Résumé Report.pdf",
            documentDate: "2026-07-05",
            uploadedAt: Date(timeIntervalSince1970: 1_700_000_000),
            storedFileName: "\(id.uuidString)-Résumé Report.pdf"
        )
        let sharedURL = FileManager.default.temporaryDirectory.appendingPathComponent("Résumé Report.pdf")
        try? Data("UI test document".utf8).write(to: sharedURL)
        let files = scenario == "stored-files" ? [file] : []
        let dependencies = ImportHomeDependencies(
            configuration: LLMConfiguration(
                provider: .appleFoundation,
                apiKey: "",
                model: "ui-test",
                apiKeySource: "ui-test"
            ),
            processImport: { _, _ in ProcessedImport(output: "UI test result", documentDate: nil) },
            archiveImport: { processed, _ in
                ArchivedImportResult(processedImport: processed, storedFile: nil, archiveWarning: nil)
            },
            scanFiles: { ImportedFileListing(files: files, issues: []) },
            deleteFile: { _ in },
            storedFileURL: { _ in sharedURL },
            startSecurityScope: { _ in true },
            stopSecurityScope: { _ in }
        )
        return ImportHomeViewModel(dependencies: dependencies)
    }
}
#endif
