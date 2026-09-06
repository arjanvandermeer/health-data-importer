import Foundation
import Testing
@testable import HealthDataImporterCore

#if os(macOS)
@Test func sampleMatcherAllowsAdditionalSourceBackedMeasurements() {
    #expect(sourceSupportsObservationName("Hemoglobin", sourceText: "Hemoglobin 14.2 g/dL"))
    #expect(sourceSupportsObservationName("Body Mass", sourceText: "Weight 78 kg"))
    #expect(!sourceSupportsObservationName("Blood glucose", sourceText: "Total cholesterol 5.4 mmol/L"))
}

@Test(.enabled(if: liveModelRegressionTestsEnabled, "Live model regression is disabled unless LIVE_MODEL_REGRESSION_TESTS=1."))
func liveModelNormalSampleRegression() async throws {
    let configuration = EnvLoader.loadLLMConfiguration()
    guard configuration.provider != .openRouter
        || !configuration.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else {
        throw LiveRegressionConfigurationError.missingOpenRouterAPIKey
    }

    let runs = max(1, Int(ProcessInfo.processInfo.environment["LIVE_OPENROUTER_RUNS"] ?? "1") ?? 1)
    let expectation = try TestFixtures.sampleExpectation("dummy_health_report.expected.json")
    let document = try DocumentReader.importDocument(
        from: TestFixtures.sampleURL(expectation.document)
    )

    for run in 1...runs {
        let extraction = try await runLiveModelRequest {
            try await LLMClient().extractAppleHealthData(from: document, configuration: configuration)
        }
        try assertLiveExtraction(
            extraction,
            matches: expectation,
            documentText: document.text,
            run: run
        )
    }
}

@Test(.enabled(if: liveModelRegressionTestsEnabled, "Live model regression is disabled unless LIVE_MODEL_REGRESSION_TESTS=1."))
func liveModelOutOfRangeSampleRegression() async throws {
    let configuration = EnvLoader.loadLLMConfiguration()
    guard configuration.provider != .openRouter
        || !configuration.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else {
        throw LiveRegressionConfigurationError.missingOpenRouterAPIKey
    }

    let expectation = try TestFixtures.sampleExpectation("dummy_health_report_out_of_range.expected.json")
    let document = try DocumentReader.importDocument(from: TestFixtures.sampleURL(expectation.document))
    let rawExtraction = try await runLiveModelRequest {
        try await LLMClient().extractAppleHealthData(from: document, configuration: configuration)
    }
    try assertLiveExtraction(
        rawExtraction,
        matches: expectation,
        documentText: document.text,
        run: 1
    )
}

private var liveModelRegressionTestsEnabled: Bool {
    ProcessInfo.processInfo.environment["LIVE_MODEL_REGRESSION_TESTS"] == "1"
        || ProcessInfo.processInfo.environment["LIVE_OPENROUTER_REGRESSION_TESTS"] == "1"
}

private enum LiveRegressionConfigurationError: LocalizedError {
    case missingOpenRouterAPIKey

    var errorDescription: String? {
        "OPENROUTER_API_KEY is required when live OpenRouter regression tests are enabled."
    }
}

