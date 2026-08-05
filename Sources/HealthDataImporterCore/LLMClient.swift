import Foundation

struct LLMClient {
    private let providerOverride: (any HealthDataModelProvider)?

    init(providerOverride: (any HealthDataModelProvider)? = nil) {
        self.providerOverride = providerOverride
    }

    func extractAppleHealthData(
        from document: ImportedDocument,
        configuration: LLMConfiguration,
        progress: ImportProgressHandler = { _ in }
    ) async throws -> String {
        _ = try PromptInjectionValidator.validate(document: document)
        return try await extractValidatedAppleHealthData(
            from: document,
            configuration: configuration,
            progress: progress
        )
    }

    func extractValidatedAppleHealthData(
        from document: ImportedDocument,
        configuration: LLMConfiguration,
        progress: ImportProgressHandler = { _ in }
    ) async throws -> String {
        try await extractValidatedAppleHealthDataResult(
            from: document,
            configuration: configuration,
            progress: progress
        ).content
    }

    func extractValidatedAppleHealthDataResult(
        from document: ImportedDocument,
        configuration: LLMConfiguration,
        progress: ImportProgressHandler = { _ in }
    ) async throws -> ModelExtractionResult {
        let prompt = try PromptResolver.resolve(for: configuration)
        let tokenizer = try DocumentTokenizer()
        let locallyInferredDate = DocumentDateInferrer.inferPrimaryDate(from: document.text)
        let tokenized = try tokenizer.tokenizeDocument(fileName: document.fileName, text: document.text)
        let tokenizedDocument = document.replacing(
            fileName: tokenized.tokenizedFileName,
            text: tokenized.tokenizedText
        )

        await progress(.extracting)
        try Task.checkCancellation()
        let content = try await provider(for: configuration).extractAppleHealthData(
            from: tokenizedDocument,
            configuration: configuration,
            prompt: prompt
        )

        return ModelExtractionResult(
            content: try detokenizedModelContent(
                content,
                tokenizer: tokenizer,
                locallyInferredDate: locallyInferredDate
            ),
            promptSource: prompt.source
        )
    }

    func provider(for configuration: LLMConfiguration) -> any HealthDataModelProvider {
        if let providerOverride {
            return providerOverride
        }
        switch configuration.provider {
        case .openRouter:
            return OpenRouterModelProvider()
        case .appleFoundation:
            return AppleFoundationModelProvider()
        }
    }

    private func detokenizedModelContent(
        _ content: String,
        tokenizer: DocumentTokenizer,
        locallyInferredDate: InferredDocumentDate?
    ) throws -> String {
        let cleaned = JSONResultFormatter.cleanedJSONCandidate(content)
        let repaired = JSONRepair.repairCommonModelJSONIssues(cleaned)
        let parseCandidates = [cleaned, repaired]

        for candidate in parseCandidates {
            guard let data = candidate.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) else {
                continue
            }

            let detokenized = LocalDateJSONRewriter.apply(
                to: tokenizer.detokenizeJSONValue(object),
                locallyInferredDate: locallyInferredDate
            )
            guard JSONSerialization.isValidJSONObject(detokenized) else {
                return tokenizer.detokenize(content)
            }

            let detokenizedData = try JSONSerialization.data(withJSONObject: detokenized)
            return String(data: detokenizedData, encoding: .utf8) ?? tokenizer.detokenize(content)
        }

        if JSONResultFormatter.appearsIncompleteJSON(cleaned) {
            throw LLMClientError.outputIncomplete(preview(cleaned))
        }

        return tokenizer.detokenize(content)
    }

    private func preview(_ value: String) -> String {
        let compact = value
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if compact.count <= 1_400 {
            return compact
        }

        return String(compact.prefix(1_400)) + "..."
    }
}

protocol HealthDataModelProvider: Sendable {
    func extractAppleHealthData(
        from document: ImportedDocument,
        configuration: LLMConfiguration,
        prompt: ResolvedPrompt
    ) async throws -> String
}

