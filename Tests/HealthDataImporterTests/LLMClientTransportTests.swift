import Foundation
import Testing
@testable import HealthDataImporterCore

@Test func openRouterRequestContainsExactEndpointHeadersParametersSchemaAndTokenizedDocument() async throws {
    let endpoint = URL(string: "https://proxy.example.test/v1/chat/completions")!
    let transport = RecordingHTTPTransport.response(
        statusCode: 200,
        body: openRouterResponse(content: "{}")
    )
    let document = testDocument()
    let configuration = testConfiguration(endpoint: endpoint)

    _ = try await LLMClient(openRouterTransport: transport).extractAppleHealthData(
        from: document,
        configuration: configuration
    )

    let request = try #require(await transport.lastRequest())
    #expect(request.url == endpoint)
    #expect(request.httpMethod == "POST")
    #expect(request.timeoutInterval == 120)
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer proxy-secret")
    #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
    #expect(request.value(forHTTPHeaderField: "X-Title") == "health-data-importer")

    let data = try #require(request.httpBody)
    let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(body["model"] as? String == "test/model")
    #expect(body["temperature"] as? Double == 0)
    #expect(body["top_p"] as? Double == 1)
    #expect(body["seed"] as? Int == 42)
    #expect(body["max_tokens"] as? Int == 12_000)
    #expect((body["provider"] as? [String: Any])?["require_parameters"] as? Bool == true)

    let messages = try #require(body["messages"] as? [[String: Any]])
    #expect(messages.count == 2)
    #expect(messages[0]["role"] as? String == "system")
    #expect(messages[0]["content"] as? String == Prompt.system)
    #expect(messages[1]["role"] as? String == "user")

    let tokenizer = DocumentTokenizer()
    let tokenizedFileName = try tokenizer.tokenizeFileName(document.fileName)
    let tokenizedText = try tokenizer.tokenizeAdditionalText(document.text)
    let expectedUserMessage = Prompt.userMessage(
        for: document.replacing(fileName: tokenizedFileName, text: tokenizedText)
    )
    let userMessage = try #require(messages[1]["content"] as? String)
    #expect(userMessage == expectedUserMessage)
    #expect(userMessage.contains("TOKEN_FILENAME"))
    #expect(userMessage.contains("TOKEN_AAAA"))
    #expect(!userMessage.contains(document.fileName))
    #expect(!userMessage.contains("Alex Sample"))
    #expect(!userMessage.contains("122/78"))

    let responseFormat = try #require(body["response_format"] as? [String: Any])
    #expect(responseFormat["type"] as? String == "json_schema")
    let jsonSchema = try #require(responseFormat["json_schema"] as? [String: Any])
    #expect(jsonSchema["name"] as? String == "health_document_extraction")
    #expect(jsonSchema["strict"] as? Bool == true)
    let schema = try #require(jsonSchema["schema"] as? [String: Any])
    #expect(schema["type"] as? String == "object")
    #expect(schema["additionalProperties"] as? Bool == false)
    #expect(schema["required"] as? [String] == expectedSchemaKeys.sorted())
    let properties = try #require(schema["properties"] as? [String: Any])
    #expect(Set(properties.keys) == Set(expectedSchemaKeys))
}

@Test(arguments: [401, 429, 500, 503])
func openRouterReportsStructuredHTTPFailures(_ statusCode: Int) async throws {
    let transport = RecordingHTTPTransport.response(
        statusCode: statusCode,
        body: Data(#"{"error":{"message":"provider rejected request"}}"#.utf8)
    )

    do {
        _ = try await provider(using: transport).extractAppleHealthData(
            from: testDocument(),
            configuration: testConfiguration()
        )
        Issue.record("Expected HTTP \(statusCode) to fail.")
    } catch LLMClientError.requestFailed(let actualStatus, let message) {
        #expect(actualStatus == statusCode)
        #expect(message == "provider rejected request")
    } catch {
        Issue.record("Unexpected HTTP error: \(error)")
    }
}

@Test func openRouterReportsUnstructuredHTTPFailureBody() async throws {
    let transport = RecordingHTTPTransport.response(
        statusCode: 429,
        body: Data("retry later".utf8)
    )

    do {
        _ = try await provider(using: transport).extractAppleHealthData(
            from: testDocument(),
            configuration: testConfiguration()
        )
        Issue.record("Expected HTTP 429 to fail.")
    } catch LLMClientError.requestFailed(let statusCode, let message) {
        #expect(statusCode == 429)
        #expect(message == "retry later")
    } catch {
        Issue.record("Unexpected HTTP error: \(error)")
    }
}

@Test func openRouterPropagatesTransportErrors() async throws {
    let transport = RecordingHTTPTransport.failure(TestTransportError.connectionLost)

    await #expect(throws: TestTransportError.self) {
        _ = try await provider(using: transport).extractAppleHealthData(
            from: testDocument(),
            configuration: testConfiguration()
        )
    }
}

