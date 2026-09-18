import Foundation
import HealthDataImporterCore
import Testing
@testable import HealthDataImporterAppSupport

@Test func directProviderDisclosureDoesNotClaimManagedOpenRouterRouting() {
    for tokenize in [true, false] {
        let capability = ImportProviderCapability(configuration: LLMConfiguration(
            apiKey: "fictional-key", model: "my/model", apiKeySource: "user-keychain",
            endpoint: URL(string: "https://models.example:8443/v1/chat/completions")!,
            tokenizeModelData: tokenize, hostedAuthentication: .directAPIKey
        ))
        #expect(capability.isHosted)
        #expect(capability.name == "User-owned model")
        #expect(capability.modelName == "my/model")
        #expect(capability.detail == "Direct extraction to models.example:8443 using your provider account")
        #expect(capability.processingDetail == "Remote · Your provider · \(tokenize ? "Tokenized" : "Not tokenized")")
        #expect(!capability.detail.contains("proxy"))
        #expect(!capability.processingDetail.contains("OpenRouter"))
    }
}

@Test func directProviderDisclosureIncludesOnlyAuthorityAndDistinguishesOwnOpenRouterAccount() {
    let capability = ImportProviderCapability(configuration: LLMConfiguration(
        apiKey: "fictional-key", model: "model", apiKeySource: "user-keychain",
        endpoint: URL(string: "https://private-user:private-password@models.example/private-path?private-query=secret#private-fragment")!,
        hostedAuthentication: .directAPIKey
    ))
    #expect(capability.detail == "Direct extraction to models.example using your provider account")
    #expect(!capability.detail.contains("private"))
    #expect(!capability.detail.contains("secret"))
    let openRouter = ImportProviderCapability(configuration: LLMConfiguration(
        apiKey: "fictional-key", model: "my/model", apiKeySource: "user-keychain",
        hostedAuthentication: .directAPIKey
    ))
    #expect(openRouter.name == "OpenRouter (your account)")
    #expect(openRouter.detail == "Direct extraction to openrouter.ai using your provider account")
    let missingHost = ImportProviderCapability(configuration: LLMConfiguration(
        apiKey: "fictional-key", model: "model", apiKeySource: "test",
        endpoint: URL(fileURLWithPath: "/private-path"), hostedAuthentication: .directAPIKey
    ))
    #expect(missingHost.detail == "Direct extraction to the configured server using your provider account")
}

@Test func managedAndOnDeviceProviderDisclosuresRemainUnchanged() {
    for tokenize in [true, false] {
        let managed = ImportProviderCapability(configuration: LLMConfiguration(
            apiKey: "", proxyAuthToken: "fictional-token", model: "my/model", apiKeySource: "managed",
            endpoint: URL(string: "https://proxy.example/v1/chat/completions")!, requiresProxy: true,
            tokenizeModelData: tokenize
        ))
        #expect(managed.name == "OpenRouter")
        #expect(managed.detail == "Remote extraction through the configured proxy")
        #expect(managed.processingDetail == "Remote · OpenRouter · \(tokenize ? "Tokenized" : "Not tokenized")")
    }
    let apple = ImportProviderCapability(configuration: LLMConfiguration(
        provider: .appleFoundation, apiKey: "", model: "apple-foundation", apiKeySource: "on-device"
    ))
    #expect(!apple.isHosted)
    #expect(apple.name == "Apple Foundation Models")
    #expect(apple.detail == "On-device extraction")
    #expect(apple.processingDetail == "On-device · Private")
}