private func assertLiveExtraction(
    _ rawExtraction: String,
    matches expectation: SampleExpectation,
    documentText: String,
    run: Int
) throws {
    let data = try #require(rawExtraction.data(using: .utf8))
    let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let summary = try #require(root["sourceSummary"] as? [String: Any])
    let patient = try #require(root["patient"] as? [String: Any])
    let clinician = try #require(root["clinician"] as? [String: Any])
    let organization = try #require(root["organization"] as? [String: Any])
    let observations = try #require(root["observations"] as? [[String: Any]])

    #expect(summary["inferredPrimaryDate"] as? String == expectation.primaryDate)
    #expect(patient["name"] as? String == expectation.patient.name)
    #expect(patient["dateOfBirth"] as? String == expectation.patient.dateOfBirth)
    #expect(clinician["name"] as? String == expectation.clinicianName)
    #expect(organization["name"] as? String == expectation.organizationName)
    #expect(
        observations.count >= expectation.requiredObservations.count,
        "Live run \(run) emitted \(observations.count) observations; expected at least \(expectation.requiredObservations.count)."
    )

    for observation in observations {
        let name = try #require(observation["name"] as? String)
        let value = try #require(observation["value"] as? String)
        let unit = observation["unit"] as? String
        let sourceText = try #require(observation["sourceText"] as? String)

        #expect(
            documentText.contains(sourceText),
            "Live run \(run) source text for \(name) was not an exact quote from the document."
        )
        #expect(
            sourceText.contains(value) && unit.map(sourceText.contains) != false,
            "Live run \(run) source text for \(name) did not contain its value or supplied unit."
        )
        #expect(
            sourceSupportsObservationName(name, sourceText: sourceText),
            "Live run \(run) source text did not support the observation name \(name)."
        )
    }

    for expected in expectation.requiredObservations {
        let actual = try #require(observations.first { observation in
            observation["name"] as? String == expected.name
                && observation["value"] as? String == expected.value
                && observation["unit"] as? String == expected.unit
        }, "Live run \(run) omitted or changed \(expected.name) \(expected.value) \(expected.unit).")

        #expect(actual["appleHealthCategory"] as? String == expected.appleHealthCategory)
        #expect(actual["date"] as? String == expectation.primaryDate)
        let actualSourceText = try #require(
            actual["sourceText"] as? String,
            "Live run \(run) omitted source text for \(expected.name)."
        )
        #expect(
            expected.sourceText.contains(actualSourceText)
                && actualSourceText.contains(expected.value)
                && actualSourceText.contains(expected.unit),
            "Live run \(run) did not preserve a value-and-unit source quote for \(expected.name)."
        )
    }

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

    #expect(output.validation.summary.totalObservations >= expectation.requiredObservations.count)
    #expect(output.validation.summary.accepted >= expectation.requiredAccepted.count)
    #expect(output.validation.summary.rejected >= expectation.requiredRejected.count)
    #expect(output.validation.summary.unsupported >= expectation.requiredUnsupported.count)

    for expected in expectation.requiredAccepted {
        let actual = try #require(output.validation.observations.first {
            $0.name == expected.name && $0.value == expected.value && $0.unit == expected.unit
        })
        #expect(actual.decision == .accept)
        #expect(actual.appleHealthKey == expected.appleHealthKey)
    }

    for expected in expectation.requiredRejected {
        let actual = try #require(output.validation.observations.first {
            $0.name == expected.name && $0.value == expected.value && $0.unit == expected.unit
        })
        #expect(actual.decision == .reject)
        #expect(actual.appleHealthKey == expected.appleHealthKey)
        #expect(actual.reasons.contains { $0.localizedCaseInsensitiveContains(expected.reasonContains ?? "") })
    }

    for expected in expectation.requiredUnsupported {
        let actual = try #require(output.validation.observations.first {
            $0.name == expected.name && $0.value == expected.value && $0.unit == expected.unit
        })
        #expect(actual.decision == .unsupported)
        #expect(actual.appleHealthKey == nil)
    }
}

private func sourceSupportsObservationName(_ name: String, sourceText: String) -> Bool {
    let normalizedName = normalizeEvidence(name)
    let normalizedSource = normalizeEvidence(sourceText)
    let aliases: [String: [String]] = [
        "body mass": ["weight"],
        "heart rate": ["pulse"],
        "resting heart rate": ["resting pulse"],
        "blood glucose": ["glucose", "blood sugar"],
        "step count": ["steps"],
        "dietary energy": ["calories", "energy consumed"],
        "dietary water": ["water", "water intake"],
        "activity": ["runs", "brisk walks"],
        "hemoglobin a1c": ["hba1c"],
        "sleep": ["hours average", "late bedtime"]
    ]

    return normalizedSource.contains(normalizedName)
        || aliases[normalizedName, default: []].contains { normalizedSource.contains($0) }
}

private func normalizeEvidence(_ value: String) -> String {
    value.lowercased()
        .replacingOccurrences(of: #"[^a-z0-9%]+"#, with: " ", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
}
#endif