@Test func openRouterRejectsNonHTTPResponses() async throws {
    let transport = RecordingHTTPTransport(
        outcome: .response(
            Data(),
            URLResponse(
                url: testConfiguration().endpoint,
                mimeType: nil,
                expectedContentLength: 0,
                textEncodingName: nil
            )
        )
    )

    do {
        _ = try await provider(using: transport).extractAppleHealthData(
            from: testDocument(),
            configuration: testConfiguration()
        )
        Issue.record("Expected a non-HTTP response to fail.")
    } catch LLMClientError.invalidResponse {
        // Expected.
    } catch {
        Issue.record("Unexpected invalid-response error: \(error)")
    }
}

@Test func openRouterRejectsMalformedSuccessJSON() async throws {
    let transport = RecordingHTTPTransport.response(statusCode: 200, body: Data("{".utf8))

    await #expect(throws: DecodingError.self) {
        _ = try await provider(using: transport).extractAppleHealthData(
            from: testDocument(),
            configuration: testConfiguration()
        )
    }
}

@Test(arguments: [
    #"{"choices":[]}"#,
    #"{"choices":[{"message":{"content":null},"finish_reason":"stop"}]}"#,
    #"{"choices":[{"message":{"content":""},"finish_reason":"stop"}]}"#
])
func openRouterRejectsMissingOrEmptyContent(_ responseBody: String) async throws {
    let transport = RecordingHTTPTransport.response(
        statusCode: 200,
        body: Data(responseBody.utf8)
    )

    do {
        _ = try await provider(using: transport).extractAppleHealthData(
            from: testDocument(),
            configuration: testConfiguration()
        )
        Issue.record("Expected missing or empty content to fail.")
    } catch LLMClientError.emptyCompletion {
        // Expected.
    } catch {
        Issue.record("Unexpected empty-completion error: \(error)")
    }
}

@Test(arguments: ["length", "max_tokens", "MAX-TOKENS", "max_output_tokens"])
func openRouterRejectsEveryTokenLimitFinishReason(_ finishReason: String) async throws {
    let transport = RecordingHTTPTransport.response(
        statusCode: 200,
        body: openRouterResponse(content: "{}", finishReason: finishReason)
    )

    do {
        _ = try await provider(using: transport).extractAppleHealthData(
            from: testDocument(),
            configuration: testConfiguration()
        )
        Issue.record("Expected token-limit finish reason to fail.")
    } catch LLMClientError.outputTruncated {
        // Expected.
    } catch {
        Issue.record("Unexpected token-limit error: \(error)")
    }
}

@Test func llmClientCleansAndDetokenizesJSONCompletion() async throws {
    let content = """
    Here is the result:
    ```json
    {"sourceSummary":{"fileName":"TOKEN_FILENAME"},"observations":[{"name":"Blood pressure","value":"TOKEN_AAAD/TOKEN_AAAE"}]}
    ```
    """

    let output = try await extractUsingStubbedCompletion(content)

    let root = try jsonObject(output)
    #expect((root["sourceSummary"] as? [String: Any])?["fileName"] as? String == "report-99.pdf")
    #expect((root["observations"] as? [[String: Any]])?.first?["value"] as? String == "122/78")
}

@Test func llmClientRepairsAndDetokenizesJSONCompletion() async throws {
    let content = #"{"sourceSummary":{"fileName":"TOKEN_FILENAME",},"observations":[{"value":"TOKEN_AAAD/TOKEN_AAAE",}],}"#

    let output = try await extractUsingStubbedCompletion(content)

    let root = try jsonObject(output)
    #expect((root["sourceSummary"] as? [String: Any])?["fileName"] as? String == "report-99.pdf")
    #expect((root["observations"] as? [[String: Any]])?.first?["value"] as? String == "122/78")
}

