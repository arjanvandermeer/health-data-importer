import Foundation

enum JSONRepairPolicy {
    case none
    case commonModelIssues
}

struct ParsedHealthKitResponse: Equatable, Sendable {
    let root: [String: JSONValue]
    var sourceDatesApplied = false

    var extraction: JSONValue { .object(root) }
    func serialized() throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: root.mapValues(\.foundationValue)), as: UTF8.self)
    }
    var observations: [ExtractedObservation] {
        guard case .array(let values) = root["observations"] else { return [] }
        return values.compactMap { $0.foundationValue as? [String: Any] }.map(ExtractedObservation.init(fields:))
    }
    var fallbackDate: String? {
        let source = root["sourceSummary"]?.foundationValue as? [String: Any]
        let encounter = root["encounter"]?.foundationValue as? [String: Any]
        return HealthKitValidationValueParser.firstNonEmptyString([
            HealthKitValidationValueParser.string(source?["inferredPrimaryDate"]),
            HealthKitValidationValueParser.string(encounter?["date"])
        ])
    }
    var patient: ExtractedPatientIdentity {
        let fields = root["patient"]?.foundationValue as? [String: Any]
        return ExtractedPatientIdentity(
            name: HealthKitValidationValueParser.string(fields?["name"]),
            dateOfBirth: HealthKitValidationValueParser.string(fields?["dateOfBirth"])
        )
    }
}

struct HealthKitResponseParser {
    let repairPolicy: JSONRepairPolicy

    init(repairPolicy: JSONRepairPolicy = .commonModelIssues) {
        self.repairPolicy = repairPolicy
    }

    static func parseProviderResponse(_ content: String) throws -> ParsedHealthKitResponse {
        do {
            return try HealthKitResponseParser().parse(content)
        } catch {
            let cleaned = JSONResultFormatter.cleanedJSONCandidate(content)
            if JSONResultFormatter.appearsIncompleteJSON(cleaned) {
                throw LLMClientError.outputIncomplete(Self.preview(cleaned))
            }
            throw error
        }
    }

    func parse(_ rawLLMResponse: String) throws -> ParsedHealthKitResponse {
        let cleaned = JSONResultFormatter.cleanedJSONCandidate(rawLLMResponse)
        let object = try parseJSONObject(cleaned)
        guard let root = object as? [String: Any] else {
            throw ValidationError.expectedObject
        }

        let extraction: [String: JSONValue]
        do {
            extraction = try root.mapValues(JSONValue.init(any:))
        } catch {
            throw ValidationError.unsupportedJSONValue
        }

        return ParsedHealthKitResponse(root: extraction)
    }

    private func parseJSONObject(_ cleaned: String) throws -> Any {
        let data = Data(cleaned.utf8)

        do {
            return try JSONSerialization.jsonObject(with: data)
        } catch {
            guard repairPolicy == .commonModelIssues else {
                throw ValidationError.invalidLLMJSON(Self.preview(cleaned), error.localizedDescription)
            }

            let repaired = CommonModelJSONRepairer.repair(cleaned)
            guard let repairedObject = try? JSONSerialization.jsonObject(with: Data(repaired.utf8)) else {
                throw ValidationError.invalidLLMJSON(Self.preview(cleaned), error.localizedDescription)
            }
            return repairedObject
        }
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

enum CommonModelJSONRepairer {
    static func repair(_ value: String) -> String {
        value
            .replacingOccurrences(of: #",\s*([}\]])"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #":\s*NaN([,}\]])"#, with: ": null$1", options: .regularExpression)
            .replacingOccurrences(of: #":\s*Infinity([,}\]])"#, with: ": null$1", options: .regularExpression)
            .replacingOccurrences(of: #":\s*-Infinity([,}\]])"#, with: ": null$1", options: .regularExpression)
    }
}

enum JSONRepair {
    static func repairCommonModelJSONIssues(_ value: String) -> String {
        CommonModelJSONRepairer.repair(value)
    }
}
