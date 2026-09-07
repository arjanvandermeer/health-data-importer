import Foundation
import Security
import Testing
@testable import HealthDataImporterAppSupport
import HealthDataImporterCore

@MainActor
@Test func ownModelExtractionConfigurationCannotFallBackToManagedOrOtherEndpointKeys() throws {
    let backend = MemoryModelKeychain()
    let store = OwnModelCredentialStore(keychain: backend)
    let configuration = try OwnModelConfiguration(endpoint: "https://models.example/v1/chat/completions", model: "my/model")
    #expect(throws: OwnModelCredentialError.missingKey) { try store.extractionConfiguration(for: configuration) }
    #expect(OwnModelCredentialError.missingKey.errorDescription == "Enter an API key for this server before continuing.")
    try store.save("user-key", for: configuration)
    let extraction = try store.extractionConfiguration(for: configuration)
    #expect(extraction.provider == .openRouter)
    #expect(extraction.endpoint == configuration.endpoint)
    #expect(extraction.model == configuration.model)
    #expect(extraction.apiKey == "user-key")
    #expect(extraction.apiKeySource == "user-keychain")
    #expect(extraction.proxyAuthToken.isEmpty)
    #expect(!extraction.requiresProxy)
    #expect(extraction.promptOverridePath == nil)
    #expect(extraction.hostedAuthentication == .directAPIKey)
    #expect(extraction.tokenizeModelData)
    #expect(try !store.extractionConfiguration(for: configuration, tokenizeModelData: false).tokenizeModelData)
    let changed = try OwnModelConfiguration(endpoint: "https://models.example/v2/chat/completions", model: configuration.model)
    #expect(throws: OwnModelCredentialError.missingKey) { try store.extractionConfiguration(for: changed) }
    backend.readFailure = errSecInteractionNotAllowed
    #expect(throws: OwnModelCredentialError.storageFailure(errSecInteractionNotAllowed)) {
        try store.extractionConfiguration(for: configuration)
    }
}

@Test func ownModelConfigurationNormalizesOnlyEquivalentOrigins() throws {
    let preset = try OwnModelConfiguration.openRouter(model: " vendor/model-v2 ")
    let equivalent = try OwnModelConfiguration(
        endpoint: " HTTPS://OPENROUTER.AI:443/api/v1/chat/completions ", model: "vendor/model-v2"
    )
    #expect(preset == equivalent)
    #expect(preset.model == "vendor/model-v2")
    #expect(preset.endpoint.absoluteString == "https://openrouter.ai/api/v1/chat/completions")
    for endpoint in [
        "https://other.example/api/v1/chat/completions",
        "https://openrouter.ai:8443/api/v1/chat/completions",
        "https://openrouter.ai/other/chat/completions",
        "https://openrouter.ai/api/v1/chat/completions/"
    ] {
        #expect(try OwnModelConfiguration(endpoint: endpoint, model: preset.model).credentialAccount != preset.credentialAccount)
    }
}

@Test func ownModelConfigurationRejectsUnsafeOrIncompleteEndpoints() {
    for endpoint in [
        "http://example.com/v1/chat/completions", "file:///secret", "https:///",
        "https://example.com", "https://example.com/", "https://user:secret@example.com/v1",
        "https://user@example.com/v1", "https://example.com/v1?key=secret",
        "https://example.com/v1#secret", "https://example.com:0/v1",
        "https://example.com:65536/v1", "https://example.com/a b",
        "https://example.com/a\nb", "https://example.com/" + String(repeating: "a", count: 2_048)
    ] {
        #expect(throws: OwnModelConfigurationError.invalidEndpoint) {
            try OwnModelConfiguration(endpoint: endpoint, model: "test-model")
        }
    }
    for model in ["", " \n ", "model\nheader", "model\0suffix", String(repeating: "a", count: 257)] {
        #expect(throws: OwnModelConfigurationError.invalidModel) {
            try OwnModelConfiguration.openRouter(model: model)
        }
    }
}

@Test func ownModelPersistedConfigurationContainsNoCredentialsAndIsRevalidated() throws {
    let configuration = try OwnModelConfiguration.openRouter(model: "test-model")
    let encoded = try JSONEncoder().encode(configuration)
    let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: String])
    #expect(Set(object.keys) == ["endpoint", "model"])
    #expect(try JSONDecoder().decode(OwnModelConfiguration.self, from: encoded) == configuration)
    for endpoint in ["http://example.com/v1", "https://user:secret@example.com/v1"] {
        let data = try JSONSerialization.data(withJSONObject: ["endpoint": endpoint, "model": "test-model"])
        #expect(throws: OwnModelConfigurationError.invalidEndpoint) {
            try JSONDecoder().decode(OwnModelConfiguration.self, from: data)
        }
    }
    let emptyModel = try JSONSerialization.data(withJSONObject: ["endpoint": configuration.endpoint.absoluteString, "model": ""])
    #expect(throws: OwnModelConfigurationError.invalidModel) {
        try JSONDecoder().decode(OwnModelConfiguration.self, from: emptyModel)
    }
    #expect(throws: DecodingError.self) {
        try JSONDecoder().decode(OwnModelConfiguration.self, from: Data("{}".utf8))
    }
}

