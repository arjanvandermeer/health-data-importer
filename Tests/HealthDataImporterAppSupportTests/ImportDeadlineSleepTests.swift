import Foundation
import Testing
@testable import HealthDataImporterAppSupport

private func productionDeadlineSleeper() -> ImportViewModelDependencies.TimeoutSleeper {
    ImportViewModelDependencies(
        process: { _, _, _ in throw CancellationError() },
        archive: { _, _, _ in throw CancellationError() },
        scanStoredFiles: { throw CancellationError() },
        startSecurityScopedAccess: { _ in false },
        stopSecurityScopedAccess: { _ in }
    ).sleep
}

@Test func productionDeadlineSleeperCompletesExpiredDeadline() async throws {
    try await productionDeadlineSleeper()(.zero)
}

@Test func productionDeadlineSleeperCancelsAcrossModuleBoundary() async {
    let sleep = productionDeadlineSleeper()
    await withTaskGroup(of: Void.self) { group in
        for _ in 0..<64 {
            group.addTask {
                let started = AsyncSignal()
                let timer = Task {
                    await started.signal()
                    try await sleep(.seconds(300))
                }
                await started.wait()
                await Task.yield()
                timer.cancel()
                do {
                    try await timer.value
                    Issue.record("Cancelled deadline timer returned successfully.")
                } catch {
                    #expect(error is CancellationError)
                }
            }
        }
    }
}
