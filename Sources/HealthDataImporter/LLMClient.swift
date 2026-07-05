import Foundation

struct LLMClient {
    private let endpoint = URL(string: "https://openrouter.ai/api/v1/chat/completions")!

    func extractAppleHealthData(from document: ImportedDocument, configuration: LLMConfiguration) async throws -> String {
        try PromptInjectionValidator.validate(document: document)

        let tokenizer = DocumentTokenizer()
        let locallyInferredDate = DocumentDateInferrer.inferPrimaryDate(from: document.text)
        let tokenizedFileName = try tokenizer.tokenizeFileName(document.fileName)
        let tokenizedText = try tokenizer.tokenizeAdditionalText(document.text)
        let tokenizedDocument = document.replacing(fileName: tokenizedFileName, text: tokenizedText)

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(configuration.apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("health-data-importer", forHTTPHeaderField: "X-Title")
        request.timeoutInterval = 120

        let body = ChatCompletionRequest(
            model: configuration.model,
            messages: [
                .init(role: "system", content: Prompt.system),
                .init(role: "user", content: Prompt.userMessage(for: tokenizedDocument))
            ],
            temperature: 0,
            maxTokens: 12_000,
            responseFormat: .init(type: "json_object")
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

        return try detokenizedModelContent(content, tokenizer: tokenizer, locallyInferredDate: locallyInferredDate)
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

            let detokenized = applyLocalDateFallback(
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

    private func applyLocalDateFallback(to value: Any, locallyInferredDate: InferredDocumentDate?) -> Any {
        guard let locallyInferredDate,
              var root = value as? [String: Any]
        else {
            return value
        }

        var sourceSummary = root["sourceSummary"] as? [String: Any] ?? [:]
        if isEmptyString(sourceSummary["inferredPrimaryDate"]) {
            sourceSummary["inferredPrimaryDate"] = locallyInferredDate.date
        }

        if isEmptyString(sourceSummary["primaryDateBasis"]) || stringValue(sourceSummary["primaryDateBasis"]) == "unknown" {
            sourceSummary["primaryDateBasis"] = locallyInferredDate.basis
        }

        if sourceSummary["dateRangeFound"] == nil || sourceSummary["dateRangeFound"] is NSNull {
            sourceSummary["dateRangeFound"] = false
        }

        root["sourceSummary"] = sourceSummary

        if let observations = root["observations"] as? [[String: Any]] {
            root["observations"] = observations.map { observation in
                var updated = observation
                if isEmptyString(updated["date"]) {
                    updated["date"] = locallyInferredDate.date
                }

                return updated
            }
        }

        return root
    }

    private func stringValue(_ value: Any?) -> String? {
        switch value {
        case let value as String:
            return value.trimmingCharacters(in: .whitespacesAndNewlines)
        default:
            return nil
        }
    }

    private func isEmptyString(_ value: Any?) -> Bool {
        guard let value = stringValue(value) else {
            return true
        }

        return value.isEmpty
    }

    private func isTokenLimitFinishReason(_ value: String) -> Bool {
        let normalized = value.lowercased()
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")

        return normalized == "length"
            || normalized == "maxtokens"
            || normalized == "maxoutputtokens"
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

private enum Prompt {
    static let system = """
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
    - Do not infer, diagnose, normalize, calculate, or convert values.
    - Do not invent missing units, dates, reference ranges, patient details, clinician details, or health facts.
    - Preserve the source value text, source unit text, and source reference range text.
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
    - Copy TOKEN_FILENAME, TOKEN_EMAIL_ADDRESS, TOKEN_URL, and TOKEN_ABCD-style placeholders exactly into output fields when they are part of file names, names, dates, numeric values, source snippets, reference ranges, identifiers, phone numbers, addresses, URLs, emails, or observations.
    - Do not modify, split, translate, normalize, decode, or invent TOKEN_FILENAME, TOKEN_EMAIL_ADDRESS, TOKEN_URL, or TOKEN_ABCD-style placeholders.

    Observation inclusion rules:
    - Include only observations with a concrete value from the document.
    - A concrete value is a number, numeric range, ratio, explicit categorical value, or explicit presence/absence statement.
    - Do not include general advice, recommendations, lifestyle narrative, risk discussion, follow-up instructions, preventive-care guidance, or prose-only notes as observations.
    - Put such non-observation material in warnings only when it affects trust or interpretation.
    - For blood pressure, use name "Blood pressure", value like "122/78", unit "mmHg".
    - For height, weight, BMI, pulse, temperature, oxygen saturation, and supported labs, create one observation per measurement row.
    - Do not split a single lab row into multiple observations.
    - Do not include lab values or narrative observations that are not in the allowed observation names list below.

    Allowed observation names:
    - Height
    - Weight
    - Body Mass
    - BMI
    - Body Fat Percentage
    - Waist Circumference
    - Heart Rate
    - Resting Heart Rate
    - Resting pulse
    - HRV
    - Blood pressure
    - Respiratory Rate
    - Oxygen saturation
    - Temperature
    - Step Count
    - Steps
    - Fasting glucose
    - Blood glucose
    - Dietary Energy
    - Calories
    - Water

    If a document contains other labs such as hemoglobin, WBC, platelets, HbA1c, cholesterol, creatinine, eGFR, or ALT, do not include them in observations yet. Add one warning string: "Some unsupported lab values were present but not emitted as observations."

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

        DOCUMENT TEXT
        ---

        \(document.text)
        ---
        """
    }
}

private struct ChatCompletionRequest: Encodable {
    let model: String
    let messages: [Message]
    let temperature: Double
    let maxTokens: Int
    let responseFormat: ResponseFormat

    enum CodingKeys: String, CodingKey {
        case model
        case messages
        case temperature
        case maxTokens = "max_tokens"
        case responseFormat = "response_format"
    }

    struct Message: Encodable {
        let role: String
        let content: String
    }

    struct ResponseFormat: Encodable {
        let type: String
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
    case emptyCompletion
    case invalidResponse
    case outputIncomplete(String)
    case outputTruncated
    case requestFailed(Int, String)

    var errorDescription: String? {
        switch self {
        case .emptyCompletion:
            return "OpenRouter returned an empty completion."
        case .invalidResponse:
            return "OpenRouter returned an invalid HTTP response."
        case .outputIncomplete(let preview):
            return "OpenRouter returned an incomplete JSON object before the response ended, so there is no valid Apple Health extraction to print to stdout. Try again, use a model with a larger output limit, or reduce the input document size. Model output preview: \(preview)"
        case .outputTruncated:
            return "OpenRouter stopped the model because the response hit the token limit. Try a smaller input document or a model with a larger output limit."
        case .requestFailed(let statusCode, let message):
            return "OpenRouter request failed with HTTP \(statusCode): \(message)"
        }
    }
}
