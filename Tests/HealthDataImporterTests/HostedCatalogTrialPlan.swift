import Foundation

struct HostedCatalogTrial: Equatable {
    let run: Int
    let model: String
    let documentID: String
    var label: String { "run \(run), \(model)/\(documentID)" }
}

struct HostedCatalogTrialPlan {
    enum InvalidPlan: Error { case invalidRuns, invalidCatalog }
    let trials: [HostedCatalogTrial]

    static func selectedModels(_ requested: String?, catalog: [String]) throws -> [String] {
        guard let requested else { return catalog }
        guard !requested.isEmpty, catalog.contains(requested) else {
            throw InvalidPlan.invalidCatalog
        }
        return [requested]
    }

    init(runs rawRuns: String?, models: [String], documents: [String]) throws {
        let raw = rawRuns ?? "1"
        guard raw.range(of: #"^(?:[1-9]|10)$"#, options: .regularExpression) != nil,
              let runs = Int(raw) else { throw InvalidPlan.invalidRuns }
        guard !models.isEmpty, !documents.isEmpty,
              Set(models).count == models.count, Set(documents).count == documents.count,
              !models.contains(""), !documents.contains("") else { throw InvalidPlan.invalidCatalog }
        trials = (1...runs).flatMap { run in
            models.flatMap { model in
                documents.map { HostedCatalogTrial(run: run, model: model, documentID: $0) }
            }
        }
    }
}

struct HostedCatalogTrialResult {
    let trial: HostedCatalogTrial
    let duration: Duration
    let findings: [String]
}

/// Every predeclared trial gets a result; a later success never replaces an earlier failure.
func runHostedCatalogTrials(
    _ plan: HostedCatalogTrialPlan,
    operation: (HostedCatalogTrial) async throws -> [String]
) async -> [HostedCatalogTrialResult] {
    var results: [HostedCatalogTrialResult] = []
    for trial in plan.trials {
        let start = ContinuousClock.now
        let findings: [String]
        do {
            try Task.checkCancellation()
            findings = try await operation(trial)
        } catch {
            findings = ["extraction failed (\(LiveModelFailureDiagnostic(error).message))"]
        }
        results.append(.init(trial: trial, duration: start.duration(to: .now), findings: findings))
    }
    return results
}
