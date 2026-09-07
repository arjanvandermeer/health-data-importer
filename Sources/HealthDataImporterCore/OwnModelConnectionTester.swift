import Foundation

/// Exercises extraction on fictional data only, without accessing user documents or identity stores.
public struct OwnModelConnectionTester: Sendable {
    private let factory: ModelProviderFactory

    public init() { factory = ModelProviderFactory() }
    init(provider: any HealthDataModelProvider) { factory = ModelProviderFactory(providerOverride: provider) }

    public func test(configuration: LLMConfiguration) async throws {
        guard configuration.provider == .openRouter,
              configuration.hostedAuthentication == .directAPIKey,
              !configuration.requiresProxy, configuration.promptOverridePath == nil else {
            throw OwnModelConnectionError.invalidConfiguration
        }
        do {
            try Task.checkCancellation()
            let document = Self.document
            _ = try PromptInjectionValidator.validate(document: document, policy: .blockSuspiciousContent)
            let extraction = try await ExtractionPipeline(providerFactory: factory).extract(from: document, configuration: configuration)
            try Task.checkCancellation()
            let response = try SourceDatePolicy.apply(to: extraction.response, source: document.text)
            let catalog = try HealthKitMetricCatalog.load()
            let output = try SourceEvidenceVerifier(catalog: catalog).validate(
                HealthKitValidator(catalog: catalog).validate(response: response, identityValidation: Self.noIdentityAccess),
                source: document.text
            )
            let observations = output.validation.observations
            guard observations.count == 2,
                  observations.allSatisfy({ $0.decision == .accept && $0.date == "2026-07-01" && $0.sourceEvidence != nil }),
                  observations.contains(where: { $0.appleHealthKey == "HKQuantityTypeIdentifier.height" && $0.value == "178" && $0.unit == "cm" }),
                  observations.contains(where: { $0.appleHealthKey == "HKQuantityTypeIdentifier.bodyMass" && $0.value == "72" && $0.unit == "kg" }) else {
                throw OwnModelConnectionError.unsupportedResponse
            }
            try Task.checkCancellation()
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as OwnModelConnectionError {
            throw error
        } catch {
            throw OwnModelConnectionError.failed(AnalysisFailureDescription(error: error))
        }
    }

    static let source = "01 July 2026 Height: 178 cm\n01 July 2026 Weight: 72 kg"

    private static var document: ImportedDocument {
        ImportedDocument(
            url: URL(fileURLWithPath: "/connection-test.html"), fileName: "connection-test.html", documentType: "html",
            text: source, originalCharacterCount: source.count, visibleCharacterCount: source.count, wasTruncated: false
        )
    }

    private static let noIdentityAccess = IdentityValidationReport(
        decision: .unableToVerify, extractedPatient: .init(name: nil, dateOfBirth: nil),
        activeUser: ActiveUserIdentity(
            localAccountFullName: nil, contactsMeCardName: nil, contactsMeCardDateOfBirth: nil,
            contactsStatus: "Not accessed", healthKitDateOfBirth: nil, healthKitStatus: "Not accessed"
        ), checks: [], reasons: []
    )
}

public enum OwnModelConnectionError: Error, LocalizedError, Equatable {
    case invalidConfiguration
    case unsupportedResponse
    case failed(AnalysisFailureDescription)

    public var errorDescription: String? {
        switch self {
        case .invalidConfiguration: "Choose a user-owned hosted configuration without a prompt override to test this connection."
        case .unsupportedResponse: "The server did not return the expected source-verified test measurements. Check the model and structured-output support."
        case .failed(let detail): detail.message
        }
    }
}
