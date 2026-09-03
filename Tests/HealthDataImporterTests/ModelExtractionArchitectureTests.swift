import Foundation
import Testing
@testable import HealthDataImporterCore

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
    #expect(provider.responseNormalization == .openRouter)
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

@Test func responseNormalizerAppliesOpenRouterPolicyOutsideTransportProvider() throws {
    let document = testModelDocument(text: "Activity note")
    let tokenizer = try DocumentTokenizer()
    let tokenized = try tokenizer.tokenizeDocument(
        fileName: document.fileName,
        text: document.text
    )
    let tokenizedDocument = document.replacing(
        fileName: tokenized.tokenizedFileName,
        text: tokenized.tokenizedText
    )
    let content = #"{"observations":[{"name":"Activity","value":null}]}"#
    let normalizer = ModelResponseNormalizer()

    let standard = try normalizer.normalize(
        content,
        from: StaticModelProvider(content: content),
        document: tokenizedDocument,
        tokenizer: tokenizer,
        locallyInferredDate: nil
    )
    let openRouter = try normalizer.normalize(
        content,
        from: OpenRouterModelProvider(transport: StubOpenRouterTransport(
            data: Data(),
            response: testHTTPResponse(statusCode: 200)
        )),
        document: tokenizedDocument,
        tokenizer: tokenizer,
        locallyInferredDate: nil
    )

    #expect(try observationCount(in: standard) == 1)
    #expect(try observationCount(in: openRouter) == 0)
}

@Test func responseNormalizerRejectsIncompleteJSONWithBoundedPreview() throws {
    let tokenizer = try DocumentTokenizer()
    let document = testModelDocument(text: "Height 178 cm")
    let partial = "{\"sourceSummary\":{\"fileName\":\"" + String(repeating: "x", count: 1_600)

    do {
        _ = try ModelResponseNormalizer().normalize(
            partial,
            from: StaticModelProvider(content: partial),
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

@Test func promptEvidenceExtractorStopsBeforeOversizedLines() {
    let oversizedLine = "Measurement TOKEN_AAAA " + String(repeating: "x", count: 8_100)

    #expect(OpenRouterMeasurementEvidenceExtractor.evidenceBlock(for: oversizedLine).isEmpty)
}

@Test func llmClientErrorsKeepActionableDescriptions() {
    let errors: [LLMClientError] = [
        .appleFoundationGenerationFailed("generation detail"),
        .appleFoundationModelsUnavailable("availability detail"),
        .emptyCompletion,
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
