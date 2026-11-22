import Foundation
import Testing
@testable import HealthDataImporterCore

@Test func workbookReliabilityRequiresEveryExactAssociationButNotModelOrdering() {
    let rows = workbookOracleRows()
    #expect(HostedWorkbookRegression.findings(in: rows).isEmpty)
    #expect(HostedWorkbookRegression.findings(in: rows.reversed()).isEmpty)
    #expect(!HostedWorkbookRegression.findings(in: Array(rows.dropLast())).isEmpty)
    #expect(!HostedWorkbookRegression.findings(in: rows + [rows[0]]).isEmpty)
    var duplicate = rows
    duplicate[1] = rows[0]
    #expect(HostedWorkbookRegression.findings(in: duplicate).contains("measurement_associations"))
}

@Test func workbookReliabilityRejectsAlteredValuesUnitsDatesTimesAndEvidence() {
    let mutations: [String: Any] = [
        "appleHealthKey": "HKQuantityTypeIdentifier.height", "value": "79",
        "unit": "mg/dL", "date": "2025-07-01", "time": "20:00:00Z", "decision": "reject",
        "sourceEvidence": ["occurrenceID": ""]
    ]
    for (key, value) in mutations {
        var rows = workbookOracleRows()
        rows[0][key] = value
        #expect(!HostedWorkbookRegression.findings(in: rows).isEmpty, "Must reject changed \(key)")
    }
    for value: Any in [NSNull(), "NaN", "infinity", 70] {
        var rows = workbookOracleRows()
        rows[0]["value"] = value
        #expect(!HostedWorkbookRegression.findings(in: rows).isEmpty)
    }
    var reusedEvidence = workbookOracleRows()
    reusedEvidence[1]["sourceEvidence"] = reusedEvidence[0]["sourceEvidence"]
    #expect(HostedWorkbookRegression.findings(in: reusedEvidence).contains("source_occurrence_count"))
}

@Test(.enabled(
    if: ProcessInfo.processInfo.environment["LIVE_HOSTED_WORKBOOK_TESTS"] == "1",
    "Paid workbook catalog regression is opt-in: LIVE_HOSTED_WORKBOOK_TESTS=1."
))
func liveHostedWorkbookCatalogRegression() async throws {
    let base = EnvLoader.loadLLMConfiguration(
        sourceFilePath: ProcessInfo.processInfo.environment["LIVE_MODEL_CONFIG_SOURCE"]
    )
    try HostedWorkbookRegression.requireCredentials(base)
    let plan = try HostedCatalogTrialPlan(
        runs: ProcessInfo.processInfo.environment["LIVE_HOSTED_CATALOG_RUNS"],
        models: try HostedCatalogTrialPlan.selectedModels(
            ProcessInfo.processInfo.environment["LIVE_WORKBOOK_MODEL"],
            catalog: HostedImportModel.allCases.map { try #require($0.modelID) }
        ),
        documents: ["synthetic-thirty-row-workbook"]
    )
    print("WORKBOOK PLAN: \(plan.trials.count) trials; no retries or replacements")
    for trial in plan.trials { print("PLANNED: \(trial.label)") }
    let results = await runHostedCatalogTrials(plan) { trial in
        try await HostedWorkbookRegression.evaluate(configuration: LLMConfiguration(
            apiKey: base.apiKey, proxyAuthToken: base.proxyAuthToken, model: trial.model,
            apiKeySource: base.apiKeySource, endpoint: base.endpoint, promptOverridePath: base.promptOverridePath
        ))
    }
    for result in results {
        print("WORKBOOK TRIAL \(result.trial.label), latency=\(result.duration), findings=\(result.findings), cost=unavailable")
    }
    print("WORKBOOK SUMMARY: \(results.count) trials, \(results.filter { $0.findings.isEmpty }.count) passed, \(results.filter { !$0.findings.isEmpty }.count) failed")
    #expect(results.allSatisfy { $0.findings.isEmpty }, "Every predeclared workbook trial must pass; failures are retained above.")
}

@Test func workbookReliabilityPreflightRequiresCredentialsWithoutSendingRequests() throws {
    let direct = LLMConfiguration(apiKey: "", model: "test", apiKeySource: "none")
    #expect(throws: HostedWorkbookRegression.ConfigurationError.missingCredentials) {
        try HostedWorkbookRegression.requireCredentials(direct)
    }
    let proxy = URL(string: "https://proxy.example/v1/chat/completions")!
    #expect(throws: HostedWorkbookRegression.ConfigurationError.missingCredentials) {
        try HostedWorkbookRegression.requireCredentials(.init(apiKey: " ", proxyAuthToken: " ", model: "test", apiKeySource: "none", endpoint: proxy))
    }
    try HostedWorkbookRegression.requireCredentials(.init(apiKey: "fictional", model: "test", apiKeySource: "test"))
    try HostedWorkbookRegression.requireCredentials(.init(apiKey: "", proxyAuthToken: "fictional", model: "test", apiKeySource: "test", endpoint: proxy))
    try HostedWorkbookRegression.requireCredentials(.init(apiKey: "fictional", model: "test", apiKeySource: "test", endpoint: proxy))
}

private func workbookOracleRows() -> [[String: Any]] {
    var rows: [[String: Any]] = []
    for index in 0..<30 {
        for metric in 0..<2 {
            let value = metric == 0 ? Double(700 + index) / 10 : Double(45 + index % 10) / 10
            var row: [String: Any] = [:]
            row["appleHealthKey"] = metric == 0 ? "HKQuantityTypeIdentifier.bodyMass" : "HKQuantityTypeIdentifier.bloodGlucose"
            row["value"] = String(value)
            row["unit"] = metric == 0 ? "kg" : "mmol/L"
            row["decision"] = "accept"
            row["date"] = String(format: "2026-07-%02d", 1 + index / 2)
            row["time"] = index.isMultiple(of: 2) ? "08:00:00Z" : "20:00:00Z"
            row["sourceEvidence"] = ["occurrenceID": "row-\(index)-metric-\(metric)"]
            rows.append(row)
        }
    }
    return rows
}
