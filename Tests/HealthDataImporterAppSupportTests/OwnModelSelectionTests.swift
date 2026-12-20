import Foundation
import HealthDataImporterCore
import Security
import Testing
@testable import HealthDataImporterAppSupport

@MainActor
@Test func disabledManagedHostingRejectsStaleSelectionButPreservesAppleAndOwnModels() async throws {
    let fixture = SelectionFixture()
    defer { fixture.clean() }
    let store = fixture.store()
    let hosted = LLMConfiguration(apiKey: "", model: "hosted", apiKeySource: "test")
    let rejected = store.resolve(tokenizeModelData: true, allowManagedHostedModel: false) { hosted }
    #expect(rejected.configuration == nil)
    #expect(rejected.failure?.message.contains("disabled in this build") == true)
    #expect(store.resolve(tokenizeModelData: true, allowManagedHostedModel: true) { hosted }.configuration == hosted)
    let apple = LLMConfiguration(provider: .appleFoundation, apiKey: "", model: "apple-foundation", apiKeySource: "on-device")
    #expect(store.resolve(tokenizeModelData: false, allowManagedHostedModel: false) { apple }.configuration == apple)
    let vision = LLMConfiguration(provider: .appleVision, apiKey: "", model: "apple-vision", apiKeySource: "on-device")
    let local = store.resolve(tokenizeModelData: false, allowManagedHostedModel: false) { vision }
    #expect(local.configuration == vision)
    #expect(local.failure == nil)
    try await fixture.save(store)
    let own = store.resolve(tokenizeModelData: false, allowManagedHostedModel: false) {
        Issue.record("A user-owned model must not resolve shared hosting")
        return hosted
    }
    #expect(own.failure == nil)
    #expect(own.configuration?.apiKey == "fictional-secret")
    #expect(own.configuration?.hostedAuthentication == .directAPIKey)
    #expect(own.configuration?.tokenizeModelData == false)
}

@MainActor
@Test func ownSelectionPersistsOnlyMetadataAndResolvesFreshEndpointBoundKeys() async throws {
    let fixture = SelectionFixture()
    defer { fixture.clean() }
    let store = fixture.store()
    try await fixture.save(store)
    let data = try #require(fixture.defaults.data(forKey: "selection"))
    let text = String(decoding: data, as: UTF8.self)
    #expect(!text.contains("fictional-secret"))
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    let metadata = try #require(object["configuration"] as? [String: Any])
    #expect(metadata["model"] as? String == "vendor/model")
    #expect(Set(metadata.keys) == ["endpoint", "model"])
    let restored = fixture.store()
    #expect(restored.isEnabled && restored.configuration == store.configuration)
    var fallbackCalls = 0
    for tokenize in [true, false] {
        let result = restored.resolve(tokenizeModelData: tokenize) {
            fallbackCalls += 1
            return appSupportTestConfiguration
        }
        #expect(result.failure == nil)
        #expect(result.configuration?.apiKey == "fictional-secret")
        #expect(result.configuration?.hostedAuthentication == .directAPIKey)
        #expect(result.configuration?.proxyAuthToken == "")
        #expect(result.configuration?.tokenizeModelData == tokenize)
    }
    fixture.backend.values.removeAll()
    let missing = restored.resolve(tokenizeModelData: true) {
        fallbackCalls += 1
        return appSupportTestConfiguration
    }
    #expect(missing.configuration == nil && missing.failure != nil)
    #expect(fallbackCalls == 0)
}

@MainActor
@Test func ownSelectionSaveRequiresVerifiedSetupAndDoesNotActivateOnKeychainFailure() async throws {
    let fixture = SelectionFixture()
    defer { fixture.clean() }
    let store = fixture.store()
    let setup = fixture.setup()
    #expect(throws: OwnModelSetupError.testRequired) { try store.save(using: setup) }
    #expect(!store.isEnabled && fixture.defaults.object(forKey: "selection") == nil)
    try setup.confirmDestinationAndBilling(setup.consentRequest())
    try await setup.testConnection()
    fixture.backend.writeFailure = errSecInteractionNotAllowed
    #expect(throws: OwnModelCredentialError.self) { try store.save(using: setup) }
    #expect(!store.isEnabled && store.configuration == nil)
    #expect(fixture.defaults.object(forKey: "selection") == nil)
}

