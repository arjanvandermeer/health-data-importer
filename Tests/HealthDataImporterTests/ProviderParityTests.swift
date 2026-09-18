import Foundation
import Testing
@testable import HealthDataImporterCore

#if os(macOS)
@Test func providerParityRecordingsMatchGovernedGoldenReport() throws {
    let suite = try ProviderParitySuite.load()
    let reports = try suite.documents.map { document in
        let imported = try DocumentReader.importDocument(from: document.sourceURL)
        return try ProviderParityHarness.evaluate(document: document, documentText: imported.text)
    }
    let golden = try ProviderParitySuite.loadGoldenReport()
    #expect(golden.schemaVersion == 1)
    #expect(golden.goldenRevision == suite.revision)
    #expect(golden.changeID == suite.changeID)
    #expect(golden.reports == reports)
}

@Test func providerParityReportNamesEveryDifferenceClassPerProvider() throws {
    let suite = try ProviderParitySuite.load()
    let document = try #require(suite.documents.first { $0.id == "normal-report" })
    let imported = try DocumentReader.importDocument(from: document.sourceURL)
    let report = try ProviderParityHarness.evaluate(document: document, documentText: imported.text)
    let summary = report.description

    #expect(summary.contains("added:"))
    #expect(summary.contains("missed:"))
    #expect(summary.contains("changed:"))
    #expect(summary.contains("rejected:"))
    #expect(summary.contains("unsupported:"))
    #expect(summary.contains("[apple-foundation vs openrouter]"))
}

@Test func providerParityReportBlocksMetadataDriftAndUntraceableEvidence() throws {
    let suite = try ProviderParitySuite.load()
    let document = try #require(suite.documents.first { $0.id == "normal-report" })
    let imported = try DocumentReader.importDocument(from: document.sourceURL)
    let recording = try #require(document.recordings.first { $0.provider == "openrouter" })
    let corrupted = ProviderParityRecording(
        provider: recording.provider,
        model: recording.model,
        rawResponse: recording.rawResponse
            .replacingOccurrences(of: "Alex Sample", with: "Wrong Patient")
            .replacingOccurrences(
                of: "Height 178 cm Self-reported",
                with: "Height 178 cm fabricated evidence"
            )
    )
    let report = try ProviderParityHarness.evaluate(
        document: document,
        documentText: imported.text,
        recordings: [corrupted]
    )
    let assessment = try #require(report.providers.first)

    #expect(assessment.metadataChanges.map(\.field).contains("patient.name"))
    #expect(assessment.traceabilityFailures.contains { $0.contains("Height") })
    #expect(report.blockingFindings.count == 2)
}

