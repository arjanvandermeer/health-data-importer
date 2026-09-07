import Foundation

/// Non-secret settings for a user-owned, HTTPS chat-completions endpoint.
public struct OwnModelConfiguration: Codable, Equatable, Sendable {
    public let endpoint: URL
    public let model: String

    public static func openRouter(model: String) throws -> Self {
        try Self(endpoint: "https://openrouter.ai/api/v1/chat/completions", model: model)
    }

    private enum CodingKeys: String, CodingKey { case endpoint, model }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // Persisted settings must pass the same validation as newly entered settings.
        try self.init(
            endpoint: values.decode(String.self, forKey: .endpoint),
            model: values.decode(String.self, forKey: .model)
        )
    }

    public init(endpoint: String, model: String) throws {
        let endpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard endpoint.utf8.count <= 2_048,
              !endpoint.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) }),
              var components = URLComponents(string: endpoint),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.port.map({ (1...65_535).contains($0) }) ?? true,
              !components.path.isEmpty, components.path != "/" else {
            throw OwnModelConfigurationError.invalidEndpoint
        }
        components.scheme = "https"
        components.host = host.lowercased()
        if components.port == 443 { components.port = nil }
        guard let url = components.url else { throw OwnModelConfigurationError.invalidEndpoint }
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, model.utf8.count <= 256,
              !model.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw OwnModelConfigurationError.invalidModel
        }
        self.endpoint = url
        self.model = model
    }

    // Bind to the full endpoint, not only the host: path/port changes must not reuse a key.
    var credentialAccount: String { endpoint.absoluteString }
}

public enum OwnModelConfigurationError: Error, LocalizedError, Equatable {
    case invalidEndpoint
    case invalidModel

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            "Enter a complete HTTPS chat-completions URL without credentials, query parameters, or a fragment."
        case .invalidModel:
            "Enter a valid model identifier."
        }
    }
}
