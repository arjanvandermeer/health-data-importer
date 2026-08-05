import Foundation

enum JSONRepairPolicy {
    case none
    case commonModelIssues
}

struct ParsedHealthKitResponse {
    let extraction: JSONValue
    let observations: [[String: Any]]
    let fallbackDate: String?
}

struct HealthKitResponseParser {
    let repairPolicy: JSONRepairPolicy

    init(repairPolicy: JSONRepairPolicy = .commonModelIssues) {
        self.repairPolicy = repairPolicy
    }

    func parse(_ rawLLMResponse: String) throws -> ParsedHealthKitResponse {
        let cleaned = JSONResultFormatter.cleanedJSONCandidate(rawLLMResponse)
        let object = try parseJSONObject(cleaned)
        guard let root = object as? [String: Any] else {
            throw ValidationError.expectedObject
        }

        let extraction: JSONValue
        do {
            extraction = try JSONValue(any: object)
        } catch {
            throw ValidationError.unsupportedJSONValue
        }

        return ParsedHealthKitResponse(
            extraction: extraction,
            observations: root["observations"] as? [[String: Any]] ?? [],
            fallbackDate: fallbackDate(from: root)
        )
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

    private func fallbackDate(from root: [String: Any]) -> String? {
        let sourceSummary = root["sourceSummary"] as? [String: Any]
        let encounter = root["encounter"] as? [String: Any]

        return HealthKitValidationValueParser.firstNonEmptyString([
            sourceSummary.flatMap { HealthKitValidationValueParser.string($0["inferredPrimaryDate"]) },
            encounter.flatMap { HealthKitValidationValueParser.string($0["date"]) }
        ])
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
