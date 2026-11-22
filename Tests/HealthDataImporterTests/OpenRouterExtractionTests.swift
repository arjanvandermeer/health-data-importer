import Foundation
import Testing
@testable import HealthDataImporterCore

@Test(arguments: [true, false])
func leadingCalendarDatesDoNotBecomeMeasurementCandidates(_ tokenize: Bool) throws {
    let tokenizer = try DocumentTokenizer()
    let source = OwnModelConnectionTester.source
    let input = tokenize ? try tokenizer.tokenize(source) : source
    let candidates = try ObservationCandidateExtractor.extract(from: input)
    #expect(candidates.map(\.rawLabel) == ["Height", "Weight"])
    #expect(candidates.map { tokenizer.detokenize($0.value) } == ["178", "72"])
    #expect(candidates.map(\.unit) == ["cm", "kg"])
    #expect(candidates.map(\.sourceText) == input.components(separatedBy: "\n"))
    for date in ["2026-07-01", "July 1, 2026", "01/07/2026"] {
        let text = date + " Height: 178 cm"
        let masked = tokenize ? try tokenizer.tokenize(text) : text
        let rows = try ObservationCandidateExtractor.extract(from: masked)
        #expect(rows.count == 1)
        #expect(rows.first?.rawLabel == "Height")
        #expect(rows.first?.sourceText == masked)
    }
    #expect(DocumentDateInferrer.leadingDateLength(in: "Height 178 cm") == nil)
    #expect(DocumentDateInferrer.leadingDateLength(in: "TOKEN_HEMOGLOBIN_A_ONE_C TOKEN_AAAA percent") == nil)
}

@Test(arguments: [HostedImportModel.scaleDownExtract, .cloudflareClairic])
func extractionConnectionTestUsesUnchangedDatedSourceAndRealValidation(_ model: HostedImportModel) async throws {
    let provider = OpenRouterModelProvider(transport: ExtractionTransport(data: try extractionResponse(model, answers: [:]), status: 200))
    let configuration = LLMConfiguration(apiKey: "synthetic-key", model: model.modelID!, apiKeySource: "test", hostedAuthentication: .directAPIKey)
    try await OwnModelConnectionTester(provider: provider).test(configuration: configuration)
}

@Test(arguments: [
    ["scaledown/extract", "scaledown/extract-20260928"],
    ["cloudflare/clairic", "cloudflare/clairic-20261029"]
])
func openRouterExtractionAcceptsOnlyVerifiedCanonicalResponseModels(_ identifiers: [String]) throws {
    let model = try #require(HostedImportModel.find(modelID: identifiers[0]))
    let source = "Patient name TOKEN_AAAA"
    let payload = try extractionResponse(model, answers: ["patient_name": textAnswer("TOKEN_AAAA", in: source)], extra: ["model": identifiers[1]])
    let response = try OpenRouterExtractionAdapter.adapt(payload, document: extractionDocument(source), model: identifiers[0])
    #expect(try HealthKitResponseParser.parseProviderResponse(response).patient.name == "TOKEN_AAAA")
    for wrong in [identifiers[0] + "-20990101", "other/model", identifiers[0] == "scaledown/extract" ? "cloudflare/clairic-20261029" : "scaledown/extract-20260928"] {
        #expect(throws: LLMClientError.self) {
            try OpenRouterExtractionAdapter.adapt(extractionResponse(model, answers: [:], extra: ["model": wrong]), document: extractionDocument(source), model: identifiers[0])
        }
    }
}

@Test func openRouterExtractionDoesNotAskModelsToAssignDatesToPatientIdentity() throws {
    #expect(OpenRouterExtractionRequest.fields["patient_date_of_birth"] == nil)
    let source = "Measurement date TOKEN_AAAA\nHeight TOKEN_AAAB cm"
    let answers = ["patient_date_of_birth": textAnswer("TOKEN_AAAA", in: source)]
    #expect(throws: LLMClientError.self) {
        try OpenRouterExtractionAdapter.adapt(extractionResponse(.cloudflareClairic, answers: answers), document: extractionDocument(source), model: "cloudflare/clairic")
    }
    let content = try OpenRouterExtractionAdapter.adapt(extractionResponse(.cloudflareClairic, answers: [:]), document: extractionDocument(source), model: "cloudflare/clairic")
    let normalized = try ModelResponseNormalizer().normalizeResponse(
        HealthKitResponseParser.parseProviderResponse(content), document: extractionDocument(source),
        tokenizer: PassthroughExtractionTokenizer(), locallyInferredDate: nil
    )
    #expect(normalized.patient.dateOfBirth == nil)
}

