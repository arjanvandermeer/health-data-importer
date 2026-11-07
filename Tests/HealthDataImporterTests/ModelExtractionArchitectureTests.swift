import Foundation
import Testing
@testable import HealthDataImporterCore

@Test(arguments: [LLMProvider.openRouter, .appleFoundation], [true, false])
func tokenizationPreferenceControlsEveryProviderBoundary(provider: LLMProvider, enabled: Bool) async throws {
    let pipeline = ExtractionPipeline(providerFactory: ModelProviderFactory(
        providerOverride: StaticModelProvider(content: #"{"observationClassifications":[]}"#)
    ))
    let document = testModelDocument(fileName: "Alex Sample 2026.pdf", text: "Report date 2026-07-05\nHeight 178 cm")
    let configuration = LLMConfiguration(provider: provider, apiKey: "", model: "test", apiKeySource: "test", tokenizeModelData: enabled)
    let prepared = try await pipeline.prepare(document: document, configuration: configuration)
    #expect(prepared.document.fileName == (enabled ? "TOKEN_FILENAME" : document.fileName))
    #expect(prepared.modelInput.contains("178") == !enabled)
    #expect(prepared.modelInput.contains(document.fileName) == !enabled)
    #expect(prepared.detokenizer.detokenize(prepared.document.text) == document.text)
    let result = try await prepared.execute(progress: { _ in })
    #expect(result.processingData.modelInput == prepared.modelInput)
    #expect(result.processingData.originalOCRData == document.text)
    #expect(result.content.contains("178"))
}

@Test func unTokenizedOpenRouterPreviewMatchesSentBodyAndPreservesOriginalPlaceholders() async throws {
    let transport = CapturingPreparedTransport()
    let pipeline = ExtractionPipeline(providerFactory: ModelProviderFactory(
        providerOverride: OpenRouterModelProvider(transport: transport)
    ))
    let config = LLMConfiguration(apiKey: "test", model: "test/model", apiKeySource: "test", tokenizeModelData: false)
    let document = testModelDocument(fileName: "Alex 2026.pdf", text: "Report date 2026-07-05\nHeight 178 cm\nNote TOKEN_ABCD")
    let prepared = try await pipeline.prepare(document: document, configuration: config)
    #expect(prepared.document.text == document.text)
    #expect(prepared.detokenizer.detokenize("TOKEN_ABCD") == "TOKEN_ABCD")
    let result = try await prepared.execute(progress: { _ in })
    let requests = await transport.requests
    let body = try #require(requests.first?.httpBody)
    let root = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
    let messages = try #require(root["messages"] as? [[String: String]])
    #expect(messages[0]["content"]?.contains("INPUT MODE: Tokenization is disabled.") == true)
    #expect(messages[1]["content"] == prepared.modelInput)
    #expect(result.processingData.modelInput == prepared.modelInput)
    #expect(prepared.modelInput.contains(document.fileName))
    #expect(requests.count == 1)
}

@Test func preparedOpenRouterRequestKeepsPreviewAndPromptSnapshotUntilExecution() async throws {
    let promptFile = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: promptFile) }
    try "Original custom instructions".write(to: promptFile, atomically: true, encoding: .utf8)
    let transport = CapturingPreparedTransport()
    let pipeline = ExtractionPipeline(providerFactory: ModelProviderFactory(
        providerOverride: OpenRouterModelProvider(transport: transport)
    ))
    let config = LLMConfiguration(apiKey: "test", model: "test/model", apiKeySource: "test", promptOverridePath: promptFile.path)
    let resolvedPrompt = try PromptResolver.resolve(for: config).content
    let prepared = try await pipeline.prepare(
        document: testModelDocument(text: "Report date 2026-07-05\nWeight 78 kg"), configuration: config
    )
    #expect(await transport.requests.isEmpty)
    try "Changed instructions".write(to: promptFile, atomically: true, encoding: .utf8)
    let result = try await prepared.execute(progress: { _ in })
    let requests = await transport.requests
    let request = try #require(requests.first)
    let data = try #require(request.httpBody)
    let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let messages = try #require(body["messages"] as? [[String: String]])
    #expect(messages[0]["content"] == resolvedPrompt)
    #expect(messages[1]["content"] == prepared.modelInput)
    #expect(result.processingData.modelInput == prepared.modelInput)
    #expect(!prepared.modelInput.contains("78"))
    #expect(result.content.contains("78"))
    #expect(requests.count == 1)
}

