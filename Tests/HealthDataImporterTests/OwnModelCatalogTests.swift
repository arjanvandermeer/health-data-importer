import Foundation
import Testing
@testable import HealthDataImporterCore

@Test func ownCatalogIncludesOnlyTheSupportedExtractorsWithoutChatSchemaCapabilities() throws {
    var clairic = catalogModel("cloudflare/clairic", "Clairic", parameters: [], output: ["decisions"])
    clairic.removeValue(forKey: "supported_parameters")
    let models = [
        catalogModel("scaledown/extract", "Extract", parameters: []), clairic,
        catalogModel("scaledown/extract-other", "Not a supported extractor", parameters: []),
        catalogModel("other/decisions", "Other decisions", output: ["decisions"]),
        catalogModel("cloudflare/clairic", "Image only", parameters: [], input: ["image"]),
        catalogModel("scaledown/extract", "Unsupported output", parameters: [], output: ["image"])
    ]
    let data = try JSONSerialization.data(withJSONObject: ["data": models])
    #expect(try OwnModelCatalog.decode(data).map(\.id) == ["cloudflare/clairic", "scaledown/extract"])
    #expect(try OwnModelCatalog.decode(Data(#"{"data":[]}"#.utf8)).isEmpty)
}

@Test func ownCatalogFiltersCapabilitiesAndRejectsUnsafeLabels() throws {
    let models: [[String: Any]] = [
        catalogModel("z/model", "Z model"), catalogModel("a/model", "A model"),
        catalogModel("a/model", "Duplicate"), catalogModel("bad\nmodel", "Bad"),
        catalogModel("huge", String(repeating: "x", count: 257)),
        catalogModel("plain", "Plain", parameters: []),
        catalogModel("audio", "Audio", input: ["audio"]),
        catalogModel("image", "Image", output: ["image"]), [:]
    ]
    let data = try JSONSerialization.data(withJSONObject: ["data": models])
    let entries = try OwnModelCatalog.decode(data)
    #expect(entries.map(\.id) == ["a/model", "z/model"])
    #expect(entries.map(\.name) == ["A model", "Z model"])
    #expect(try OwnModelCatalog.decode(Data("{\"data\":[]}".utf8)).isEmpty)
    for data in [Data("private-provider-error".utf8), Data(repeating: 0, count: OwnModelCatalog.byteLimit + 1),
                 try JSONSerialization.data(withJSONObject: ["data": Array(repeating: [:], count: 10_001)])] {
        #expect(throws: OwnModelCatalogError.invalidResponse) { try OwnModelCatalog.decode(data) }
    }
    #expect(throws: OwnModelCatalogError.invalidResponse) {
        try OwnModelCatalog.validate(URLResponse(url: OwnModelCatalog.endpoint, mimeType: nil, expectedContentLength: 0, textEncodingName: nil))
    }
}

@Test func ownCatalogRequestsOnlyAccountFilteredModelsAndUsesSafeSession() async throws {
    _ = OwnModelCatalog()
    let session = URLSessionOpenRouterTransport.makeSession(resourceTimeout: 30)
    #expect(session.configuration.timeoutIntervalForResource == 30)
    #expect(session.configuration.urlCache == nil && session.configuration.httpCookieStorage == nil)
    #expect(session.configuration.urlCredentialStorage == nil && !session.configuration.httpShouldSetCookies)
    session.invalidateAndCancel()
    let entries = try await mockCatalog().fetch(apiKey: "test-success")
    #expect(entries.map(\.id) == ["fictional/model"])
    let redirect = HostedRedirectPolicy()
    let task = URLSession.shared.dataTask(with: OwnModelCatalog.endpoint)
    redirect.urlSession(URLSession.shared, task: task,
        willPerformHTTPRedirection: HTTPURLResponse(url: OwnModelCatalog.endpoint, statusCode: 302, httpVersion: nil, headerFields: nil)!,
        newRequest: URLRequest(url: URL(string: "https://other.example")!)) { #expect($0 == nil) }
    task.cancel()
}

@Test func ownCatalogFailuresAreBoundedAndNeverExposeProviderBodies() async throws {
    for key in ["test-401", "test-403"] {
        await #expect(throws: OwnModelCatalogError.authentication) { try await mockCatalog().fetch(apiKey: key) }
    }
    for key in ["test-302", "test-500", "test-malformed", "test-large-header", "test-large-body"] {
        await #expect(throws: OwnModelCatalogError.invalidResponse) { try await mockCatalog().fetch(apiKey: key) }
    }
    await #expect(throws: OwnModelCatalogError.unavailable) { try await mockCatalog().fetch(apiKey: "test-network") }
    await #expect(throws: CancellationError.self) { try await mockCatalog().fetch(apiKey: "test-cancel") }
    for key in ["", "bad key", "bad\nkey", String(repeating: "k", count: 8_193)] {
        await #expect(throws: OwnModelCatalogError.authentication) { try await mockCatalog().fetch(apiKey: key) }
    }
    let cancelled = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await mockCatalog().fetch(apiKey: "test-success")
    }
    await #expect(throws: CancellationError.self) { try await cancelled.value }
    for error in [OwnModelCatalogError.authentication, .invalidResponse, .unavailable] {
        #expect(!error.localizedDescription.contains("private-provider-error"))
    }
}

private func catalogModel(_ id: String, _ name: String, parameters: [String] = ["structured_outputs"],
                          input: [String] = ["text"], output: [String] = ["text"]) -> [String: Any] {
    ["id": id, "name": name, "supported_parameters": parameters,
     "architecture": ["input_modalities": input, "output_modalities": output]]
}

private func mockCatalog() -> OwnModelCatalog {
    OwnModelCatalog {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CatalogURLProtocol.self]
        return URLSession(configuration: configuration, delegate: HostedRedirectPolicy(), delegateQueue: nil)
    }
}

private final class CatalogURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        #expect(request.url == OwnModelCatalog.endpoint)
        #expect(request.httpMethod == "GET" && request.httpBody == nil)
        #expect(request.timeoutInterval == 30)
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        let key = request.value(forHTTPHeaderField: "Authorization") ?? ""
        #expect(key.hasPrefix("Bearer test-"))
        if key == "Bearer test-network" || key == "Bearer test-cancel" {
            client?.urlProtocol(self, didFailWithError: URLError(key.hasSuffix("cancel") ? .cancelled : .notConnectedToInternet))
            return
        }
        let status = Int(key.replacingOccurrences(of: "Bearer test-", with: "")) ?? 200
        let headers = key.hasSuffix("large-header") ? ["Content-Length": "99999999"] : [:]
        let response = HTTPURLResponse(url: OwnModelCatalog.endpoint, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let data: Data
        if key.hasSuffix("large-body") { data = Data(repeating: 32, count: OwnModelCatalog.byteLimit + 1) }
        else if key == "Bearer test-success" {
            data = try! JSONSerialization.data(withJSONObject: ["data": [catalogModel("fictional/model", "Fictional Model")]])
        } else { data = Data("private-provider-error".utf8) }
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}
