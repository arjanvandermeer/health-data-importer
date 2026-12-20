import Foundation

public struct ResolvedPrompt: Sendable, Equatable {
    public let content: String
    public let source: PromptSource

    public init(content: String, source: PromptSource) {
        self.content = content
        self.source = source
    }
}

public enum PromptSource: Sendable, Equatable {
    case explicitFile(String)
    case bundledResource(String)
    case builtInDefault

    public var description: String {
        switch self {
        case .explicitFile(let path): "explicit file: \(path)"
        case .bundledResource(let identifier): "bundled resource: \(identifier)"
        case .builtInDefault: "built-in default"
        }
    }
}

public enum PromptResolverError: LocalizedError, Sendable, Equatable {
    case unsupportedForStructuredExtraction
    case explicitOverrideUnreadable(path: String, reason: String)
    case explicitOverrideEmpty(path: String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedForStructuredExtraction:
            "This extraction method uses fixed fields, not a chat prompt. Remove the prompt override or choose a language model."
        case .explicitOverrideUnreadable(let path, let reason):
            "Unable to read LLM_PROMPT_PATH at \(path): \(reason)"
        case .explicitOverrideEmpty(let path):
            "LLM_PROMPT_PATH at \(path) is empty."
        }
    }
}

public enum PromptResolver {
    public static func resolve(for configuration: LLMConfiguration) throws -> ResolvedPrompt {
        if configuration.provider == .appleVision
            || (configuration.provider == .openRouter && HostedImportModel.find(modelID: configuration.model)?.usesExtractionsAPI == true) {
            guard configuration.promptOverridePath == nil else { throw PromptResolverError.unsupportedForStructuredExtraction }
            return ResolvedPrompt(content: "", source: .builtInDefault)
        }
        if let path = configuration.promptOverridePath {
            return try finalized(explicitPromptOverride(path), for: configuration.provider)
        }

        for name in promptResourceNames(for: configuration) {
            if let prompt = bundledPrompt(named: name) {
                return try finalized(prompt, for: configuration.provider)
            }
        }

        let catalog = try HealthKitMetricCatalog.load()
        return ResolvedPrompt(content: Prompt.system(catalog: catalog), source: .builtInDefault)
    }

    private static func finalized(_ prompt: ResolvedPrompt, for provider: LLMProvider) throws -> ResolvedPrompt {
        guard provider == .openRouter else {
            return ResolvedPrompt(
                content: prompt.content.replacingOccurrences(
                    of: Prompt.catalogGuidancePlaceholder,
                    with: ""
                ),
                source: prompt.source
            )
        }
        return try addingCatalogGuidance(to: prompt)
    }

    private static func addingCatalogGuidance(to prompt: ResolvedPrompt) throws -> ResolvedPrompt {
        let catalog = try HealthKitMetricCatalog.load()
        return ResolvedPrompt(
            content: Prompt.renderCatalogGuidance(in: prompt.content, catalog: catalog),
            source: prompt.source
        )
    }

    private static func explicitPromptOverride(_ path: String) throws -> ResolvedPrompt {
        let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else {
            throw PromptResolverError.explicitOverrideEmpty(path: "<configured value>")
        }

        let url = URL(fileURLWithPath: trimmedPath).standardizedFileURL
        let contents: String
        do {
            contents = try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw PromptResolverError.explicitOverrideUnreadable(path: url.path, reason: error.localizedDescription)
        }

        let prompt = contents.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else {
            throw PromptResolverError.explicitOverrideEmpty(path: url.path)
        }

        return ResolvedPrompt(content: prompt, source: .explicitFile(url.path))
    }

    static func promptResourceNames(for configuration: LLMConfiguration) -> [String] {
        let provider = configuration.provider.rawValue
        let model = sanitizedModelSlug(configuration.model)
        return [
            "\(provider)-\(model)",
            provider
        ]
    }

    private static func sanitizedModelSlug(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let scalars = value.lowercased().unicodeScalars.map { scalar -> Character in
            allowed.contains(scalar) ? Character(scalar) : "-"
        }
        let collapsed = String(scalars).split(separator: "-").joined(separator: "-")
        return collapsed.isEmpty ? "default" : collapsed
    }

    private static func bundledPrompt(named name: String) -> ResolvedPrompt? {
        let url = ResourceBundle.current.url(
            forResource: name,
            withExtension: "txt",
            subdirectory: "Prompts"
        ) ?? ResourceBundle.current.url(forResource: name, withExtension: "txt")
        guard let url, let contents = try? String(contentsOf: url, encoding: .utf8) else {
            return nil
        }

        let prompt = contents.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else {
            return nil
        }

        return ResolvedPrompt(
            content: prompt,
            source: .bundledResource("Prompts/\(name).txt")
        )
    }
}
