import CoreFoundation
import Foundation

struct ValidationOutput: Encodable {
    let extraction: JSONValue
    let identityValidation: IdentityValidationReport
    let validation: HealthKitValidationReport
    var documentCompleteness: DocumentCompleteness? = nil
    var partialInputAccepted: Bool? = nil
    var importProvenance: ImportProvenance? = nil
}

/// Application-generated metadata, never copied from the model's response.
public struct ImportProvenance: Codable, Hashable, Sendable {
    public let version: Int
    public let provider: String
    public let model: String?
    public let onDevice: Bool
    public let tokenized: Bool

    public init(configuration: LLMConfiguration) {
        version = 1
        provider = configuration.provider.rawValue
        onDevice = configuration.provider == .appleFoundation
        model = onDevice ? nil : configuration.model
        tokenized = configuration.tokenizeModelData
    }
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
    var sourceEvidence: ObservationSourceEvidence? = nil
    var time: String? = nil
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

enum JSONValue: Encodable, Equatable, Sendable {
    case array([JSONValue])
    case bool(Bool)
    case null
    case number(Double)
    case object([String: JSONValue])
    case string(String)

    var foundationValue: Any {
        switch self {
        case .array(let values): values.map(\.foundationValue)
        case .object(let values): values.mapValues(\.foundationValue)
        case .bool(let value): value
        case .number(let value): value
        case .string(let value): value
        case .null: NSNull()
        }
    }

    init(any value: Any) throws {
        switch value {
        case let value as [Any]:
            self = .array(try value.map(JSONValue.init(any:)))
        case let value as [String: Any]:
            self = .object(try value.mapValues(JSONValue.init(any:)))
        case let value as String:
            self = .string(value)
        case let value as NSNumber:
            if CFGetTypeID(value) == CFBooleanGetTypeID() {
                self = .bool(value.boolValue)
            } else {
                self = .number(value.doubleValue)
            }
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
