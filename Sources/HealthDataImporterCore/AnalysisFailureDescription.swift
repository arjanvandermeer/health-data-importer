import Foundation

/// Safe presentation of pre-import failures. Never includes provider bodies,
/// model output, URLs, credentials, or arbitrary localized error descriptions.
public struct AnalysisFailureDescription: Hashable, Sendable {
    public let message: String
    public let technicalDetails: String

    public init(error: any Error) {
        switch error {
        case is SpreadsheetReadError:
            message = "This spreadsheet is unreadable or uses unsupported features. Choose an unencrypted XLSX file with values instead of formulas."
            technicalDetails = "Spreadsheet validation failed."
        case VisionDocumentError.unavailable:
            message = "Apple Vision document extraction requires iOS 26 or macOS 26. Choose an available extraction method in Settings."
            technicalDetails = "Vision document recognition unavailable."
        case VisionDocumentError.sourceDisagreement:
            message = "Text recognition disagrees with the PDF's values or units. Review the source or choose another extraction method. No results were accepted."
            technicalDetails = "Vision and PDF source evidence disagree."
        case VisionDocumentError.unrenderablePage:
            message = "A PDF page could not be read safely. Try another copy of the document."
            technicalDetails = "PDF page rendering failed."
        case VisionDocumentError.ambiguousLayout:
            message = "The document's table or date layout is ambiguous. Review the source or choose another extraction method. No results were accepted."
            technicalDetails = "Vision document layout is ambiguous."
        case LLMClientError.modelProviderAuthenticationFailed,
             LLMClientError.proxyAuthenticationFailed,
             LLMClientError.requestFailed(401, _),
             LLMClientError.requestFailed(403, _):
            message = "We couldn’t authenticate with the hosted service. Try again. If this continues, cancel and try later."
            technicalDetails = "Hosted service authentication failed."
        case let error as URLError where error.code == .userAuthenticationRequired:
            message = "We couldn’t authenticate with the hosted service. Try again. If this continues, cancel and try later."
            technicalDetails = "Hosted service authentication failed."
        case LLMClientError.requestFailed(429, _):
            message = "The hosted service is busy or has reached its usage limit. Wait a while before trying again."
            technicalDetails = "Hosted service request failed (HTTP 429)."
        case LLMClientError.requestFailed(let status, _):
            message = "The hosted service couldn’t complete the analysis. Try again later."
            technicalDetails = "Hosted service request failed (HTTP \(status))."
        case LLMClientError.appleFoundationModelsUnavailable:
            message = "On-device analysis is unavailable. Check that Apple Intelligence is enabled and ready on this device."
            technicalDetails = "On-device model unavailable."
        case LLMClientError.appleFoundationGenerationFailed:
            message = "The on-device model couldn’t complete the analysis. Try again."
            technicalDetails = "On-device generation failed."
        case LLMClientError.outputTruncated, LLMClientError.outputIncomplete:
            message = "The model couldn’t finish reading this document. Try again with a smaller document."
            technicalDetails = "Model output incomplete."
        case LLMClientError.unusableCompletion, LLMClientError.invalidResponse:
            message = "The model returned an unusable response. Try again."
            technicalDetails = "Invalid model response."
        case is URLError:
            message = "We couldn’t connect to the analysis service. Check your connection and try again."
            technicalDetails = "Network request failed."
        default:
            message = "We couldn’t safely analyze this document. Check the file and try again."
            technicalDetails = "Document analysis failed."
        }
    }
}
