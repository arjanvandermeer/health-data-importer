import Foundation

enum PromptResolver {
    static func systemPrompt(for configuration: LLMConfiguration) -> String {
        if let explicit = explicitPromptOverride(configuration.promptOverridePath) {
            return explicit
        }

        for name in promptResourceNames(for: configuration) {
            if let prompt = bundledPrompt(named: name) ?? localPrompt(named: name) {
                return prompt
            }
        }

        return Prompt.system
    }

    private static func explicitPromptOverride(_ path: String?) -> String? {
        guard let path, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        return try? String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nonEmpty
    }

    private static func promptResourceNames(for configuration: LLMConfiguration) -> [String] {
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

    private static func bundledPrompt(named name: String) -> String? {
        guard let url = ResourceBundle.current.url(forResource: name, withExtension: "txt", subdirectory: "Prompts")
            ?? ResourceBundle.current.url(forResource: name, withExtension: "txt")
            ?? recursiveBundledPromptURL(named: name) else {
            return nil
        }

        return try? String(contentsOf: url, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nonEmpty
    }

    private static func recursiveBundledPromptURL(named name: String) -> URL? {
        guard let resourceURL = ResourceBundle.current.resourceURL,
              let enumerator = FileManager.default.enumerator(
                at: resourceURL,
                includingPropertiesForKeys: nil
              ) else {
            return nil
        }

        for case let url as URL in enumerator where url.lastPathComponent == "\(name).txt" {
            return url
        }

        return nil
    }

    private static func localPrompt(named name: String) -> String? {
        let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Prompts", isDirectory: true)
            .appendingPathComponent("\(name).txt")

        return try? String(contentsOf: url, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nonEmpty
    }
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}
