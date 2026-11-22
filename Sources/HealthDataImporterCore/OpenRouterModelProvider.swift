import Foundation

protocol OpenRouterTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

struct URLSessionOpenRouterTransport: OpenRouterTransport {
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let session = Self.makeSession()
        defer { session.invalidateAndCancel() }
        return try await session.data(for: request)
    }

    static func makeSession(resourceTimeout: TimeInterval = 604_800) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = resourceTimeout
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration, delegate: HostedRedirectPolicy(), delegateQueue: nil)
    }
}

/// Consent and credentials apply to the configured endpoint, never a redirect destination.
final class HostedRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

struct OpenRouterRequestBuilder: Sendable {
    func makeRequest(
        for document: ImportedDocument,
        configuration: LLMConfiguration,
        prompt: ResolvedPrompt
    ) throws -> URLRequest {
        guard !configuration.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw HostedModelConfigurationError.unavailable
        }
        if configuration.hostedAuthentication == .directAPIKey {
            guard !configuration.requiresProxy,
                  configuration.endpoint.scheme?.lowercased() == "https",
                  let host = configuration.endpoint.host, !host.isEmpty,
                  configuration.endpoint.user == nil, configuration.endpoint.password == nil,
                  configuration.endpoint.query == nil, configuration.endpoint.fragment == nil,
                  !configuration.apiKey.isEmpty,
                  !configuration.apiKey.unicodeScalars.contains(where: {
                      CharacterSet.controlCharacters.union(.whitespacesAndNewlines).contains($0)
                  }) else { throw HostedModelConfigurationError.unavailable }
        }
        if configuration.requiresProxy {
            guard configuration.endpoint.scheme == "https",
                  configuration.endpoint.host != nil,
                  !usesDirectOpenRouter(configuration),
                  configuration.endpoint.user == nil,
                  configuration.endpoint.password == nil,
                  !configuration.proxyAuthToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw HostedModelConfigurationError.proxyRequired }
        }
        let selectedModel = HostedImportModel.find(modelID: configuration.model)
        if selectedModel?.usesExtractionsAPI == true {
            return try OpenRouterExtractionRequest.makeRequest(
                document: document, configuration: configuration,
                authorizationToken: authorizationToken(for: configuration)
            )
        }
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
            temperature: selectedModel?.supportsSampling == false ? nil : 0,
            topP: selectedModel?.supportsSampling == false ? nil : 1,
            seed: selectedModel?.supportsSeed == false ? nil : 42,
            maxTokens: 12_000,
            responseFormat: .strictHealthExtraction,
            provider: configuration.hostedAuthentication == .directAPIKey && !usesDirectOpenRouter(configuration)
                ? nil : .init(requireParameters: true)
        )
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }

    func authorizationToken(for configuration: LLMConfiguration) -> String? {
        let token = configuration.hostedAuthentication == .directAPIKey || usesDirectOpenRouter(configuration)
            ? configuration.apiKey
            : configuration.proxyAuthToken
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func usesDirectOpenRouter(_ configuration: LLMConfiguration) -> Bool {
        configuration.endpoint.host?.lowercased() == "openrouter.ai"
    }
}

struct OpenRouterModelProvider: HealthDataModelProvider {
    private let requestBuilder: OpenRouterRequestBuilder
    private let transport: any OpenRouterTransport

    init(
        requestBuilder: OpenRouterRequestBuilder = OpenRouterRequestBuilder(),
        transport: any OpenRouterTransport = URLSessionOpenRouterTransport()
    ) {
        self.requestBuilder = requestBuilder
        self.transport = transport
    }

    func extractAppleHealthData(
        from document: ImportedDocument,
        configuration: LLMConfiguration,
        prompt: ResolvedPrompt
    ) async throws -> String {
        let request = try requestBuilder.makeRequest(for: document, configuration: configuration, prompt: prompt)
        return try await responseContent(for: request, configuration: configuration, document: document)
    }

    func modelInputPreview(for document: ImportedDocument, configuration: LLMConfiguration, prompt: ResolvedPrompt) async throws -> String {
        HostedImportModel.find(modelID: configuration.model)?.usesExtractionsAPI == true
            ? document.text : Prompt.userMessage(for: document)
    }

    func extractAppleHealthDataExchange(from document: ImportedDocument, configuration: LLMConfiguration, prompt: ResolvedPrompt) async throws -> ModelProviderExchange {
        try await prepareRequest(for: document, configuration: configuration, prompt: prompt).send()
    }

    func prepareRequest(for document: ImportedDocument, configuration: LLMConfiguration, prompt: ResolvedPrompt) async throws -> PreparedProviderRequest {
        let request = try requestBuilder.makeRequest(for: document, configuration: configuration, prompt: prompt)
        let input = try await modelInputPreview(for: document, configuration: configuration, prompt: prompt)
        return PreparedProviderRequest(modelInput: input) {
            try ModelProviderExchange(modelInput: input, rawResponse: await responseContent(for: request, configuration: configuration, document: document))
        }
    }

    private func responseContent(for request: URLRequest, configuration: LLMConfiguration, document: ImportedDocument) async throws -> String {
        let (data, response) = try await transport.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw LLMClientError.invalidResponse
        }

        guard (200..<300).contains(httpResponse.statusCode) else {
            if httpResponse.statusCode == 401 {
                if configuration.hostedAuthentication == .directAPIKey || configuration.endpoint.host?.lowercased() == "openrouter.ai" {
                    throw LLMClientError.modelProviderAuthenticationFailed
                }
                throw LLMClientError.proxyAuthenticationFailed
            }
            if let failure = try? JSONDecoder().decode(OpenRouterFailure.self, from: data) {
                throw LLMClientError.requestFailed(httpResponse.statusCode, failure.error.message)
            }

            let responseText = String(data: data, encoding: .utf8) ?? "No response body."
            throw LLMClientError.requestFailed(httpResponse.statusCode, responseText)
        }

        if HostedImportModel.find(modelID: configuration.model)?.usesExtractionsAPI == true {
            return try OpenRouterExtractionAdapter.adapt(data, document: document, model: configuration.model)
        }
        let decoded = try JSONDecoder().decode(OpenRouterResponse.self, from: data)
        if let finishReason = decoded.choices.first?.finishReason,
           Self.isTokenLimitFinishReason(finishReason) {
            throw LLMClientError.outputTruncated
        }

        guard let choice = decoded.choices.first else {
            throw LLMClientError.unusableCompletion(.init(reason: .missingChoice, finish: .missing))
        }
        let finish = CompletionFailure.Finish(choice.finishReason)
        if finish == .error {
            throw LLMClientError.unusableCompletion(.init(reason: .providerError, finish: finish))
        }
        guard let message = choice.message else {
            throw LLMClientError.unusableCompletion(.init(reason: .missingMessage, finish: finish))
        }
        guard let content = message.content else {
            throw LLMClientError.unusableCompletion(.init(reason: .missingContent, finish: finish))
        }
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LLMClientError.unusableCompletion(.init(reason: .emptyContent, finish: finish))
        }

        return content
    }

    func authorizationToken(for configuration: LLMConfiguration) -> String? {
        requestBuilder.authorizationToken(for: configuration)
    }

    private static func isTokenLimitFinishReason(_ value: String) -> Bool {
        let normalized = value.lowercased()
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")

        return normalized == "length"
            || normalized == "maxtokens"
            || normalized == "maxoutputtokens"
    }
}

private struct OpenRouterResponse: Decodable {
    let choices: [Choice]

    struct Choice: Decodable {
        let message: Message?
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