@Test(arguments: [HostedImportModel.scaleDownExtract, .cloudflareClairic])
func openRouterExtractionCatalogAndRequests(_ model: HostedImportModel) throws {
    #expect(HostedImportModel(rawValue: model.rawValue) == model)
    #expect(HostedImportModel.find(modelID: try #require(model.modelID)) == model)
    #expect(model.version == nil)
    #expect(model.stability == "alpha")
    #expect(!model.displayName.isEmpty)
    for endpoint in ["https://openrouter.ai/api/v1/chat/completions", "https://proxy.example/v1/chat/completions", "https://proxy.example/api/alpha/extractions"] {
        let configuration = extractionConfiguration(model, endpoint: endpoint)
        let document = extractionDocument("Patient name TOKEN_AAAA\nNovel marker TOKEN_AAAB TOKEN_AAAC")
        let request = try OpenRouterRequestBuilder().makeRequest(for: document, configuration: configuration, prompt: extractionPrompt)
        #expect(request.url?.path == "/api/alpha/extractions")
        #expect(request.url?.host == URL(string: endpoint)?.host)
        #expect(request.httpMethod == "POST")
        #expect(request.timeoutInterval == 120)
        #expect(request.value(forHTTPHeaderField: "Authorization") == (endpoint.contains("openrouter.ai") ? "Bearer synthetic-key" : "Bearer proxy-token"))
        let data = try #require(request.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(body.keys) == Set(["model", "state", "fields", "provider"]))
        #expect(body["model"] as? String == model.modelID)
        #expect(body["state"] as? String == document.text)
        let fields = try #require(body["fields"] as? [String: [String: Any]])
        #expect(fields["patient_date_of_birth"] == nil)
        #expect(fields["category_lab"]?["items"] as? String == "text")
        #expect(fields.values.allSatisfy { ["text", "list"].contains($0["type"] as? String ?? "") })
        let provider = try #require(body["provider"] as? [String: Any])
        #expect(provider["require_parameters"] as? Bool == true)
        if model == .cloudflareClairic {
            let options = try #require(provider["options"] as? [String: [String: Bool]])
            #expect(options == ["cloudflare": ["return_state_text": true]])
        } else { #expect(provider["options"] == nil) }
    }
}

@Test(arguments: [
    "http://proxy.example/v1/chat/completions", "https://proxy.example/arbitrary",
    "https://proxy.example/v1/chat/completions?secret=x", "https://proxy.example/v1/chat/completions#fragment",
    "https://user:password@proxy.example/v1/chat/completions", "https://proxy.example:8443/v1/chat/completions",
    "https://proxy.example/%61pi/alpha/extractions"
])
func openRouterExtractionRejectsUnsafeEndpoint(_ endpoint: String) {
    #expect(throws: HostedModelConfigurationError.self) {
        try OpenRouterRequestBuilder().makeRequest(for: extractionDocument("Height TOKEN_AAAA cm"), configuration: extractionConfiguration(.scaleDownExtract, endpoint: endpoint), prompt: extractionPrompt)
    }
}

@Test func openRouterExtractionRejectsMissingCredentialsAndEmptyState() {
    for (state, token) in [("", "proxy-token"), ("Height TOKEN_AAAA cm", ""), ("Height TOKEN_AAAA cm", "a\nb")] {
        #expect(throws: HostedModelConfigurationError.self) {
            try OpenRouterExtractionRequest.makeRequest(document: extractionDocument(state), configuration: extractionConfiguration(.scaleDownExtract), authorizationToken: token)
        }
    }
}

