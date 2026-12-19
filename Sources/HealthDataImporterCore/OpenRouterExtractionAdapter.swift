import Foundation

enum OpenRouterExtractionAdapter {
    private struct Response: Decodable {
        let model: String
        let answers: [String: Answer]
        let truncated: Bool?
        let stateText: String?

        enum CodingKeys: String, CodingKey {
            case model, answers, truncated
            case stateText = "state_text"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            model = try container.decode(String.self, forKey: .model)
            answers = try container.decode([String: Answer].self, forKey: .answers)
            truncated = container.contains(.truncated) ? try container.decode(Bool.self, forKey: .truncated) : nil
            stateText = try container.decodeIfPresent(String.self, forKey: .stateText)
        }
    }

    private struct Answer: Decodable {
        let type: String
        let values: [String]
        let spans: [[Int]?]
        let confidence: Double?
        let confidences: [Double]?
        let nullProbability: Double?
        let source: String?

        enum CodingKeys: String, CodingKey {
            case type, value, span, spans, confidence, confidences, source
            case nullProbability = "p_null"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            type = try container.decode(String.self, forKey: .type)
            guard ["text", "list"].contains(type), container.contains(.value) else {
                throw LLMClientError.invalidResponse
            }
            confidence = try container.decodeIfPresent(Double.self, forKey: .confidence)
            confidences = try container.decodeIfPresent([Double].self, forKey: .confidences)
            nullProbability = try container.decodeIfPresent(Double.self, forKey: .nullProbability)
            source = try container.decodeIfPresent(String.self, forKey: .source)
            if try container.decodeNil(forKey: .value) {
                values = []
                spans = []
            } else if type == "text" {
                values = [try container.decode(String.self, forKey: .value)]
                spans = [try container.decodeIfPresent([Int].self, forKey: .span)]
            } else {
                values = try container.decode([String].self, forKey: .value)
                spans = try container.decodeIfPresent([[Int]?].self, forKey: .spans) ?? []
            }
        }
    }

    private struct Evidence {
        let text: String
        let line: String
    }

    static func adapt(_ data: Data, document: ImportedDocument, model: String) throws -> String {
        let response: Response
        do { response = try JSONDecoder().decode(Response.self, from: data) }
        catch { throw LLMClientError.invalidResponse }
        guard let selectedModel = HostedImportModel.find(modelID: model), selectedModel.usesExtractionsAPI,
              response.model == model || selectedModel.canonicalExtractionModelID == response.model,
              response.stateText.map({ $0.utf8.elementsEqual(document.text.utf8) }) ?? true,
              Set(response.answers.keys).isSubset(of: Set(OpenRouterExtractionRequest.fields.keys))
        else { throw LLMClientError.invalidResponse }
        guard response.truncated != true else { throw LLMClientError.outputTruncated }

        let candidates = try ObservationCandidateExtractor.extract(from: document.text)
        var root: [String: Any] = [
            "sourceSummary": [
                "fileName": document.fileName, "documentType": document.documentType,
                "inferredPrimaryDate": NSNull(), "primaryDateBasis": "unknown",
                "dateRangeFound": NSNull(), "truncated": document.wasTruncated
            ],
            "patient": ["sourceText": NSNull(), "identifiers": []] as [String: Any],
            "clinician": ["sourceText": NSNull()], "organization": ["sourceText": NSNull()],
            "encounter": ["sourceText": NSNull()]
        ]
        for (name, target) in OpenRouterExtractionRequest.scalarFields {
            var section = root[target.section] as? [String: Any] ?? [:]
            let evidence = try evidence(for: name, in: response.answers, state: document.text).first
            section[target.key] = evidence?.text ?? (NSNull() as Any)
            if let evidence, section["sourceText"] is NSNull { section["sourceText"] = evidence.line }
            root[target.section] = section
        }
        for name in OpenRouterExtractionRequest.listFields {
            root[name] = try evidence(for: name, in: response.answers, state: document.text).map(\.text)
        }

        var categoriesByCandidate: [String: Set<String>] = [:]
        for category in OpenRouterExtractionRequest.categories {
            for evidence in try evidence(for: "category_" + category, in: response.answers, state: document.text) {
                for candidate in candidates where candidate.deterministicCategory == "other"
                    && candidate.rawLabel.utf8.elementsEqual(evidence.text.utf8)
                    && candidate.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).utf8.elementsEqual(evidence.line.utf8) {
                    categoriesByCandidate[candidate.id, default: []].insert(category)
                }
            }
        }
        // Only classifications cross this boundary. Values, units, row order and dates remain local.
        root["observationClassifications"] = candidates.compactMap { candidate -> [String: String]? in
            guard let categories = categoriesByCandidate[candidate.id], categories.count == 1,
                  let category = categories.first else { return nil }
            return ["candidateID": candidate.id, "name": candidate.rawLabel, "appleHealthCategory": category]
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys]), as: UTF8.self)
    }

    private static func evidence(for name: String, in answers: [String: Answer], state: String) throws -> [Evidence] {
        guard let answer = answers[name] else { return [] }
        let expectedType = OpenRouterExtractionRequest.scalarFields[name] == nil ? "list" : "text"
        guard answer.type == expectedType, answer.source == nil,
              [answer.confidence, answer.nullProbability].compactMap({ $0 }).allSatisfy(validProbability),
              answer.confidences.map({ $0.count == answer.values.count && $0.allSatisfy(validProbability) }) ?? true,
              answer.values.isEmpty || (answer.nullProbability ?? 0) <= 0.5,
              answer.values.count == answer.spans.count
        else { throw LLMClientError.invalidResponse }
        let scalarCount = state.unicodeScalars.count
        return try zip(answer.values, answer.spans).map { value, offsets in
            guard let offsets, offsets.count == 2,
                  offsets[0] >= 0, offsets[1] > offsets[0], offsets[1] <= scalarCount else {
                throw LLMClientError.invalidResponse
            }
            let start = state.unicodeScalars.index(state.unicodeScalars.startIndex, offsetBy: offsets[0])
            let end = state.unicodeScalars.index(state.unicodeScalars.startIndex, offsetBy: offsets[1])
            let quote = String(state.unicodeScalars[start..<end])
            guard !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  quote.utf8.elementsEqual(value.utf8),
                  preservesTokens(in: state, range: start..<end) else { throw LLMClientError.invalidResponse }
            let lineStart = state[..<start].lastIndex(where: { $0.isNewline }).map { state.index(after: $0) } ?? state.startIndex
            let lineEnd = state[end...].firstIndex(where: { $0.isNewline }) ?? state.endIndex
            return Evidence(text: quote, line: String(state[lineStart..<lineEnd]).trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private static func validProbability(_ value: Double) -> Bool { value.isFinite && (0...1).contains(value) }

    private static func preservesTokens(in state: String, range: Range<String.Index>) -> Bool {
        let selection = NSRange(range, in: state)
        let regex = try! NSRegularExpression(pattern: #"TOKEN_[A-Z][A-Z0-9_]*"#)
        return regex.matches(in: state, range: NSRange(state.startIndex..., in: state)).allSatisfy { match in
            NSIntersectionRange(selection, match.range).length == 0
                || (selection.location <= match.range.location && NSMaxRange(selection) >= NSMaxRange(match.range))
        }
    }
}
