import Foundation
import HealthDataImporterCore

public enum ImportTerminalOutcome: String, Hashable, Sendable {
    case succeeded
    case failed
    case duplicate
    case cancelled
    case timedOut = "timed_out"
}

public struct ImportTelemetryEvent: Hashable, Sendable {
    public let outcome: ImportTerminalOutcome
    public let durationMilliseconds: Int64
    public let lastStage: String
    public let provider: String

    public init(
        outcome: ImportTerminalOutcome,
        durationMilliseconds: Int64,
        lastStage: String,
        provider: String
    ) {
        self.outcome = outcome
        self.durationMilliseconds = durationMilliseconds
        self.lastStage = lastStage
        self.provider = provider
    }
}

struct ImportDeadlineExceeded: LocalizedError, Sendable {
    let timeoutSeconds: Int

    var errorDescription: String? {
        "The import took longer than \(timeoutSeconds / 60) minutes and was cancelled. Try a smaller document or try again."
    }
}

enum ImportDeadlineOutcome: @unchecked Sendable {
    case processed(ProcessedImport)
    case failed(any Error)
    case cancelled
    case timedOut
}

actor ImportDeadlineRace {
    private var outcome: ImportDeadlineOutcome?
    private var continuation: CheckedContinuation<ImportDeadlineOutcome, Never>?

    func wait() async -> ImportDeadlineOutcome {
        if let outcome {
            return outcome
        }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func resolve(_ outcome: ImportDeadlineOutcome) {
        guard self.outcome == nil else {
            return
        }
        self.outcome = outcome
        continuation?.resume(returning: outcome)
        continuation = nil
    }
}
