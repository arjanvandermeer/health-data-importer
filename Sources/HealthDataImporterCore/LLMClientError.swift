import Foundation

enum LLMClientError: LocalizedError {
    case appleFoundationGenerationFailed(String)
    case appleFoundationModelsUnavailable(String)
    case emptyCompletion
    case invalidResponse
    case outputIncomplete(String)
    case outputTruncated
    case modelProviderAuthenticationFailed
    case proxyAuthenticationFailed
    case requestFailed(Int, String)

    var errorDescription: String? {
        switch self {
        case .appleFoundationGenerationFailed(let detail):
            return "Apple Foundation Models generation failed: \(detail)"
        case .appleFoundationModelsUnavailable(let detail):
            return "Apple Foundation Models are not available: \(detail) Choose the OpenRouter provider or run on a supported Apple Intelligence device."
        case .emptyCompletion:
            return "The model provider returned an empty completion."
        case .invalidResponse:
            return "The model provider returned an invalid HTTP response."
        case .outputIncomplete(let preview):
            return "The model provider returned an incomplete JSON object before the response ended, so there is no valid Apple Health extraction to print to stdout. Try again, use a model with a larger output limit, or reduce the input document size. Model output preview: \(preview)"
        case .outputTruncated:
            return "The model provider stopped generation because the response hit the token limit. Try a smaller input document or a model with a larger output limit."
        case .modelProviderAuthenticationFailed:
            return "The hosted model service rejected its credentials. The app configuration must be updated before hosted extraction can be used."
        case .proxyAuthenticationFailed:
            return "The secure model proxy rejected this app build. Update to a build with the current hosted-model configuration."
        case .requestFailed(let statusCode, let message):
            return "Model provider request failed with HTTP \(statusCode): \(message)"
        }
    }
}
