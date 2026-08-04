import Foundation

struct ValidationOutput: Encodable {
    let extraction: JSONValue
    let identityValidation: IdentityValidationReport
    let validation: HealthKitValidationReport
}

struct HealthKitValidationReport: Encodable {
    let summary: ValidationSummary
    let observations: [ObservationValidation]
}

struct ValidationSummary: Encodable {
    let totalObservations: Int
    let accepted: Int
    let unsupported: Int
    let rejected: Int
}

struct ObservationValidation: Encodable {
    let index: Int
    let name: String?
    let value: String?
    let unit: String?
    let date: String?
    let appleHealthCategory: String?
    let decision: ValidationDecision
    let appleHealthKey: String?
    let canonicalValue: Double?
    let canonicalUnit: String?
    let reasons: [String]
}

enum ValidationDecision: String, Encodable {
    case accept
    case reject
    case unsupported
}

enum HealthKitValidator {
    static func validate(rawLLMResponse: String, identityValidation: IdentityValidationReport) throws -> ValidationOutput {
        let catalog = try HealthKitMetricCatalog.load()
        let cleaned = JSONResultFormatter.cleanedJSONCandidate(rawLLMResponse)
        let repaired = JSONRepair.repairCommonModelJSONIssues(cleaned)
        guard let data = cleaned.data(using: .utf8) else {
            throw ValidationError.invalidUTF8
        }

        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            guard let repairedData = repaired.data(using: .utf8),
                  let repairedObject = try? JSONSerialization.jsonObject(with: repairedData)
            else {
                throw ValidationError.invalidLLMJSON(preview(cleaned), error.localizedDescription)
            }

            object = repairedObject
        }

        let json: JSONValue
        do {
            json = try JSONValue(any: object)
        } catch {
            throw ValidationError.unsupportedJSONValue
        }

        guard let root = object as? [String: Any] else {
            throw ValidationError.expectedObject
        }

        let observations = root["observations"] as? [[String: Any]] ?? []
        let fallbackDate = documentFallbackDate(from: root)
        let validated = observations.enumerated().map { index, observation in
            validateObservation(index: index, observation: observation, fallbackDate: fallbackDate, catalog: catalog)
        }

        let acceptedCount = validated.filter { $0.decision == .accept }.count
        let unsupportedCount = validated.filter { $0.decision == .unsupported }.count
        let report = HealthKitValidationReport(
            summary: ValidationSummary(
                totalObservations: observations.count,
                accepted: acceptedCount,
                unsupported: unsupportedCount,
                rejected: validated.count - acceptedCount - unsupportedCount
            ),
            observations: validated
        )