@Test func frozenDetokenizerSurvivesSubsequentTokenizerUse() throws {
    let tokenizer = try DocumentTokenizer()
    let tokenized = try tokenizer.tokenize("Weight 78 kg")
    let frozen = tokenizer.detokenizer
    _ = try tokenizer.tokenize("Weight 91 kg")
    #expect(frozen.detokenize(tokenized) == "Weight 78 kg")
}

@Test func cancelledPreparedOpenRouterRequestDoesNotReachTransport() async throws {
    let transport = CapturingPreparedTransport()
    let provider = OpenRouterModelProvider(transport: transport)
    let request = try await provider.prepareRequest(
        for: testModelDocument(text: "Height TOKEN_AAAA cm"),
        configuration: testOpenRouterConfiguration(),
        prompt: ResolvedPrompt(content: "instructions", source: .builtInDefault)
    )
    let execution = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await request.send()
    }

    await #expect(throws: CancellationError.self) { _ = try await execution.value }
    #expect(await transport.requests.isEmpty)
}

private actor CapturingPreparedTransport: OpenRouterTransport {
    private(set) var requests: [URLRequest] = []
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        requests.append(request)
        let body = #"{"choices":[{"message":{"content":"{\"observationClassifications\":[]}"}}]}"#
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

@Test func extractionPipelineOwnsTokenizationAndDoesNotExposeOriginalFileName() async throws {
    let capture = PipelineProviderCapture()
    let provider = PipelineEchoProvider(capture: capture)
    let pipeline = ExtractionPipeline(
        providerFactory: ModelProviderFactory(providerOverride: provider)
    )
    let originalFileName = "Alex Sample cardiology report 2026.pdf"
    let document = testModelDocument(fileName: originalFileName, text: "Height 178 cm")

    let result = try await pipeline.extract(
        from: document,
        configuration: testOpenRouterConfiguration()
    )
    let captured = await capture.snapshot()
    let data = try #require(result.content.data(using: .utf8))
    let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let summary = try #require(root["sourceSummary"] as? [String: Any])
    let observations = try #require(root["observations"] as? [[String: Any]])

    #expect(captured.fileName == "TOKEN_FILENAME")
    #expect(captured.text.contains("TOKEN_"))
    #expect(!captured.text.contains("178"))
    #expect(summary["fileName"] as? String == "Health document.pdf")
    #expect(observations.first?["value"] as? String == "178")
    #expect(!result.content.contains("TOKEN_FILENAME"))
    #expect(!result.content.contains("TOKEN_AAAA"))
    #expect(!result.content.contains(originalFileName))
    #expect(result.processingData.originalOCRData == "Height 178 cm")
    #expect(result.processingData.modelInput.contains("TOKEN_"))
    #expect(!result.processingData.modelInput.contains("178"))
    #expect(result.processingData.modelResponse.contains("TOKEN_"))
    #expect(result.processingData.untokenizedData == result.content)
    #expect(!result.processingData.untokenizedData.contains("TOKEN_AAAA"))
}

@Test func modelFacingFileNameOmitsUnknownExtensions() {
    let document = testModelDocument(fileName: "Patient Name.private", text: "Height 178 cm")

    #expect(document.modelFacingFileName == "Health document")
}

@Test func appleFoundationPipelineAlsoWithholdsTheCanonicalArchivedFileName() async throws {
    let capture = PipelineProviderCapture()
    let pipeline = ExtractionPipeline(
        providerFactory: ModelProviderFactory(providerOverride: PipelineEchoProvider(capture: capture))
    )
    let canonicalFileName = "José's private cardiology report.pdf"

    let result = try await pipeline.extract(
        from: testModelDocument(fileName: canonicalFileName, text: "Height 178 cm"),
        configuration: LLMConfiguration(
            provider: .appleFoundation,
            apiKey: "",
            model: "apple-foundation",
            apiKeySource: "test"
        )
    )
    let captured = await capture.snapshot()

    #expect(captured.fileName == "TOKEN_FILENAME")
    #expect(!captured.text.contains(canonicalFileName))
    #expect(!result.content.contains(canonicalFileName))
    #expect(result.content.contains("Health document.pdf"))
}

@Test func providerFactoryPreservesAnExplicitOverride() {
    let override = StaticModelProvider(content: #"{"observations":[]}"#)
    let factory = ModelProviderFactory(providerOverride: override)

    #expect(factory.provider(for: testOpenRouterConfiguration()) is StaticModelProvider)
}

@Test func openRouterRequestBuilderCreatesDeterministicRequestWithoutNetwork() throws {
    let configuration = testOpenRouterConfiguration(apiKey: "direct-key")
    let prompt = ResolvedPrompt(content: "system instructions", source: .builtInDefault)

    let request = try OpenRouterRequestBuilder().makeRequest(
        for: testModelDocument(text: "Height TOKEN_AAAA cm"),
        configuration: configuration,
        prompt: prompt
    )
    let body = try #require(request.httpBody)
    let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
    let messages = try #require(json["messages"] as? [[String: Any]])
    let responseFormat = try #require(json["response_format"] as? [String: Any])

    #expect(request.url == configuration.endpoint)
    #expect(request.httpMethod == "POST")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer direct-key")
    #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
    #expect(messages.first?["content"] as? String == "system instructions")
    #expect(messages.last?["content"] as? String != "system instructions")
    #expect(responseFormat["type"] as? String == "json_schema")
}

@Test func userOwnedRequestsUseOnlyTheEndpointBoundAPIKey() throws {
    for host in ["models.example", "openrouter.ai"] {
        let endpoint = URL(string: "https://\(host)/v1/chat/completions")!
        let configuration = LLMConfiguration(
            apiKey: "user-key", proxyAuthToken: "must-not-be-used", model: "user/model",
            apiKeySource: "test", endpoint: endpoint, hostedAuthentication: .directAPIKey
        )
        let request = try OpenRouterRequestBuilder().makeRequest(
            for: testModelDocument(text: "Height TOKEN_AAAA cm"), configuration: configuration,
            prompt: ResolvedPrompt(content: "instructions", source: .builtInDefault)
        )
        #expect(request.url == endpoint)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer user-key")
        let body = try #require(request.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["model"] as? String == "user/model")
        #expect((json["response_format"] as? [String: Any])?["type"] as? String == "json_schema")
        #expect((json["provider"] != nil) == (host == "openrouter.ai"))
    }
}

@Test func userOwnedRequestsRejectMissingCredentialsUnsafeDestinationsAndProxyConflicts() {
    for (endpoint, key, requiresProxy) in [
        ("https://models.example/v1", "", false),
        ("https://models.example/v1", "key\nheader", false),
        ("http://models.example/v1", "key", false),
        ("https://user:password@models.example/v1", "key", false),
        ("https://models.example/v1?secret=value", "key", false),
        ("https://models.example/v1#fragment", "key", false),
        ("https://models.example/v1", "key", true)
    ] {
        let configuration = LLMConfiguration(
            apiKey: key, proxyAuthToken: "must-not-fallback", model: "user/model", apiKeySource: "test",
            endpoint: URL(string: endpoint)!, requiresProxy: requiresProxy, hostedAuthentication: .directAPIKey
        )
        #expect(throws: HostedModelConfigurationError.unavailable) {
            try OpenRouterRequestBuilder().makeRequest(
                for: testModelDocument(text: "Height TOKEN_AAAA cm"), configuration: configuration,
                prompt: ResolvedPrompt(content: "instructions", source: .builtInDefault)
            )
        }
    }
}

@Test func userOwnedUnauthorizedResponseIsNotMisreportedAsManagedProxyFailure() async throws {
    let provider = OpenRouterModelProvider(transport: StubOpenRouterTransport(
        data: Data("private-provider-body".utf8), response: testHTTPResponse(statusCode: 401)
    ))
    let configuration = LLMConfiguration(
        apiKey: "user-key", model: "user/model", apiKeySource: "test",
        endpoint: URL(string: "https://models.example/v1/chat/completions")!, hostedAuthentication: .directAPIKey
    )
    do {
        _ = try await provider.extractAppleHealthData(
            from: testModelDocument(text: "Height TOKEN_AAAA cm"), configuration: configuration,
            prompt: ResolvedPrompt(content: "instructions", source: .builtInDefault)
        )
        Issue.record("An unauthorized response must fail.")
    } catch LLMClientError.modelProviderAuthenticationFailed {
        #expect(!LLMClientError.modelProviderAuthenticationFailed.localizedDescription.contains("private-provider-body"))
    }
}

@Test func openRouterProviderUsesInjectedTransportAndReturnsUnnormalizedContent() async throws {
    let content = #"{"observations":[{"name":"Activity","value":null}]}"#
    let transport = StubOpenRouterTransport(
        data: try openRouterResponseData(content: content, finishReason: "stop"),
        response: testHTTPResponse(statusCode: 200)
    )
    let provider = OpenRouterModelProvider(transport: transport)

    let result = try await provider.extractAppleHealthData(
        from: testModelDocument(text: "Activity note"),
        configuration: testOpenRouterConfiguration(),
        prompt: ResolvedPrompt(content: "prompt", source: .builtInDefault)
    )

    #expect(result == content)
}

@Test func openRouterProviderSurfacesTransportFailureAndTokenLimit() async throws {
    let failureProvider = OpenRouterModelProvider(
        transport: StubOpenRouterTransport(
            data: Data(#"{"error":{"message":"denied"}}"#.utf8),
            response: testHTTPResponse(statusCode: 401)
        )
    )
    let truncatedProvider = OpenRouterModelProvider(
        transport: StubOpenRouterTransport(
            data: try openRouterResponseData(content: "{}", finishReason: "max_tokens"),
            response: testHTTPResponse(statusCode: 200)
        )
    )
    let document = testModelDocument(text: "Height TOKEN_AAAA cm")
    let configuration = testOpenRouterConfiguration()
    let prompt = ResolvedPrompt(content: "prompt", source: .builtInDefault)

    await #expect(throws: LLMClientError.self) {
        _ = try await failureProvider.extractAppleHealthData(
            from: document,
            configuration: configuration,
            prompt: prompt
        )
    }

    await #expect(throws: LLMClientError.self) {
        _ = try await truncatedProvider.extractAppleHealthData(
            from: document,
            configuration: configuration,
            prompt: prompt
        )
    }
}

