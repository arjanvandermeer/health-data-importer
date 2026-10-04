import Foundation
import Testing
@testable import HealthDataImporterCore

@Test func liveModelFailureDiagnosticOmitsSensitiveIncompleteResponse() {
    let error = LLMClientError.outputIncomplete("synthetic patient private@example.invalid token-secret")
    #expect(LiveModelFailureDiagnostic(error).message == "incomplete_json")
}

@Test func liveModelFailureDiagnosticOmitsProviderBody() {
    let error = LLMClientError.requestFailed(429, "synthetic patient private@example.invalid token-secret")
    #expect(LiveModelFailureDiagnostic(error).message == "http_error status=429")
}

@Test func liveModelFailureDiagnosticOmitsUnknownDomainAndUserInfo() {
    let error = NSError(domain: "private@example.invalid", code: 12345, userInfo: [
        NSLocalizedDescriptionKey: "synthetic patient token-secret",
        NSURLErrorFailingURLErrorKey: URL(string: "https://example.invalid/private-file.pdf?key=secret")!
    ])
    #expect(LiveModelFailureDiagnostic(error).message == "unclassified_error")
}

@Test func liveModelFailureDiagnosticClassifiesAllProviderFailures() {
    let cases: [(LLMClientError, String)] = [
        (.appleFoundationGenerationFailed("private detail"), "apple_generation_failed"),
        (.appleFoundationModelsUnavailable("private detail"), "apple_model_unavailable"),
        (.unusableCompletion(.init(reason: .emptyContent, finish: .stop)), "unusable_completion reason=empty_content finish=stop"),
        (.invalidResponse, "invalid_http_response"),
        (.outputIncomplete("private detail"), "incomplete_json"),
        (.outputTruncated, "output_token_limit"),
        (.modelProviderAuthenticationFailed, "provider_authentication_failed"),
        (.proxyAuthenticationFailed, "proxy_authentication_failed"),
        (.requestFailed(100, "private detail"), "http_error status=100"),
        (.requestFailed(401, "private detail"), "http_error status=401"),
        (.requestFailed(500, "private detail"), "http_error status=500"),
        (.requestFailed(599, "private detail"), "http_error status=599"),
        (.requestFailed(99, "private detail"), "invalid_http_status"),
        (.requestFailed(600, "private detail"), "invalid_http_status")
    ]
    for (error, expected) in cases {
        let diagnostic = LiveModelFailureDiagnostic(error)
        #expect(diagnostic.message == expected)
        #expect(diagnostic.localizedDescription == expected)
        #expect(LiveModelFailureDiagnostic(diagnostic) == diagnostic)
    }
}

@Test func liveModelFailureDiagnosticClassifiesTransportWithoutLeakingURL() {
    let cases: [(Int, String)] = [
        (URLError.timedOut.rawValue, "network_timeout"),
        (URLError.cancelled.rawValue, "cancelled"),
        (URLError.notConnectedToInternet.rawValue, "network_offline"),
        (URLError.networkConnectionLost.rawValue, "network_connection_lost"),
        (URLError.cannotConnectToHost.rawValue, "network_error"),
        (12345, "network_error")
    ]
    for (code, expected) in cases {
        let error = NSError(domain: NSURLErrorDomain, code: code, userInfo: [
            NSLocalizedDescriptionKey: "private patient document",
            NSURLErrorFailingURLStringErrorKey: "https://example.invalid/private.pdf?key=secret",
            NSUnderlyingErrorKey: LLMClientError.outputIncomplete("private response")
        ])
        #expect(LiveModelFailureDiagnostic(error).message == expected)
    }
    #expect(LiveModelFailureDiagnostic(CancellationError()).message == "cancelled")
}

@Test func liveModelFailureDiagnosticClassifiesJSONWithoutLeakingParserContext() {
    let context = DecodingError.Context(codingPath: [], debugDescription: "private response")
    let errors: [any Error] = [
        DecodingError.dataCorrupted(context),
        DecodingError.typeMismatch(String.self, context),
        DecodingError.valueNotFound(String.self, context)
    ]
    for error in errors {
        #expect(LiveModelFailureDiagnostic(error).message == "response_decoding_failed")
    }
    let parserError = NSError(domain: NSCocoaErrorDomain,
                              code: CocoaError.propertyListReadCorrupt.rawValue,
                              userInfo: [NSDebugDescriptionErrorKey: "private response"])
    #expect(LiveModelFailureDiagnostic(parserError).message == "invalid_json")
    #expect(LiveModelFailureDiagnostic(NSError(domain: NSCocoaErrorDomain, code: 0)).message
        == "unclassified_error")
    let validationCases: [(ValidationError, String)] = [
        (.invalidLLMJSON("private response", "private parser detail"), "invalid_extraction_json"),
        (.expectedObject, "invalid_extraction_json"),
        (.invalidUTF8, "invalid_extraction_json"),
        (.unsupportedJSONValue, "invalid_extraction_json"),
        (.invalidMappingResource("private filename", "private detail"), "validation_resource_error"),
        (.missingMappingResource, "validation_resource_error")
    ]
    for (error, expected) in validationCases {
        #expect(LiveModelFailureDiagnostic(error).message == expected)
    }
}

@Test func liveModelRequestPreservesSuccessAndPropagatesSafeFailure() async throws {
    let response = try await runLiveModelRequest { "unchanged model output" }
    #expect(response == "unchanged model output")
    do {
        _ = try await runLiveModelRequest {
            throw LLMClientError.outputIncomplete("private response")
        }
        Issue.record("A failed model request must still throw.")
    } catch let error as LiveModelFailureDiagnostic {
        #expect(error.message == "incomplete_json")
    }
}