        return ValidationOutput(
            extraction: json,
            identityValidation: identityValidation,
            validation: report
        )
    }

    private static func validateObservation(
        index: Int,
        observation: [String: Any],
        fallbackDate: String?,
        catalog: HealthKitMetricCatalog
    ) -> ObservationValidation {
        let name = stringValue(observation["name"])
        let unit = stringValue(observation["unit"])
        let value = stringValue(observation["value"])
        let date = observationDate(from: observation, fallbackDate: fallbackDate)
        let category = stringValue(observation["appleHealthCategory"])
        var reasons: [String] = []

        guard let name, !name.isEmpty else {
            return rejected(index: index, observation: observation, reason: "Missing observation name.")
        }

        if let bloodPressure = validateBloodPressure(index: index, observation: observation, name: name, fallbackDate: fallbackDate) {
            return bloodPressure
        }

        guard let mapping = catalog.mapping(for: name) else {
            return unsupported(index: index, observation: observation, reason: "No deterministic Apple Health mapping for '\(name)'.")
        }

        guard let value, let numericValue = numericPrefix(from: value) else {
            return rejected(index: index, observation: observation, reason: "Missing or non-numeric value for \(mapping.displayName).")
        }

        guard let unit, !unit.isEmpty else {
            return rejected(index: index, observation: observation, reason: "Missing unit for \(mapping.displayName).")
        }

        guard let canonicalValue = mapping.convert(numericValue, from: unit) else {
            return rejected(
                index: index,
                observation: observation,
                reason: "Unsupported unit '\(unit)' for \(mapping.displayName). Expected one of: \(mapping.supportedUnits.joined(separator: ", "))."
            )
        }

        if canonicalValue < mapping.minimum || canonicalValue > mapping.maximum {
            reasons.append(
                "\(mapping.displayName) value \(format(canonicalValue)) \(mapping.canonicalUnit) is outside plausible range \(format(mapping.minimum))...\(format(mapping.maximum)) \(mapping.canonicalUnit)."
            )
        }

        if date == nil || date?.isEmpty == true {
            reasons.append("Missing observation date.")
        }

        let decision: ValidationDecision = reasons.isEmpty ? .accept : .reject
        if decision == .accept {
            reasons.append("Mapped to \(mapping.healthKitIdentifier) and passed unit/range checks.")
        }

        return ObservationValidation(
            index: index,
            name: name,
            value: value,
            unit: unit,
            date: date,
            appleHealthCategory: category,
            decision: decision,
            appleHealthKey: mapping.healthKitIdentifier,
            canonicalValue: canonicalValue,
            canonicalUnit: mapping.canonicalUnit,
            reasons: reasons
        )
    }

    private static func validateBloodPressure(
        index: Int,
        observation: [String: Any],
        name: String,
        fallbackDate: String?
    ) -> ObservationValidation? {
        let normalizedName = name.lowercased()
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard ["blood pressure", "bp"].contains(normalizedName) else {
            return nil
        }

        let value = stringValue(observation["value"])
        let unit = stringValue(observation["unit"])
        let date = observationDate(from: observation, fallbackDate: fallbackDate)
        let category = stringValue(observation["appleHealthCategory"])
        var reasons: [String] = []

        guard let value,
              let components = bloodPressureComponents(from: value)
        else {
            return rejected(index: index, observation: observation, reason: "Blood pressure must be expressed as systolic/diastolic, for example 122/78.")
        }

        guard let unit, unit.lowercased().replacingOccurrences(of: " ", with: "") == "mmhg" else {
            return rejected(index: index, observation: observation, reason: "Blood pressure requires unit mmHg.")
        }

        if components.systolic < 50 || components.systolic > 260 {
            reasons.append("Systolic blood pressure \(format(components.systolic)) mmHg is outside plausible range 50...260 mmHg.")
        }

        if components.diastolic < 30 || components.diastolic > 160 {
            reasons.append("Diastolic blood pressure \(format(components.diastolic)) mmHg is outside plausible range 30...160 mmHg.")
        }

        if components.diastolic >= components.systolic {
            reasons.append("Diastolic pressure must be lower than systolic pressure.")
        }

        if date == nil || date?.isEmpty == true {
            reasons.append("Missing observation date.")
        }

        let decision: ValidationDecision = reasons.isEmpty ? .accept : .reject
        if decision == .accept {
            reasons.append("Mapped to HKCorrelationTypeIdentifier.bloodPressure with components HKQuantityTypeIdentifier.bloodPressureSystolic=\(format(components.systolic)) mmHg and HKQuantityTypeIdentifier.bloodPressureDiastolic=\(format(components.diastolic)) mmHg.")
        }

        return ObservationValidation(
            index: index,
            name: name,
            value: value,
            unit: unit,
            date: date,
            appleHealthCategory: category,
            decision: decision,
            appleHealthKey: "HKCorrelationTypeIdentifier.bloodPressure",
            canonicalValue: nil,
            canonicalUnit: "mmHg",
            reasons: reasons
        )
    }

    private static func bloodPressureComponents(from value: String) -> (systolic: Double, diastolic: Double)? {
        let pattern = #"(\d+(?:[.,]\d+)?)\s*/\s*(\d+(?:[.,]\d+)?)"#
        guard let range = value.range(of: pattern, options: .regularExpression) else {
            return nil
        }

        let match = String(value[range])
        let parts = match.split(separator: "/", maxSplits: 1).map {
            Double($0.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "."))
        }

        guard parts.count == 2, let systolic = parts[0], let diastolic = parts[1] else {
            return nil
        }

        return (systolic, diastolic)
    }

    private static func documentFallbackDate(from root: [String: Any]) -> String? {
        let sourceSummary = root["sourceSummary"] as? [String: Any]
        let encounter = root["encounter"] as? [String: Any]

        return firstNonEmptyString([
            sourceSummary.flatMap { stringValue($0["inferredPrimaryDate"]) },
            encounter.flatMap { stringValue($0["date"]) }
        ])
    }

    private static func observationDate(from observation: [String: Any], fallbackDate: String?) -> String? {
        firstNonEmptyString([
            stringValue(observation["date"]),
            fallbackDate
        ])
    }

    private static func firstNonEmptyString(_ values: [String?]) -> String? {
        values.first { value in
            guard let value else {
                return false
            }

            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } ?? nil
    }

    private static func rejected(index: Int, observation: [String: Any], reason: String) -> ObservationValidation {
        ObservationValidation(
            index: index,
            name: stringValue(observation["name"]),
            value: stringValue(observation["value"]),
            unit: stringValue(observation["unit"]),
            date: stringValue(observation["date"]),
            appleHealthCategory: stringValue(observation["appleHealthCategory"]),
            decision: .reject,
            appleHealthKey: nil,
            canonicalValue: nil,
            canonicalUnit: nil,
            reasons: [reason]
        )
    }

    private static func unsupported(index: Int, observation: [String: Any], reason: String) -> ObservationValidation {
        ObservationValidation(
            index: index,
            name: stringValue(observation["name"]),
            value: stringValue(observation["value"]),
            unit: stringValue(observation["unit"]),
            date: stringValue(observation["date"]),
            appleHealthCategory: stringValue(observation["appleHealthCategory"]),
            decision: .unsupported,
            appleHealthKey: nil,
            canonicalValue: nil,
            canonicalUnit: nil,
            reasons: [reason]
        )
    }

    private static func stringValue(_ value: Any?) -> String? {
        switch value {
        case let value as String:
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case let value as NSNumber:
            return value.stringValue
        default:
            return nil
        }
    }

    private static func numericPrefix(from value: String) -> Double? {
        let pattern = #"[-+]?\d+(?:[.,]\d+)?(?:[eE][-+]?\d+)?"#
        guard let range = value.range(of: pattern, options: .regularExpression) else {
            return nil
        }

        return Double(value[range].replacingOccurrences(of: ",", with: "."))
    }

    private static func format(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.maximumFractionDigits = 3
        formatter.minimumFractionDigits = 0
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    private static func preview(_ value: String) -> String {
        let compact = value
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if compact.count <= 1_400 {
            return compact
        }

        return String(compact.prefix(1_400)) + "..."
    }
}

