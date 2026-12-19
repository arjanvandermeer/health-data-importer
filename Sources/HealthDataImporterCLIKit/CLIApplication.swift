import Foundation
import HealthDataImporterCore

public struct CLIApplication {
    typealias ProcessImport = (URL, LLMConfiguration) async throws -> ProcessedImport
    typealias ArchiveImport = (ProcessedImport, URL, URL?) -> ArchivedImportResult
    typealias LoadConfiguration = () -> LLMConfiguration
    typealias WriteText = (String) throws -> Void
    typealias WriteOutputFile = (String, URL) throws -> Void

    private let processImport: ProcessImport
    private let archiveImport: ArchiveImport
    private let loadConfiguration: LoadConfiguration
    private let listFiles: () throws -> ImportedFileListing
    private let retrieveFile: (UUID, URL) throws -> URL
    private let deleteFile: (UUID) throws -> Void
    private let writeStandardOutput: WriteText
    private let writeStandardError: WriteText
    private let writeOutputFile: WriteOutputFile

    public static var live: CLIApplication {
        CLIApplication(
            processImport: { fileURL, configuration in
                try await HealthDataImporterEngine.processImport(
                    at: fileURL,
                    configuration: configuration,
                    identityProvider: MacOSActiveUserIdentityProvider()
                )
            },
            archiveImport: { processedImport, originalFileURL, archiveDirectory in
                if let archiveDirectory {
                    return ImportArchiveCoordinator.archive(
                        processedImport,
                        originalFileURL: originalFileURL
                    ) { fileURL, documentDate in
                        try ImportedFileStore(rootURL: archiveDirectory)
                            .store(fileAt: fileURL, documentDate: documentDate)
                    }
                }
                return ImportArchiveCoordinator.archive(processedImport, originalFileURL: originalFileURL)
            },
            loadConfiguration: { EnvLoader.loadLLMConfiguration() },
            listFiles: { try ImportedFileStore().scan() },
            retrieveFile: { id, destination in try ImportedFileStore().retrieve(id: id, to: destination) },
            deleteFile: { id in try ImportedFileStore().delete(id: id) },
            writeStandardOutput: { try Self.write($0, to: .standardOutput) },
            writeStandardError: { try Self.write($0, to: .standardError) },
            writeOutputFile: { text, url in
                guard let data = text.data(using: .utf8) else {
                    throw CLIError.invalidUTF8Output
                }
                try data.write(to: url, options: .atomic)
            }
        )
    }

    init(
        processImport: @escaping ProcessImport,
        archiveImport: @escaping ArchiveImport,
        loadConfiguration: @escaping LoadConfiguration,
        listFiles: @escaping () throws -> ImportedFileListing = { ImportedFileListing(files: [], issues: []) },
        retrieveFile: @escaping (UUID, URL) throws -> URL = { _, destination in destination },
        deleteFile: @escaping (UUID) throws -> Void = { _ in },
        writeStandardOutput: @escaping WriteText,
        writeStandardError: @escaping WriteText,
        writeOutputFile: @escaping WriteOutputFile = { text, url in
            try Data(text.utf8).write(to: url, options: .atomic)
        }
    ) {
        self.processImport = processImport
        self.archiveImport = archiveImport
        self.loadConfiguration = loadConfiguration
        self.listFiles = listFiles
        self.retrieveFile = retrieveFile
        self.deleteFile = deleteFile
        self.writeStandardOutput = writeStandardOutput
        self.writeStandardError = writeStandardError
        self.writeOutputFile = writeOutputFile
    }