@Test func providerParityReportTreatsDuplicateProviderRowsAsAddedInsteadOfCrashing() throws {
    let suite = try ProviderParitySuite.load()
    let document = try #require(suite.documents.first { $0.id == "normal-report" })
    let imported = try DocumentReader.importDocument(from: document.sourceURL)
    let recording = try #require(document.recordings.first { $0.provider == "openrouter" })
    let data = try #require(recording.rawResponse.data(using: .utf8))
    var root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    var observations = try #require(root["observations"] as? [[String: Any]])
    observations.append(try #require(observations.first))
    root["observations"] = observations
    let duplicatedData = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
    let duplicated = ProviderParityRecording(
        provider: recording.provider,
        model: recording.model,
        rawResponse: String(decoding: duplicatedData, as: UTF8.self)
    )

    let report = try ProviderParityHarness.evaluate(
        document: document,
        documentText: imported.text,
        recordings: [duplicated]
    )
    #expect(report.providers.first?.added == ["Height | 178 cm"])
}

@Test func providerParityAllowsUnknownUnitsButStillBlocksMissingRequiredAndInventedEvidence() throws {
    let suite = try ProviderParitySuite.load()
    let document = try #require(suite.documents.first { $0.id == "normal-report" })
    let imported = try DocumentReader.importDocument(from: document.sourceURL)
    let recording = try #require(document.recordings.first { $0.provider == "openrouter" })
    let data = Data(recording.rawResponse.utf8)
    let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let original = try #require(root["observations"] as? [[String: Any]])
    let quote = "Sleep 7 hours average; occasional late bedtime"
    #expect(imported.text.contains(quote))
    for variant in ["unknown", "missingRequired", "inventedValue", "inventedUnit"] {
        var modified = root
        var observations = original
        var extra: [String: Any] = [
            "name": "Sleep", "value": "7 hours average", "unit": NSNull(),
            "sourceText": quote, "appleHealthCategory": "other", "date": "2026-07-05"
        ]
        switch variant {
        case "missingRequired": observations[0]["unit"] = NSNull()
        case "inventedValue": extra["value"] = "99 hours"
        case "inventedUnit": extra["unit"] = "kg"
        default: break
        }
        observations.append(extra)
        modified["observations"] = observations
        let report = try ProviderParityHarness.evaluate(
            document: document, documentText: imported.text,
            recordings: [.init(provider: recording.provider, model: recording.model,
                rawResponse: String(decoding: try JSONSerialization.data(withJSONObject: modified), as: UTF8.self))]
        )
        if variant == "unknown" {
            #expect(report.blockingFindings.isEmpty)
        } else {
            #expect(!report.blockingFindings.isEmpty, "Must reject \(variant)")
        }
    }
}

@Test(.enabled(if: liveProviderParityEnabled, Comment(rawValue: liveProviderParityDisabledReason)))
func liveModelProviderParityRegression() async throws {
    let suite = try ProviderParitySuite.load()
    let baseConfiguration = EnvLoader.loadLLMConfiguration()
    let providers = try configuredLiveProviders()
    let runs = max(
        1,
        Int(
            ProcessInfo.processInfo.environment["LIVE_MODEL_RUNS"]
                ?? ProcessInfo.processInfo.environment["LIVE_OPENROUTER_RUNS"]
                ?? "1"
    ) ?? 1
    )
    var providerFailures: [String] = []

    for run in 1...runs {
        for document in suite.documents {
            let imported = try DocumentReader.importDocument(from: document.sourceURL)
            var recordings: [ProviderParityRecording] = []
            for provider in providers {
                let configuration = configuration(baseConfiguration, for: provider)
                do {
                    try requireLiveConfiguration(configuration)
                    let response = try await LLMClient().extractAppleHealthData(
                        from: imported,
                        configuration: configuration
                    )
                    if let outputDirectory = ProcessInfo.processInfo.environment["LIVE_MODEL_OUTPUT_DIRECTORY"] {
                        let directory = URL(fileURLWithPath: outputDirectory, isDirectory: true)
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        try response.write(
                            to: directory.appendingPathComponent("\(provider.rawValue)-\(document.id)-\(run).json"),
                            atomically: true, encoding: .utf8
                        )
                    }
                    recordings.append(
                        ProviderParityRecording(
                            provider: provider.rawValue,
                            model: provider == .openRouter ? configuration.model : "SystemLanguageModel.default",
                            rawResponse: response
                        )
                    )
                } catch {
                    let failure = "run \(run), \(document.id), \(provider.rawValue): \(LiveModelFailureDiagnostic(error).message)"
                    providerFailures.append(failure)
                    print("FAILED: \(failure)")
                }
            }

            guard !recordings.isEmpty else { continue }
            let report = try ProviderParityHarness.evaluate(
                document: document,
                documentText: imported.text,
                recordings: recordings
            )
            print("\nLIVE RUN \(run)\n\(report.description)\n")
            #expect(
                report.blockingFindings.isEmpty,
                "Live run \(run) parity blockers:\n\(report.blockingFindings.joined(separator: "\n"))"
            )
        }
    }
    #expect(
        providerFailures.isEmpty,
        "Live provider failures:\n\(providerFailures.joined(separator: "\n"))"
    )
}