enum JSONRepair {
    static func repairCommonModelJSONIssues(_ value: String) -> String {
        value
            .replacingOccurrences(of: #",\s*([}\]])"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #":\s*NaN([,}\]])"#, with: ": null$1", options: .regularExpression)
            .replacingOccurrences(of: #":\s*Infinity([,}\]])"#, with: ": null$1", options: .regularExpression)
            .replacingOccurrences(of: #":\s*-Infinity([,}\]])"#, with: ": null$1", options: .regularExpression)
    }
}

struct HealthKitMetricCatalog {
    private let mappings: [HealthKitMetricMapping]

    static func load() throws -> HealthKitMetricCatalog {
        guard let url = ResourceBundle.current.url(forResource: "healthkit-metrics", withExtension: "json") else {
            throw ValidationError.missingMappingResource
        }

        let data = try Data(contentsOf: url)
        let mappings: [HealthKitMetricMapping]

        do {
            mappings = try JSONDecoder().decode([HealthKitMetricMapping].self, from: data)
        } catch {
            throw ValidationError.invalidMappingResource("healthkit-metrics.json", error.localizedDescription)
        }

        return HealthKitMetricCatalog(mappings: mappings)
    }

    func mapping(for name: String) -> HealthKitMetricMapping? {
        let normalizedName = Self.normalize(name)
        return mappings.first { mapping in
            mapping.normalizedAliases.contains(normalizedName)
        }
    }

    private static func normalize(_ value: String) -> String {
        value.lowercased()
            .replacingOccurrences(of: #"[^a-z0-9%]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct HealthKitMetricMapping {
    let displayName: String
    let healthKitIdentifier: String
    let aliases: [String]
    let canonicalUnit: String
    let minimum: Double
    let maximum: Double
    let units: [HealthKitUnitConversion]

    var supportedUnits: [String] {
        units.map(\.unit).sorted()
    }

    var normalizedAliases: Set<String> {
        Set(aliases.map(Self.normalize))
    }

    func convert(_ value: Double, from unit: String) -> Double? {
        let normalizedUnits = Self.normalizedInputUnits(unit, for: displayName)
        guard let conversion = units.first(where: { normalizedUnits.contains(Self.normalizeUnit($0.unit)) }) else {
            return nil
        }

        return value * conversion.multiplier + conversion.offset
    }

    private static func normalize(_ value: String) -> String {
        value.lowercased()
            .replacingOccurrences(of: #"[^a-z0-9%]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizeUnit(_ value: String) -> String {
        value.lowercased()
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
}

extension HealthKitMetricMapping: Decodable {}

struct HealthKitUnitConversion: Decodable {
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

enum JSONValue: Encodable {
    case array([JSONValue])
    case bool(Bool)
    case null
    case number(Double)
    case object([String: JSONValue])
    case string(String)

    init(any value: Any) throws {
        switch value {
        case let value as [Any]:
            self = .array(try value.map(JSONValue.init(any:)))
        case let value as [String: Any]:
            self = .object(try value.mapValues(JSONValue.init(any:)))
        case let value as String:
            self = .string(value)
        case let value as Bool:
            self = .bool(value)
        case let value as NSNumber:
            self = .number(value.doubleValue)
        case _ as NSNull:
            self = .null
        default:
            throw ValidationError.unsupportedJSONValue
        }
    }

    func encode(to encoder: Encoder) throws {
        var singleValue = encoder.singleValueContainer()

        switch self {
        case .array(let values):
            try singleValue.encode(values)
        case .bool(let value):
            try singleValue.encode(value)
        case .null:
            try singleValue.encodeNil()
        case .number(let value):
            try singleValue.encode(value)
        case .object(let values):
            try singleValue.encode(values)
        case .string(let value):
            try singleValue.encode(value)
        }
    }
}

enum ValidationError: LocalizedError {
    case expectedObject
    case invalidLLMJSON(String, String)
    case invalidMappingResource(String, String)
    case invalidUTF8
    case missingMappingResource
    case unsupportedJSONValue

    var errorDescription: String? {
        switch self {
        case .expectedObject:
            return "The LLM response was valid JSON but not a JSON object."
        case .invalidLLMJSON(let preview, let detail):
            return "The model did not return valid JSON, so the result could not be validated. Parser detail: \(detail). Model output preview: \(preview)"
        case .invalidMappingResource(let fileName, let detail):
            return "The bundled validation mapping file \(fileName) is not in the expected format. Detail: \(detail)"
        case .invalidUTF8:
            return "The LLM response could not be encoded as UTF-8."
        case .missingMappingResource:
            return "Missing bundled HealthKit mapping resource: healthkit-metrics.json."
        case .unsupportedJSONValue:
            return "The LLM response contained an unsupported JSON value."
        }
    }
}