@Test func openRouterProviderDistinguishesDirectAndProxyAuthenticationFailures() async throws {
    let transport = StubOpenRouterTransport(
        data: Data(#"{"error":"Unauthorized."}"#.utf8),
        response: testHTTPResponse(statusCode: 401)
    )
    let provider = OpenRouterModelProvider(transport: transport)
    let document = testModelDocument(text: "Height TOKEN_AAAA cm")
    let prompt = ResolvedPrompt(content: "prompt", source: .builtInDefault)

    do {
        _ = try await provider.extractAppleHealthData(
            from: document,
            configuration: testOpenRouterConfiguration(),
            prompt: prompt
        )
        Issue.record("Expected direct OpenRouter authentication to fail.")
    } catch LLMClientError.modelProviderAuthenticationFailed {
        // Expected: direct OpenRouter credentials were rejected.
    } catch {
        Issue.record("Expected a direct-provider authentication error, got \(error).")
    }

    let directConfiguration = testOpenRouterConfiguration()
    let proxyConfiguration = LLMConfiguration(
        provider: directConfiguration.provider,
        apiKey: "",
        proxyAuthToken: String(repeating: "x", count: 64),
        model: directConfiguration.model,
        apiKeySource: "test",
        endpoint: URL(string: "https://worker.example/v1/chat/completions")!
    )
    do {
        _ = try await provider.extractAppleHealthData(
            from: document,
            configuration: proxyConfiguration,
            prompt: prompt
        )
        Issue.record("Expected proxy authentication to fail.")
    } catch LLMClientError.proxyAuthenticationFailed {
        // Expected: the app build's proxy token was rejected.
    } catch {
        Issue.record("Expected a proxy authentication error, got \(error).")
    }

    #expect(
        LLMClientError.modelProviderAuthenticationFailed.errorDescription
            != LLMClientError.proxyAuthenticationFailed.errorDescription
    )
}

