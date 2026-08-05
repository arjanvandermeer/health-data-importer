import Foundation

#if canImport(FoundationModels)
import FoundationModels

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
enum AppleFoundationAvailability {
    static func requireAvailable(_ model: SystemLanguageModel) throws {
        guard model.isAvailable else {
            throw LLMClientError.appleFoundationModelsUnavailable(
                "SystemLanguageModel.default is \(description(for: model.availability))."
            )
        }
    }

    static func description(for availability: SystemLanguageModel.Availability) -> String {
        switch availability {
        case .available:
            return "available"
        case .unavailable(let reason):
            return "unavailable: \(description(for: reason))"
        @unknown default:
            return "unavailable for an unknown reason"
        }
    }

    static func description(for reason: SystemLanguageModel.Availability.UnavailableReason) -> String {
        switch reason {
        case .appleIntelligenceNotEnabled:
            return "Apple Intelligence is not enabled"
        case .deviceNotEligible:
            return "this device is not eligible"
        case .modelNotReady:
            return "the local model is not ready"
        @unknown default:
            return "unknown reason"
        }
    }
}
#endif
