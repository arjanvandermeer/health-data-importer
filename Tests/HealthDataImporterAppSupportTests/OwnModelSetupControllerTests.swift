import Foundation
@testable import HealthDataImporterCore
import Security
import Testing
@testable import HealthDataImporterAppSupport

@MainActor
@Test func ownDiscoveryRequiresFreshConsentWithoutAModelAndNeverVerifiesSetup() async throws {
    let keychain = SetupKeychain()
    let controller = OwnModelSetupController(credentials: OwnModelCredentialStore(keychain: keychain), fetchCatalog: { key in
        #expect(key == "fictional-key")
        return [.init(id: "fictional/model", name: "Fictional")]
    }) { _ in Issue.record("Discovery must not run extraction") }
    #expect(controller.supportsDiscovery)
    #expect(throws: OwnModelCredentialError.invalidKey) { try controller.catalogConsentRequest() }
    controller.apiKey = "fictional-key"
    let consent = try controller.catalogConsentRequest()
    #expect(consent.message.contains("https://openrouter.ai/api/v1/models/user"))
    #expect(consent.message.contains("No documents"))
    #expect(controller.model.isEmpty)
    try await controller.discoverModels(after: consent)
    #expect(controller.discoveredModels.map(\.id) == ["fictional/model"])
    #expect(!controller.canSave && !controller.hasDestinationAndBillingConsent)
    #expect(keychain.writes == 0 && !controller.isDiscovering)
    controller.model = "fictional/model"
    #expect(controller.discoveredModels.isEmpty)
    await #expect(throws: OwnModelSetupError.consentRequired) { try await controller.discoverModels(after: consent) }
    controller.endpoint = "https://custom.example/v1/chat/completions"
    #expect(!controller.supportsDiscovery && controller.apiKey.isEmpty)
    #expect(throws: OwnModelSetupError.discoveryUnsupported) { try controller.catalogConsentRequest() }
}

@MainActor
@Test func ownDiscoveryIgnoresLateResultsAndDoesNotExposeFailures() async throws {
    for edit in [true, false] {
        let probe = SetupProbe()
        let controller = OwnModelSetupController(credentials: OwnModelCredentialStore(keychain: SetupKeychain()), fetchCatalog: { _ in
            try await probe.test(LLMConfiguration(apiKey: "fictional", model: "fictional", apiKeySource: "test"))
            return [.init(id: "stale/model", name: "Stale")]
        }) { _ in }
        controller.apiKey = "fictional-key"
        let consent = try controller.catalogConsentRequest()
        let run = Task { try await controller.discoverModels(after: consent) }
        await probe.waitUntilStarted()
        #expect(controller.isDiscovering)
        await #expect(throws: OwnModelSetupError.testInProgress) { try await controller.discoverModels(after: consent) }
        if edit { controller.apiKey = "changed-key" } else { controller.cancel() }
        await probe.finish()
        await #expect(throws: CancellationError.self) { try await run.value }
        #expect(controller.discoveredModels.isEmpty && !controller.isDiscovering)
    }
    for error: any Error in [NSError(domain: "secret-key-private-response", code: 1), OwnModelCatalogError.authentication, URLError(.cancelled)] {
        let controller = OwnModelSetupController(credentials: OwnModelCredentialStore(keychain: SetupKeychain()), fetchCatalog: { _ in throw error }) { _ in }
        controller.apiKey = "fictional-key"
        do { try await controller.discoverModels(after: controller.catalogConsentRequest()); Issue.record("Expected failure") } catch {}
        #expect(!controller.isDiscovering && !controller.canSave)
        #expect(!(controller.discoveryFailure ?? "").contains("secret-key-private-response"))
    }
    let empty = OwnModelSetupController(credentials: OwnModelCredentialStore(keychain: SetupKeychain()), fetchCatalog: { _ in [] }) { _ in }
    empty.apiKey = "fictional-key"
    try await empty.discoverModels(after: empty.catalogConsentRequest())
    #expect(empty.discoveryFailure?.contains("No compatible models") == true)
    let other = setupController(SetupKeychain(), SetupProbe())
    await #expect(throws: OwnModelSetupError.consentRequired) { try await other.discoverModels(after: empty.catalogConsentRequest()) }
    let cancelled = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        try await empty.discoverModels(after: empty.catalogConsentRequest())
    }
    await #expect(throws: CancellationError.self) { try await cancelled.value }
    #expect(OwnModelSetupError.discoveryUnsupported.errorDescription != nil)
    #expect(OwnModelSetupError.discoveryFailed.errorDescription != nil)
}

