import Foundation

enum HealthKitMetricValueKind: String, Decodable, Sendable {
    case scalar
    case bloodPressure
}

enum HealthKitMetricValueDefinition: Sendable {
    case scalar
    case bloodPressure(systolic: HealthKitMetricComponent, diastolic: HealthKitMetricComponent)
}

struct HealthKitMetricComponent: Decodable, Sendable {
    let role: String
    let healthKitIdentifier: String
    let minimum: Double
    let maximum: Double
}

struct HealthKitMetricCatalog: Sendable {
    let mappings: [HealthKitMetricMapping]
    private let mappingByAlias: [String: HealthKitMetricMapping]

    init(mappings: [HealthKitMetricMapping]) throws {
        guard !mappings.isEmpty else {
            throw Self.invalid("The catalog must contain at least one metric.")
        }

        var identifiers = Set<String>()
        var aliases: [String: HealthKitMetricMapping] = [:]

        for mapping in mappings {
            guard !mapping.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !mapping.healthKitIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !mapping.appleHealthCategory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Self.invalid("Every metric requires a display name, HealthKit identifier, and category.")
            }
            guard mapping.minimum <= mapping.maximum else {
                throw Self.invalid("\(mapping.displayName) has a minimum greater than its maximum.")
            }
            guard identifiers.insert(mapping.healthKitIdentifier).inserted else {
                throw Self.invalid("Duplicate HealthKit identifier '\(mapping.healthKitIdentifier)'.")
            }
            guard Self.allowedCategories.contains(mapping.appleHealthCategory) else {
                throw Self.invalid(
                    "\(mapping.displayName) has unsupported category '\(mapping.appleHealthCategory)'."
                )
            }
            guard !mapping.promptNames.isEmpty else {
                throw Self.invalid("\(mapping.displayName) requires at least one prompt name.")
            }
            for alias in mapping.matchingNames {
                let normalized = Self.normalizeName(alias)
                guard !normalized.isEmpty else {
                    throw Self.invalid("\(mapping.displayName) contains an empty alias.")
                }
                if let existing = aliases[normalized],
                   existing.healthKitIdentifier != mapping.healthKitIdentifier {
                    throw Self.invalid(
                        "Alias '\(alias)' is shared by \(existing.displayName) and \(mapping.displayName)."
                    )
                }
                aliases[normalized] = mapping
            }
        }

