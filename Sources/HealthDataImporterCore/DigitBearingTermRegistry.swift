import Foundation

struct DigitBearingTermRegistry: Sendable {
    struct Entry: Codable, Equatable, Sendable {
        let aliases: [String]
        let token: String
        let meaning: String
        let observationName: String?
        let category: String?
        let modelNames: [String]

        fileprivate var allModelNames: [String] {
            aliases + modelNames + [observationName].compactMap { $0 }
        }
    }

    struct SemanticMatch: Equatable, Sendable {
        let token: String
        let entry: Entry
        let range: Range<String.Index>
    }

    private struct RegistryDocument: Decodable {
        let version: Int
        let terms: [Entry]
    }

    let entries: [Entry]

    private let entriesByAlias: [String: Entry]

    init(entries: [Entry]) throws {
        var aliases: [String: Entry] = [:]
        var tokens = Set<String>()

        for entry in entries {
            guard entry.token.range(
                of: #"^TOKEN_[A-Z]+(?:_[A-Z]+)*$"#,
                options: .regularExpression
            ) != nil else {
                throw DigitBearingTermRegistryError.invalidToken(entry.token)
            }
            guard tokens.insert(entry.token).inserted else {
                throw DigitBearingTermRegistryError.duplicateToken(entry.token)
            }
            guard !entry.aliases.isEmpty else {
                throw DigitBearingTermRegistryError.missingAliases(entry.token)
            }

            for alias in entry.aliases {
                guard Self.containsLetterAndDigit(alias) else {
                    throw DigitBearingTermRegistryError.invalidAlias(alias)
                }
                let key = Self.normalize(alias)
                guard aliases[key] == nil else {
                    throw DigitBearingTermRegistryError.duplicateAlias(alias)
                }
                aliases[key] = entry
            }
        }

        self.entries = entries
        self.entriesByAlias = aliases
    }

    static func loadBundled() throws -> DigitBearingTermRegistry {
        guard let url = ResourceBundle.current.url(
            forResource: "digit-bearing-clinical-terms",
            withExtension: "json"
        ) else {
            throw DigitBearingTermRegistryError.missingResource
        }

        do {
            let document = try JSONDecoder().decode(RegistryDocument.self, from: Data(contentsOf: url))
            guard document.version == 1 else {
                throw DigitBearingTermRegistryError.unsupportedVersion(document.version)
            }
            return try DigitBearingTermRegistry(entries: document.terms)
        } catch let error as DigitBearingTermRegistryError {
            throw error
        } catch {
            throw DigitBearingTermRegistryError.invalidResource(error.localizedDescription)
        }
    }

    func entry(matching term: String) -> Entry? {
        entriesByAlias[Self.normalize(term)]
    }

    func semanticMatches(in text: String) -> [SemanticMatch] {
        entries.flatMap { entry -> [SemanticMatch] in
            let escapedToken = NSRegularExpression.escapedPattern(for: entry.token)
            let pattern = #"(?<![A-Z0-9_])\#(escapedToken)(?:_[A-Z]{4})?(?![A-Z0-9_])"#
            guard let regex = try? NSRegularExpression(pattern: pattern) else {
                return []
            }

            return regex.matches(
                in: text,
                range: NSRange(text.startIndex..., in: text)
            ).compactMap { match in
                guard let range = Range(match.range, in: text) else {
                    return nil
                }
                return SemanticMatch(token: String(text[range]), entry: entry, range: range)
            }
        }.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    func firstSemanticObservation(in text: String) -> SemanticMatch? {
        semanticMatches(in: text).first { $0.entry.observationName != nil }
    }

    func semanticObservation(
        in text: String,
        matchingModelName name: String,
        allowSoleEvidenceFallback: Bool = true
    ) -> SemanticMatch? {
        let observationMatches = semanticMatches(in: text).filter { $0.entry.observationName != nil }
        let nameEntry = entry(matchingModelName: name)
            ?? semanticMatches(in: name).first?.entry

        if let nameEntry {
            return observationMatches.first { $0.entry == nameEntry }
        }

        guard allowSoleEvidenceFallback, observationMatches.count == 1 else {
            return nil
        }
        return observationMatches[0]
    }

    func trailingUnitAlias(in value: String) -> String? {
        let aliases = entries
            .filter { $0.observationName == nil }
            .flatMap(\.aliases)
            .sorted { $0.count > $1.count }

        for alias in aliases where value.count > alias.count {
            let suffixStart = value.index(value.endIndex, offsetBy: -alias.count)
            let prefix = value[..<suffixStart]
            let suffix = value[suffixStart...]
            guard prefix.allSatisfy(\.isNumber),
                  suffix.compare(alias, options: .caseInsensitive) == .orderedSame else {
                continue
            }

            return String(suffix)
        }

        return nil
    }

    func entry(matchingModelName name: String) -> Entry? {
        let normalizedName = Self.normalize(name)
        return entries.first { entry in
            entry.observationName != nil
                && entry.allModelNames.contains { Self.normalize($0) == normalizedName }
        }
    }

    func existingSemanticToken(in text: String) -> String? {
        semanticMatches(in: text).first?.token
    }

    func promptInstructions(for text: String) -> String {
        let matches = semanticMatches(in: text)
        guard !matches.isEmpty else {
            return ""
        }

        var seen = Set<String>()
        let lines = matches.compactMap { match -> String? in
            guard seen.insert(match.token).inserted else {
                return nil
            }
            if let observationName = match.entry.observationName {
                return "- \(match.token) is the measurement name \(observationName). Copy \(match.token) exactly as the observation name."
            }
            return "- \(match.token) represents \(match.entry.meaning). Copy it exactly wherever it appears."
        }

        return "SEMANTIC TOKEN DEFINITIONS\n" + lines.joined(separator: "\n")
    }

    private static func containsLetterAndDigit(_ value: String) -> Bool {
        value.range(of: #"[A-Za-z]"#, options: .regularExpression) != nil
            && value.range(of: #"[0-9]"#, options: .regularExpression) != nil
    }

    private static func normalize(_ value: String) -> String {
        value.lowercased()
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum DigitBearingTermRegistryError: LocalizedError, Equatable {
    case missingResource
    case invalidResource(String)
    case unsupportedVersion(Int)
    case invalidToken(String)
    case duplicateToken(String)
    case missingAliases(String)
    case invalidAlias(String)
    case duplicateAlias(String)

    var errorDescription: String? {
        switch self {
        case .missingResource:
            return "Missing bundled digit-bearing clinical term registry."
        case .invalidResource(let detail):
            return "The digit-bearing clinical term registry is invalid: \(detail)"
        case .unsupportedVersion(let version):
            return "Unsupported digit-bearing clinical term registry version \(version)."
        case .invalidToken(let token):
            return "Semantic token '\(token)' must contain only uppercase letters and underscores after TOKEN_."
        case .duplicateToken(let token):
            return "Semantic token '\(token)' is duplicated."
        case .missingAliases(let token):
            return "Semantic token '\(token)' has no source aliases."
        case .invalidAlias(let alias):
            return "Registry alias '\(alias)' must contain at least one ASCII letter and digit."
        case .duplicateAlias(let alias):
            return "Registry alias '\(alias)' is duplicated."
        }
    }
}
