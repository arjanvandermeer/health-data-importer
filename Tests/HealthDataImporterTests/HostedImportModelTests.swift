import Foundation
import Testing
@testable import HealthDataImporterCore

@Test func hostedCatalogHasExactVersionedIDs() {
    #expect(HostedImportModel.allCases.compactMap(\.modelID) == [
        "google/gemini-2.5-flash-lite",
        "google/gemini-3.8-flash",
        "anthropic/claude-sonnet-5",
        "anthropic/claude-sonnet-5.5",
        "openai/gpt-5.4",
        "openai/gpt-6-luna",
        "openai/gpt-6.1-sol",
        "openai/o3-mini",
        "scaledown/extract",
        "cloudflare/clairic"
    ])
    #expect(HostedImportModel.allCases.compactMap(\.version) == ["2.5", "3.8", "5", "5.5", "5.4", "6", "6.1", "o3"])
    for model in HostedImportModel.allCases {
        #expect(model.stability == (model.usesExtractionsAPI ? "alpha" : "versioned"))
        #expect(!model.intendedUse.isEmpty)
    }
    let unavailable = HostedImportModel(rawValue: "retired")
    #expect(unavailable.modelID == nil)
    #expect(unavailable.version == nil)
    #expect(unavailable.stability == "unavailable")
    #expect(unavailable.displayName == "Unavailable model")
    #expect(unavailable.intendedUse.contains("Settings"))
    #expect(HostedImportModel.gemini.rawValue == "gemini")
}

@Test(arguments: HostedImportModel.allCases.filter { !$0.usesExtractionsAPI })
func hostedRequestsUseSupportedParametersAndSameStrictSchema(_ model: HostedImportModel) throws {
    let configuration = LLMConfiguration(
        apiKey: "", proxyAuthToken: "proxy-token", model: try #require(model.modelID),
        apiKeySource: "test", endpoint: URL(string: "https://proxy.example/v1/chat/completions")!,
        requiresProxy: true
    )
    let prompt = try PromptResolver.resolve(for: configuration)
    #expect(!prompt.content.isEmpty)
    let request = try OpenRouterRequestBuilder().makeRequest(
        for: catalogDocument, configuration: configuration, prompt: prompt
    )
    let data = try #require(request.httpBody)
    let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(body["model"] as? String == model.modelID)
    let samples = model == .gemini || model == .gemini38Flash
    let seeds = [HostedImportModel.gemini, .gemini38Flash, .gpt54, .gpt6Luna, .gpt61Sol]
    #expect((body["temperature"] != nil) == samples)
    #expect((body["top_p"] != nil) == samples)
    #expect((body["seed"] != nil) == seeds.contains(model))
    #expect(body["models"] == nil)
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer proxy-token")
    let format = try #require(body["response_format"] as? [String: Any])
    let schema = try #require(format["json_schema"] as? [String: Any])
    #expect(format["type"] as? String == "json_schema")
    #expect(schema["strict"] as? Bool == true)
    let root = try #require(schema["schema"] as? [String: Any])
    let definitions = try #require(root["$defs"] as? [String: Any])
    let nullableString = try #require(definitions["nullableString"] as? [String: Any])
    #expect(nullableString["type"] as? [String] == ["string", "null"])
    let properties = try #require(root["properties"] as? [String: Any])
    let patient = try #require(properties["patient"] as? [String: Any])
    let patientProperties = try #require(patient["properties"] as? [String: Any])
    let dateOfBirth = try #require(patientProperties["dateOfBirth"] as? [String: Any])
    #expect(dateOfBirth["$ref"] as? String == "#/$defs/nullableString")
    #expect(properties["observations"] == nil)
    #expect(properties["observationClassifications"] != nil)
    #expect(prompt.content.contains("Swift has already extracted measurement candidates"))
    #expect(prompt.content.contains("Copy each candidateID exactly"))
    #expect(prompt.content.contains("This summary date does not filter measurement candidates"))
    #expect(prompt.content.contains("Do not invent missing names or other metadata"))
    for name in ["medications", "conditions", "allergies", "immunizations", "procedures", "appointments"] {
        let list = try #require(properties[name] as? [String: Any])
        let items = try #require(list["items"] as? [String: Any])
        #expect(list["type"] as? String == "array")
        #expect(items["type"] as? String == "string")
    }
    let provider = try #require(body["provider"] as? [String: Any])
    #expect(provider["require_parameters"] as? Bool == true)
}

@Test func unavailableSelectionFailsBeforeRequestCreation() {
    #expect(throws: HostedModelConfigurationError.self) {
        try OpenRouterRequestBuilder().makeRequest(
            for: catalogDocument,
            configuration: LLMConfiguration(apiKey: "", model: "", apiKeySource: "test"),
            prompt: ResolvedPrompt(content: "test", source: .builtInDefault)
        )
    }
    #expect(HostedModelConfigurationError.unavailable.localizedDescription.contains("no substitute"))
    #expect(HostedModelConfigurationError.proxyRequired.localizedDescription.contains("proxy"))
}

@Test(arguments: [
    "https://openrouter.ai/api/v1/chat/completions",
    "http://proxy.example/v1/chat/completions",
    "https://user:password@proxy.example/v1/chat/completions"
])
func appHostedConfigurationRejectsUnsafeRouting(_ endpoint: String) throws {
    #expect(throws: HostedModelConfigurationError.self) {
        try OpenRouterRequestBuilder().makeRequest(
            for: catalogDocument,
            configuration: LLMConfiguration(
                apiKey: "must-not-be-used", proxyAuthToken: "token", model: "openai/gpt-5.4",
                apiKeySource: "test", endpoint: URL(string: endpoint)!, requiresProxy: true
            ),
            prompt: ResolvedPrompt(content: "test", source: .builtInDefault)
        )
    }
}

@Test func appHostedConfigurationRequiresProxyCredentials() throws {
    #expect(throws: HostedModelConfigurationError.self) {
        try OpenRouterRequestBuilder().makeRequest(
            for: catalogDocument,
            configuration: LLMConfiguration(
                apiKey: "must-not-be-used", proxyAuthToken: "  ", model: "openai/gpt-5.4",
                apiKeySource: "test", endpoint: URL(string: "https://proxy.example/v1/chat/completions")!,
                requiresProxy: true
            ),
            prompt: ResolvedPrompt(content: "test", source: .builtInDefault)
        )
    }
}

private let catalogDocument = ImportedDocument(
    url: URL(fileURLWithPath: "/tmp/synthetic.txt"), fileName: "synthetic.txt", documentType: "text",
    text: "Height TOKEN_AAAA cm", originalCharacterCount: 20, visibleCharacterCount: 20, wasTruncated: false
)