@MainActor
@Test func ownSetupRequiresConsentAndSuccessBeforePersistingCredentials() async throws {
    _ = OwnModelSetupController()
    let keychain = SetupKeychain()
    let probe = SetupProbe()
    let controller = setupController(keychain, probe)
    #expect(controller.endpoint == "https://openrouter.ai/api/v1/chat/completions")
    #expect(controller.disclosure.contains(controller.endpoint))
    #expect(controller.disclosure.contains("billing"))
    #expect(controller.disclosure.contains("fictional"))
    await #expect(throws: OwnModelSetupError.consentRequired) { try await controller.testConnection() }
    #expect(throws: OwnModelSetupError.testRequired) { try controller.save() }
    try controller.confirmDestinationAndBilling(controller.consentRequest())
    let run = Task { try await controller.testConnection() }
    await probe.waitUntilStarted()
    #expect(controller.state == .testing)
    #expect(keychain.writes == 0)
    await #expect(throws: OwnModelSetupError.testInProgress) { try await controller.testConnection() }
    await probe.finish()
    try await run.value
    #expect(controller.canSave)
    let request = try #require(await probe.request)
    #expect(request.apiKey == "fictional-key")
    #expect(request.proxyAuthToken.isEmpty && !request.requiresProxy)
    #expect(request.hostedAuthentication == .directAPIKey)
    #expect(request.tokenizeModelData && request.promptOverridePath == nil)
    let saved = try controller.save()
    #expect(saved.model == "vendor/model")
    #expect(keychain.writes == 1)
    #expect(keychain.savedKey == Data("fictional-key".utf8))
    #expect(controller.apiKey.isEmpty && !controller.canSave)
    #expect(!controller.hasDestinationAndBillingConsent)
}

@MainActor
@Test func ownSetupDraftEditsRevokeConsentAndVerifiedState() async throws {
    for field in ["endpoint", "model", "key"] {
        let keychain = SetupKeychain()
        let probe = SetupProbe()
        let controller = setupController(keychain, probe)
        try controller.confirmDestinationAndBilling(controller.consentRequest())
        let run = Task { try await controller.testConnection() }
        await probe.waitUntilStarted()
        await probe.finish()
        try await run.value
        // Identical assignments do not discard a successful test.
        let endpoint = controller.endpoint, model = controller.model, key = controller.apiKey
        controller.endpoint = endpoint; controller.model = model; controller.apiKey = key
        #expect(controller.canSave)
        switch field {
        case "endpoint":
            controller.endpoint = "https://other.example/v1/chat/completions"
            #expect(controller.apiKey.isEmpty)
        case "model": controller.model = "another/model"
        default: controller.apiKey = "replacement-key"
        }
        #expect(controller.state == .idle && !controller.hasDestinationAndBillingConsent)
        #expect(throws: OwnModelSetupError.testRequired) { try controller.save() }
        #expect(keychain.writes == 0)
    }
}

@MainActor
@Test func ownSetupIgnoresStaleResponsesAfterEditsOrCancellation() async throws {
    for edit in [true, false] {
        let keychain = SetupKeychain()
        let probe = SetupProbe()
        let controller = setupController(keychain, probe)
        try controller.confirmDestinationAndBilling(controller.consentRequest())
        let run = Task { try await controller.testConnection() }
        await probe.waitUntilStarted()
        if edit { controller.model = "another/model" } else { controller.cancel() }
        await probe.finish() // Deliberately simulate a server that ignores cancellation.
        await #expect(throws: CancellationError.self) { try await run.value }
        #expect(controller.state == .idle && !controller.canSave)
        #expect(keychain.writes == 0)
        if !edit { #expect(controller.apiKey.isEmpty) }
    }
}

@MainActor
@Test func ownSetupLateResponseCannotReplaceNewerTest() async throws {
    let keychain = SetupKeychain()
    let oldProbe = SetupProbe(), newProbe = SetupProbe()
    let controller = OwnModelSetupController(credentials: OwnModelCredentialStore(keychain: keychain)) { request in
        try await (request.model == "old/model" ? oldProbe : newProbe).test(request)
    }
    controller.model = "old/model"
    controller.apiKey = "fictional-key"
    try controller.confirmDestinationAndBilling(controller.consentRequest())
    let oldRun = Task { try await controller.testConnection() }
    await oldProbe.waitUntilStarted()
    controller.model = "new/model"
    try controller.confirmDestinationAndBilling(controller.consentRequest())
    let newRun = Task { try await controller.testConnection() }
    await newProbe.waitUntilStarted()
    await oldProbe.finish()
    await #expect(throws: CancellationError.self) { try await oldRun.value }
    #expect(controller.state == .testing && !controller.canSave)
    await newProbe.finish()
    try await newRun.value
    #expect(controller.canSave)
    #expect(try controller.save().model == "new/model")
}

@MainActor
@Test func ownSetupAlreadyCancelledTaskDoesNotContactProvider() async throws {
    let keychain = SetupKeychain(), probe = SetupProbe()
    let controller = setupController(keychain, probe)
    try controller.confirmDestinationAndBilling(controller.consentRequest())
    let run = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        try await controller.testConnection()
    }
    await #expect(throws: CancellationError.self) { try await run.value }
    #expect(await probe.request == nil)
    #expect(controller.state == .idle && keychain.writes == 0)
}

