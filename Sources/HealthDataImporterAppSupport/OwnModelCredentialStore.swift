import Foundation
import Security
import HealthDataImporterCore

@MainActor
protocol ModelKeychainAccess {
    func read(_ query: [String: Any]) -> (OSStatus, Data?)
    func add(_ attributes: [String: Any]) -> OSStatus
    func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus
    func delete(_ query: [String: Any]) -> OSStatus
}

@MainActor
private struct SystemModelKeychainAccess: ModelKeychainAccess {
    func read(_ query: [String: Any]) -> (OSStatus, Data?) {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result as? Data)
    }

    func add(_ attributes: [String: Any]) -> OSStatus {
        SecItemAdd(attributes as CFDictionary, nil)
    }

    func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus {
        SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        SecItemDelete(query as CFDictionary)
    }
}

/// Device-local credentials. No fallback to managed credentials or another endpoint.
@MainActor
public final class OwnModelCredentialStore {
    private let keychain: any ModelKeychainAccess

    public convenience init() { self.init(keychain: SystemModelKeychainAccess()) }

    init(keychain: any ModelKeychainAccess) { self.keychain = keychain }

    public func extractionConfiguration(
        for configuration: OwnModelConfiguration,
        tokenizeModelData: Bool = true
    ) throws -> LLMConfiguration {
        guard let key = try apiKey(for: configuration) else { throw OwnModelCredentialError.missingKey }
        return LLMConfiguration(
            apiKey: key,
            model: configuration.model,
            apiKeySource: "user-keychain",
            endpoint: configuration.endpoint,
            tokenizeModelData: tokenizeModelData,
            hostedAuthentication: .directAPIKey
        )
    }

    public func save(_ apiKey: String, for configuration: OwnModelConfiguration) throws {
        let key = try Self.validatedAPIKey(apiKey)
        let query = query(for: configuration)
        let attributes: [String: Any] = [
            kSecValueData as String: Data(key.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let updated = keychain.update(query, attributes: attributes)
        if updated == errSecItemNotFound {
            let added = keychain.add(query.merging(attributes) { _, new in new })
            guard added == errSecSuccess else { throw OwnModelCredentialError.storageFailure(added) }
        } else if updated != errSecSuccess {
            throw OwnModelCredentialError.storageFailure(updated)
        }
    }

    static func validatedAPIKey(_ apiKey: String) throws -> String {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.utf8.count <= 8_192,
              !key.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.union(.whitespacesAndNewlines).contains($0)
              }) else {
            throw OwnModelCredentialError.invalidKey
        }
        return key
    }

    public func apiKey(for configuration: OwnModelConfiguration) throws -> String? {
        var query = query(for: configuration)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let (status, data) = keychain.read(query)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw OwnModelCredentialError.storageFailure(status) }
        guard let data, let value = String(data: data, encoding: .utf8), !value.isEmpty,
              data.count <= 8_192,
              !value.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.union(.whitespacesAndNewlines).contains($0)
              }) else {
            throw OwnModelCredentialError.invalidStoredKey
        }
        return value
    }

    public func remove(for configuration: OwnModelConfiguration) throws {
        let status = keychain.delete(query(for: configuration))
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw OwnModelCredentialError.storageFailure(status)
        }
    }

    private func query(for configuration: OwnModelConfiguration) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "health-data-importer.own-model.credentials.v1",
            kSecAttrAccount as String: configuration.credentialAccount,
            kSecAttrSynchronizable as String: false
        ]
    }
}

public enum OwnModelCredentialError: Error, LocalizedError, Equatable {
    case missingKey
    case invalidKey
    case invalidStoredKey
    case storageFailure(Int32)

    public var errorDescription: String? {
        switch self {
        case .missingKey: "Enter an API key for this server before continuing."
        case .invalidKey: "Enter a valid API key."
        case .invalidStoredKey: "The saved API key could not be read. Please enter it again."
        case .storageFailure: "The API key could not be accessed securely. Unlock this device and try again."
        }
    }
}