@Test(arguments: [HostedImportModel.scaleDownExtract, .cloudflareClairic])
func openRouterExtractionProviderAdaptsBothModels(_ model: HostedImportModel) async throws {
    let document = extractionDocument("Patient name TOKEN_AAAA\nNovel marker TOKEN_AAAB TOKEN_AAAC")
    let answers: [String: Any] = [
        "patient_name": textAnswer("TOKEN_AAAA", in: document.text),
        "category_lab": listAnswer(["Novel marker"], in: document.text)
    ]
    let transport = ExtractionTransport(data: try extractionResponse(model, answers: answers), status: 200)
    let provider = OpenRouterModelProvider(transport: transport)
    let configuration = extractionConfiguration(model)
    let prepared = try await provider.prepareRequest(for: document, configuration: configuration, prompt: extractionPrompt)
    #expect(prepared.modelInput == document.text)
    let exchange = try await prepared.send()
    #expect(exchange.modelInput == document.text)
    #expect(exchange.response.patient.name == "TOKEN_AAAA")
    #expect(exchange.response.root["observations"] == nil)
    #expect(exchange.rawResponse.contains("CANDIDATE_AAAA"))
    #expect(exchange.rawResponse.contains("Novel marker"))
    #expect(!exchange.rawResponse.contains("TOKEN_AAAB"))
    let direct = try await provider.extractAppleHealthData(from: document, configuration: configuration, prompt: extractionPrompt)
    #expect(direct == exchange.rawResponse)
    let directExchange = try await provider.extractAppleHealthDataExchange(from: document, configuration: configuration, prompt: extractionPrompt)
    #expect(directExchange.modelInput == document.text)
}

@Test func openRouterExtractionPreservesRepeatedRowsDatesAndIdentityLocally() throws {
    let source = "Patient name Synthetic Person\nDate of birth 1985-01-01\nMeasurement date 2026-07-01\nWeight 78 kg\nMeasurement date 2026-07-02\nWeight 78 kg"
    let document = extractionDocument(source)
    let raw = try OpenRouterExtractionAdapter.adapt(extractionResponse(.cloudflareClairic, answers: [:]), document: document, model: "cloudflare/clairic")
    let result = try ModelResponseNormalizer().normalizeResponse(
        HealthKitResponseParser.parseProviderResponse(raw), document: document,
        tokenizer: PassthroughExtractionTokenizer(), locallyInferredDate: nil
    )
    #expect(result.patient.name == "Synthetic Person")
    #expect(result.patient.dateOfBirth == "1985-01-01")
    #expect(result.observations.map(\.value) == ["78", "78"])
    #expect(result.observations.map(\.unit) == ["kg", "kg"])
    #expect(result.observations.map(\.date) == ["2026-07-01", "2026-07-02"])
    #expect(result.observations.map(\.sourceText) == ["Weight 78 kg", "Weight 78 kg"])
}

@Test(arguments: [HostedImportModel.scaleDownExtract, .cloudflareClairic], [true, false])
func openRouterExtractionPipelinePreservesTokenizationAndTableEvidence(_ model: HostedImportModel, _ tokenize: Bool) async throws {
    let source = "Patient name Synthetic Person\nMeasurement date 2026-07-01\n"
        + StructuredTableText.render(rows: [
            ["Test", "Result", "Unit", "Reference range"],
            ["Weight", "78", "kg", "60-80"], ["Novel marker", "7", "mg/L", "1-9"]
        ]) + "\nMeasurement date 2026-07-02\nWeight 78 kg"
    let transport = ExtractionEchoTransport()
    let pipeline = ExtractionPipeline(providerFactory: ModelProviderFactory(providerOverride: OpenRouterModelProvider(transport: transport)))
    let configuration = LLMConfiguration(apiKey: "synthetic-key", model: model.modelID!, apiKeySource: "test", tokenizeModelData: tokenize)
    let prepared = try await pipeline.prepare(document: extractionDocument(source), configuration: configuration)
    #expect(prepared.modelInput == prepared.document.text)
    #expect(await transport.requests.isEmpty)
    let result = try await prepared.execute(progress: { _ in })
    let requests = await transport.requests
    #expect(requests.count == 1)
    let request = try #require(requests.first)
    let data = try #require(request.httpBody)
    let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let state = try #require(body["state"] as? String)
    #expect(state == prepared.modelInput)
    #expect(state.contains("78") == !tokenize)
    // Existing tokenization masks values, not every name; it is not anonymization.
    #expect(state.contains("Synthetic Person"))
    let response = try HealthKitResponseParser.parseProviderResponse(result.content)
    #expect(response.patient.name == "Synthetic Person")
    #expect(response.observations.map(\.value) == ["78", "7", "78"])
    #expect(response.observations.map(\.unit) == ["kg", "mg/L", "kg"])
    #expect(response.observations.map(\.date) == ["2026-07-01", "2026-07-01", "2026-07-02"])
    #expect(response.observations[1].appleHealthCategory == "lab")
    #expect(result.processingData.modelInput == state)
}

