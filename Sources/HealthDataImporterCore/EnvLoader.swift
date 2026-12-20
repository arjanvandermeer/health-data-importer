import Foundation

public enum HostedAuthentication: Sendable, Equatable {
    case endpointDefault
    case directAPIKey
}

public struct LLMConfiguration: Sendable, Equatable {
    public let provider: LLMProvider
    public let apiKey: String
    public let proxyAuthToken: String
    public let model: String
    public let apiKeySource: String
    public let endpoint: URL
    public let promptOverridePath: String?
    public let requiresProxy: Bool
    public let tokenizeModelData: Bool
    public let hostedAuthentication: HostedAuthentication

    public init(
        provider: LLMProvider = .openRouter,
        apiKey: String,
        proxyAuthToken: String = "",
        model: String,
        apiKeySource: String,
        endpoint: URL = URL(string: "https://openrouter.ai/api/v1/chat/completions")!,
        promptOverridePath: String? = nil,
        requiresProxy: Bool = false,
        tokenizeModelData: Bool = true,
        hostedAuthentication: HostedAuthentication = .endpointDefault
    ) {
        self.provider = provider
        self.apiKey = apiKey
        self.proxyAuthToken = proxyAuthToken
        self.model = model
        self.apiKeySource = apiKeySource
        self.endpoint = endpoint
        self.promptOverridePath = promptOverridePath
        self.requiresProxy = requiresProxy
        self.tokenizeModelData = tokenizeModelData
        self.hostedAuthentication = hostedAuthentication
    }
}

public enum LLMProvider: String, Sendable {
    case openRouter = "openrouter"
    case appleVision = "apple-vision"
    case appleFoundation = "apple-foundation"

    public init?(configuredValue: String) {
        let normalized = configuredValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
            .replacingOccurrences(of: " ", with: "-")

        switch normalized {
        case "openrouter", "open-router", "remote":
            self = .openRouter
        case "apple-vision", "vision", "document-recognition":
            self = .appleVision
        case "apple", "apple-foundation", "apple-foundation-models", "foundation-models", "foundationmodels":
            self = .appleFoundation
        default:
            return nil
        }
    }
}

public enum EnvLoader {
    private static let providerName = "LLM_PROVIDER"
    private static let legacyProviderName = "HEALTH_DATA_IMPORTER_LLM_PROVIDER"
    private static let apiKeyName = "OPENROUTER_API_KEY"
    private static let proxyAuthTokenName = "OPENROUTER_PROXY_AUTH_TOKEN"
    private static let modelName = "OPENROUTER_MODEL"
    private static let endpointName = "OPENROUTER_ENDPOINT"
    private static let promptOverridePathName = "LLM_PROMPT_PATH"
    private static let fallbackModel = "google/gemini-2.5-flash-lite"
    private static let fallbackEndpoint = URL(string: "https://openrouter.ai/api/v1/chat/completions")!

    public static func loadLLMConfiguration(
        sourceFilePath: String? = nil,
        environment processEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) -> LLMConfiguration {
        let fileValues = mergedEnvFileValues(sourceFilePath: sourceFilePath)

        let apiKey = clean(processEnvironment[apiKeyName])
            .map { ($0, "environment:\(apiKeyName)") }
            ?? clean(fileValues[apiKeyName])
            .map { ($0, ".env:\(apiKeyName)") }
            ?? ("", "none")
        let proxyAuthToken = clean(processEnvironment[proxyAuthTokenName])
            ?? clean(fileValues[proxyAuthTokenName])

        let provider = clean(processEnvironment[providerName])
            .flatMap(LLMProvider.init(configuredValue:))
            ?? clean(fileValues[providerName])
            .flatMap(LLMProvider.init(configuredValue:))
            ?? clean(processEnvironment[legacyProviderName])
            .flatMap(LLMProvider.init(configuredValue:))
            ?? clean(fileValues[legacyProviderName])
            .flatMap(LLMProvider.init(configuredValue:))
            ?? .openRouter
        let model = clean(processEnvironment[modelName])
            ?? clean(fileValues[modelName])
            ?? fallbackModel
        let endpoint = clean(processEnvironment[endpointName])
            .flatMap(URL.init(string:))
            ?? clean(fileValues[endpointName])
            .flatMap(URL.init(string:))
            ?? fallbackEndpoint
        let promptOverridePath = processEnvironment[promptOverridePathName]
            ?? fileValues[promptOverridePathName]

        return LLMConfiguration(
            provider: provider,
            apiKey: apiKey.0,
            proxyAuthToken: proxyAuthToken ?? "",
            model: model,
            apiKeySource: apiKey.1,
            endpoint: endpoint,
            promptOverridePath: promptOverridePath
        )
    }

