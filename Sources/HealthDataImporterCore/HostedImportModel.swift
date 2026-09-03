import Foundation

/// Raw values are persisted independently of availability so upgrades never substitute a model.
public struct HostedImportModel: RawRepresentable, CaseIterable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }

    public static let gemini = Self(rawValue: "gemini")
    public static let claudeSonnet5 = Self(rawValue: "claude-sonnet-5")
    public static let gpt54 = Self(rawValue: "gpt-5.4")
    public static let allCases: [Self] = [.gemini, .claudeSonnet5, .gpt54]

    public var modelID: String? {
        switch self {
        case .gemini: "google/gemini-2.5-flash-lite"
        case .claudeSonnet5: "anthropic/claude-sonnet-5"
        case .gpt54: "openai/gpt-5.4"
        default: nil
        }
    }

    public var displayName: String {
        switch self {
        case .gemini: "Gemini 2.5 Flash-Lite"
        case .claudeSonnet5: "Claude Sonnet 5"
        case .gpt54: "GPT-5.4"
        default: "Unavailable model"
        }
    }

    public var version: String? {
        switch self {
        case .gemini: "2.5"
        case .claudeSonnet5: "5"
        case .gpt54: "5.4"
        default: nil
        }
    }

    public var intendedUse: String {
        switch self {
        case .gemini: "Economy option for straightforward reports"
        case .claudeSonnet5: "Candidate for narrative-heavy reports"
        case .gpt54: "Candidate for complex, multi-date reports"
        default: "Choose an available model in Settings"
        }
    }

    public var stability: String { modelID == nil ? "unavailable" : "versioned" }

    public static func find(modelID: String) -> Self? {
        allCases.first { $0.modelID == modelID }
    }

    // Verified against OpenRouter's supported_parameters. Do not require unsupported sampling knobs.
    var supportsSampling: Bool { self == .gemini }
    var supportsSeed: Bool { self == .gemini || self == .gpt54 }
}

public enum HostedModelConfigurationError: LocalizedError {
    case unavailable
    case proxyRequired

    public var errorDescription: String? {
        switch self {
        case .unavailable:
            "The selected remote model is unavailable. Choose an available model in Settings; no substitute was used."
        case .proxyRequired:
            "Remote extraction is not configured in this app build. An authenticated HTTPS proxy is required."
        }
    }
}
