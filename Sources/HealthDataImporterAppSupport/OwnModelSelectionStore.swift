import Foundation
import HealthDataImporterCore
import Observation

/// Persists only the selected endpoint/model. Credentials are resolved afresh from Keychain.
@MainActor
@Observable
public final class OwnModelSelectionStore {
    public private(set) var isEnabled: Bool
    public private(set) var configuration: OwnModelConfiguration?

    public struct Resolution: Sendable {
        public let configuration: LLMConfiguration?
        public let failure: ImportWorkflowFailure?
    }

    private struct Selection: Codable {
        let isEnabled: Bool
        let configuration: OwnModelConfiguration?
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let key: String
    @ObservationIgnored private let credentials: OwnModelCredentialStore

    public init(
        defaults: UserDefaults = .standard,
        key: String = "health-data-importer.own-model.selection.v1",
        credentials: OwnModelCredentialStore = OwnModelCredentialStore()
    ) {
        self.defaults = defaults
        self.key = key
        self.credentials = credentials
        if defaults.object(forKey: key) == nil {
            isEnabled = false
            configuration = nil
        } else if let data = defaults.data(forKey: key),
                  let selection = try? JSONDecoder().decode(Selection.self, from: data) {
            isEnabled = selection.isEnabled
            configuration = selection.configuration
        } else {
            // Corrupt persisted selection must not activate an unrelated provider.
            isEnabled = true
            configuration = nil
        }
    }

    /// The setup controller requires consent and a successful current-draft connection test.
    public func save(using setup: OwnModelSetupController) throws {
        let configuration = try setup.save()
        try persist(Selection(isEnabled: true, configuration: configuration))
    }

    /// Explicitly select the existing Apple/managed configuration without deleting the saved key.
    public func disable() throws {
        try persist(Selection(isEnabled: false, configuration: configuration))
    }

    public func enable() throws {
        guard let configuration else { throw OwnModelSelectionError.setupRequired }
        _ = try credentials.extractionConfiguration(for: configuration)
        try persist(Selection(isEnabled: true, configuration: configuration))
    }

    /// A failed Keychain removal leaves selection intact so the user can retry.
    public func remove() throws {
        if let configuration { try credentials.remove(for: configuration) }
        defaults.removeObject(forKey: key)
        configuration = nil
        isEnabled = false
    }

    public func resolve(
        tokenizeModelData: Bool,
        allowManagedHostedModel: Bool = true,
        existingConfiguration: () -> LLMConfiguration
    ) -> Resolution {
        guard isEnabled else {
            let existing = existingConfiguration()
            guard allowManagedHostedModel || existing.provider == .appleFoundation else {
                return unavailable("Hosted models are disabled in this build. Select an on-device model or configure your own model in Settings.")
            }
            return Resolution(configuration: existing, failure: nil)
        }
        guard let configuration else {
            return unavailable(OwnModelSelectionError.setupRequired.localizedDescription)
        }
        do {
            return Resolution(configuration: try credentials.extractionConfiguration(
                for: configuration, tokenizeModelData: tokenizeModelData
            ), failure: nil)
        } catch {
            return unavailable((error as? OwnModelCredentialError)?.localizedDescription
                ?? "The model could not be configured securely. Open Settings and try again.")
        }
    }

    private func unavailable(_ message: String) -> Resolution {
        Resolution(configuration: nil, failure: .init(title: "Model unavailable", message: message))
    }

    private func persist(_ selection: Selection) throws {
        let data = try JSONEncoder().encode(selection)
        defaults.set(data, forKey: key)
        configuration = selection.configuration
        isEnabled = selection.isEnabled
    }
}

public enum OwnModelSelectionError: Error, LocalizedError {
    case setupRequired

    public var errorDescription: String? {
        "Configure and test your model in Settings before importing."
    }
}