@Test(.enabled(
    if: ProcessInfo.processInfo.environment["LIVE_HOSTED_CATALOG_TESTS"] == "1",
    "Paid hosted catalog regression is opt-in: LIVE_HOSTED_CATALOG_TESTS=1."
))
func liveHostedCatalogRegression() async throws {
    let suite = try ProviderParitySuite.load()
    let base = EnvLoader.loadLLMConfiguration()
    let plan = try HostedCatalogTrialPlan(
        runs: ProcessInfo.processInfo.environment["LIVE_HOSTED_CATALOG_RUNS"],
        models: try HostedImportModel.allCases.map { try #require($0.modelID) },
        documents: suite.documents.map(\.id)
    )
    print("HOSTED CATALOG PLAN: \(plan.trials.count) trials; no retries or replacement trials")
    for trial in plan.trials { print("PLANNED: \(trial.label)") }
    let results = await runHostedCatalogTrials(plan) { trial in
        let modelID = trial.model
        let document = try #require(suite.documents.first { $0.id == trial.documentID })
        let configuration = LLMConfiguration(
            apiKey: base.apiKey, proxyAuthToken: base.proxyAuthToken, model: modelID,
            apiKeySource: base.apiKeySource, endpoint: base.endpoint,
            promptOverridePath: base.promptOverridePath
        )
        try requireLiveConfiguration(configuration)
        let imported = try DocumentReader.importDocument(from: document.sourceURL)
        _ = try PromptInjectionValidator.validate(document: imported)
        let result = try await LLMClient().extractValidatedAppleHealthDataResult(from: imported, configuration: configuration)
        let response = result.content
        if ProcessInfo.processInfo.environment["LIVE_HOSTED_CATALOG_DIAGNOSTICS"] == "1" {
            print("SYNTHETIC INPUT \(trial.label)\n\(result.processingData.modelInput)")
            print("SYNTHETIC RESPONSE \(trial.label)\n\(response)")
        }
        let report = try ProviderParityHarness.evaluate(
            document: document, documentText: imported.text,
            recordings: [ProviderParityRecording(provider: modelID, model: modelID, rawResponse: response)]
        )
        print("HOSTED CATALOG \(trial.label)\n\(report.description)")
        return report.blockingFindings
    }
    for result in results {
        print("HOSTED TRIAL \(result.trial.label), latency=\(result.duration), findings=\(result.findings.count), cost=unavailable")
    }
    let failures = results.flatMap { result in result.findings.map { "\(result.trial.label): \($0)" } }
    print("HOSTED SUMMARY: \(results.count) trials, \(results.filter { $0.findings.isEmpty }.count) passed, \(results.filter { !$0.findings.isEmpty }.count) failed")
    #expect(failures.isEmpty, "Hosted catalog blockers:\n\(failures.joined(separator: "\n"))")
}

@Test(.enabled(if: liveProviderParityEnabled, Comment(rawValue: liveProviderParityDisabledReason)))
func liveModelMultipleMeasurementDates() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("synthetic-multiple-dates.html")
    try """
    <html><body><p>Report date 2026-07-05</p>
    <p>Measurement date 2026-07-01</p><p>Weight 78 kg</p>
    <p>Measurement date 2026-07-02</p><p>Weight 78 kg</p>
    <p>Measurement date unknown</p><p>Weight 79 kg</p></body></html>
    """.write(to: file, atomically: true, encoding: .utf8)
    let document = try DocumentReader.importDocument(from: file)
    let base = EnvLoader.loadLLMConfiguration()
    let runs = max(1, Int(ProcessInfo.processInfo.environment["LIVE_MODEL_RUNS"] ?? "1") ?? 1)
    for _ in 1...runs {
        for provider in try configuredLiveProviders() {
            let config = configuration(base, for: provider)
            try requireLiveConfiguration(config)
            let response = try await LLMClient().extractAppleHealthData(from: document, configuration: config)
            let parsed = try HealthKitResponseParser.parseProviderResponse(response)
            let rows = try #require(parsed.root["observations"]?.foundationValue as? [[String: Any]])
            #expect(rows.count == 3)
            #expect(rows.compactMap { $0["date"] as? String } == ["2026-07-01", "2026-07-02"])
            #expect(rows.compactMap { $0["value"] as? String } == ["78", "78", "79"])
            let ids = rows.compactMap { ($0["sourceEvidence"] as? [String: Any])?["occurrenceID"] as? String }
            #expect(Set(ids).count == 3)
        }
    }
}