@Test func openRouterExtractionUsesUnicodeCodePointsAndDoesNotGuessMissingMetadata() throws {
    let source = "\u{1F9EA} Cafe\u{301}\nPatient name TOKEN_AAAA\nNovel marker TOKEN_AAAB TOKEN_AAAC"
    let answers: [String: Any] = [
        "patient_name": textAnswer("TOKEN_AAAA", in: source),
        "clinician_name": ["type": "text", "value": NSNull(), "guess": "Fabricated Clinician", "p_null": 0.99],
        "category_lab": listAnswer(["Novel marker"], in: source)
    ]
    let content = try OpenRouterExtractionAdapter.adapt(extractionResponse(.cloudflareClairic, answers: answers, extra: ["state_text": source]), document: extractionDocument(source), model: "cloudflare/clairic")
    let result = try HealthKitResponseParser.parseProviderResponse(content)
    #expect(result.patient.name == "TOKEN_AAAA")
    #expect(!content.contains("Fabricated"))
    #expect(content.contains("CANDIDATE_AAAA"))
}

@Test func openRouterExtractionConflictingCategoriesLeaveLocalCandidateUnclassified() throws {
    let source = "Novel marker TOKEN_AAAA TOKEN_AAAB"
    let answers = ["category_lab": listAnswer(["Novel marker"], in: source), "category_vital": listAnswer(["Novel marker"], in: source)]
    let content = try OpenRouterExtractionAdapter.adapt(extractionResponse(.scaleDownExtract, answers: answers), document: extractionDocument(source), model: "scaledown/extract")
    #expect(try HealthKitResponseParser.parseProviderResponse(content).root["observationClassifications"] == .array([]))
}

@Test func openRouterExtractionRetainsOnlyExactClinicalListEvidence() throws {
    let source = "Medication Synthetic supplement\nCondition Synthetic finding\nClinician Dr Sample"
    let answers: [String: Any] = [
        "medications": listAnswer(["Synthetic supplement"], in: source),
        "conditions": listAnswer(["Synthetic finding"], in: source),
        "clinician_name": textAnswer("Dr Sample", in: source)
    ]
    let content = try OpenRouterExtractionAdapter.adapt(extractionResponse(.scaleDownExtract, answers: answers), document: extractionDocument(source), model: "scaledown/extract")
    let response = try HealthKitResponseParser.parseProviderResponse(content)
    #expect(response.root["medications"] == .array([.string("Synthetic supplement")]))
    #expect(response.root["conditions"] == .array([.string("Synthetic finding")]))
    let clinician = try #require(response.root["clinician"]?.foundationValue as? [String: Any])
    #expect(clinician["name"] as? String == "Dr Sample")
    let untraceable: [String: Any] = ["type": "list", "value": ["Invented supplement"], "spans": [textAnswer("Synthetic supplement", in: source)["span"]!]]
    #expect(throws: LLMClientError.self) {
        try OpenRouterExtractionAdapter.adapt(extractionResponse(.scaleDownExtract, answers: ["medications": untraceable]), document: extractionDocument(source), model: "scaledown/extract")
    }
}