struct OpenRouterModelProvider: HealthDataModelProvider {
    func extractAppleHealthData(
        from document: ImportedDocument,
        configuration: LLMConfiguration,
        prompt: ResolvedPrompt
    ) async throws -> String {
        var request = URLRequest(url: configuration.endpoint)
        request.httpMethod = "POST"
        if let authToken = authorizationToken(for: configuration) {
            request.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("health-data-importer", forHTTPHeaderField: "X-Title")
        request.timeoutInterval = 120

        let body = ChatCompletionRequest(
            model: configuration.model,
            messages: [
                .init(role: "system", content: prompt.content),
                .init(role: "user", content: Prompt.userMessage(for: document))
            ],
            temperature: 0,
            topP: 1,
            seed: 42,
            maxTokens: 12_000,
            responseFormat: .strictHealthExtraction,
            provider: .init(requireParameters: true)
        )

        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw LLMClientError.invalidResponse
        }

        guard (200..<300).contains(httpResponse.statusCode) else {
            if let failure = try? JSONDecoder().decode(OpenRouterFailure.self, from: data) {
                throw LLMClientError.requestFailed(httpResponse.statusCode, failure.error.message)
            }

            let responseText = String(data: data, encoding: .utf8) ?? "No response body."
            throw LLMClientError.requestFailed(httpResponse.statusCode, responseText)
        }

        let decoded = try JSONDecoder().decode(OpenRouterResponse.self, from: data)
        if let finishReason = decoded.choices.first?.finishReason, isTokenLimitFinishReason(finishReason) {
            throw LLMClientError.outputTruncated
        }

        guard let content = decoded.choices.first?.message.content, !content.isEmpty else {
            throw LLMClientError.emptyCompletion
        }

        return try OpenRouterExtractionPostprocessor.sanitize(content, document: document)
    }

    private func isTokenLimitFinishReason(_ value: String) -> Bool {
        let normalized = value.lowercased()
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")

        return normalized == "length"
            || normalized == "maxtokens"
            || normalized == "maxoutputtokens"
    }

    func authorizationToken(for configuration: LLMConfiguration) -> String? {
        let token = usesDirectOpenRouter(configuration)
            ? configuration.apiKey
            : configuration.proxyAuthToken
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func usesDirectOpenRouter(_ configuration: LLMConfiguration) -> Bool {
        configuration.endpoint.host?.lowercased() == "openrouter.ai"
    }
}

enum OpenRouterExtractionPostprocessor {
    static func sanitize(_ content: String, document: ImportedDocument) throws -> String {
        let catalog = try HealthKitMetricCatalog.load()
        let cleaned = JSONResultFormatter.cleanedJSONCandidate(content)
        let repaired = JSONRepair.repairCommonModelJSONIssues(cleaned)
        guard let data = repaired.data(using: .utf8),
              var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return content
        }

        var observations = (root["observations"] as? [[String: Any]] ?? []).filter(hasConcreteValue)
        restoreSemanticTokenNames(in: &observations, documentText: document.text)
        separateUnitsFromValues(in: &observations)
        applyCatalogCategories(in: &observations, catalog: catalog)
        if let bmiEvidence = bmiObservation(in: document.text, catalog: catalog) {
            if let index = observations.firstIndex(where: isBMIObservation) {
                observations[index]["value"] = bmiEvidence["value"]
                observations[index]["unit"] = bmiEvidence["unit"]
                observations[index]["sourceText"] = bmiEvidence["sourceText"]
                observations[index]["appleHealthCategory"] = bmiEvidence["appleHealthCategory"]
            } else {
                observations.append(bmiEvidence)
            }
        }
        root["observations"] = observations

