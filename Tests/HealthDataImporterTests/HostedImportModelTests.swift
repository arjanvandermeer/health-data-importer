import Foundation
import Testing
@testable import HealthDataImporterCore

@Test func hostedCatalogHasExactVersionedIDs() {
    #expect(HostedImportModel.allCases.compactMap(\.modelID) == [
        "google/gemini-2.5-flash-lite", "anthropic/claude-sonnet-5", "openai/gpt-5.4"
    ])
    #expect(HostedImportModel.allCases.compactMap(\.version) == ["2.5", "5", "5.4"])
    for model in HostedImportModel.allCases {
        #expect(model.stability == "versioned")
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

@Test(arguments: HostedImportModel.allCases)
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
    #expect((body["temperature"] != nil) == (model == .gemini))
    #expect((body["top_p"] != nil) == (model == .gemini))
    #expect((body["seed"] != nil) == (model != .claudeSonnet5))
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
    #expect(prompt.content.contains("Copy patient.dateOfBirth whenever the source labels a date of birth"))
    #expect(prompt.content.contains("Preserve dates exactly as shown in the source"))
    #expect(prompt.content.contains("must not be omitted because it has no numeric value or date"))
    #expect(prompt.content.contains("Use null only when that field is absent or genuinely ambiguous"))
    #expect(prompt.content.contains("Do not infer identity or organization names from email addresses, URLs, or the file name"))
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