@Test func llmClientRejectsIncompleteJSONWithBoundedPreview() async throws {
    let incomplete = "{\"warnings\":[\"" + String(repeating: "x", count: 1_500)
    let transport = RecordingHTTPTransport.response(
        statusCode: 200,
        body: openRouterResponse(content: incomplete)
    )

    do {
        _ = try await LLMClient(openRouterTransport: transport).extractAppleHealthData(
            from: testDocument(),
            configuration: testConfiguration()
        )
        Issue.record("Expected incomplete JSON to fail.")
    } catch LLMClientError.outputIncomplete(let preview) {
        #expect(preview.count == 1_403)
        #expect(preview.hasSuffix("..."))
        #expect(preview.hasPrefix("{\"warnings\""))
    } catch {
        Issue.record("Unexpected incomplete-output error: \(error)")
    }
}

@Test func llmClientFallsBackToPlainTextDetokenization() async throws {
    let output = try await extractUsingStubbedCompletion("Measured value TOKEN_AAAD/TOKEN_AAAE")

    #expect(output == "Measured value 122/78")
}

private let expectedSchemaKeys = [
    "allergies", "appointments", "clinician", "conditions", "encounter", "immunizations",
    "medications", "observations", "organization", "patient", "procedures", "sourceSummary", "warnings"
]

private func provider(using transport: RecordingHTTPTransport) -> OpenRouterModelProvider {
    OpenRouterModelProvider(transport: transport)
}

private func testConfiguration(
    endpoint: URL = URL(string: "https://proxy.example.test/v1/chat/completions")!
) -> LLMConfiguration {
    LLMConfiguration(
        provider: .openRouter,
        apiKey: "direct-secret",
        proxyAuthToken: "proxy-secret",
        model: "test/model",
        apiKeySource: "test",
        endpoint: endpoint
    )
}

private func testDocument() -> ImportedDocument {
    let text = "Patient: Alex Sample\nReport date 5 July 2026\nBlood pressure 122/78 mmHg"
    return ImportedDocument(
        url: URL(fileURLWithPath: "/tmp/report-99.pdf"),
        fileName: "report-99.pdf",
        documentType: "pdf",
        text: text,
        originalCharacterCount: text.count,
        visibleCharacterCount: text.count,
        wasTruncated: false
    )
}

private func extractUsingStubbedCompletion(_ content: String) async throws -> String {
    let transport = RecordingHTTPTransport.response(
        statusCode: 200,
        body: openRouterResponse(content: content)
    )
    return try await LLMClient(openRouterTransport: transport).extractAppleHealthData(
        from: testDocument(),
        configuration: testConfiguration()
    )
}

private func jsonObject(_ value: String) throws -> [String: Any] {
    let data = try #require(value.data(using: .utf8))
    return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private func openRouterResponse(content: String, finishReason: String = "stop") -> Data {
    let root: [String: Any] = [
        "choices": [[
            "message": ["content": content],
            "finish_reason": finishReason
        ]]
    ]
    return try! JSONSerialization.data(withJSONObject: root)
}

private actor RecordingHTTPTransport: HTTPTransport {
    enum Outcome: @unchecked Sendable {
        case response(Data, URLResponse)
        case failure(any Error)
    }

    private let outcome: Outcome
    private var request: URLRequest?

    init(outcome: Outcome) {
        self.outcome = outcome
    }

    static func response(statusCode: Int, body: Data) -> RecordingHTTPTransport {
        let url = URL(string: "https://proxy.example.test/v1/chat/completions")!
        let response = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return RecordingHTTPTransport(outcome: .response(body, response))
    }

    static func failure(_ error: any Error) -> RecordingHTTPTransport {
        RecordingHTTPTransport(outcome: .failure(error))
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        self.request = request
        switch outcome {
        case .response(let data, let response):
            return (data, response)
        case .failure(let error):
            throw error
        }
    }

    func lastRequest() -> URLRequest? {
        request
    }
}

private enum TestTransportError: Error {
    case connectionLost
}
