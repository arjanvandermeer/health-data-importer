import Foundation
import Testing

@Test func hostedWorkbookSelectionIsExactAndDoesNotExpandPaidScope() throws {
    let catalog = ["google/gemini", "openai/gpt"]
    #expect(try HostedCatalogTrialPlan.selectedModels(nil, catalog: catalog) == catalog)
    let selected = try HostedCatalogTrialPlan.selectedModels("google/gemini", catalog: catalog)
    #expect(selected == ["google/gemini"])
    let plan = try HostedCatalogTrialPlan(runs: "5", models: selected, documents: ["workbook"])
    #expect(plan.trials.count == 5)
    #expect(plan.trials.allSatisfy { $0.model == "google/gemini" })
    for invalid in ["", " ", "google/gemini ", "unknown", "google/gemini,openai/gpt", "$(echo injected)"] {
        #expect(throws: HostedCatalogTrialPlan.InvalidPlan.self) {
            try HostedCatalogTrialPlan.selectedModels(invalid, catalog: catalog)
        }
    }
}

@Test func hostedCatalogPlansEveryTrialBeforeExecution() throws {
    let plan = try HostedCatalogTrialPlan(runs: "3", models: ["gemini", "gpt", "claude"], documents: ["normal", "range"])
    #expect(plan.trials.count == 18)
    #expect(plan.trials.first == .init(run: 1, model: "gemini", documentID: "normal"))
    #expect(plan.trials.last == .init(run: 3, model: "claude", documentID: "range"))
    #expect(Set(plan.trials.map(\.label)).count == 18)
    #expect(try HostedCatalogTrialPlan(runs: nil, models: ["m"], documents: ["d"]).trials.count == 1)
    #expect(try HostedCatalogTrialPlan(runs: "10", models: ["m"], documents: ["d"]).trials.count == 10)
}

@Test(arguments: ["", "0", "-1", "11", "999999999999999999999", "1.5", "abc", " 3", "03"])
func hostedCatalogRejectsInvalidTrialCounts(_ value: String) {
    #expect(throws: HostedCatalogTrialPlan.InvalidPlan.self) {
        try HostedCatalogTrialPlan(runs: value, models: ["m"], documents: ["d"])
    }
}

@Test func hostedCatalogRejectsAmbiguousCatalogs() {
    for models in [[], [""], ["m", "m"]] {
        #expect(throws: HostedCatalogTrialPlan.InvalidPlan.self) {
            try HostedCatalogTrialPlan(runs: "1", models: models, documents: ["d"])
        }
    }
    for documents in [[], [""], ["d", "d"]] {
        #expect(throws: HostedCatalogTrialPlan.InvalidPlan.self) {
            try HostedCatalogTrialPlan(runs: "1", models: ["m"], documents: documents)
        }
    }
}

@Test func hostedCatalogRetainsFailedTrialsAndLaterSuccesses() async throws {
    let plan = try HostedCatalogTrialPlan(runs: "3", models: ["m"], documents: ["d"])
    var calls: [Int] = []
    let results = await runHostedCatalogTrials(plan) { trial in
        calls.append(trial.run)
        if trial.run == 1 { throw NSError(domain: "secret-provider-body", code: 12, userInfo: [NSLocalizedDescriptionKey: "secret-key"]) }
        return trial.run == 2 ? ["missing expected synthetic measurement"] : []
    }
    #expect(calls == [1, 2, 3])
    #expect(results.map(\.findings) == [["extraction failed (unclassified_error)"], ["missing expected synthetic measurement"], []])
    #expect(results.allSatisfy { $0.duration >= .zero })
}
