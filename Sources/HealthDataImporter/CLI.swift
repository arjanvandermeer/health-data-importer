import Foundation

@main
struct HealthDataImporterCLI {
    static func main() async {
        do {
            let options = try CLIOptions.parse(CommandLine.arguments)
            let loadedConfiguration = EnvLoader.loadLLMConfiguration()
            let configuration = try options.resolvedConfiguration(defaults: loadedConfiguration)
            let document = try DocumentReader.importDocument(from: options.fileURL)

            let result = try await LLMClient().extractAppleHealthData(
                from: document,
                configuration: configuration
            )
            let identityValidation = await PatientIdentityValidator.validate(rawLLMResponse: result)
            let validated = try HealthKitValidator.validate(
                rawLLMResponse: result,
                identityValidation: identityValidation
            )

            print(try OutputFormatter.prettyPrinted(validated))
        } catch CLIError.helpRequested {
            print(CLIOptions.usage)
        } catch let error as CLIError {
            writeError(error.localizedDescription)
            writeError("")
            writeError(CLIOptions.usage)
            Foundation.exit(1)
        } catch {
            writeError(error.localizedDescription)
            Foundation.exit(1)
        }
    }

    private static func writeError(_ message: String) {
        if let data = (message + "\n").data(using: .utf8) {
            FileHandle.standardError.write(data)
        }
    }
}

struct CLIOptions {
    let fileURL: URL
    let model: String?
    let apiKey: String?

    static let usage = """
    Usage:
      health-data-importer [--model openrouter/model] <file>

    Supported files:
      PDF, HTML, DOC, DOCX, RTF, ODT, XLSX, PPTX

    Credentials:
      Set OPENROUTER_API_KEY in the environment or in a local .env file.

    Output:
      Infers the document's primary report/encounter date and prints Apple Health JSON for that date to stdout.
      This tool does not write to Apple Health.
    """

    static func parse(_ arguments: [String]) throws -> CLIOptions {
        var model: String?
        var apiKey: String?
        var files: [String] = []
        var iterator = arguments.dropFirst().makeIterator()

        while let argument = iterator.next() {
            switch argument {
            case "-h", "--help":
                throw CLIError.helpRequested
            case "--model":
                model = try requiredValue(after: argument, from: &iterator)
            case "--api-key":
                apiKey = try requiredValue(after: argument, from: &iterator)
            default:
                if argument.hasPrefix("-") {
                    throw CLIError.unknownArgument(argument)
                }

                files.append(argument)
            }
        }

        guard files.count == 1, let file = files.first else {
            throw CLIError.invalidFileCount
        }

        let url = URL(fileURLWithPath: file).standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw CLIError.fileNotFound(file)
        }

        return CLIOptions(fileURL: url, model: model, apiKey: apiKey)
    }

    func resolvedConfiguration(defaults: LLMConfiguration) throws -> LLMConfiguration {
        let resolved = LLMConfiguration(
            apiKey: apiKey ?? defaults.apiKey,
            model: model ?? defaults.model,
            apiKeySource: apiKey == nil ? defaults.apiKeySource : "argument"
        )

        guard !resolved.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CLIError.missingAPIKey
        }

        return resolved
    }

    private static func requiredValue(
        after argument: String,
        from iterator: inout IndexingIterator<ArraySlice<String>>
    ) throws -> String {
        guard let value = iterator.next(), !value.hasPrefix("-") else {
            throw CLIError.missingValue(argument)
        }

        return value
    }
}

enum CLIError: LocalizedError {
    case fileNotFound(String)
    case helpRequested
    case invalidFileCount
    case missingAPIKey
    case missingValue(String)
    case unknownArgument(String)

    var errorDescription: String? {
        switch self {
        case .fileNotFound(let path):
            return "File not found: \(path)"
        case .helpRequested:
            return nil
        case .invalidFileCount:
            return "Provide exactly one input file."
        case .missingAPIKey:
            return "Missing OPENROUTER_API_KEY. Set it in the environment or a local .env file."
        case .missingValue(let argument):
            return "Missing value after \(argument)."
        case .unknownArgument(let argument):
            return "Unknown argument: \(argument)"
        }
    }
}

enum OutputFormatter {
    static func prettyPrinted<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        return String(data: data, encoding: .utf8) ?? ""
    }
}
