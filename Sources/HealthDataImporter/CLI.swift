import Foundation
import HealthDataImporterCore

@main
struct HealthDataImporterCLI {
    static func main() async {
        do {
            let command = try CLICommand.parse(CommandLine.arguments)
            switch command {
            case .importFile(let options):
                let defaults = EnvLoader.loadLLMConfiguration()
                let processed = try await HealthDataImporterEngine.processImport(
                    at: options.fileURL,
                    configuration: try options.resolvedConfiguration(defaults: defaults)
                )
                print(processed.output)
                let archived = ImportArchiveCoordinator.archive(processed, originalFileURL: options.fileURL)
                if let stored = archived.storedFile {
                    writeError("Stored original in iCloud with ID \(stored.id.uuidString).")
                } else if let warning = archived.archiveWarning {
                    writeError("Warning: \(warning)")
                }
            case .listFiles:
                try printStoredFiles(ImportedFileStore().scan())
            case .retrieve(let id, let destination):
                let url = try ImportedFileStore().retrieve(id: id, to: destination)
                print(url.path)
            case .delete(let id):
                try ImportedFileStore().delete(id: id)
                print("Deleted \(id.uuidString).")
            }
        } catch CLIError.helpRequested {
            print(CLICommand.usage)
        } catch let error as CLIError {
            fail(error.localizedDescription, includeUsage: true)
        } catch {
            fail(error.localizedDescription, includeUsage: false)
        }
    }

    private static func printStoredFiles(_ listing: ImportedFileListing) throws {
        guard !listing.files.isEmpty else {
            print("No stored files.")
            printArchiveIssues(listing.issues)
            return
        }
        let formatter = ISO8601DateFormatter()
        print("ID\tDOCUMENT DATE\tUPLOADED AT\tFILE NAME")
        for file in listing.files {
            print("\(file.id.uuidString)\t\(file.documentDate ?? "-")\t\(formatter.string(from: file.uploadedAt))\t\(file.fileName)")
        }
        printArchiveIssues(listing.issues)
    }

    private static func printArchiveIssues(_ issues: [ImportedFileStoreIssue]) {
        for issue in issues {
            writeError("Warning: \(issue.metadataFileName): \(issue.message)")
        }
    }

    private static func fail(_ message: String, includeUsage: Bool) -> Never {
        writeError(message)
        if includeUsage {
            writeError("")
            writeError(CLICommand.usage)
        }
        Foundation.exit(1)
    }

    private static func writeError(_ message: String) {
        if let data = (message + "\n").data(using: .utf8) {
            FileHandle.standardError.write(data)
        }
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
