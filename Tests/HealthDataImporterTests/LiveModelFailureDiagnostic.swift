import Foundation
@testable import HealthDataImporterCore

struct LiveModelFailureDiagnostic: LocalizedError, Equatable {
    let message: String

    init(_ error: any Error) {
        if let diagnostic = error as? Self {
            self = diagnostic
            return
        }
        if let error = error as? LLMClientError {
            message = switch error {
            case .appleFoundationGenerationFailed: "apple_generation_failed"
            case .appleFoundationModelsUnavailable: "apple_model_unavailable"
            case .unusableCompletion(let failure): failure.diagnostic
            case .invalidResponse: "invalid_http_response"
            case .outputIncomplete: "incomplete_json"
            case .outputTruncated: "output_token_limit"
            case .modelProviderAuthenticationFailed: "provider_authentication_failed"
            case .proxyAuthenticationFailed: "proxy_authentication_failed"
            case .requestFailed(let status, _):
                (100...599).contains(status) ? "http_error status=\(status)" : "invalid_http_status"
            }
            return
        }
        if error is CancellationError {
            message = "cancelled"
            return
        }
        if error is DecodingError {
            message = "response_decoding_failed"
            return
        }
        if let error = error as? ValidationError {
            message = switch error {
            case .invalidLLMJSON, .expectedObject, .invalidUTF8, .unsupportedJSONValue:
                "invalid_extraction_json"
            case .invalidMappingResource, .missingMappingResource:
                "validation_resource_error"
            }
            return
        }
        // Never include arbitrary domains, userInfo, descriptions, or underlying errors.
        let failure = error as NSError
        if failure.domain == NSURLErrorDomain {
            message = switch failure.code {
            case URLError.timedOut.rawValue: "network_timeout"
            case URLError.cancelled.rawValue: "cancelled"
            case URLError.notConnectedToInternet.rawValue: "network_offline"
            case URLError.networkConnectionLost.rawValue: "network_connection_lost"
            default: "network_error"
            }
        } else if failure.domain == NSCocoaErrorDomain,
                  failure.code == CocoaError.propertyListReadCorrupt.rawValue {
            message = "invalid_json"
        } else {
            message = "unclassified_error"
        }
    }

    var errorDescription: String? { message }
}

func runLiveModelRequest(_ operation: () async throws -> String) async throws -> String {
    do {
        return try await operation()
    } catch {
        throw LiveModelFailureDiagnostic(error)
    }
}