        self.mappings = mappings
        mappingByAlias = aliases
    }

    static func load() throws -> HealthKitMetricCatalog {
        try bundledResult.get()
    }

    func mapping(for name: String) -> HealthKitMetricMapping? {
        mappingByAlias[Self.normalizeName(name)]
    }

    func mappingForCompositeAliases(for name: String) -> HealthKitMetricMapping? {
        guard mapping(for: name) == nil else {
            return nil
        }

        let components = name
            .split { character in
                character == "," || character == "/" || character == ";" || character == "|"
            }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard components.count > 1 else {
            return nil
        }

        let componentMappings = components.compactMap(mapping(for:))
        guard componentMappings.count == components.count,
              let first = componentMappings.first,
              componentMappings.allSatisfy({ $0.healthKitIdentifier == first.healthKitIdentifier }) else {
            return nil
        }

        return first
    }

    func aliases(for name: String) -> [String] {
        mapping(for: name)?.matchingNames ?? [name]
    }

    func category(for name: String) -> String? {
        mapping(for: name)?.appleHealthCategory
    }

    func unitValue(for name: String, in sourceText: String) -> String? {
        mapping(for: name)?.sourceUnit(in: sourceText)
    }

    func sourceContainsEquivalentUnit(_ unit: String, in sourceText: String) -> Bool {
        mappings.contains { mapping in
            mapping.supports(unit: unit) && mapping.sourceUnit(in: sourceText) != nil
        }
    }

    var promptGuidance: String {
        let mappedNames = mappings.map { mapping in
            "- \(mapping.promptNames.joined(separator: ", "))"
        }.joined(separator: "\n")
        let categoryOrder = ["bodyMeasurement", "vital", "activity", "nutrition", "lab"]
        let categoryMappings = categoryOrder.compactMap { category -> String? in
            let names = mappings
                .filter { $0.appleHealthCategory == category }
                .flatMap(\.promptNames)
            guard !names.isEmpty else {
                return nil
            }
            return "- Use \"\(category)\" for: \(names.joined(separator: ", "))."
        }.joined(separator: "\n")

        return """
        Current deterministic Apple Health mapping names (generated from healthkit-metrics.json):
        \(mappedNames)

        Canonical observation-name rules:
        - Output exactly one listed name for each mapped observation.
        - When a mapping lists multiple names, prefer the first name.
        - Never combine aliases into a comma-, slash-, semicolon-, or pipe-separated name.

        Deterministic appleHealthCategory mapping (generated from healthkit-metrics.json):
        \(categoryMappings)
        - Use "lab" for any other named laboratory test.
        - Use "other" for a source-backed measurement that does not fit another deterministic category.
        - Do not choose a category from clinical interpretation. Choose only from the observation name mapping above.
        """
    }

    private static let bundledResult: Result<HealthKitMetricCatalog, ValidationError> = {
        guard let url = ResourceBundle.current.url(forResource: "healthkit-metrics", withExtension: "json") else {
            return .failure(.missingMappingResource)
        }

        do {
            let data = try Data(contentsOf: url)
            let mappings = try JSONDecoder().decode([HealthKitMetricMapping].self, from: data)
            return .success(try HealthKitMetricCatalog(mappings: mappings))
        } catch let error as ValidationError {
            return .failure(error)
        } catch {
            return .failure(.invalidMappingResource("healthkit-metrics.json", error.localizedDescription))
        }
    }()

    private static let allowedCategories = Set([
        "bodyMeasurement", "vital", "activity", "nutrition", "lab"
    ])

    private static func normalizeName(_ value: String) -> String {
        value.lowercased()
            .replacingOccurrences(of: #"[^a-z0-9%]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func invalid(_ detail: String) -> ValidationError {
        .invalidMappingResource("healthkit-metrics.json", detail)
    }
}

struct HealthKitMetricMapping: Decodable, Sendable {
    let displayName: String
    let healthKitIdentifier: String
    let appleHealthCategory: String
    let aliases: [String]
    let promptNames: [String]
    let canonicalUnit: String
    let minimum: Double
    let maximum: Double
    let units: [HealthKitUnitConversion]
    let valueDefinition: HealthKitMetricValueDefinition

    var valueKind: HealthKitMetricValueKind {
        switch valueDefinition {
        case .scalar: .scalar
        case .bloodPressure: .bloodPressure
        }
    }

    var components: [HealthKitMetricComponent] {
        switch valueDefinition {
        case .scalar:
            []
        case .bloodPressure(let systolic, let diastolic):
            [systolic, diastolic]
        }
    }

    var supportedUnits: [String] {
        units.map(\.unit).sorted()
    }

    var matchingNames: [String] {
        var seen = Set<String>()
        return ([displayName] + aliases + promptNames).filter { name in
            seen.insert(Self.normalizeName(name)).inserted
        }
    }

    func supports(unit: String) -> Bool {
        let normalizedUnits = Self.normalizedInputUnits(unit, for: displayName)
        return units.contains { normalizedUnits.contains(Self.normalizeUnit($0.unit)) }
    }

    func convert(_ value: Double, from unit: String) -> Double? {
        let normalizedUnits = Self.normalizedInputUnits(unit, for: displayName)
        guard let conversion = units.first(where: { normalizedUnits.contains(Self.normalizeUnit($0.unit)) }) else {
            return nil
        }

        return value * conversion.multiplier + conversion.offset
    }