    @discardableResult
    public func run(arguments: [String]) async -> Int {
        do {
            let command = try CLICommand.parse(arguments)
            switch command {
            case .config:
                try printConfiguration(loadConfiguration())
            case .importFile(let options):
                try await runImport(options)
            case .listFiles:
                try printStoredFiles(listFiles())
            case .retrieve(let id, let destination):
                try writeLine(retrieveFile(id, destination).path, using: writeStandardOutput)
            case .delete(let id):
                try deleteFile(id)
                try writeLine("Deleted \(id.uuidString).", using: writeStandardOutput)
            }
            return 0
        } catch CLIError.helpRequested {
            try? writeLine(CLICommand.usage, using: writeStandardOutput)
            return 0
        } catch let error as CLIError {
            writeFailure(error.localizedDescription, includeUsage: true)
            return 1
        } catch {
            writeFailure(error.localizedDescription, includeUsage: false)
            return 1
        }
    }

    private func runImport(_ options: CLIOptions) async throws {
        let configuration = try options.resolvedConfiguration(defaults: loadConfiguration())
        let processed = try await processImport(options.fileURL, configuration)
        let output = try validatedJSONLine(processed.output)

        if let outputURL = options.outputURL {
            do {
                try writeOutputFile(output, outputURL)
            } catch {
                throw CLIError.cannotWriteOutput(outputURL.path, error.localizedDescription)
            }
        } else {
            try writeStandardOutput(output)
        }

        if let inputWarning = processed.inputValidation.warningMessage {
            try writeLine("Warning: \(inputWarning)", using: writeStandardError)
        }

        guard options.archiveEnabled else { return }
        let archived = archiveImport(processed, options.fileURL, options.archiveDirectoryURL)
        if let stored = archived.storedFile {
            try writeLine("Archived original with ID \(stored.id.uuidString).", using: writeStandardError)
        } else if let warning = archived.archiveWarning {
            try writeLine("Warning: \(warning)", using: writeStandardError)
        }
    }

    private func validatedJSONLine(_ output: String) throws -> String {
        guard let data = output.data(using: .utf8) else {
            throw CLIError.invalidUTF8Output
        }
        do {
            _ = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw CLIError.invalidJSONOutput(error.localizedDescription)
        }
        return output.hasSuffix("\n") ? output : output + "\n"
    }

    private func printConfiguration(_ configuration: LLMConfiguration) throws {
        let prompt = try PromptResolver.resolve(for: configuration)
        let lines = [
            "Provider: \(configuration.provider.rawValue)",
            "Model: \(configuration.model)",
            "API key source: \(configuration.apiKeySource)",
            "Proxy auth token configured: \(!configuration.proxyAuthToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)",
            "Prompt source: \(prompt.source.description)",
        ]
        try writeLine(lines.joined(separator: "\n"), using: writeStandardOutput)
    }

    private func printStoredFiles(_ listing: ImportedFileListing) throws {
        guard !listing.files.isEmpty else {
            try writeLine("No stored files.", using: writeStandardOutput)
            try printArchiveIssues(listing.issues)
            return
        }
        let formatter = ISO8601DateFormatter()
        try writeLine("ID\tDOCUMENT DATE\tUPLOADED AT\tFILE NAME", using: writeStandardOutput)
        for file in listing.files {
            try writeLine(
                "\(file.id.uuidString)\t\(file.documentDate ?? "-")\t\(formatter.string(from: file.uploadedAt))\t\(file.fileName)",
                using: writeStandardOutput
            )
        }
        try printArchiveIssues(listing.issues)
    }

    private func printArchiveIssues(_ issues: [ImportedFileStoreIssue]) throws {
        for issue in issues {
            try writeLine("Warning: \(issue.metadataFileName): \(issue.message)", using: writeStandardError)
        }
    }

    private func writeFailure(_ message: String, includeUsage: Bool) {
        try? writeLine(message, using: writeStandardError)
        if includeUsage {
            try? writeLine("", using: writeStandardError)
            try? writeLine(CLICommand.usage, using: writeStandardError)
        }
    }

    private func writeLine(_ text: String, using writer: WriteText) throws {
        try writer(text.hasSuffix("\n") ? text : text + "\n")
    }

    private static func write(_ text: String, to handle: FileHandle) throws {
        guard let data = text.data(using: .utf8) else {
            throw CLIError.invalidUTF8Output
        }
        try handle.write(contentsOf: data)
    }
}

