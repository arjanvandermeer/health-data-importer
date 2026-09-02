import Foundation
import HealthDataImporterCore

public enum ImportTerminalOutcome: String, Hashable, Sendable {
    case succeeded
    case failed
    case duplicate
    case cancelled
    case timedOut = "timed_out"
}

public enum ImportTelemetryEventKind: String, Hashable, Sendable {
    case started = "import_started"
    case stageCompleted = "import_stage_completed"
    case finished = "import_finished"
}

public struct ImportStageMeasurement: Hashable, Sendable {
    public let stage: String
    public let durationMilliseconds: Int64

    public init(stage: String, durationMilliseconds: Int64) {
        self.stage = stage
        self.durationMilliseconds = durationMilliseconds
    }
}

public struct ImportTelemetryEvent: Hashable, Sendable {
    public let kind: ImportTelemetryEventKind
    public let outcome: ImportTerminalOutcome?
    public let durationMilliseconds: Int64
    public let lastStage: String
    public let provider: String
    public let stageMeasurements: [ImportStageMeasurement]

    public init(
        kind: ImportTelemetryEventKind,
        outcome: ImportTerminalOutcome? = nil,
        durationMilliseconds: Int64,
        lastStage: String,
        provider: String,
        stageMeasurements: [ImportStageMeasurement] = []
    ) {
        self.kind = kind
        self.outcome = outcome
        self.durationMilliseconds = durationMilliseconds
        self.lastStage = lastStage
        self.provider = provider
        self.stageMeasurements = stageMeasurements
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

enum ImportPreparationDeadlineOutcome: @unchecked Sendable {
    case prepared(PreparedImportWorkflow)
    case failed(any Error)
    case cancelled
    case timedOut
}

actor ImportPreparationDeadlineRace {
    private var outcome: ImportPreparationDeadlineOutcome?
    private var continuation: CheckedContinuation<ImportPreparationDeadlineOutcome, Never>?

    func wait() async -> ImportPreparationDeadlineOutcome {
        if let outcome { return outcome }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func resolve(_ outcome: ImportPreparationDeadlineOutcome) {
        guard self.outcome == nil else { return }
        self.outcome = outcome
        continuation?.resume(returning: outcome)
        continuation = nil
    }
}