@Test func openRouterExtractionHandlesOptionalConfidenceAndTruncationFieldsPerSpec() throws {
    let source = "Patient name TOKEN_AAAA\nNovel marker TOKEN_AAAB TOKEN_AAAC"
    var patient = textAnswer("TOKEN_AAAA", in: source)
    patient.removeValue(forKey: "confidence")
    var category = listAnswer(["Novel marker"], in: source)
    category.removeValue(forKey: "confidences")
    let payload: [String: Any] = [
        "model": "scaledown/extract", "usage": ["input_tokens": 20, "output_tokens": 0, "cost": 0.00001],
        "answers": ["patient_name": patient, "category_lab": category]
    ]
    let content = try OpenRouterExtractionAdapter.adapt(JSONSerialization.data(withJSONObject: payload), document: extractionDocument(source), model: "scaledown/extract")
    #expect(try HealthKitResponseParser.parseProviderResponse(content).patient.name == "TOKEN_AAAA")
    #expect(content.contains("CANDIDATE_AAAA"))
    // Scores do not establish provenance: even confidence zero needs an exact source span.
    patient["confidence"] = 0.0
    patient["p_null"] = 0.5
    category["confidence"] = 0.1
    category["confidences"] = [0.0]
    let lowConfidence = try OpenRouterExtractionAdapter.adapt(extractionResponse(.cloudflareClairic, answers: ["patient_name": patient, "category_lab": category]), document: extractionDocument(source), model: "cloudflare/clairic")
    #expect(try HealthKitResponseParser.parseProviderResponse(lowConfidence).patient.name == "TOKEN_AAAA")
    #expect(lowConfidence.contains("CANDIDATE_AAAA"))
    for nullAnswer: [String: Any] in [
        ["type": "list", "value": NSNull(), "guess": ["Invented medicine"], "p_null": 0.99],
        ["type": "list", "value": [String](), "confidences": [Double]()]
    ] {
        let empty = try OpenRouterExtractionAdapter.adapt(extractionResponse(.cloudflareClairic, answers: ["medications": nullAnswer]), document: extractionDocument(source), model: "cloudflare/clairic")
        #expect(try HealthKitResponseParser.parseProviderResponse(empty).root["medications"] == .array([]))
    }
    for required in ["model", "answers"] {
        var missing = payload
        missing.removeValue(forKey: required)
        #expect(throws: LLMClientError.self) {
            try OpenRouterExtractionAdapter.adapt(JSONSerialization.data(withJSONObject: missing), document: extractionDocument(source), model: "scaledown/extract")
        }
    }
}

@Test func openRouterExtractionRejectsMalformedAnswersAndOffsets() throws {
    let source = "Patient name TOKEN_AAAA\nNovel marker TOKEN_AAAB TOKEN_AAAC"
    let valid = textAnswer("TOKEN_AAAA", in: source)
    let cases: [[String: Any]] = [
        ["type": "text"], ["type": "number", "value": 12], ["type": "text", "value": 12],
        ["type": "text", "value": "TOKEN_AAAA"],
        valid.merging(["span": [-1, 4]]) { _, new in new },
        valid.merging(["span": [0, 9999]]) { _, new in new },
        valid.merging(["span": [13, 13]]) { _, new in new },
        valid.merging(["span": [13]]) { _, new in new },
        valid.merging(["value": "TOKEN_ZZZZ"]) { _, new in new },
        valid.merging(["confidence": 1.1]) { _, new in new },
        valid.merging(["p_null": 0.9]) { _, new in new },
        valid.merging(["source": "image"]) { _, new in new },
        valid.merging(["confidences": [0.9, 0.8]]) { _, new in new },
        textAnswer("TOKEN_AAA", in: source)
    ]
    for answer in cases {
        #expect(throws: LLMClientError.self) {
            try OpenRouterExtractionAdapter.adapt(extractionResponse(.scaleDownExtract, answers: ["patient_name": answer]), document: extractionDocument(source), model: "scaledown/extract")
        }
    }
    for answer: [String: Any] in [
        ["type": "list", "value": ["Novel marker"], "spans": [NSNull()]],
        ["type": "list", "value": ["Novel marker"]],
        ["type": "text", "value": "Novel marker", "span": [24, 36]],
        ["type": "list", "value": ["Novel marker"], "spans": [[24, 36]], "confidences": [-1]]
    ] {
        #expect(throws: LLMClientError.self) {
            try OpenRouterExtractionAdapter.adapt(extractionResponse(.scaleDownExtract, answers: ["category_lab": answer]), document: extractionDocument(source), model: "scaledown/extract")
        }
    }
}