    private static func mergedEnvFileValues(sourceFilePath: String?) -> [String: String] {
        var merged: [String: String] = [:]

        for fileURL in candidateEnvFiles(sourceFilePath: sourceFilePath).reversed() {
            guard let values = try? parseEnvFile(at: fileURL) else {
                continue
            }

            merged.merge(values) { _, new in new }
        }

        return merged
    }

    private static func candidateEnvFiles(sourceFilePath: String?) -> [URL] {
        let fileManager = FileManager.default
        var candidates: [URL] = []
        let cursor = URL(fileURLWithPath: fileManager.currentDirectoryPath)

        if let sourceFilePath {
            let sourceDirectory = URL(fileURLWithPath: sourceFilePath).deletingLastPathComponent()
            appendEnvCandidates(startingAt: sourceDirectory, to: &candidates)
        }

        appendEnvCandidates(startingAt: cursor, to: &candidates)

        if let homeURL = homeDirectoryURL() {
            candidates.append(homeURL.appendingPathComponent(".config/health-data-importer/.env"))
        }

        candidates.append(contentsOf: bundledEnvFileCandidates())

        var seen = Set<String>()
        return candidates.filter { url in
            guard !seen.contains(url.path) else {
                return false
            }

            seen.insert(url.path)
            return true
        }
    }

    private static func appendEnvCandidates(startingAt directory: URL, to candidates: inout [URL]) {
        var cursor = directory

        for _ in 0..<8 {
            candidates.append(cursor.appendingPathComponent(".env"))

            let next = cursor.deletingLastPathComponent()
            if next.path == cursor.path {
                break
            }

            cursor = next
        }
    }

    private static func bundledEnvFileCandidates() -> [URL] {
        var candidates: [URL] = []

        if let appEnv = Bundle.main.url(forResource: "AppEnv", withExtension: "local") {
            candidates.append(appEnv)
        }

        if let directEnv = Bundle.main.url(forResource: ".env", withExtension: nil) {
            candidates.append(directEnv)
        }

        if let resourceURL = Bundle.main.resourceURL {
            candidates.append(resourceURL.appendingPathComponent("AppEnv.local"))
            candidates.append(resourceURL.appendingPathComponent("Resources/AppEnv.local"))
            candidates.append(resourceURL.appendingPathComponent(".env"))
            candidates.append(resourceURL.appendingPathComponent("Resources/.env"))
        }

        return candidates
    }

    private static func homeDirectoryURL() -> URL? {
        let homePath = NSHomeDirectory().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !homePath.isEmpty else {
            return nil
        }

        return URL(fileURLWithPath: homePath, isDirectory: true)
    }

    private static func parseEnvFile(at url: URL) throws -> [String: String] {
        let contents = try String(contentsOf: url, encoding: .utf8)
        var values: [String: String] = [:]

        for rawLine in contents.components(separatedBy: .newlines) {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#") else {
                continue
            }

            if line.hasPrefix("export ") {
                line.removeFirst("export ".count)
            }

            guard let separator = line.firstIndex(of: "=") else {
                continue
            }

            let key = line[..<separator].trimmingCharacters(in: .whitespacesAndNewlines)
            let valueStart = line.index(after: separator)
            let value = String(line[valueStart...]).trimmingCharacters(in: .whitespacesAndNewlines)
            values[key] = stripWrappingQuotes(value)
        }

        return values
    }

    private static func stripWrappingQuotes(_ value: String) -> String {
        guard value.count >= 2 else {
            return value
        }

        if (value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'")) {
            return String(value.dropFirst().dropLast())
        }

        return value
    }

    private static func clean(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }
}