private var liveProviderParityEnabled: Bool {
    let environment = ProcessInfo.processInfo.environment
    return environment["LIVE_MODEL_REGRESSION_TESTS"] == "1"
        || environment["LIVE_OPENROUTER_REGRESSION_TESTS"] == "1"
        || environment["LIVE_APPLE_FOUNDATION_REGRESSION_TESTS"] == "1"
}

private let liveProviderParityDisabledReason = "Live provider parity is disabled. Set LIVE_MODEL_REGRESSION_TESTS=1 and LIVE_MODEL_PROVIDERS=openrouter,apple-foundation to enable it."

private func configuredLiveProviders() throws -> [LLMProvider] {
    let environment = ProcessInfo.processInfo.environment
    if let configured = environment["LIVE_MODEL_PROVIDERS"] {
        let providers = try configured.split(separator: ",").map { value -> LLMProvider in
            guard let provider = LLMProvider(configuredValue: String(value)) else {
                throw LiveProviderParityError.invalidProvider(String(value))
            }
            return provider
        }
        guard !providers.isEmpty else {
            throw LiveProviderParityError.noProviders
        }
        return unique(providers)
    }

    var providers: [LLMProvider] = []
    if environment["LIVE_OPENROUTER_REGRESSION_TESTS"] == "1" {
        providers.append(.openRouter)
    }
    if environment["LIVE_APPLE_FOUNDATION_REGRESSION_TESTS"] == "1" {
        providers.append(.appleFoundation)
    }
    if providers.isEmpty, environment["LIVE_MODEL_REGRESSION_TESTS"] == "1" {
        providers.append(EnvLoader.loadLLMConfiguration().provider)
    }
    guard !providers.isEmpty else {
        throw LiveProviderParityError.noProviders
    }
    return unique(providers)
}

private func unique(_ providers: [LLMProvider]) -> [LLMProvider] {
    providers.reduce(into: []) { result, provider in
        if !result.contains(where: { $0 == provider }) {
            result.append(provider)
        }
    }
}

private func configuration(_ base: LLMConfiguration, for provider: LLMProvider) -> LLMConfiguration {
    LLMConfiguration(
        provider: provider,
        apiKey: base.apiKey,
        proxyAuthToken: base.proxyAuthToken,
        model: base.model,
        apiKeySource: base.apiKeySource,
        endpoint: base.endpoint,
        promptOverridePath: base.promptOverridePath
    )
}

private func requireLiveConfiguration(_ configuration: LLMConfiguration) throws {
    guard configuration.provider != .openRouter
        || configuration.endpoint.host?.lowercased() != "openrouter.ai"
        || !configuration.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else {
        throw LiveProviderParityError.missingOpenRouterAPIKey
    }
}

private enum LiveProviderParityError: LocalizedError {
    case invalidProvider(String)
    case missingOpenRouterAPIKey
    case noProviders

    var errorDescription: String? {
        switch self {
        case .invalidProvider(let provider): "Unsupported LIVE_MODEL_PROVIDERS entry: \(provider)"
        case .missingOpenRouterAPIKey: "OPENROUTER_API_KEY is required for direct OpenRouter parity runs."
        case .noProviders: "No live providers were selected."
        }
    }
}
#endif
