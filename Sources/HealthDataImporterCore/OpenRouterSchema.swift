struct ChatCompletionRequest: Encodable {
    let model: String
    let messages: [Message]
    let temperature: Double
    let topP: Double
    let seed: Int
    let maxTokens: Int
    let responseFormat: ResponseFormat
    let provider: ProviderPreferences

    enum CodingKeys: String, CodingKey {
        case model
        case messages
        case temperature
        case topP = "top_p"
        case seed
        case maxTokens = "max_tokens"
        case responseFormat = "response_format"
        case provider
    }

    struct Message: Encodable {
        let role: String
        let content: String
    }

    struct ResponseFormat: Encodable {
        let type: String
        let jsonSchema: JSONSchema

        enum CodingKeys: String, CodingKey {
            case type
            case jsonSchema = "json_schema"
        }

        static let strictHealthExtraction = ResponseFormat(
            type: "json_schema",
            jsonSchema: JSONSchema(
                name: "health_document_extraction",
                strict: true,
                schema: OpenRouterHealthExtractionSchema.root
            )
        )
    }

    struct JSONSchema: Encodable {
        let name: String
        let strict: Bool
        let schema: JSONValue
    }

    struct ProviderPreferences: Encodable {
        let requireParameters: Bool

        enum CodingKeys: String, CodingKey {
            case requireParameters = "require_parameters"
        }
    }
}

enum OpenRouterHealthExtractionSchema {
    static let root: JSONValue = object(
        properties: [
            "sourceSummary": object(properties: [
                "fileName": nullableString,
                "documentType": nullableString,
                "inferredPrimaryDate": nullableString,
                "primaryDateBasis": string,
                "dateRangeFound": nullableBoolean,
                "truncated": boolean
            ]),
            "patient": object(properties: [
                "name": nullableString,
                "age": nullableString,
                "dateOfBirth": nullableString,
                "sex": nullableString,
                "identifiers": array(items: object(properties: [
                    "type": string,
                    "value": string,
                    "sourceText": nullableString
                ])),
                "sourceText": nullableString
            ]),
            "clinician": object(properties: [
                "name": nullableString,
                "role": nullableString,
                "specialty": nullableString,
                "identifier": nullableString,
                "sourceText": nullableString
            ]),
            "organization": object(properties: [
                "name": nullableString,
                "address": nullableString,
                "phone": nullableString,
                "sourceText": nullableString
            ]),
            "encounter": object(properties: [
                "date": nullableString,
                "type": nullableString,
                "reason": nullableString,
                "sourceText": nullableString
            ]),
            "observations": array(items: object(properties: [
                "appleHealthCategory": string,
                "name": string,
                "value": nullableString,
                "unit": nullableString,
                "referenceRange": nullableString,
                "status": nullableString,
                "date": nullableString,
                "time": nullableString,
                "endDateOrTime": nullableString,
                "sourceText": nullableString
            ])),
            "medications": openArray,
            "conditions": openArray,
            "allergies": openArray,
            "immunizations": openArray,
            "procedures": openArray,
            "appointments": openArray,
            "warnings": array(items: string)
        ]
    )

    private static let string: JSONValue = .object(["type": .string("string")])
    private static let boolean: JSONValue = .object(["type": .string("boolean")])
    private static let nullableString: JSONValue = .object([
        "type": .array([.string("string"), .string("null")])
    ])
    private static let nullableBoolean: JSONValue = .object([
        "type": .array([.string("boolean"), .string("null")])
    ])
    private static let openArray: JSONValue = array(items: .object([:]))

    private static func object(properties: [String: JSONValue]) -> JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object(properties),
            "required": .array(properties.keys.sorted().map(JSONValue.string)),
            "additionalProperties": .bool(false)
        ])
    }

    private static func array(items: JSONValue) -> JSONValue {
        .object([
            "type": .string("array"),
            "items": items
        ])
    }
}