    func sourceUnit(in sourceText: String) -> String? {
        let candidates = units
            .map(\.unit)
            .filter { !$0.isEmpty }
            .sorted { $0.count > $1.count }

        for candidate in candidates {
            let pattern = Self.sourceUnitPattern(for: candidate)
            if let range = sourceText.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
                return String(sourceText[range])
            }
        }
        return nil
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        displayName = try container.decode(String.self, forKey: .displayName)
        healthKitIdentifier = try container.decode(String.self, forKey: .healthKitIdentifier)
        appleHealthCategory = try container.decode(String.self, forKey: .appleHealthCategory)
        aliases = try container.decode([String].self, forKey: .aliases)
        promptNames = try container.decodeIfPresent([String].self, forKey: .promptNames) ?? [displayName]
        canonicalUnit = try container.decode(String.self, forKey: .canonicalUnit)
        minimum = try container.decode(Double.self, forKey: .minimum)
        maximum = try container.decode(Double.self, forKey: .maximum)
        units = try container.decode([HealthKitUnitConversion].self, forKey: .units)
        let valueKind = try container.decodeIfPresent(HealthKitMetricValueKind.self, forKey: .valueKind) ?? .scalar
        let components = try container.decodeIfPresent([HealthKitMetricComponent].self, forKey: .components) ?? []
        switch valueKind {
        case .scalar:
            guard components.isEmpty else {
                throw DecodingError.dataCorruptedError(
                    forKey: .components,
                    in: container,
                    debugDescription: "Scalar metric \(displayName) cannot define components."
                )
            }
            valueDefinition = .scalar
        case .bloodPressure:
            guard components.count == 2,
                  let systolic = components.first(where: { Self.normalizeName($0.role) == "systolic" }),
                  let diastolic = components.first(where: { Self.normalizeName($0.role) == "diastolic" }) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .components,
                    in: container,
                    debugDescription: "\(displayName) requires exactly systolic and diastolic components."
                )
            }
            valueDefinition = .bloodPressure(systolic: systolic, diastolic: diastolic)
        }
    }

    private static func sourceUnitPattern(for unit: String) -> String {
        if normalizeUnit(unit) == "kg/m2" {
            return #"(?<![A-Za-z0-9])kg\s*/\s*m(?:2|²|\^2)(?![A-Za-z0-9])"#
        }

        let escaped = NSRegularExpression.escapedPattern(for: unit)
            .replacingOccurrences(of: #"\ "#, with: #"\s*"#)
        return "(?<![A-Za-z0-9])\(escaped)(?![A-Za-z0-9])"
    }

    private static func normalizeName(_ value: String) -> String {
        value.lowercased()
            .replacingOccurrences(of: #"[^a-z0-9%]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizeUnit(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        // A single balanced wrapper is presentation, not part of the unit.
        let unwrapped = trimmed.hasPrefix("(") && trimmed.hasSuffix(")")
            ? String(trimmed.dropFirst().dropLast()) : trimmed
        return unwrapped.lowercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "·", with: "")
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "²", with: "2")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizedInputUnits(_ value: String, for displayName: String) -> Set<String> {
        var values = Set([normalizeUnit(value)])

        if displayName == "Body Mass Index" {
            values.insert(
                normalizeUnit(value)
                    .replacingOccurrences(of: "[redacted]", with: "2")
                    .replacingOccurrences(of: "redacted", with: "2")
            )
        }

        return values
    }

    private enum CodingKeys: String, CodingKey {
        case aliases
        case appleHealthCategory
        case canonicalUnit
        case components
        case displayName
        case healthKitIdentifier
        case maximum
        case minimum
        case promptNames
        case units
        case valueKind
    }
}

struct HealthKitUnitConversion: Decodable, Sendable {
    let unit: String
    let multiplier: Double
    let offset: Double

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        unit = try container.decode(String.self, forKey: .unit)
        multiplier = try container.decodeIfPresent(Double.self, forKey: .multiplier) ?? 1
        offset = try container.decodeIfPresent(Double.self, forKey: .offset) ?? 0
    }

    private enum CodingKeys: String, CodingKey {
        case unit
        case multiplier
        case offset
    }
}