enum CLICommand {
    case config
    case importFile(CLIOptions)
    case listFiles
    case retrieve(UUID, URL)
    case delete(UUID)

    static let usage = """
    Usage:
      health-data-importer [--provider openrouter|apple-vision|apple-foundation] [--model openrouter/model] [--no-archive | --archive-dir path] [--output path] <file>
      health-data-importer config
      health-data-importer files list
      health-data-importer files retrieve <id> [destination]
      health-data-importer files delete <id>

    Imports print JSON to stdout unless --output writes it to a file. Diagnostics go to stderr.
    Successful imports archive the original by default. Use --no-archive to disable that side effect.
    """

    static func parse(_ arguments: [String]) throws -> CLICommand {
        let values = Array(arguments.dropFirst())
        if values.first == "config" {
            guard values.count == 1 else { throw CLIError.invalidConfigCommand }
            return .config
        }
        if values.first == "files" {
            return try parseFilesCommand(Array(values.dropFirst()))
        }
        return .importFile(try CLIOptions.parse(values))
    }

    private static func parseFilesCommand(_ arguments: [String]) throws -> CLICommand {
        guard let action = arguments.first else { throw CLIError.invalidFilesCommand }
        switch action {
        case "list" where arguments.count == 1:
            return .listFiles
        case "retrieve" where arguments.count == 2 || arguments.count == 3:
            let id = try parseID(arguments[1])
            let destination = arguments.count == 3
                ? URL(fileURLWithPath: arguments[2]).standardizedFileURL
                : URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            return .retrieve(id, destination)
        case "delete" where arguments.count == 2:
            return .delete(try parseID(arguments[1]))
        default:
            throw CLIError.invalidFilesCommand
        }
    }

    private static func parseID(_ value: String) throws -> UUID {
        guard let id = UUID(uuidString: value) else { throw CLIError.invalidStoredFileID(value) }
        return id
    }
}

struct CLIOptions {
    let fileURL: URL
    let provider: LLMProvider?
    let model: String?
    let apiKey: String?
    let archiveEnabled: Bool
    let archiveDirectoryURL: URL?
    let outputURL: URL?

    static func parse(_ arguments: [String]) throws -> CLIOptions {
        var provider: LLMProvider?
        var model: String?
        var apiKey: String?
        var archiveEnabled = true
        var archiveDirectoryURL: URL?
        var outputURL: URL?
        var files: [String] = []
        var iterator = arguments.makeIterator()
        while let argument = iterator.next() {
            switch argument {
            case "-h", "--help": throw CLIError.helpRequested
            case "--provider":
                let value = try requiredValue(after: argument, from: &iterator)
                guard let parsed = LLMProvider(configuredValue: value) else {
                    throw CLIError.invalidProvider(value)
                }
                provider = parsed
            case "--model": model = try requiredValue(after: argument, from: &iterator)
            case "--api-key": apiKey = try requiredValue(after: argument, from: &iterator)
            case "--no-archive": archiveEnabled = false
            case "--archive-dir":
                archiveDirectoryURL = URL(
                    fileURLWithPath: try requiredValue(after: argument, from: &iterator),
                    isDirectory: true
                ).standardizedFileURL
            case "--output":
                outputURL = URL(
                    fileURLWithPath: try requiredValue(after: argument, from: &iterator),
                    isDirectory: false
                ).standardizedFileURL
            default:
                if argument.hasPrefix("-") { throw CLIError.unknownArgument(argument) }
                files.append(argument)
            }
        }
        guard archiveEnabled || archiveDirectoryURL == nil else {
            throw CLIError.conflictingArchiveOptions
        }
        guard files.count == 1, let file = files.first else { throw CLIError.invalidFileCount }
        let fileURL = URL(fileURLWithPath: file).standardizedFileURL
        guard FileManager.default.fileExists(atPath: fileURL.path) else { throw CLIError.fileNotFound(file) }
        guard outputURL != fileURL else { throw CLIError.outputMatchesInput(fileURL.path) }
        return CLIOptions(
            fileURL: fileURL,
            provider: provider,
            model: model,
            apiKey: apiKey,
            archiveEnabled: archiveEnabled,
            archiveDirectoryURL: archiveDirectoryURL,
            outputURL: outputURL
        )
    }