@Test func openRouterProviderRejectsInvalidAndEmptyResponses() async throws {
    let invalidResponse = URLResponse(
        url: URL(string: "https://openrouter.ai/api/v1/chat/completions")!,
        mimeType: nil,
        expectedContentLength: 0,
        textEncodingName: nil
    )
    let invalidProvider = OpenRouterModelProvider(
        transport: StubOpenRouterTransport(data: Data(), response: invalidResponse)
    )
    let emptyProvider = OpenRouterModelProvider(
        transport: StubOpenRouterTransport(
            data: try openRouterResponseData(content: "", finishReason: "stop"),
            response: testHTTPResponse(statusCode: 200)
        )
    )
    let undecodableFailureProvider = OpenRouterModelProvider(
        transport: StubOpenRouterTransport(
            data: Data([0xFF]),
            response: testHTTPResponse(statusCode: 500)
        )
    )
    let document = testModelDocument(text: "Height TOKEN_AAAA cm")
    let configuration = testOpenRouterConfiguration()
    let prompt = ResolvedPrompt(content: "prompt", source: .builtInDefault)

    await #expect(throws: LLMClientError.self) {
        _ = try await invalidProvider.extractAppleHealthData(
            from: document,
            configuration: configuration,
            prompt: prompt
        )
    }
    await #expect(throws: LLMClientError.self) {
        _ = try await emptyProvider.extractAppleHealthData(
            from: document,
            configuration: configuration,
            prompt: prompt
        )
    }
    do {
        _ = try await undecodableFailureProvider.extractAppleHealthData(
            from: document,
            configuration: configuration,
            prompt: prompt
        )
        Issue.record("Expected undecodable HTTP failure body to be surfaced.")
    } catch LLMClientError.requestFailed(let statusCode, let message) {
        #expect(statusCode == 500)
        #expect(message == "No response body.")
    }
}

