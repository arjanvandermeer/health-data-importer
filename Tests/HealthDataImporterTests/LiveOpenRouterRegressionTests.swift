import Foundation
import Testing
@testable import HealthDataImporterCore

@Test func liveOpenRouterSamplePDFRegression() async throws {
    guard ProcessInfo.processInfo.environment["LIVE_OPENROUTER_REGRESSION_TESTS"] == "1" else {
        return
    }

    let configuration = EnvLoader.loadLLMConfiguration()
    guard !configuration.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        Issue.record("Set OPENROUTER_API_KEY or a local .env before running live OpenRouter regression tests.")
        return
    }

    let sampleURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent("Samples/dummy_health_report_out_of_range.pdf")
    let document = try DocumentReader.importDocument(from: sampleURL)
    let rawExtraction = try await LLMClient().extractAppleHealthData(
        from: document,
        configuration: configuration
    )
    let identity = IdentityValidationReport(
        decision: .unableToVerify,
        extractedPatient: .init(name: nil, dateOfBirth: nil),
        activeUser: .init(
            localAccountFullName: nil,
            contactsMeCardName: nil,
            contactsMeCardDateOfBirth: nil,
            contactsStatus: "not tested in live regression",
            healthKitDateOfBirth: nil,
            healthKitStatus: "not tested in live regression"
        ),
        checks: [],
        reasons: []
    )

    let output = try HealthKitValidator.validate(
        rawLLMResponse: rawExtraction,
        identityValidation: identity
    )

    #expect(output.validation.summary.totalObservations >= 5)
    #expect(output.validation.summary.accepted >= 3)
    #expect(output.validation.summary.rejected >= 1)
    #expect(output.validation.observations.contains { observation in
        observation.name == "Temperature"
            && observation.decision == .accept
            && observation.date != nil
            && !observation.reasons.contains("Missing observation date.")
    })
    #expect(output.validation.observations.contains { observation in
        observation.name == "Height"
            && observation.decision == .reject
            && observation.reasons.contains { $0.contains("outside plausible range") }
    })
}
