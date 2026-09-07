import Foundation
import Testing
@testable import HealthDataImporterCore

@Test func hostedTransportPropagatesRequestFailureWithoutFallback() async throws {
    let request = URLRequest(url: URL(string: "unsupported-test-scheme://synthetic/request")!)
    do {
        _ = try await URLSessionOpenRouterTransport().data(for: request)
        Issue.record("An unsupported request unexpectedly succeeded")
    } catch let error as URLError {
        #expect(error.code == .unsupportedURL)
    }
}

@Test func hostedTransportDoesNotPersistOrShareSessionState() {
    let session = URLSessionOpenRouterTransport.makeSession()
    defer { session.invalidateAndCancel() }
    let configuration = session.configuration
    #expect(configuration.urlCache == nil)
    #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
    #expect(configuration.httpCookieStorage == nil)
    #expect(!configuration.httpShouldSetCookies)
    #expect(configuration.httpCookieAcceptPolicy == .never)
    #expect(configuration.urlCredentialStorage == nil)
    #expect(session.delegate is HostedRedirectPolicy)
    #expect(session !== URLSession.shared)
    let another = URLSessionOpenRouterTransport.makeSession()
    defer { another.invalidateAndCancel() }
    #expect(another !== session)
}

@Test(arguments: [301, 302, 303, 307, 308], [
    "https://provider.example/other-path",
    "https://other.example/chat/completions",
    "http://provider.example/chat/completions"
])
func hostedTransportRefusesRedirectsEvenOnTheSameHost(status: Int, destination: String) async throws {
    let session = URLSessionOpenRouterTransport.makeSession()
    defer { session.invalidateAndCancel() }
    let original = URL(string: "https://provider.example/chat/completions")!
    let response = try #require(HTTPURLResponse(url: original, statusCode: status, httpVersion: nil, headerFields: ["Location": destination]))
    let policy = try #require(session.delegate as? HostedRedirectPolicy)
    var proposed = URLRequest(url: URL(string: destination)!)
    proposed.httpMethod = "POST"
    proposed.httpBody = Data("synthetic document".utf8)
    proposed.setValue("Bearer synthetic-test-key", forHTTPHeaderField: "Authorization")
    let task = session.dataTask(with: original)
    defer { task.cancel() }
    let redirected: URLRequest? = await withCheckedContinuation { continuation in
        policy.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: proposed) {
            continuation.resume(returning: $0)
        }
    }
    #expect(redirected == nil)
}