@MainActor
@Test func ownSelectionDisableIsExplicitAndEnableFailsClosedForLockedKeychain() async throws {
    let fixture = SelectionFixture()
    defer { fixture.clean() }
    let store = fixture.store()
    #expect(throws: OwnModelSelectionError.setupRequired) { try store.enable() }
    #expect(store.resolve(tokenizeModelData: true) { appSupportTestConfiguration }.configuration == appSupportTestConfiguration)
    try await fixture.save(store)
    try store.disable()
    #expect(!fixture.store().isEnabled)
    #expect(store.configuration != nil && !fixture.backend.values.isEmpty)
    #expect(store.resolve(tokenizeModelData: true) { appSupportTestConfiguration }.configuration == appSupportTestConfiguration)
    fixture.backend.readFailure = errSecInteractionNotAllowed
    #expect(throws: OwnModelCredentialError.self) { try store.enable() }
    #expect(!store.isEnabled)
    fixture.backend.readFailure = nil
    try store.enable()
    #expect(fixture.store().isEnabled)
    fixture.backend.readFailure = errSecInteractionNotAllowed
    let result = store.resolve(tokenizeModelData: true) {
        Issue.record("Must not fall back while selected credentials are locked")
        return appSupportTestConfiguration
    }
    #expect(result.configuration == nil)
    #expect(result.failure?.message.contains("Unlock") == true)
    #expect(result.failure?.message.contains("fictional-secret") == false)
}

@MainActor
@Test func ownSelectionCorruptPersistenceCannotSilentlySwitchProviders() throws {
    let fixture = SelectionFixture()
    defer { fixture.clean() }
    let invalidValues: [Any] = ["invalid", Data("{}".utf8), Data("{\"isEnabled\":true,\"configuration\":null}".utf8),
        Data("{\"isEnabled\":true,\"configuration\":{\"endpoint\":\"http://bad.test/chat\",\"model\":\"m\"}}".utf8)]
    for value in invalidValues {
        fixture.defaults.set(value, forKey: "selection")
        let store = fixture.store()
        #expect(store.isEnabled)
        let result = store.resolve(tokenizeModelData: true) {
            Issue.record("Corrupt configuration must not fall back")
            return appSupportTestConfiguration
        }
        #expect(result.configuration == nil && result.failure != nil)
        #expect(throws: OwnModelSelectionError.setupRequired) { try store.enable() }
        try store.disable()
        #expect(!fixture.store().isEnabled)
        try store.remove()
        #expect(fixture.defaults.object(forKey: "selection") == nil)
    }
}

@MainActor
@Test func ownSelectionRemovalPreservesRetryOnFailureAndDeletesOnlySelectedEndpoint() async throws {
    let fixture = SelectionFixture()
    defer { fixture.clean() }
    let store = fixture.store()
    try await fixture.save(store)
    fixture.backend.values["https://other.test/chat"] = Data("another-key".utf8)
    fixture.backend.deleteFailure = errSecInteractionNotAllowed
    #expect(throws: OwnModelCredentialError.self) { try store.remove() }
    #expect(store.isEnabled && fixture.store().configuration != nil)
    fixture.backend.deleteFailure = nil
    try store.remove()
    #expect(!store.isEnabled && store.configuration == nil)
    #expect(fixture.defaults.object(forKey: "selection") == nil)
    #expect(fixture.backend.values.count == 1)
    #expect(fixture.backend.values["https://other.test/chat"] != nil)
}

@MainActor
private final class SelectionFixture {
    let suite = "own-selection-tests-\(UUID())"
    let defaults: UserDefaults
    let backend = SelectionKeychain()
    init() { defaults = UserDefaults(suiteName: suite)! }
    func clean() { defaults.removePersistentDomain(forName: suite) }
    func store() -> OwnModelSelectionStore {
        OwnModelSelectionStore(defaults: defaults, key: "selection", credentials: .init(keychain: backend))
    }
    func setup() -> OwnModelSetupController {
        let setup = OwnModelSetupController(credentials: .init(keychain: backend), tester: { _ in })
        setup.model = "vendor/model"
        setup.apiKey = "fictional-secret"
        return setup
    }
    func save(_ store: OwnModelSelectionStore) async throws {
        let setup = setup()
        try setup.confirmDestinationAndBilling(setup.consentRequest())
        try await setup.testConnection()
        try store.save(using: setup)
    }
}

@MainActor
private final class SelectionKeychain: ModelKeychainAccess {
    var values: [String: Data] = [:]
    var readFailure: OSStatus?
    var writeFailure: OSStatus?
    var deleteFailure: OSStatus?
    func read(_ query: [String: Any]) -> (OSStatus, Data?) {
        if let readFailure { return (readFailure, nil) }
        let data = values[query[kSecAttrAccount as String] as! String]
        return (data == nil ? errSecItemNotFound : errSecSuccess, data)
    }
    func add(_ attributes: [String: Any]) -> OSStatus {
        if let writeFailure { return writeFailure }
        values[attributes[kSecAttrAccount as String] as! String] = attributes[kSecValueData as String] as? Data
        return errSecSuccess
    }
    func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus {
        if let writeFailure { return writeFailure }
        let key = query[kSecAttrAccount as String] as! String
        guard values[key] != nil else { return errSecItemNotFound }
        values[key] = attributes[kSecValueData as String] as? Data
        return errSecSuccess
    }
    func delete(_ query: [String: Any]) -> OSStatus {
        if let deleteFailure { return deleteFailure }
        values.removeValue(forKey: query[kSecAttrAccount as String] as! String)
        return errSecSuccess
    }
}
