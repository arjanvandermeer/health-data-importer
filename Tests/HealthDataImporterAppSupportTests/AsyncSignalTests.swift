import Foundation
import Testing

@Test func boundedSignalWaitAcceptsAnAlreadyDeliveredSignal() async {
    let signal = AsyncSignal()
    await signal.signal()
    #expect(await signal.wait(timeout: 0))
}

@Test func boundedSignalWaitRejectsAMissingSignalAtAnExpiredDeadline() async {
    let signal = AsyncSignal()
    let pauses = LockedCounter()
    #expect(await signal.wait(timeout: 0, pause: { pauses.increment() }) == false)
    #expect(pauses.value == 0)
}

@Test func boundedSignalWaitExpiresAfterAnInjectedClockAdvance() async {
    let signal = AsyncSignal()
    let uptime = LockedUptimeSequence([0, 0, 2])
    let pauses = LockedCounter()
    #expect(await signal.wait(timeout: 1, uptime: { uptime.next() }, pause: {
        pauses.increment()
    }) == false)
    #expect(pauses.value == 1)
}

@Test func boundedSignalWaitObservesASignalDuringItsPause() async {
    let signal = AsyncSignal()
    #expect(await signal.wait(timeout: 1, pause: { await signal.signal() }))
}

@Test func boundedSignalWaitStopsForAnAlreadyCancelledTask() async {
    let signal = AsyncSignal()
    let task = Task {
        try? await Task.sleep(for: .seconds(30))
        return await signal.wait(timeout: 1, pause: {
            Issue.record("A cancelled signal wait must not keep polling.")
        })
    }
    task.cancel()
    #expect(await task.value == false)
}

@Test func boundedSignalWaitStopsWhenItsPauseFails() async {
    enum PauseFailure: Error { case stopped }
    let signal = AsyncSignal()
    #expect(await signal.wait(timeout: 1, pause: { throw PauseFailure.stopped }) == false)
}

@Test(arguments: [-1.0, .infinity, .nan])
func boundedSignalWaitRejectsInvalidTimeouts(timeout: TimeInterval) async {
    let signal = AsyncSignal()
    let pauses = LockedCounter()
    #expect(await signal.wait(timeout: timeout, pause: { pauses.increment() }) == false)
    #expect(pauses.value == 0)
}