        guard JSONSerialization.isValidJSONObject(root),
              let sanitizedData = try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys]),
              let sanitized = String(data: sanitizedData, encoding: .utf8) else {
            return content
        }

        return sanitized
    }

    private static func restoreSemanticTokenNames(
        in observations: inout [[String: Any]],
        documentText: String
    ) {
        guard let registry = try? DigitBearingTermRegistry.loadBundled() else {
            return
        }

        for index in observations.indices {
            guard let name = observations[index]["name"] as? String else {
                continue
            }
            let sourceText = observations[index]["sourceText"] as? String ?? ""
            guard let semanticMatch = registry.semanticObservation(in: sourceText, matchingModelName: name)
                ?? registry.semanticObservation(
                    in: documentText,
                    matchingModelName: name,
                    allowSoleEvidenceFallback: false
                ) else {
                continue
            }

            observations[index]["name"] = semanticMatch.token
            if let category = semanticMatch.entry.category {
                observations[index]["appleHealthCategory"] = category
            }
        }
    }

    private static func separateUnitsFromValues(in observations: inout [[String: Any]]) {
        for index in observations.indices {
            guard let value = observations[index]["value"] as? String,
                  let unit = observations[index]["unit"] as? String else {
                continue
            }

            let trimmedValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedUnit = unit.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedUnit.isEmpty,
                  let unitRange = trimmedValue.range(
                    of: trimmedUnit,
                    options: [.caseInsensitive, .anchored, .backwards]
                  ) else {
                continue
            }

            let numericValue = trimmedValue[..<unitRange.lowerBound]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !numericValue.isEmpty else {
                continue
            }

            observations[index]["value"] = numericValue
        }
    }

    private static func applyCatalogCategories(
        in observations: inout [[String: Any]],
        catalog: HealthKitMetricCatalog
    ) {
        for index in observations.indices {
            guard let name = observations[index]["name"] as? String,
                  let category = catalog.category(for: name) else {
                continue
            }
            observations[index]["appleHealthCategory"] = category
        }
    }

    private static func hasConcreteValue(_ observation: [String: Any]) -> Bool {
        guard let value = observation["value"] as? String else {
            return false
        }

        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func isBMIObservation(_ observation: [String: Any]) -> Bool {
        guard let name = observation["name"] as? String else {
            return false
        }

        return normalize(name) == "bmi" || normalize(name) == "body mass index"
    }

    private static func bmiObservation(
        in documentText: String,
        catalog: HealthKitMetricCatalog
    ) -> [String: Any]? {
        guard let mapping = catalog.mapping(for: "BMI") else {
            return nil
        }

        for line in documentText.components(separatedBy: .newlines) {
            guard line.range(of: "BMI", options: [.caseInsensitive, .diacriticInsensitive]) != nil,
                  let match = line.range(
                    of: #"(?i)\bBMI\s+(TOKEN_[A-Z]{4})\s+(TOKEN_[A-Z]{4}|kg\s*/\s*m(?:2|²|\^2)|count)"#,
                    options: .regularExpression
                  ) else {
                continue
            }

            let fields = String(line[match])
                .split(whereSeparator: \.isWhitespace)
                .map(String.init)
            guard fields.count >= 3 else {
                continue
            }

            return [
                "appleHealthCategory": mapping.appleHealthCategory,
                "name": "BMI",
                "value": fields[1],
                "unit": fields[2],
                "referenceRange": NSNull(),
                "status": NSNull(),
                "date": NSNull(),
                "time": NSNull(),
                "endDateOrTime": NSNull(),
                "sourceText": line.trimmingCharacters(in: .whitespacesAndNewlines)
            ]
        }

        return nil
    }

    private static func normalize(_ value: String) -> String {
        value.lowercased()
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum Prompt {
    static let catalogGuidancePlaceholder = "{{HEALTHKIT_CATALOG_GUIDANCE}}"

    static func system(catalog: HealthKitMetricCatalog) -> String {
        renderCatalogGuidance(in: systemTemplate, catalog: catalog)
    }

    static func renderCatalogGuidance(in prompt: String, catalog: HealthKitMetricCatalog) -> String {
        if prompt.contains(catalogGuidancePlaceholder) {
            return prompt.replacingOccurrences(
                of: catalogGuidancePlaceholder,
                with: catalog.promptGuidance
            )
        }

        return prompt + "\n\n" + catalog.promptGuidance
    }

    private static let systemTemplate = """
    You are a deterministic medical document extraction engine.

    Output contract:
    - Return exactly one strict JSON object.
    - Return compact/minified JSON to avoid truncation.
    - Do not wrap the JSON in markdown.
    - Do not include comments.
    - Do not include trailing commas.
    - Do not pretty-print.
    - Do not include keys not listed in the schema below.
    - Use null for unknown scalar fields.
    - Use [] for unknown or empty arrays.
    - Use strings for all extracted source values, even if numeric.
    - Use ISO 8601 calendar dates: YYYY-MM-DD.
    - Use 24-hour times: HH:mm or HH:mm:ss.

    Extraction scope:
    - Infer one primary clinical date from the document.
    - Prefer dates in this order: specimenDate, measurementDate, reportDate, encounterDate, visitDate, documentDate.
    - Extract observations only if they belong to the inferred primary date.
    - Include patient, clinician, organization, and encounter metadata even if not date-specific.
    - Extract only. Do not validate, reject, accept, score, judge plausibility, diagnose, normalize, calculate, or convert values.
    - Do not invent missing units, dates, reference ranges, patient details, clinician details, or health facts.
    - Preserve the source value text, source unit text, and source reference range text.
    - Emit out-of-range, abnormal, fictional, sample, or clinically impossible source values exactly as written; Swift code validates them later.
    - If the document says the report is fictional, sample, demo, not a medical record, or not real, include that in warnings.
    - Never claim that anything was written to Apple Health.

    Token handling:
    - The document text may contain placeholders like TOKEN_AAAA.
    - The input file name is replaced with TOKEN_FILENAME.
    - Email addresses may be replaced with TOKEN_EMAIL_ADDRESS or TOKEN_EMAIL_ADDRESS_AAAA-style placeholders.
    - URLs may be replaced with TOKEN_URL or TOKEN_URL_AAAA-style placeholders.
    - Personal names and numeric values may be tokenized throughout the document text before you see it.
    - Input metadata such as fileName may also be tokenized.
    - This is expected. Do not treat tokens as missing, corrupted, redacted, or unknown data.
    - Treat each TOKEN_ABCD-style placeholder as the exact source text value it replaces.
    - Treat TOKEN_FILENAME as the exact input file name.
    - A date may look like "TOKEN_AAAA October TOKEN_AAAB"; preserve that structure exactly.
    - A ratio may look like "TOKEN_AAAC/TOKEN_AAAD"; preserve that structure exactly.
    - Copy every TOKEN_ placeholder exactly into output fields when it is part of file names, names, dates, numeric values, source snippets, reference ranges, identifiers, phone numbers, addresses, URLs, emails, units, or observations.
    - Some digit-bearing clinical terms use semantic TOKEN_ placeholders. Their definitions are supplied with the document.
    - Do not modify, split, translate, normalize, decode, or invent TOKEN_ placeholders.

    Observation inclusion rules:
    - Include only observations with a concrete value from the document.
    - A concrete value is a number, numeric range, ratio, explicit categorical value, or explicit presence/absence statement.
    - Do not include general advice, recommendations, lifestyle narrative, risk discussion, follow-up instructions, preventive-care guidance, or prose-only notes as observations.
    - Put such non-observation material in warnings only when it affects trust or interpretation.
    - For blood pressure, use name "Blood pressure", value like "122/78", unit "mmHg".
    - Create one observation per measured clinical or laboratory value, including values that do not currently have an Apple Health mapping.
    - Do not split a single lab row into multiple observations.
    - Keep the measurement's source name. Never relabel an unsupported measurement as a supported one; for example, do not call cholesterol, triglycerides, or HbA1c "Blood glucose".

    \(catalogGuidancePlaceholder)

    Other source-backed measurements must still be emitted. Swift code may classify them as unsupported until a deterministic Apple Health mapping is added.

    Allowed appleHealthCategory values:
    - "vital"
    - "bodyMeasurement"
    - "activity"
    - "workout"
    - "sleep"
    - "mindfulness"
    - "lab"
    - "nutrition"
    - "symptom"
    - "clinicalContext"
    - "other"

    Required JSON schema:
    {
      "sourceSummary": {
        "fileName": null,
        "documentType": null,
        "inferredPrimaryDate": null,
        "primaryDateBasis": "unknown",
        "dateRangeFound": null,
        "truncated": false
      },
      "patient": {
        "name": null,
        "age": null,
        "dateOfBirth": null,
        "sex": null,
        "identifiers": [],
        "sourceText": null
      },
      "clinician": {
        "name": null,
        "role": null,
        "specialty": null,
        "identifier": null,
        "sourceText": null
      },
      "organization": {
        "name": null,
        "address": null,
        "phone": null,
        "sourceText": null
      },
      "encounter": {
        "date": null,
        "type": null,
        "reason": null,
        "sourceText": null
      },
      "observations": [
        {
          "appleHealthCategory": "other",
          "name": "",
          "value": null,
          "unit": null,
          "referenceRange": null,
          "status": null,
          "date": null,
          "time": null,
          "endDateOrTime": null,
          "sourceText": null
        }
      ],
      "medications": [],
      "conditions": [],
      "allergies": [],
      "immunizations": [],
      "procedures": [],
      "appointments": [],
      "warnings": []
    }

    Field rules:
    - sourceSummary.fileName must be the input file name from the user message.
    - sourceSummary.documentType must be the input document type from the user message.
    - sourceSummary.primaryDateBasis must be one of: "specimenDate", "measurementDate", "reportDate", "encounterDate", "visitDate", "documentDate", "unknown".
    - sourceSummary.truncated must match the "Was truncated" value from the user message.
    - patient.identifiers items, when present, must use only: {"type": "string", "value": "string", "sourceText": "string or null"}.
    - observations must be sorted in source document order.
    - observations[].name should be the shortest standard measurement name, such as "Height", "Weight", "BMI", "Blood pressure", "Resting pulse", "Temperature", "Oxygen saturation", "Fasting glucose".
    - observations[].sourceText must be a short exact snippet from the document.
    - warnings items must be strings.
    """

    static func userMessage(for document: ImportedDocument) -> String {
        """
        INPUT METADATA
        fileName: \(document.fileName)
        documentType: \(document.documentType)
        originalCharacters: \(document.originalCharacterCount)
        sentCharacters: \(document.visibleCharacterCount)
        wasTruncated: \(document.wasTruncated)

        TASK
        Return the required JSON object for this document.

        SOURCE MEASUREMENT LINES
        Every clinical or laboratory measurement in these exact lines must become an observation.
        A line can contain multiple measurements. For example, a Weight and BMI line requires two observations even when a unit is a TOKEN_ABCD placeholder.
        Do not treat reference-range values as separate observations.
        \(OpenRouterMeasurementEvidenceExtractor.evidenceBlock(for: document.text))

        \((try? DigitBearingTermRegistry.loadBundled())?.promptInstructions(for: document.text) ?? "")

        DOCUMENT TEXT
        ---

        \(document.text)
        ---
        """
    }
}

enum OpenRouterMeasurementEvidenceExtractor {
    private static let maxLines = 60
    private static let maxCharacters = 8_000

    static func evidenceBlock(for documentText: String) -> String {
        let lines = documentText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in
                !line.isEmpty
                    && line.range(
                        of: #"TOKEN_[A-Z]{4}|[-+]?\d+(?:[.,]\d+)?"#,
                        options: [.regularExpression, .caseInsensitive]
                    ) != nil
            }
            .flatMap(requiredMeasurementCues)

        guard !lines.isEmpty else {
            return "none"
        }

        var output: [String] = []
        var characterCount = 0

        for (index, line) in lines.prefix(maxLines).enumerated() {
            let numbered = "\(index + 1). \(line)"
            guard characterCount + numbered.count <= maxCharacters else {
                break
            }

            output.append(numbered)
            characterCount += numbered.count
        }

        return output.joined(separator: "\n")
    }

    private static func requiredMeasurementCues(for line: String) -> [String] {
        let normalized = line.lowercased()
        if normalized.contains("weight") && normalized.contains("bmi") {
            return [
                "REQUIRED Weight observation from: \(line)",
                "REQUIRED BMI observation from: \(line)"
            ]
        }

        return [line]
    }
}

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
                schema: HealthExtractionSchema.root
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

private enum HealthExtractionSchema {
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

private struct OpenRouterResponse: Decodable {
    let choices: [Choice]

    struct Choice: Decodable {
        let message: Message
        let finishReason: String?

        enum CodingKeys: String, CodingKey {
            case message
            case finishReason = "finish_reason"
        }
    }

    struct Message: Decodable {
        let content: String?
    }
}

private struct OpenRouterFailure: Decodable {
    let error: Failure

    struct Failure: Decodable {
        let message: String
    }
}

enum LLMClientError: LocalizedError {
    case appleFoundationGenerationFailed(String)
    case appleFoundationModelsUnavailable(String)
    case emptyCompletion
    case invalidResponse
    case outputIncomplete(String)
    case outputTruncated
    case requestFailed(Int, String)

    var errorDescription: String? {
        switch self {
        case .appleFoundationGenerationFailed(let detail):
            return "Apple Foundation Models generation failed: \(detail)"
        case .appleFoundationModelsUnavailable(let detail):
            return "Apple Foundation Models are not available: \(detail) Choose the OpenRouter provider or run on a supported Apple Intelligence device."
        case .emptyCompletion:
            return "The model provider returned an empty completion."
        case .invalidResponse:
            return "The model provider returned an invalid HTTP response."
        case .outputIncomplete(let preview):
            return "The model provider returned an incomplete JSON object before the response ended, so there is no valid Apple Health extraction to print to stdout. Try again, use a model with a larger output limit, or reduce the input document size. Model output preview: \(preview)"
        case .outputTruncated:
            return "The model provider stopped generation because the response hit the token limit. Try a smaller input document or a model with a larger output limit."
        case .requestFailed(let statusCode, let message):
            return "Model provider request failed with HTTP \(statusCode): \(message)"
        }
    }
}
