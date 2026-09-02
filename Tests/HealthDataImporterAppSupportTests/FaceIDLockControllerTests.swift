import Foundation
import HealthDataImporterAppSupport
import Testing

@MainActor
@Test func faceIDRequirementEnablesOnlyAfterSuccessfulAuthentication() async {
    let (settings, cleanup) = makeFaceIDSettings()
    defer { cleanup() }
    let authenticator = FaceIDAuthenticatorStub(results: [true])
    let controller = FaceIDLockController(settings: settings, authenticator: authenticator)

    await controller.setRequirement(true)

    #expect(settings.requireFaceID)
    #expect(!controller.isLocked)
    #expect(controller.failureMessage == nil)
    #expect(authenticator.authenticationReasons == ["Enable Face ID to protect your health data."])
}

@MainActor
@Test func cancelledFaceIDAuthenticationLeavesRequirementDisabled() async {
    let (settings, cleanup) = makeFaceIDSettings()
    defer { cleanup() }
    let controller = FaceIDLockController(
        settings: settings,
        authenticator: FaceIDAuthenticatorStub(results: [false])
    )

    await controller.setRequirement(true)

    #expect(!settings.requireFaceID)
    #expect(!controller.isLocked)
    #expect(controller.failureMessage == "Face ID was not enabled. Try again when you're ready.")
}

@MainActor
@Test func unavailableFaceIDCannotBeEnabled() async {
    let (settings, cleanup) = makeFaceIDSettings()
    defer { cleanup() }
    let reason = "Face ID isn't available on this device."
    let authenticator = FaceIDAuthenticatorStub(
        availability: .unavailable(reason: reason),
        results: []
    )
    let controller = FaceIDLockController(settings: settings, authenticator: authenticator)

    await controller.setRequirement(true)

    #expect(!settings.requireFaceID)
    #expect(controller.failureMessage == reason)
    #expect(authenticator.authenticationReasons.isEmpty)
}

@MainActor
@Test func enabledFaceIDLocksOnInactivityAndRequiresAuthenticationToRevealData() async {
    let (settings, cleanup) = makeFaceIDSettings()
    defer { cleanup() }
    settings.requireFaceID = true
    let authenticator = FaceIDAuthenticatorStub(results: [false, true, true])
    let controller = FaceIDLockController(settings: settings, authenticator: authenticator)

    #expect(controller.isLocked)
    #expect(!(await controller.unlockIfNeeded()))
    #expect(controller.isLocked)

    #expect(await controller.unlockIfNeeded())
    #expect(!controller.isLocked)

    controller.lockForPrivacy()
    #expect(controller.isLocked)

    #expect(await controller.unlockIfNeeded())
    controller.enterBackground()
    #expect(controller.isLocked)
}

@MainActor
@Test func disablingFaceIDImmediatelyRemovesTheLock() async {
    let (settings, cleanup) = makeFaceIDSettings()
    defer { cleanup() }
    settings.requireFaceID = true
    let controller = FaceIDLockController(
        settings: settings,
        authenticator: FaceIDAuthenticatorStub(results: [])
    )

    await controller.setRequirement(false)

    #expect(!settings.requireFaceID)
    #expect(!controller.isLocked)
}

@MainActor
@Test func successfulAuthenticationCannotRevealDataAfterEnteringBackground() async {
    let (settings, cleanup) = makeFaceIDSettings()
    defer { cleanup() }
    settings.requireFaceID = true
    let authenticator = DeferredFaceIDAuthenticator()
    let controller = FaceIDLockController(settings: settings, authenticator: authenticator)

    let authentication = Task { await controller.unlockIfNeeded() }
    await Task.yield()
    #expect(controller.isAuthenticating)

    controller.enterBackground()
    authenticator.resolve(with: true)

    #expect(!(await authentication.value))
    #expect(controller.isLocked)
    #expect(!controller.isAuthenticating)
}

@MainActor
@Test func disabledFaceIDIgnoresLifecycleLockingAndNeedsNoAuthentication() async {
    let (settings, cleanup) = makeFaceIDSettings()
    defer { cleanup() }
    let authenticator = FaceIDAuthenticatorStub(results: [])
    let controller = FaceIDLockController(settings: settings, authenticator: authenticator)

    controller.lockForPrivacy()
    controller.enterBackground()

    #expect(await controller.unlockIfNeeded())
    #expect(!controller.isLocked)
    #expect(authenticator.authenticationReasons.isEmpty)
}

@MainActor
@Test func lockedAppStaysLockedWhenFaceIDBecomesUnavailable() async {
    let (settings, cleanup) = makeFaceIDSettings()
    defer { cleanup() }
    settings.requireFaceID = true
    let authenticator = FaceIDAuthenticatorStub(results: [])
    let controller = FaceIDLockController(settings: settings, authenticator: authenticator)
    let reason = "Face ID is temporarily unavailable."
    authenticator.availability = .unavailable(reason: reason)

    #expect(!(await controller.unlockIfNeeded()))
    #expect(controller.isLocked)
    #expect(controller.failureMessage == reason)
    #expect(authenticator.authenticationReasons.isEmpty)
}

@MainActor
@Test func duplicateRequestsDoNotStartAnotherAuthentication() async {
    let (settings, cleanup) = makeFaceIDSettings()
    defer { cleanup() }
    settings.requireFaceID = true
    let authenticator = DeferredFaceIDAuthenticator()
    let controller = FaceIDLockController(settings: settings, authenticator: authenticator)
    let authentication = Task { await controller.unlockIfNeeded() }
    await Task.yield()

    await controller.setRequirement(true)
    #expect(!(await controller.unlockIfNeeded()))
    #expect(authenticator.authenticationCount == 1)

    authenticator.resolve(with: true)
    #expect(await authentication.value)
}

@MainActor
private func makeFaceIDSettings() -> (ImportSettingsStore, () -> Void) {
    let suiteName = "FaceIDLockControllerTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    return (
        ImportSettingsStore(defaults: defaults),
        { defaults.removePersistentDomain(forName: suiteName) }
    )
}

@MainActor
private final class FaceIDAuthenticatorStub: FaceIDAuthenticating {
    var availability: FaceIDAvailability
    private var results: [Bool]
    private(set) var authenticationReasons: [String] = []

    init(
        availability: FaceIDAvailability = .available,
        results: [Bool]
    ) {
        self.availability = availability
        self.results = results
    }

    func authenticate(reason: String) async -> Bool {
        authenticationReasons.append(reason)
        guard !results.isEmpty else {
            return false
        }
        return results.removeFirst()
    }
}

@MainActor
private final class DeferredFaceIDAuthenticator: FaceIDAuthenticating {
    let availability = FaceIDAvailability.available
    private var continuation: CheckedContinuation<Bool, Never>?
    private(set) var authenticationCount = 0

    func authenticate(reason: String) async -> Bool {
        authenticationCount += 1
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func resolve(with result: Bool) {
        continuation?.resume(returning: result)
        continuation = nil
    }
}