@Test func hostedResponseFailuresRetainOnlyAllowlistedDiagnostics() async throws {
    let cases: [(String, String)] = [
        (#"{"choices":[]}"#, "unusable_completion reason=missing_choice finish=missing"),
        (#"{"choices":[{"finish_reason":"stop"}]}"#, "unusable_completion reason=missing_message finish=stop"),
        (#"{"choices":[{"message":{},"finish_reason":"stop"}]}"#, "unusable_completion reason=missing_content finish=stop"),
        (#"{"choices":[{"message":{"content":null},"finish_reason":"error"}]}"#, "unusable_completion reason=provider_error finish=error"),
        (#"{"choices":[{"message":{"content":"private response"},"finish_reason":"error"}]}"#, "unusable_completion reason=provider_error finish=error"),
        (#"{"choices":[{"message":{"content":""},"finish_reason":"stop"}]}"#, "unusable_completion reason=empty_content finish=stop"),
        (#"{"choices":[{"message":{"content":" \n\t"}}]}"#, "unusable_completion reason=empty_content finish=missing"),
        (#"{"choices":[{"message":{"content":null},"finish_reason":"content_filter"}]}"#, "unusable_completion reason=missing_content finish=content_filter"),
        (#"{"choices":[{"message":{"content":null},"finish_reason":"tool_calls"}]}"#, "unusable_completion reason=missing_content finish=tool_calls"),
        (#"{"choices":[{"message":{"content":null},"finish_reason":"private response https://secret.invalid?key=private"}]}"#, "unusable_completion reason=missing_content finish=other"),
        (#"{"choices":[{"message":{"content":"{}"},"finish_reason":"length"}]}"#, "output_token_limit")
    ]
    for (body, expected) in cases {
        let provider = OpenRouterModelProvider(transport: StubOpenRouterTransport(
            data: Data(body.utf8), response: testHTTPResponse(statusCode: 200)
        ))
        do {
            _ = try await provider.extractAppleHealthData(
                from: testModelDocument(text: "private document"),
                configuration: testOpenRouterConfiguration(),
                prompt: ResolvedPrompt(content: "private instructions", source: .builtInDefault)
            )
            Issue.record("An unusable completion must fail, never return partial output.")
        } catch {
            #expect(LiveModelFailureDiagnostic(error).message == expected)
            let presentation = AnalysisFailureDescription(error: error)
            for text in [error.localizedDescription, presentation.message, presentation.technicalDetails] {
                #expect(!text.contains("private"))
                #expect(!text.contains("secret"))
            }
            if expected != "output_token_limit" {
                #expect(presentation.message == "The model returned an unusable response. Try again.")
            }
        }
    }
}

@Test func responseNormalizerRejectsValuelessObservations() throws {
    let document = testModelDocument(text: "Activity note")
    let normalized = try ModelResponseNormalizer().normalize(
        #"{"observations":[{"name":"Activity","value":null}]}"#,
        document: document,
        tokenizer: DocumentTokenizer(),
        locallyInferredDate: nil
    )
    #expect(try observationCount(in: normalized) == 0)
}

@Test func responseNormalizerRejectsIncompleteJSONWithBoundedPreview() throws {
    let tokenizer = try DocumentTokenizer()
    let document = testModelDocument(text: "Height 178 cm")
    let partial = "{\"sourceSummary\":{\"fileName\":\"" + String(repeating: "x", count: 1_600)

    do {
        _ = try ModelResponseNormalizer().normalize(
            partial,
            document: document,
            tokenizer: tokenizer,
            locallyInferredDate: nil
        )
        Issue.record("Expected incomplete JSON to be rejected.")
    } catch LLMClientError.outputIncomplete(let preview) {
        #expect(preview.count == 1_403)
        #expect(preview.hasSuffix("..."))
    }
}

@Test func sharedPromptPreservesLongSourceLinesWithoutAnExtraTruncatedCopy() {
    let oversizedLine = "Measurement TOKEN_AAAA " + String(repeating: "x", count: 8_100)

    let prompt = Prompt.userMessage(for: testModelDocument(text: oversizedLine))
    #expect(prompt.components(separatedBy: oversizedLine).count == 2)
    #expect(!prompt.contains("SOURCE MEASUREMENT LINES"))
}

@Test func llmClientErrorsKeepActionableDescriptions() {
    let errors: [LLMClientError] = [
        .appleFoundationGenerationFailed("generation detail"),
        .appleFoundationModelsUnavailable("availability detail"),
        .unusableCompletion(.init(reason: .emptyContent, finish: .stop)),
        .invalidResponse,
        .outputIncomplete("preview"),
        .outputTruncated,
        .modelProviderAuthenticationFailed,
        .proxyAuthenticationFailed,
        .requestFailed(429, "rate limited")
    ]
    let descriptions = errors.compactMap(\.errorDescription)

    #expect(descriptions.count == errors.count)
    #expect(descriptions.allSatisfy { !$0.isEmpty })
    #expect(descriptions[0].contains("generation detail"))
    #expect(descriptions[1].contains("availability detail"))
    #expect(descriptions[4].contains("preview"))
    #expect(descriptions[6].contains("credentials"))
    #expect(descriptions[7].contains("app build"))
    #expect(descriptions.last?.contains("429") == true)
    #expect(descriptions.last?.contains("rate limited") == true)
}

private actor PipelineProviderCapture {
    private var fileName = ""
    private var text = ""

    func record(document: ImportedDocument) {
        fileName = document.fileName
        text = document.text
    }

    func snapshot() -> (fileName: String, text: String) {
        (fileName, text)
    }
}

private struct PipelineEchoProvider: HealthDataModelProvider {
    let capture: PipelineProviderCapture

    func extractAppleHealthData(
        from document: ImportedDocument,
        configuration: LLMConfiguration,
        prompt: ResolvedPrompt
    ) async throws -> String {
        await capture.record(document: document)
        guard let range = document.text.range(
            of: #"TOKEN_[A-Z]{4}"#,
            options: .regularExpression
        ) else {
            throw ArchitectureTestError.missingToken
        }
        let valueToken = String(document.text[range])
        return """
        {"sourceSummary":{"fileName":"\(document.fileName)"},"observations":[{"name":"Height","value":"\(valueToken)","unit":"cm"}]}
        """
    }
}

private struct StaticModelProvider: HealthDataModelProvider {
    let content: String

    func extractAppleHealthData(
        from document: ImportedDocument,
        configuration: LLMConfiguration,
        prompt: ResolvedPrompt
    ) async throws -> String {
        content
    }
}

private struct StubOpenRouterTransport: OpenRouterTransport {
    let data: Data
    let response: URLResponse

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        (data, response)
    }
}

private enum ArchitectureTestError: Error {
    case missingToken
}

private func testModelDocument(fileName: String = "report.pdf", text: String) -> ImportedDocument {
    ImportedDocument(
        url: URL(fileURLWithPath: "/tmp/\(fileName)"),
        fileName: fileName,
        documentType: "pdf",
        text: text,
        originalCharacterCount: text.count,
        visibleCharacterCount: text.count,
        wasTruncated: false
    )
}

private func testOpenRouterConfiguration(apiKey: String = "") -> LLMConfiguration {
    LLMConfiguration(
        provider: .openRouter,
        apiKey: apiKey,
        model: "test/model",
        apiKeySource: "test",
        endpoint: URL(string: "https://openrouter.ai/api/v1/chat/completions")!
    )
}

private func testHTTPResponse(statusCode: Int) -> HTTPURLResponse {
    HTTPURLResponse(
        url: URL(string: "https://openrouter.ai/api/v1/chat/completions")!,
        statusCode: statusCode,
        httpVersion: nil,
        headerFields: nil
    )!
}

private func openRouterResponseData(content: String, finishReason: String) throws -> Data {
    try JSONSerialization.data(withJSONObject: [
        "choices": [[
            "message": ["content": content],
            "finish_reason": finishReason
        ]]
    ])
}

private func observationCount(in content: String) throws -> Int {
    let data = try #require(content.data(using: .utf8))
    let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    return (root["observations"] as? [[String: Any]])?.count ?? 0
}