@MainActor
@Test func ownSetupCannotAcceptDisclosureFromAnOlderDraftOrAnotherController() throws {
    let controller = setupController(SetupKeychain(), SetupProbe())
    let consent = try controller.consentRequest()
    #expect(consent.message == controller.disclosure)
    controller.model = "changed/model"
    #expect(throws: OwnModelSetupError.consentRequired) { try controller.confirmDestinationAndBilling(consent) }
    let other = setupController(SetupKeychain(), SetupProbe())
    #expect(throws: OwnModelSetupError.consentRequired) { try other.confirmDestinationAndBilling(consent) }
    #expect(!controller.hasDestinationAndBillingConsent && !other.hasDestinationAndBillingConsent)
}

@MainActor
@Test func ownSetupParentCancellationCannotVerifyDraft() async throws {
    let keychain = SetupKeychain()
    let probe = SetupProbe()
    let controller = setupController(keychain, probe)
    try controller.confirmDestinationAndBilling(controller.consentRequest())
    let run = Task { try await controller.testConnection() }
    await probe.waitUntilStarted()
    run.cancel()
    await probe.finish()
    await #expect(throws: CancellationError.self) { try await run.value }
    #expect(controller.state == .idle && !controller.canSave)
    #expect(keychain.writes == 0)
}

@MainActor
@Test func ownSetupSafeErrorsInvalidDraftsAndKeychainFailures() async throws {
    let keychain = SetupKeychain()
    let probe = SetupProbe()
    let controller = setupController(keychain, probe)
    controller.endpoint = "http://insecure.example/v1"
    #expect(throws: OwnModelConfigurationError.invalidEndpoint) { try controller.consentRequest() }
    controller.endpoint = "https://custom.example/v1/chat/completions"
    #expect(throws: OwnModelCredentialError.invalidKey) { try controller.consentRequest() }
    controller.apiKey = "fictional-key"
    for failure: any Error in [
        NSError(domain: "private-api-key-and-response", code: 1),
        OwnModelConnectionError.unsupportedResponse,
        URLError(.cancelled)
    ] {
        try controller.confirmDestinationAndBilling(controller.consentRequest())
        let run = Task { try await controller.testConnection() }
        await probe.waitUntilStarted()
        await probe.finish(failure)
        do { try await run.value; Issue.record("Expected failed test") } catch {}
        #expect(!controller.canSave)
        #expect(!String(describing: controller.state).contains("private-api-key-and-response"))
    }
    try controller.confirmDestinationAndBilling(controller.consentRequest())
    let run = Task { try await controller.testConnection() }
    await probe.waitUntilStarted()
    await probe.finish()
    try await run.value
    keychain.failure = errSecInteractionNotAllowed
    #expect(throws: OwnModelCredentialError.storageFailure(errSecInteractionNotAllowed)) { try controller.save() }
    #expect(controller.canSave)
    #expect(keychain.savedKey == nil)
    controller.cancel()
    for error in [OwnModelSetupError.consentRequired, .testInProgress, .testRequired, .testFailed] {
        #expect(error.errorDescription != nil)
    }
}

@MainActor
private func setupController(_ keychain: SetupKeychain, _ probe: SetupProbe) -> OwnModelSetupController {
    let controller = OwnModelSetupController(credentials: OwnModelCredentialStore(keychain: keychain)) {
        try await probe.test($0)
    }
    controller.model = "vendor/model"
    controller.apiKey = "fictional-key"
    return controller
}

private actor SetupProbe {
    var request: LLMConfiguration?
    private var completion: CheckedContinuation<Void, Error>?
    private var started: CheckedContinuation<Void, Never>?
    func test(_ request: LLMConfiguration) async throws {
        self.request = request
        try await withCheckedThrowingContinuation { continuation in
            completion = continuation
            started?.resume(); started = nil
        }
    }
    func waitUntilStarted() async {
        if completion != nil { return }
        await withCheckedContinuation { started = $0 }
    }
    func finish(_ error: (any Error)? = nil) {
        let continuation = completion
        completion = nil
        if let error { continuation?.resume(throwing: error) } else { continuation?.resume() }
    }
}

@MainActor
private final class SetupKeychain: ModelKeychainAccess {
    var writes = 0
    var savedKey: Data?
    var failure: OSStatus?
    func read(_ query: [String: Any]) -> (OSStatus, Data?) {
        Issue.record("Setup must not read or reuse an existing key")
        return (errSecItemNotFound, nil)
    }
    func add(_ attributes: [String: Any]) -> OSStatus {
        writes += 1
        savedKey = attributes[kSecValueData as String] as? Data
        return errSecSuccess
    }
    func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus {
        failure ?? errSecItemNotFound
    }
    func delete(_ query: [String: Any]) -> OSStatus {
        Issue.record("Draft cancellation must not delete saved credentials")
        return errSecSuccess
    }
}
