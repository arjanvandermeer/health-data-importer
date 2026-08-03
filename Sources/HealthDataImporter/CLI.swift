import Foundation
import HealthDataImporterCore

@main
struct HealthDataImporterCLI {
    static func main() async {
        let result = await CLICommandRunner.live.run(arguments: CommandLine.arguments)
        write(result.stdout, to: .standardOutput)
        write(result.stderr, to: .standardError)
        if result.exitCode != 0 {
            Foundation.exit(result.exitCode)
        }
    }

    private static func write(_ value: String, to handle: FileHandle) {
        guard !value.isEmpty, let data = value.data(using: .utf8) else {
            return
        }
        handle.write(data)
    }
}

struct CLIExecutionResult: Sendable {
    let stdout: String
    let stderr: String
    let exitCode: Int32
}

struct CLICommandDependencies: Sendable {
    let loadConfiguration: @Sendable () -> LLMConfiguration
    let processImport: @Sendable (URL, LLMConfiguration) async throws -> ProcessedImport
    let archiveImport: @Sendable (ProcessedImport, URL) -> ArchivedImportResult
    let scanFiles: @Sendable () throws -> ImportedFileListing
    let retrieveFile: @Sendable (UUID, URL) throws -> URL
    let deleteFile: @Sendable (UUID) throws -> Void

    static let live = CLICommandDependencies(
        loadConfiguration: { EnvLoader.loadLLMConfiguration() },
        processImport: { try await HealthDataImporterEngine.processImport(at: $0, configuration: $1) },
        archiveImport: { ImportArchiveCoordinator.archive($0, originalFileURL: $1) },
        scanFiles: { try ImportedFileStore().scan() },
        retrieveFile: { try ImportedFileStore().retrieve(id: $0, to: $1) },
        deleteFile: { try ImportedFileStore().delete(id: $0) }
    )
}

struct CLICommandRunner: Sendable {
    let dependencies: CLICommandDependencies

    static let live = CLICommandRunner(dependencies: .live)

    func run(arguments: [String]) async -> CLIExecutionResult {
        do {
            let command = try CLICommand.parse(arguments)
            switch command {
            case .importFile(let options):
                let configuration = try options.resolvedConfiguration(
                    defaults: dependencies.loadConfiguration()
                )
                let processed = try await dependencies.processImport(options.fileURL, configuration)
                let archived = dependencies.archiveImport(processed, options.fileURL)
                var stderr = ""
                if let stored = archived.storedFile {
                    stderr = line("Stored original in iCloud with ID \(stored.id.uuidString).")
                } else if let warning = archived.archiveWarning {
                    stderr = line("Warning: \(warning)")
                }
                return CLIExecutionResult(stdout: line(processed.output), stderr: stderr, exitCode: 0)
            case .listFiles:
                let output = formatStoredFiles(try dependencies.scanFiles())
                return CLIExecutionResult(stdout: output.stdout, stderr: output.stderr, exitCode: 0)
            case .retrieve(let id, let destination):
                let url = try dependencies.retrieveFile(id, destination)
                return CLIExecutionResult(stdout: line(url.path), stderr: "", exitCode: 0)
            case .delete(let id):
                try dependencies.deleteFile(id)
                return CLIExecutionResult(stdout: line("Deleted \(id.uuidString)."), stderr: "", exitCode: 0)
            }
        } catch CLIError.helpRequested {
            return CLIExecutionResult(stdout: line(CLICommand.usage), stderr: "", exitCode: 0)
        } catch let error as CLIError {
            return CLIExecutionResult(
                stdout: "",
                stderr: line(error.localizedDescription) + line("") + line(CLICommand.usage),
                exitCode: 1
            )
        } catch {
            return CLIExecutionResult(stdout: "", stderr: line(error.localizedDescription), exitCode: 1)
        }
    }

    private func formatStoredFiles(_ listing: ImportedFileListing) -> (stdout: String, stderr: String) {
        guard !listing.files.isEmpty else {
            return (line("No stored files."), formatArchiveIssues(listing.issues))
        }
        let formatter = ISO8601DateFormatter()
        var stdout = line("ID\tDOCUMENT DATE\tUPLOADED AT\tFILE NAME")
        for file in listing.files {
            stdout += line(
                "\(file.id.uuidString)\t\(file.documentDate ?? "-")\t\(formatter.string(from: file.uploadedAt))\t\(escapedField(file.fileName))"
            )
        }
        return (stdout, formatArchiveIssues(listing.issues))
    }

    private func formatArchiveIssues(_ issues: [ImportedFileStoreIssue]) -> String {
        issues.map {
            line("Warning: \(escapedField($0.metadataFileName)): \(escapedField($0.message))")
        }.joined()
    }

    private func escapedField(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\t", with: "\\t")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    private func line(_ value: String) -> String {
        value + "\n"
    }
}

enum CLICommand {
    case importFile(CLIOptions)
    case listFiles
    case retrieve(UUID, URL)
    case delete(UUID)

    static let usage = """
    Usage:
      health-data-importer [--provider openrouter|apple-foundation] [--model openrouter/model] <file>
      health-data-importer files list
      health-data-importer files retrieve <id> [destination]
      health-data-importer files delete <id>

    A successful import stores the original file and its metadata in iCloud Drive.
    Set HEALTH_DATA_IMPORTER_ARCHIVE_DIR to override the archive location.
    """

    static func parse(_ arguments: [String]) throws -> CLICommand {
        let values = Array(arguments.dropFirst())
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

    static func parse(_ arguments: [String]) throws -> CLIOptions {
        var provider: LLMProvider?
        var model: String?
        var apiKey: String?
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
            default:
                if argument.hasPrefix("-") { throw CLIError.unknownArgument(argument) }
                files.append(argument)
            }
        }
        guard files.count == 1, let file = files.first else { throw CLIError.invalidFileCount }
        let url = URL(fileURLWithPath: file).standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else { throw CLIError.fileNotFound(file) }
        return CLIOptions(fileURL: url, provider: provider, model: model, apiKey: apiKey)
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
            && (configuration.endpoint.host?.lowercased() == "openrouter.ai")
    }

    private func requiresProxyAuthToken(_ configuration: LLMConfiguration) -> Bool {
        configuration.provider == .openRouter
            && !requiresRemoteAPIKey(configuration)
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
    case fileNotFound(String), helpRequested, invalidFileCount, invalidFilesCommand
    case invalidProvider(String)
    case invalidStoredFileID(String), missingAPIKey, missingProxyAuthToken, missingValue(String), unknownArgument(String)

    var errorDescription: String? {
        switch self {
        case .fileNotFound(let path): "File not found: \(path)"
        case .helpRequested: nil
        case .invalidFileCount: "Provide exactly one input file."
        case .invalidFilesCommand: "Invalid stored-files command."
        case .invalidProvider(let provider): "Invalid LLM provider: \(provider). Use openrouter or apple-foundation."
        case .invalidStoredFileID(let id): "Invalid stored file ID: \(id)"
        case .missingAPIKey: "Missing OPENROUTER_API_KEY for direct OpenRouter access. Set it in the environment, a local .env file, or point OPENROUTER_ENDPOINT at the Cloudflare Worker proxy."
        case .missingProxyAuthToken: "Missing OPENROUTER_PROXY_AUTH_TOKEN for Cloudflare Worker access. Set it in the environment or a local .env file."
        case .missingValue(let argument): "Missing value after \(argument)."
        case .unknownArgument(let argument): "Unknown argument: \(argument)"
        }
    }
}
