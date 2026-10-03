import Foundation
import Testing
@testable import HealthDataImporterCore

@Test func analysisFailureNeverExposesProviderBodiesOrModelOutput() {
    let sensitive = "Bearer private-credential; patient document; https://user:secret@example.test"
    let errors: [any Error] = [
        LLMClientError.requestFailed(401, sensitive), LLMClientError.requestFailed(403, sensitive),
        LLMClientError.requestFailed(429, sensitive), LLMClientError.requestFailed(503, sensitive),
        LLMClientError.modelProviderAuthenticationFailed, LLMClientError.proxyAuthenticationFailed,
        LLMClientError.appleFoundationGenerationFailed(sensitive),
        LLMClientError.appleFoundationModelsUnavailable(sensitive),
        LLMClientError.outputIncomplete(sensitive), LLMClientError.outputTruncated,
        LLMClientError.unusableCompletion(.init(reason: .emptyContent, finish: .stop)), LLMClientError.invalidResponse,
        URLError(.notConnectedToInternet, userInfo: [NSLocalizedDescriptionKey: sensitive]),
        URLError(.userAuthenticationRequired, userInfo: [NSLocalizedDescriptionKey: sensitive]),
        NSError(domain: sensitive, code: 1, userInfo: [NSLocalizedDescriptionKey: sensitive])
    ]
    for error in errors {
        let result = AnalysisFailureDescription(error: error)
        #expect(!result.message.isEmpty)
        #expect(!result.technicalDetails.isEmpty)
        for text in [result.message, result.technicalDetails] {
            #expect(!text.contains("private-credential"))
            #expect(!text.contains("patient"))
            #expect(!text.contains("secret"))
            #expect(!text.contains("expired"))
        }
    }
    let authentication = AnalysisFailureDescription(error: LLMClientError.requestFailed(401, sensitive))
    #expect(authentication.message == "We couldn’t authenticate with the hosted service. Try again. If this continues, cancel and try later.")
    #expect(AnalysisFailureDescription(error: LLMClientError.requestFailed(503, sensitive)).technicalDetails.contains("503"))
}
