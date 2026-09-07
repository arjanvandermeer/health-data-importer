import Foundation
import HealthDataImporterCore
import Observation

/// Draft-only setup state. Testing never persists a key or changes the active import model.
@MainActor
@Observable
public final class OwnModelSetupController {
    public var endpoint: String {
        didSet {
            guard endpoint != oldValue else { return }
            apiKey = ""
            invalidate()
        }
    }
    public var model: String { didSet { if model != oldValue { invalidate() } } }
    public var apiKey = "" { didSet { if apiKey != oldValue { invalidate() } } }
    public private(set) var hasDestinationAndBillingConsent = false
    public private(set) var state: State = .idle

    public enum State: Equatable {
        case idle, testing, verified
        case failed(String)
    }

    public struct DestinationConsent: Equatable, Sendable {
        public let message: String
        fileprivate let revision: UUID
    }

    @ObservationIgnored private let credentials: OwnModelCredentialStore
    @ObservationIgnored private let tester: @Sendable (LLMConfiguration) async throws -> Void
    @ObservationIgnored private var revision = UUID()
    @ObservationIgnored private var activeTest: Task<Void, Error>?

    public convenience init() {
        self.init(credentials: OwnModelCredentialStore()) {
            try await OwnModelConnectionTester().test(configuration: $0)
        }
    }

    init(
        credentials: OwnModelCredentialStore,
        tester: @escaping @Sendable (LLMConfiguration) async throws -> Void
    ) {
        self.credentials = credentials
        self.tester = tester
        endpoint = "https://openrouter.ai/api/v1/chat/completions"
        model = ""
    }

    public var canSave: Bool { hasDestinationAndBillingConsent && state == .verified }

    public var disclosure: String {
        "Requests go directly to \(endpoint) using your provider account and its billing. "
            + "Test Connection sends fictional measurements and may incur a charge. "
            + "A successful test does not guarantee extraction quality."
    }

    public func consentRequest() throws -> DestinationConsent {
        _ = try configuration()
        _ = try OwnModelCredentialStore.validatedAPIKey(apiKey)
        return DestinationConsent(message: disclosure, revision: revision)
    }

    /// Pass the exact request displayed to the user, after their explicit acceptance.
    public func confirmDestinationAndBilling(_ request: DestinationConsent) throws {
        guard request.revision == revision else { throw OwnModelSetupError.consentRequired }
        hasDestinationAndBillingConsent = true
    }

    public func testConnection() async throws {
        guard hasDestinationAndBillingConsent else { throw OwnModelSetupError.consentRequired }
        guard activeTest == nil else { throw OwnModelSetupError.testInProgress }
        try Task.checkCancellation()
        let configuration = try configuration()
        let key = try OwnModelCredentialStore.validatedAPIKey(apiKey)
        let request = LLMConfiguration(
            apiKey: key, model: configuration.model, apiKeySource: "user-draft",
            endpoint: configuration.endpoint, tokenizeModelData: true, hostedAuthentication: .directAPIKey
        )
        let currentRevision = revision
        let tester = tester
        let task = Task { try await tester(request) }
        activeTest = task
        state = .testing
        do {
            try await withTaskCancellationHandler {
                try await task.value
                try Task.checkCancellation()
            } onCancel: {
                task.cancel()
            }
            // An edited/cancelled draft must never be authorized by an older response.
            guard revision == currentRevision else { throw CancellationError() }
            activeTest = nil
            state = .verified
        } catch {
            guard revision == currentRevision else { throw CancellationError() }
            activeTest = nil
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                state = .idle
                throw CancellationError()
            }
            state = .failed((error as? OwnModelConnectionError)?.localizedDescription
                ?? "The connection test could not be completed. Check the server and try again.")
            throw OwnModelSetupError.testFailed
        }
    }

    public func save() throws -> OwnModelConfiguration {
        guard canSave else { throw OwnModelSetupError.testRequired }
        let configuration = try configuration()
        try credentials.save(apiKey, for: configuration)
        apiKey = ""
        return configuration
    }

    /// Use when the setup screen is dismissed. No credential or settings writes are performed.
    public func cancel() {
        apiKey = ""
        invalidate()
    }

    private func configuration() throws -> OwnModelConfiguration {
        try OwnModelConfiguration(endpoint: endpoint, model: model)
    }

    private func invalidate() {
        revision = UUID()
        activeTest?.cancel()
        activeTest = nil
        hasDestinationAndBillingConsent = false
        state = .idle
    }
}

public enum OwnModelSetupError: Error, LocalizedError {
    case consentRequired, testInProgress, testRequired, testFailed

    public var errorDescription: String? {
        switch self {
        case .consentRequired: "Confirm the destination and provider billing before testing."
        case .testInProgress: "A connection test is already running."
        case .testRequired: "Test the current settings successfully before saving."
        case .testFailed: "The connection test did not pass."
        }
    }
}
