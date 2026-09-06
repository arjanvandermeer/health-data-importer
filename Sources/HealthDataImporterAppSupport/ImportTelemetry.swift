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

private enum ImportDeadlineOutcome<Value: Sendable>: @unchecked Sendable {
    case completed(Value)
    case failed(any Error)
    case cancelled
    case timedOut
}

private actor ImportDeadlineRace<Value: Sendable> {
    private var outcome: ImportDeadlineOutcome<Value>?
    private var continuation: CheckedContinuation<ImportDeadlineOutcome<Value>, Never>?

    func wait() async -> ImportDeadlineOutcome<Value> {
        if let outcome { return outcome }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func resolve(_ outcome: ImportDeadlineOutcome<Value>) {
        guard self.outcome == nil else { return }
        self.outcome = outcome
        continuation?.resume(returning: outcome)
        continuation = nil
    }
}

enum ImportDeadline {
    /// Detached work allows a prompt timeout even when a framework ignores cancellation.
    /// Callers still guard UI updates using the active operation identity.
    static func run<Value: Sendable>(
        timeout: Duration,
        sleep: @escaping @Sendable (Duration) async throws -> Void,
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        let race = ImportDeadlineRace<Value>()
        let work = Task.detached(priority: .userInitiated) {
            do {
                try Task.checkCancellation()
                await race.resolve(.completed(try await operation()))
            } catch is CancellationError {
                await race.resolve(.cancelled)
            } catch {
                await race.resolve(.failed(error))
            }
        }
        let timer = Task.detached {
            do {
                try await sleep(timeout)
                await race.resolve(.timedOut)
            } catch {}
        }
        let outcome = await withTaskCancellationHandler {
            await race.wait()
        } onCancel: {
            work.cancel()
            timer.cancel()
            Task { await race.resolve(.cancelled) }
        }
        work.cancel()
        timer.cancel()
        switch outcome {
        case .completed(let value): return value
        case .failed(let error): throw error
        case .cancelled: throw CancellationError()
        case .timedOut: throw ImportDeadlineExceeded(timeoutSeconds: Int(timeout.components.seconds))
        }
    }
}
