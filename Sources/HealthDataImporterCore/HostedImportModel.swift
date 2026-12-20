import Foundation

/// Raw values are persisted independently of availability so upgrades never substitute a model.
public struct HostedImportModel: RawRepresentable, CaseIterable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }

    public static let gemini = Self(rawValue: "gemini")
    public static let gemini38Flash = Self(rawValue: "gemini-3.8-flash")
    public static let claudeSonnet5 = Self(rawValue: "claude-sonnet-5")
    public static let claudeSonnet55 = Self(rawValue: "claude-sonnet-5.5")
    public static let gpt54 = Self(rawValue: "gpt-5.4")
    public static let gpt6Luna = Self(rawValue: "gpt-6-luna")
    public static let gpt61Sol = Self(rawValue: "gpt-6.1-sol")
    public static let o3Mini = Self(rawValue: "o3-mini")
    public static let scaleDownExtract = Self(rawValue: "scaledown-extract")
    public static let cloudflareClairic = Self(rawValue: "cloudflare-clairic")
    public static let allCases: [Self] = [
        .gemini, .gemini38Flash,
        .claudeSonnet5, .claudeSonnet55,
        .gpt54, .gpt6Luna, .gpt61Sol, .o3Mini, .scaleDownExtract, .cloudflareClairic
    ]

    public var modelID: String? {
        switch self {
        case .gemini: "google/gemini-2.5-flash-lite"
        case .gemini38Flash: "google/gemini-3.8-flash"
        case .claudeSonnet5: "anthropic/claude-sonnet-5"
        case .claudeSonnet55: "anthropic/claude-sonnet-5.5"
        case .gpt54: "openai/gpt-5.4"
        case .gpt6Luna: "openai/gpt-6-luna"
        case .gpt61Sol: "openai/gpt-6.1-sol"
        case .o3Mini: "openai/o3-mini"
        case .scaleDownExtract: "scaledown/extract"
        case .cloudflareClairic: "cloudflare/clairic"
        default: nil
        }
    }

    public var displayName: String {
        switch self {
        case .gemini: "Gemini 2.5 Flash-Lite"
        case .gemini38Flash: "Gemini 3.8 Flash"
        case .claudeSonnet5: "Claude Sonnet 5"
        case .claudeSonnet55: "Claude Sonnet 5.5"
        case .gpt54: "GPT-5.4"
        case .gpt6Luna: "GPT-6 Luna"
        case .gpt61Sol: "GPT-6.1 Sol"
        case .o3Mini: "o3 Mini"
        case .scaleDownExtract: "ScaleDown Extract"
        case .cloudflareClairic: "Cloudflare Clairic"
        default: "Unavailable model"
        }
    }

    public var version: String? {
        switch self {
        case .gemini: "2.5"
        case .gemini38Flash: "3.8"
        case .claudeSonnet5: "5"
        case .claudeSonnet55: "5.5"
        case .gpt54: "5.4"
        case .gpt6Luna: "6"
        case .gpt61Sol: "6.1"
        case .o3Mini: "o3"
        default: nil
        }
    }

    public var intendedUse: String {
        switch self {
        case .gemini: "Economy option for straightforward reports"
        case .gemini38Flash: "Fast current-generation option for complex reports"
        case .claudeSonnet5: "Candidate for narrative-heavy reports"
        case .claudeSonnet55: "Updated candidate for narrative-heavy reports"
        case .gpt54: "Candidate for complex, multi-date reports"
        case .gpt6Luna: "Economy option for high-volume extraction"
        case .gpt61Sol: "Candidate for demanding, document-heavy reports"
        case .o3Mini: "Legacy reasoning option for structured reports"
        case .scaleDownExtract: "Source-span text extraction (alpha)"
        case .cloudflareClairic: "Typed, source-backed extraction (alpha)"
        default: "Choose an available model in Settings"
        }
    }

    public var stability: String { modelID == nil ? "unavailable" : usesExtractionsAPI ? "alpha" : "versioned" }

    var usesExtractionsAPI: Bool { self == .scaleDownExtract || self == .cloudflareClairic }

    // Exact canonical slugs verified against OpenRouter's Models API on 2026-11-22.
    var canonicalExtractionModelID: String? {
        switch self {
        case .scaleDownExtract: "scaledown/extract-20260928"
        case .cloudflareClairic: "cloudflare/clairic-20261029"
        default: nil
        }
    }

    public static func find(modelID: String) -> Self? {
        allCases.first { $0.modelID == modelID }
    }

    // Verified against OpenRouter's supported_parameters. Do not require unsupported sampling knobs.
    var supportsSampling: Bool { self == .gemini || self == .gemini38Flash }
    var supportsSeed: Bool {
        switch self {
        case .gemini, .gemini38Flash, .gpt54, .gpt6Luna, .gpt61Sol:
            true
        default:
            false
        }
    }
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
