import Foundation

/// OpenRouter's account-filtered catalog. No document data or managed credentials are accepted.
public struct OwnModelCatalog: Sendable {
    public struct Entry: Equatable, Identifiable, Sendable {
        public let id: String
        public let name: String
    }

    static let endpoint = URL(string: "https://openrouter.ai/api/v1/models/user")!
    static let byteLimit = 4 * 1_024 * 1_024

    private let makeSession: @Sendable () -> URLSession

    public init() { makeSession = { URLSessionOpenRouterTransport.makeSession(resourceTimeout: 30) } }

    init(makeSession: @escaping @Sendable () -> URLSession) { self.makeSession = makeSession }

    public func fetch(apiKey: String) async throws -> [Entry] {
        try Task.checkCancellation()
        guard !apiKey.isEmpty, apiKey.utf8.count <= 8_192,
              !apiKey.unicodeScalars.contains(where: {
                  CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0)
              }) else { throw OwnModelCatalogError.authentication }
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "GET"
        request.timeoutInterval = 30
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            try Self.validate(response)
            var data = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                guard data.count < Self.byteLimit else { throw OwnModelCatalogError.invalidResponse }
                data.append(byte)
            }
            return try Self.decode(data)
        } catch is CancellationError { throw CancellationError() }
        catch let error as URLError where error.code == .cancelled { throw CancellationError() }
        catch let error as OwnModelCatalogError { throw error }
        catch { throw OwnModelCatalogError.unavailable }
    }

    static func validate(_ response: URLResponse) throws {
        guard let response = response as? HTTPURLResponse else { throw OwnModelCatalogError.invalidResponse }
        if [401, 403].contains(response.statusCode) { throw OwnModelCatalogError.authentication }
        guard response.statusCode == 200,
              response.expectedContentLength <= Int64(byteLimit) else { throw OwnModelCatalogError.invalidResponse }
    }

    static func decode(_ data: Data) throws -> [Entry] {
        guard data.count <= byteLimit,
              let catalog = try? JSONDecoder().decode(Response.self, from: data),
              catalog.data.count <= 10_000 else { throw OwnModelCatalogError.invalidResponse }
        var seen = Set<String>()
        return catalog.data.compactMap { model in
            guard let id = model.id, Self.safeText(id, limit: 256),
                  let name = model.name, Self.safeText(name, limit: 256),
                  model.architecture?.input_modalities?.contains("text") == true else { return nil }
            let outputs = model.architecture?.output_modalities ?? []
            let supportsChat = model.supported_parameters?.contains("structured_outputs") == true
                && outputs.contains("text")
            let supportsExtraction = HostedImportModel.find(modelID: id)?.usesExtractionsAPI == true
                && (outputs.contains("text") || outputs.contains("decisions"))
            guard supportsChat || supportsExtraction,
                  seen.insert(id).inserted else { return nil }
            return Entry(id: id, name: name)
        }.sorted { $0.name == $1.name ? $0.id < $1.id : $0.name < $1.name }
    }

    private static func safeText(_ value: String, limit: Int) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.utf8.count <= limit
            && !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    }

    private struct Response: Decodable {
        let data: [Model]
        struct Model: Decodable {
            let id: String?
            let name: String?
            let supported_parameters: [String]?
            let architecture: Architecture?
        }
        struct Architecture: Decodable {
            let input_modalities: [String]?
            let output_modalities: [String]?
        }
    }
}

public enum OwnModelCatalogError: Error, LocalizedError, Equatable {
    case authentication, invalidResponse, unavailable

    public var errorDescription: String? {
        switch self {
        case .authentication: "OpenRouter did not authorize model discovery. Check your API key and account permissions."
        case .invalidResponse: "OpenRouter returned an unsupported model list. You can enter a model identifier manually."
        case .unavailable: "The model list could not be loaded. Try again or enter a model identifier manually."
        }
    }
}
