import Foundation
import Testing
@testable import HealthDataImporterCore

private let probeResponse = #"{"observations":[{"name":"Height","value":"178","unit":"cm","date":"2026-07-01","sourceText":"Height: 178 cm"},{"name":"Weight","value":"72","unit":"kg","date":"2026-07-01","sourceText":"Weight: 72 kg"}]}"#

@Test func ownConnectionChecksRealSharedExtractionAndSourceValidation() async throws {
    _ = OwnModelConnectionTester()
    for tokenize in [false, true] {
        let provider = ConnectionProbeProvider(response: probeResponse)
        try await OwnModelConnectionTester(provider: provider).test(configuration: probeConfiguration(tokenize: tokenize))
        #expect(await provider.calls == 1)
        let input = await provider.input
        #expect(tokenize ? input.contains("TOKEN_") : input.contains("178"))
    }
}

@Test func ownConnectionRejectsReachabilityOnlyMalformedMissingAndInventedValues() async throws {
    for response in ["OK", "{}", #"{"observations":[]}"#,
                     probeResponse.replacingOccurrences(of: "178", with: "179"),
                     probeResponse.replacingOccurrences(of: "\"cm\"", with: "\"kg\"")] {
        let provider = ConnectionProbeProvider(response: response)
        await #expect(throws: OwnModelConnectionError.self) {
            try await OwnModelConnectionTester(provider: provider).test(configuration: probeConfiguration())
        }
        #expect(await provider.calls == 1)
    }
}

@Test func ownConnectionUsesAuthoritativeSourceDatesInsteadOfModelDates() async throws {
    let provider = ConnectionProbeProvider(response: probeResponse.replacingOccurrences(of: "2026-07-01", with: "2025-01-01"))
    try await OwnModelConnectionTester(provider: provider).test(configuration: probeConfiguration())
    #expect(await provider.calls == 1)
}

@Test func ownConnectionDoesNotSendManagedOrOverrideConfigurations() async throws {
    for configuration in [
        LLMConfiguration(apiKey: "key", model: "test", apiKeySource: "test"),
        LLMConfiguration(apiKey: "key", model: "test", apiKeySource: "test", promptOverridePath: "/private-prompt", hostedAuthentication: .directAPIKey),
        LLMConfiguration(apiKey: "key", model: "test", apiKeySource: "test", requiresProxy: true, hostedAuthentication: .directAPIKey)
    ] {
        let provider = ConnectionProbeProvider(response: probeResponse)
        await #expect(throws: OwnModelConnectionError.invalidConfiguration) {
            try await OwnModelConnectionTester(provider: provider).test(configuration: configuration)
        }
        #expect(await provider.calls == 0)
    }
}

@Test func ownConnectionFailuresAreSafeAndCancellationDoesNotRetry() async throws {
    let provider = ConnectionProbeProvider(response: "", failure: .requestFailed(401, "secret-provider-payload"))
    do {
        try await OwnModelConnectionTester(provider: provider).test(configuration: probeConfiguration())
        Issue.record("Expected failure")
    } catch let error as OwnModelConnectionError {
        #expect(!String(reflecting: error).contains("secret-provider-payload"))
        #expect(error.localizedDescription.contains("authenticate"))
    }
    #expect(await provider.calls == 1)
    for urlCancellation in [false, true] {
        let cancelled = ConnectionProbeProvider(response: "", cancel: true, urlCancellation: urlCancellation)
        await #expect(throws: CancellationError.self) {
            try await OwnModelConnectionTester(provider: cancelled).test(configuration: probeConfiguration())
        }
        #expect(await cancelled.calls == 1)
    }
    #expect(OwnModelConnectionError.invalidConfiguration.errorDescription != nil)
    #expect(OwnModelConnectionError.unsupportedResponse.errorDescription != nil)
}

private func probeConfiguration(tokenize: Bool = false) -> LLMConfiguration {
    LLMConfiguration(apiKey: "synthetic-key", model: "test/model", apiKeySource: "test", tokenizeModelData: tokenize, hostedAuthentication: .directAPIKey)
}

private actor ConnectionProbeProvider: HealthDataModelProvider {
    let response: String
    let failure: LLMClientError?
    let cancel: Bool
    let urlCancellation: Bool
    var calls = 0
    var input = ""
    init(response: String, failure: LLMClientError? = nil, cancel: Bool = false, urlCancellation: Bool = false) {
        self.response = response; self.failure = failure; self.cancel = cancel
        self.urlCancellation = urlCancellation
    }
    func extractAppleHealthData(from document: ImportedDocument, configuration: LLMConfiguration, prompt: ResolvedPrompt) async throws -> String {
        calls += 1
        input = document.text
        if cancel {
            if urlCancellation { throw URLError(.cancelled) }
            throw CancellationError()
        }
        if let failure { throw failure }
        return response
    }
}