@Test func openRouterExtractionRejectsTruncationSubstitutionsAndUnknownFields() throws {
    for extra: [String: Any] in [["truncated": true], ["truncated": NSNull()], ["truncated": "false"], ["model": "other/model"], ["state_text": "modified state"], ["answers": ["unknown": ["type": "text", "value": NSNull()]]]] {
        #expect(throws: LLMClientError.self) {
            try OpenRouterExtractionAdapter.adapt(extractionResponse(.scaleDownExtract, answers: [:], extra: extra), document: extractionDocument("Weight TOKEN_AAAA kg"), model: "scaledown/extract")
        }
    }
    #expect(throws: LLMClientError.self) {
        try OpenRouterExtractionAdapter.adapt(Data("{not-json".utf8), document: extractionDocument("Weight TOKEN_AAAA kg"), model: "scaledown/extract")
    }
}

@Test(arguments: [401, 429, 302])
func openRouterExtractionPreservesHTTPFailureHandling(_ status: Int) async throws {
    let provider = OpenRouterModelProvider(transport: ExtractionTransport(data: Data(#"{"error":{"message":"Synthetic rejection"}}"#.utf8), status: status))
    await #expect(throws: LLMClientError.self) {
        try await provider.extractAppleHealthData(from: extractionDocument("Weight TOKEN_AAAA kg"), configuration: extractionConfiguration(.cloudflareClairic), prompt: extractionPrompt)
    }
}

private let extractionPrompt = ResolvedPrompt(content: "Synthetic instructions", source: .builtInDefault)

private func extractionConfiguration(_ model: HostedImportModel, endpoint: String = "https://proxy.example/v1/chat/completions") -> LLMConfiguration {
    LLMConfiguration(apiKey: "synthetic-key", proxyAuthToken: "proxy-token", model: model.modelID!, apiKeySource: "test", endpoint: URL(string: endpoint)!, requiresProxy: !endpoint.contains("openrouter.ai"))
}

private func extractionDocument(_ source: String) -> ImportedDocument {
    ImportedDocument(url: URL(fileURLWithPath: "/tmp/synthetic.txt"), fileName: "TOKEN_FILENAME", documentType: "text", text: source, originalCharacterCount: source.count, visibleCharacterCount: source.count, wasTruncated: false)
}

private func extractionResponse(_ model: HostedImportModel, answers: [String: Any], extra: [String: Any] = [:]) throws -> Data {
    try JSONSerialization.data(withJSONObject: ["model": model.modelID!, "answers": answers, "truncated": false].merging(extra) { _, new in new })
}

private func textAnswer(_ value: String, in source: String) -> [String: Any] {
    let range = source.range(of: value)!
    return ["type": "text", "value": value, "span": [source.unicodeScalars.distance(from: source.unicodeScalars.startIndex, to: range.lowerBound), source.unicodeScalars.distance(from: source.unicodeScalars.startIndex, to: range.upperBound)], "confidence": 0.99]
}

private func listAnswer(_ values: [String], in source: String) -> [String: Any] {
    ["type": "list", "value": values, "spans": values.map { textAnswer($0, in: source)["span"]! }, "confidences": values.map { _ in 0.99 }]
}

private struct ExtractionTransport: OpenRouterTransport {
    let data: Data
    let status: Int
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        #expect(request.url?.path == "/api/alpha/extractions")
        return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

private actor ExtractionEchoTransport: OpenRouterTransport {
    private(set) var requests: [URLRequest] = []
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        requests.append(request)
        let data = try #require(request.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let source = try #require(body["state"] as? String)
        let model = try #require(body["model"] as? String)
        let response = try JSONSerialization.data(withJSONObject: [
            "model": model, "truncated": false,
            "answers": ["category_lab": listAnswer(["Novel marker"], in: source)]
        ])
        return (response, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

private struct PassthroughExtractionTokenizer: DocumentDetokenizing {
    func detokenize(_ text: String) -> String { text }
    func detokenizeJSONValue(_ value: Any) -> Any { value }
}