    func resolvedConfiguration(defaults: LLMConfiguration) throws -> LLMConfiguration {
        let resolved = LLMConfiguration(
            provider: provider ?? defaults.provider,
            apiKey: apiKey ?? defaults.apiKey,
            proxyAuthToken: defaults.proxyAuthToken,
            model: model ?? defaults.model,
            apiKeySource: apiKey == nil ? defaults.apiKeySource : "argument",
            endpoint: defaults.endpoint,
            promptOverridePath: defaults.promptOverridePath
        )
        guard !requiresRemoteAPIKey(resolved) || !resolved.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CLIError.missingAPIKey
        }
        guard !requiresProxyAuthToken(resolved) || !resolved.proxyAuthToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CLIError.missingProxyAuthToken
        }
        return resolved
    }

    private func requiresRemoteAPIKey(_ configuration: LLMConfiguration) -> Bool {
        configuration.provider == .openRouter
            && configuration.endpoint.host?.lowercased() == "openrouter.ai"
    }

    private func requiresProxyAuthToken(_ configuration: LLMConfiguration) -> Bool {
        configuration.provider == .openRouter && !requiresRemoteAPIKey(configuration)
    }

    private static func requiredValue(
        after argument: String,
        from iterator: inout IndexingIterator<[String]>
    ) throws -> String {
        guard let value = iterator.next(), !value.hasPrefix("-") else { throw CLIError.missingValue(argument) }
        return value
    }
}

enum CLIError: LocalizedError {
    case cannotWriteOutput(String, String)
    case conflictingArchiveOptions
    case fileNotFound(String)
    case helpRequested
    case invalidFileCount
    case invalidConfigCommand
    case invalidFilesCommand
    case invalidJSONOutput(String)
    case invalidProvider(String)
    case invalidStoredFileID(String)
    case invalidUTF8Output
    case missingAPIKey
    case missingProxyAuthToken
    case missingValue(String)
    case outputMatchesInput(String)
    case unknownArgument(String)

    var errorDescription: String? {
        switch self {
        case .cannotWriteOutput(let path, let detail): "Could not write JSON output to \(path): \(detail)"
        case .conflictingArchiveOptions: "Use either --no-archive or --archive-dir, not both."
        case .fileNotFound(let path): "File not found: \(path)"
        case .helpRequested: nil
        case .invalidFileCount: "Provide exactly one input file."
        case .invalidConfigCommand: "The config command does not accept arguments."
        case .invalidFilesCommand: "Invalid stored-files command."
        case .invalidJSONOutput(let detail): "The completed import did not produce valid JSON: \(detail)"
        case .invalidProvider(let provider): "Invalid LLM provider: \(provider). Use openrouter, apple-vision or apple-foundation."
        case .invalidStoredFileID(let id): "Invalid stored file ID: \(id)"
        case .invalidUTF8Output: "The completed import did not produce UTF-8 output."
        case .missingAPIKey: "Missing OPENROUTER_API_KEY for direct OpenRouter access. Set it in the environment, a local .env file, or point OPENROUTER_ENDPOINT at the Cloudflare Worker proxy."
        case .missingProxyAuthToken: "Missing OPENROUTER_PROXY_AUTH_TOKEN for Cloudflare Worker access. Set it in the environment or a local .env file."
        case .missingValue(let argument): "Missing value after \(argument)."
        case .outputMatchesInput(let path): "The output path must not overwrite the input document: \(path)"
        case .unknownArgument(let argument): "Unknown argument: \(argument)"
        }
    }
}