@MainActor
@Test func ownModelKeysAreEndpointBoundAndDoNotAlterOtherCredentials() throws {
    let backend = MemoryModelKeychain()
    let store = OwnModelCredentialStore(keychain: backend)
    let first = try OwnModelConfiguration.openRouter(model: "first-model")
    let anotherModel = try OwnModelConfiguration.openRouter(model: "another-model")
    let other = try OwnModelConfiguration(endpoint: "https://other.example/v1/chat/completions", model: "first-model")
    #expect(try store.apiKey(for: first) == nil)
    try store.save(" fictional-first-key ", for: first)
    #expect(try store.apiKey(for: anotherModel) == "fictional-first-key")
    #expect(try store.apiKey(for: other) == nil)
    for endpoint in [
        "https://openrouter.ai:8443/api/v1/chat/completions",
        "https://openrouter.ai/other/chat/completions"
    ] {
        let changed = try OwnModelConfiguration(endpoint: endpoint, model: first.model)
        #expect(try store.apiKey(for: changed) == nil)
    }
    try store.save("fictional-other-key", for: other)
    try store.save("fictional-replacement", for: first)
    #expect(try store.apiKey(for: first) == "fictional-replacement")
    #expect(try store.apiKey(for: other) == "fictional-other-key")
    try store.remove(for: first)
    try store.remove(for: first)
    #expect(try store.apiKey(for: first) == nil)
    #expect(try store.apiKey(for: other) == "fictional-other-key")

    for query in backend.queries {
        #expect(query[kSecAttrService as String] as? String == "health-data-importer.own-model.credentials.v1")
        #expect(query[kSecClass as String] as? String == kSecClassGenericPassword as String)
        #expect(query[kSecAttrSynchronizable as String] as? Bool == false)
        #expect(query[kSecAttrAccessGroup as String] == nil)
    }
    for attributes in backend.writes {
        #expect(attributes[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
    }
}

@MainActor
@Test func ownModelKeysFailClosedOnEveryKeychainFailure() throws {
    let backend = MemoryModelKeychain()
    let store = OwnModelCredentialStore(keychain: backend)
    let config = try OwnModelConfiguration.openRouter(model: "test")
    backend.readFailure = errSecInteractionNotAllowed
    #expect(throws: OwnModelCredentialError.storageFailure(errSecInteractionNotAllowed)) {
        try store.apiKey(for: config)
    }
    backend.updateFailure = errSecAuthFailed
    #expect(throws: OwnModelCredentialError.storageFailure(errSecAuthFailed)) {
        try store.save("fictional-key", for: config)
    }
    #expect(backend.addCount == 0)
    backend.updateFailure = nil
    backend.addFailure = errSecDuplicateItem
    #expect(throws: OwnModelCredentialError.storageFailure(errSecDuplicateItem)) {
        try store.save("fictional-key", for: config)
    }
    backend.deleteFailure = errSecAuthFailed
    #expect(throws: OwnModelCredentialError.storageFailure(errSecAuthFailed)) {
        try store.remove(for: config)
    }
    #expect(backend.values.isEmpty)
}

@MainActor
@Test func ownModelKeysRejectInvalidInputAndCorruptStorageWithoutExposingSecrets() throws {
    let backend = MemoryModelKeychain()
    let store = OwnModelCredentialStore(keychain: backend)
    let config = try OwnModelConfiguration.openRouter(model: "test")
    for key in ["", " \n ", "key with spaces", "key\nheader", "key\0suffix", String(repeating: "a", count: 8_193)] {
        #expect(throws: OwnModelCredentialError.invalidKey) { try store.save(key, for: config) }
    }
    #expect(backend.queries.isEmpty)
    for data in [Data(), Data([0xFF]), Data("key\rheader".utf8), Data("   ".utf8), Data(repeating: 65, count: 8_193)] {
        backend.values[config.credentialAccount] = data
        #expect(throws: OwnModelCredentialError.invalidStoredKey) { try store.apiKey(for: config) }
    }
    backend.readSuccessWithoutData = true
    #expect(throws: OwnModelCredentialError.invalidStoredKey) { try store.apiKey(for: config) }
    for error in [OwnModelCredentialError.invalidKey, .invalidStoredKey, .storageFailure(errSecAuthFailed)] {
        #expect(!error.localizedDescription.contains("key\rheader"))
        #expect(!error.localizedDescription.contains(config.endpoint.absoluteString))
    }
    #expect(OwnModelConfigurationError.invalidEndpoint.errorDescription != nil)
    #expect(OwnModelConfigurationError.invalidModel.errorDescription != nil)
}

@MainActor
private final class MemoryModelKeychain: ModelKeychainAccess {
    var values: [String: Data] = [:]
    var queries: [[String: Any]] = []
    var writes: [[String: Any]] = []
    var readFailure: OSStatus?
    var updateFailure: OSStatus?
    var addFailure: OSStatus?
    var deleteFailure: OSStatus?
    var readSuccessWithoutData = false
    var addCount = 0

    func read(_ query: [String: Any]) -> (OSStatus, Data?) {
        queries.append(query)
        #expect(query[kSecReturnData as String] as? Bool == true)
        #expect(query[kSecMatchLimit as String] as? String == kSecMatchLimitOne as String)
        if let readFailure { return (readFailure, nil) }
        if readSuccessWithoutData { return (errSecSuccess, nil) }
        guard let data = values[account(query)] else { return (errSecItemNotFound, nil) }
        return (errSecSuccess, data)
    }

    func add(_ attributes: [String: Any]) -> OSStatus {
        addCount += 1
        queries.append(attributes)
        writes.append(attributes)
        if let addFailure { return addFailure }
        values[account(attributes)] = attributes[kSecValueData as String] as? Data
        return errSecSuccess
    }

    func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus {
        queries.append(query)
        writes.append(attributes)
        if let updateFailure { return updateFailure }
        guard values[account(query)] != nil else { return errSecItemNotFound }
        values[account(query)] = attributes[kSecValueData as String] as? Data
        return errSecSuccess
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        queries.append(query)
        if let deleteFailure { return deleteFailure }
        return values.removeValue(forKey: account(query)) == nil ? errSecItemNotFound : errSecSuccess
    }

    private func account(_ query: [String: Any]) -> String { query[kSecAttrAccount as String] as! String }
}
