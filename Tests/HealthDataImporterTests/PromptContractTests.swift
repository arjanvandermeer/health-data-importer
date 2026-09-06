import Foundation
import Testing
@testable import HealthDataImporterCore

@Test func promptKeepsExtractionSeparateFromValidation() throws {
    let prompt = Prompt.system(catalog: try HealthKitMetricCatalog.load())

    #expect(prompt.contains("Do not output observations"))
    #expect(prompt.contains("Swift code performs deterministic validation"))
    #expect(prompt.contains("Unsupported measurements remain candidates"))
    #expect(prompt.contains("Keep a source-supported name"))
}

@Test func promptDefinesDeterministicObservationCategoriesFromCatalog() throws {
    let catalog = try HealthKitMetricCatalog.load()
    let prompt = Prompt.renderCatalogGuidance(in: "Custom catalog instructions", catalog: catalog)

    for mapping in catalog.mappings {
        for name in mapping.promptNames {
            #expect(prompt.contains(name), "Generated prompt omitted \(name).")
        }
    }
    #expect(prompt.contains(#"Use "bodyMeasurement" for: Height, Weight, Body Mass, BMI, Body Fat Percentage, Waist Circumference."#))
    #expect(prompt.contains(#"Use "vital" for: Heart Rate, Resting Heart Rate, Resting pulse, HRV, Blood pressure, Systolic blood pressure, Diastolic blood pressure, Respiratory Rate, Oxygen saturation, Temperature."#))
    #expect(prompt.contains(#"Use "activity" for: Step Count, Steps."#))
    #expect(prompt.contains(#"Use "nutrition" for: Dietary Energy, Calories, Water."#))
    #expect(prompt.contains(#"Use "lab" for: Fasting glucose, Blood glucose."#))
    #expect(prompt.contains(#"Use "lab" for any other named laboratory test."#))
    #expect(prompt.contains("Output exactly one listed name for each mapped observation"))
    #expect(prompt.contains("When a mapping lists multiple names, prefer the first name"))
    #expect(prompt.contains("Never combine aliases"))
    #expect(prompt.contains("Do not choose a category from clinical interpretation"))
    #expect(!prompt.contains(Prompt.catalogGuidancePlaceholder))
}

@Test func requestUsesDeterministicStrictTokenCopyingParameters() throws {
    let request = ChatCompletionRequest(
        model: "test/model",
        messages: [.init(role: "user", content: "test")],
        temperature: 0,
        topP: 1,
        seed: 42,
        maxTokens: 12_000,
        responseFormat: .strictHealthExtraction,
        provider: .init(requireParameters: true)
    )
    let data = try JSONEncoder().encode(request)
    let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let responseFormat = try #require(json["response_format"] as? [String: Any])
    let jsonSchema = try #require(responseFormat["json_schema"] as? [String: Any])
    let provider = try #require(json["provider"] as? [String: Any])

    #expect(json["temperature"] as? Double == 0)
    #expect(json["top_p"] as? Double == 1)
    #expect(json["seed"] as? Int == 42)
    #expect(responseFormat["type"] as? String == "json_schema")
    #expect(jsonSchema["strict"] as? Bool == true)
    #expect(provider["require_parameters"] as? Bool == true)
}

@Test func openRouterPromptForegroundsAllQuantitativeSourceLines() {
    let document = ImportedDocument(
        url: URL(fileURLWithPath: "/tmp/sample.pdf"),
        fileName: "TOKEN_FILENAME",
        documentType: "pdf",
        text: "Header\nWeight TOKEN_AAAA kg BMI TOKEN_AAAB TOKEN_AAAC\nHbA1c TOKEN_AAAD mmol/mol",
        originalCharacterCount: 80,
        visibleCharacterCount: 80,
        wasTruncated: false
    )

    let prompt = Prompt.userMessage(for: document)

    #expect(prompt.contains("OBSERVATION CANDIDATES REQUIRING CLASSIFICATION"))
    #expect(prompt.contains("Weight TOKEN_AAAA kg BMI TOKEN_AAAB TOKEN_AAAC"))
    #expect(prompt.contains("HbA1c TOKEN_AAAD mmol/mol"))
    #expect(prompt.contains("Do not extract,"))
    #expect(!prompt.contains("SOURCE MEASUREMENT LINES"))
    let candidates = try? ObservationCandidateExtractor.extract(from: document.text)
    #expect(candidates?.contains { $0.rawLabel == "Weight" && $0.value == "TOKEN_AAAA" } == true)
    #expect(candidates?.contains { $0.rawLabel == "BMI" && $0.value == "TOKEN_AAAB" } == true)

}

@Test func llmProviderParsesOpenRouterAndAppleFoundationAliases() {
    #expect(LLMProvider(configuredValue: "openrouter") == .openRouter)
    #expect(LLMProvider(configuredValue: "open-router") == .openRouter)
    #expect(LLMProvider(configuredValue: "apple-foundation") == .appleFoundation)
    #expect(LLMProvider(configuredValue: "Apple Foundation Models") == .appleFoundation)
    #expect(LLMProvider(configuredValue: "unsupported-provider") == nil)
}

@Test func appleFoundationUsesTheCompactSharedPrompt() throws {
    let configuration = LLMConfiguration(
        provider: .appleFoundation,
        apiKey: "",
        model: "apple-foundation",
        apiKeySource: "test"
    )

    let prompt = try PromptResolver.resolve(for: configuration).content

    #expect(prompt.contains("You extract Apple Health import data"))
    #expect(prompt.contains("using the guided Swift structure supplied by the app"))
    #expect(prompt.contains("Return document metadata and observationClassifications only."))
    #expect(prompt.contains("Classify only the unresolved candidate IDs"))
    #expect(prompt.contains("Do not output observations"))
    #expect(prompt.contains("Copy each candidateID exactly; never invent an ID."))
    #expect(!prompt.contains("Emit every measured"))
    #expect(!prompt.contains("Observation value must be"))
    #expect(!prompt.contains("Extract observations only for"))
    #expect(prompt.contains("Extract field values without their labels"))
    #expect(prompt.contains("Never invent a fallback date such as 2000-01-01."))
    #expect(prompt.contains("Use ISO calendar dates as YYYY-MM-DD"))
    #expect(prompt.contains("Swift code performs deterministic validation after extraction."))
    #expect(!prompt.contains("generated from healthkit-metrics.json"))
    #expect(prompt.count < 3_000)
    #expect(!prompt.contains(Prompt.catalogGuidancePlaceholder))
    #expect(!prompt.contains("Return exactly one minified JSON object"))
    #expect(!prompt.contains("Required JSON schema:"))
}

@Test func explicitPromptPathOverridesBundledPrompt() throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("health-data-importer-prompt-\(UUID().uuidString).txt")
    try "custom test prompt".write(to: url, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: url) }

    let configuration = LLMConfiguration(
        provider: .appleFoundation,
        apiKey: "",
        model: "apple-foundation",
        apiKeySource: "test",
        promptOverridePath: url.path
    )

    let resolved = try PromptResolver.resolve(for: configuration)

    #expect(resolved.content == "custom test prompt")
    #expect(!resolved.content.contains("generated from healthkit-metrics.json"))
    #expect(!resolved.content.contains(Prompt.catalogGuidancePlaceholder))
    #expect(resolved.source == .explicitFile(url.path))
}

@Test func explicitPromptPathFailureIsNotSilentlyIgnored() {
    let path = FileManager.default.temporaryDirectory
        .appendingPathComponent("missing-health-data-importer-prompt-\(UUID().uuidString).txt")
        .path
    let configuration = LLMConfiguration(
        provider: .openRouter,
        apiKey: "",
        model: "test/model",
        apiKeySource: "test",
        promptOverridePath: path
    )

    do {
        _ = try PromptResolver.resolve(for: configuration)
        Issue.record("Expected unreadable prompt override to fail.")
    } catch let error as PromptResolverError {
        guard case let .explicitOverrideUnreadable(resolvedPath, _) = error else {
            Issue.record("Expected an unreadable prompt override error, got \(error).")
            return
        }
        #expect(resolvedPath == path)
    } catch {
        Issue.record("Expected PromptResolverError, got \(error).")
    }
}

@Test func promptResolverErrorsHaveActionableDescriptions() {
    let unreadable = PromptResolverError.explicitOverrideUnreadable(
        path: "/private/prompt.txt",
        reason: "Permission denied"
    )
    let empty = PromptResolverError.explicitOverrideEmpty(path: "/private/empty.txt")

    #expect(unreadable.errorDescription == "Unable to read LLM_PROMPT_PATH at /private/prompt.txt: Permission denied")
    #expect(empty.errorDescription == "LLM_PROMPT_PATH at /private/empty.txt is empty.")
}

@Test func emptyExplicitPromptPathIsAConfigurationError() throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("empty-health-data-importer-prompt-\(UUID().uuidString).txt")
    try "  \n\t".write(to: url, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: url) }

    let configuration = LLMConfiguration(
        provider: .openRouter,
        apiKey: "",
        model: "test/model",
        apiKeySource: "test",
        promptOverridePath: url.path
    )

    #expect(throws: PromptResolverError.explicitOverrideEmpty(path: url.path)) {
        try PromptResolver.resolve(for: configuration)
    }
}

@Test func blankConfiguredPromptPathIsAConfigurationError() {
    let configuration = LLMConfiguration(
        provider: .openRouter,
        apiKey: "",
        model: "test/model",
        apiKeySource: "test",
        promptOverridePath: "  \n\t"
    )

    #expect(throws: PromptResolverError.explicitOverrideEmpty(path: "<configured value>")) {
        try PromptResolver.resolve(for: configuration)
    }
}

@Test func bundledPromptResolutionReportsDeterministicResourceIdentifier() throws {
    let configuration = LLMConfiguration(
        provider: .appleFoundation,
        apiKey: "",
        model: "apple-foundation",
        apiKeySource: "test"
    )

    let resolved = try PromptResolver.resolve(for: configuration)

    #expect(resolved.source == .builtInDefault)
}

@Test func bundledPromptResolutionIsDeterministicForEveryProviderFallback() throws {
    for model in ["apple-foundation", "future/apple-model"] {
        let configuration = LLMConfiguration(
            provider: .appleFoundation,
            apiKey: "",
            model: model,
            apiKeySource: "test"
        )
        #expect(
            try PromptResolver.resolve(for: configuration).source
                == .builtInDefault
        )
    }

    for model in ["google/gemini-2.5-flash-lite", "openai/gpt-4o-mini"] {
        let configuration = LLMConfiguration(
            provider: .openRouter,
            apiKey: "",
            model: model,
            apiKeySource: "test"
        )
        #expect(try PromptResolver.resolve(for: configuration).source == .builtInDefault)
    }
}

@Test func promptResourceKeysAreDeterministicForProviderAndModel() {
    let apple = LLMConfiguration(
        provider: .appleFoundation,
        apiKey: "",
        model: "Future/Apple Model",
        apiKeySource: "test"
    )
    let openRouter = LLMConfiguration(
        provider: .openRouter,
        apiKey: "",
        model: "OpenAI/GPT-4o Mini",
        apiKeySource: "test"
    )

    #expect(PromptResolver.promptResourceNames(for: apple) == [
        "apple-foundation-future-apple-model",
        "apple-foundation",
    ])
    #expect(PromptResolver.promptResourceNames(for: openRouter) == [
        "openrouter-openai-gpt-4o-mini",
        "openrouter",
    ])
}

@Test func llmClientUsesOneResolvedPromptAndReturnsItsProvenance() async throws {
    let promptURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("health-data-importer-provider-prompt-\(UUID().uuidString).txt")
    try "exact provider instructions".write(to: promptURL, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: promptURL) }

    let configuration = LLMConfiguration(
        provider: .openRouter,
        apiKey: "",
        model: "test/model",
        apiKeySource: "test",
        promptOverridePath: promptURL.path
    )
    let document = ImportedDocument(
        url: URL(fileURLWithPath: "/tmp/report.pdf"),
        fileName: "report.pdf",
        documentType: "pdf",
        text: "Height 178 cm",
        originalCharacterCount: 13,
        visibleCharacterCount: 13,
        wasTruncated: false
    )
    let expectedPrompt = Prompt.renderCatalogGuidance(
        in: "exact provider instructions",
        catalog: try HealthKitMetricCatalog.load()
    )
    let client = LLMClient(providerOverride: PromptAssertingModelProvider(
        expectedPrompt: expectedPrompt
    ))

    let result = try await client.extractValidatedAppleHealthDataResult(
        from: document,
        configuration: configuration
    )
    let stringResult = try await client.extractValidatedAppleHealthData(
        from: document,
        configuration: configuration
    )

    #expect(result.content == #"{"observations":[]}"#)
    #expect(result.promptSource == .explicitFile(promptURL.path))
    #expect(stringResult == result.content)
}

@Test func llmClientSelectsTheConfiguredDefaultProviderWithoutCallingIt() {
    let client = LLMClient()
    let openRouter = LLMConfiguration(
        provider: .openRouter,
        apiKey: "",
        model: "test/model",
        apiKeySource: "test"
    )
    let apple = LLMConfiguration(
        provider: .appleFoundation,
        apiKey: "",
        model: "apple-foundation",
        apiKeySource: "test"
    )

    #expect(client.provider(for: openRouter) is OpenRouterModelProvider)
    #expect(client.provider(for: apple) is AppleFoundationModelProvider)
}

@Test func openRouterProviderUsesProxyTokenForWorkerEndpoints() {
    let configuration = LLMConfiguration(
        provider: .openRouter,
        apiKey: "direct-openrouter-key",
        proxyAuthToken: "proxy-auth-token",
        model: "test/model",
        apiKeySource: "test",
        endpoint: URL(string: "https://health-data-importer-openrouter.example.workers.dev/v1/chat/completions")!
    )

    #expect(OpenRouterModelProvider().authorizationToken(for: configuration) == "proxy-auth-token")
}

@Test func openRouterProviderUsesApiKeyForDirectOpenRouterEndpoint() {
    let configuration = LLMConfiguration(
        provider: .openRouter,
        apiKey: "direct-openrouter-key",
        proxyAuthToken: "proxy-auth-token",
        model: "test/model",
        apiKeySource: "test",
        endpoint: URL(string: "https://openrouter.ai/api/v1/chat/completions")!
    )

    #expect(OpenRouterModelProvider().authorizationToken(for: configuration) == "direct-openrouter-key")
}

@Test func openRouterPostprocessorBackfillsSourceTraceableBMIAndDropsValuelessRows() throws {
    let document = ImportedDocument(
        url: URL(fileURLWithPath: "/tmp/sample.pdf"),
        fileName: "TOKEN_FILENAME",
        documentType: "pdf",
        text: "Weight TOKEN_AAAA kg BMI TOKEN_AAAB TOKEN_AAAC",
        originalCharacterCount: 48,
        visibleCharacterCount: 48,
        wasTruncated: false
    )
    let raw = """
    {
      "observations": [
        {"name":"Weight","value":"TOKEN_AAAA","unit":"kg","sourceText":"Weight TOKEN_AAAA kg BMI TOKEN_AAAB TOKEN_AAAC"},
        {"name":"BMI","value":"TOKEN_AAAB","unit":null,"sourceText":"Weight TOKEN_AAAA kg BMI TOKEN_AAAB TOKEN_AAAC"},
        {"name":"Activity","value":null,"unit":null,"sourceText":"Activity"}
      ]
    }
    """

    let sanitized = try ExtractionResponsePostprocessor.sanitize(raw, document: document)
    let data = try #require(sanitized.data(using: .utf8))
    let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let observations = try #require(root["observations"] as? [[String: Any]])

    #expect(observations.count == 2)
    let bmi = try #require(observations.first { $0["name"] as? String == "BMI" })
    #expect(bmi["value"] as? String == "TOKEN_AAAB")
    #expect(bmi["unit"] as? String == "TOKEN_AAAC")
    #expect(bmi["sourceText"] as? String == document.text)
}

@Test func openRouterPostprocessorRestoresExpandedHbA1cSemanticToken() throws {
    let document = ImportedDocument(
        url: URL(fileURLWithPath: "/tmp/sample.pdf"),
        fileName: "TOKEN_FILENAME",
        documentType: "pdf",
        text: "TOKEN_HEMOGLOBIN_A_ONE_C TOKEN_AAAA mmol/mol < TOKEN_AAAB",
        originalCharacterCount: 60,
        visibleCharacterCount: 60,
        wasTruncated: false
    )
    let content = """
    {"observations":[{"appleHealthCategory":"bodyMeasurement","name":"Hemoglobin A1c","value":"TOKEN_AAAA","unit":"mmol/mol","sourceText":"TOKEN_HEMOGLOBIN_A_ONE_C TOKEN_AAAA mmol/mol < TOKEN_AAAB"}]}
    """

    let sanitized = try ExtractionResponsePostprocessor.sanitize(content, document: document)
    let data = try #require(sanitized.data(using: .utf8))
    let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let observations = try #require(root["observations"] as? [[String: Any]])

    #expect(observations.first?["name"] as? String == "TOKEN_HEMOGLOBIN_A_ONE_C")
    #expect(observations.first?["appleHealthCategory"] as? String == "lab")
}

@Test func openRouterPostprocessorDoesNotRelabelUnrelatedObservationFromDocumentFallback() throws {
    let documentText = """
    Height TOKEN_AAAA cm
    TOKEN_HEMOGLOBIN_A_ONE_C TOKEN_AAAB mmol/mol
    """
    let document = ImportedDocument(
        url: URL(fileURLWithPath: "/tmp/sample.pdf"),
        fileName: "TOKEN_FILENAME",
        documentType: "pdf",
        text: documentText,
        originalCharacterCount: documentText.count,
        visibleCharacterCount: documentText.count,
        wasTruncated: false
    )
    let content = """
    {"observations":[
      {"appleHealthCategory":"bodyMeasurement","name":"Height","value":"TOKEN_AAAA","unit":"cm","sourceText":"Height TOKEN_AAAA cm"},
      {"appleHealthCategory":"other","name":"Hemoglobin A1c","value":"TOKEN_AAAB","unit":"mmol/mol","sourceText":"TOKEN_AAAB mmol/mol"}
    ]}
    """

    let sanitized = try ExtractionResponsePostprocessor.sanitize(content, document: document)
    let data = try #require(sanitized.data(using: .utf8))
    let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let observations = try #require(root["observations"] as? [[String: Any]])

    #expect(observations[0]["name"] as? String == "Height")
    #expect(observations[0]["appleHealthCategory"] as? String == "bodyMeasurement")
    #expect(observations[1]["name"] as? String == "TOKEN_HEMOGLOBIN_A_ONE_C")
    #expect(observations[1]["appleHealthCategory"] as? String == "lab")
}

@Test func openRouterPostprocessorRestoresRegistryDrivenSemanticNames() throws {
    let document = ImportedDocument(
        url: URL(fileURLWithPath: "/tmp/sample.pdf"),
        fileName: "TOKEN_FILENAME",
        documentType: "pdf",
        text: "TOKEN_OXYGEN_SATURATION TOKEN_AAAA %\nTOKEN_VITAMIN_B_TWELVE TOKEN_AAAB pg/mL",
        originalCharacterCount: 84,
        visibleCharacterCount: 84,
        wasTruncated: false
    )
    let content = """
    {"observations":[
      {"appleHealthCategory":"other","name":"Peripheral oxygen saturation","value":"TOKEN_AAAA","unit":"%","sourceText":"TOKEN_OXYGEN_SATURATION TOKEN_AAAA %"},
      {"appleHealthCategory":"other","name":"Cobalamin","value":"TOKEN_AAAB","unit":"pg/mL","sourceText":"TOKEN_VITAMIN_B_TWELVE TOKEN_AAAB pg/mL"}
    ]}
    """

    let sanitized = try ExtractionResponsePostprocessor.sanitize(content, document: document)
    let data = try #require(sanitized.data(using: .utf8))
    let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let observations = try #require(root["observations"] as? [[String: Any]])

    #expect(observations[0]["name"] as? String == "TOKEN_OXYGEN_SATURATION")
    #expect(observations[0]["appleHealthCategory"] as? String == "vital")
    #expect(observations[1]["name"] as? String == "TOKEN_VITAMIN_B_TWELVE")
    #expect(observations[1]["appleHealthCategory"] as? String == "lab")
}

@Test func openRouterPostprocessorDisambiguatesSemanticNamesOnSharedSourceLine() throws {
    let sourceText = "TOKEN_OXYGEN_SATURATION TOKEN_AAAA %; TOKEN_VITAMIN_B_TWELVE TOKEN_AAAB pg/mL"
    let document = ImportedDocument(
        url: URL(fileURLWithPath: "/tmp/sample.pdf"),
        fileName: "TOKEN_FILENAME",
        documentType: "pdf",
        text: sourceText,
        originalCharacterCount: sourceText.count,
        visibleCharacterCount: sourceText.count,
        wasTruncated: false
    )
    let content = """
    {"observations":[
      {"appleHealthCategory":"other","name":"Oxygen saturation","value":"TOKEN_AAAA","unit":"%","sourceText":"\(sourceText)"},
      {"appleHealthCategory":"other","name":"Cobalamin","value":"TOKEN_AAAB","unit":"pg/mL","sourceText":"\(sourceText)"}
    ]}
    """

    let sanitized = try ExtractionResponsePostprocessor.sanitize(content, document: document)
    let data = try #require(sanitized.data(using: .utf8))
    let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let observations = try #require(root["observations"] as? [[String: Any]])

    #expect(observations[0]["name"] as? String == "TOKEN_OXYGEN_SATURATION")
    #expect(observations[0]["appleHealthCategory"] as? String == "vital")
    #expect(observations[1]["name"] as? String == "TOKEN_VITAMIN_B_TWELVE")
    #expect(observations[1]["appleHealthCategory"] as? String == "lab")
}

@Test func openRouterPostprocessorSeparatesUnitAppendedToValue() throws {
    let sourceText = "eGFR TOKEN_AAAA mL/min/TOKEN_AAABmTOKEN_AAAC > TOKEN_AAAD"
    let document = ImportedDocument(
        url: URL(fileURLWithPath: "/tmp/sample.pdf"),
        fileName: "TOKEN_FILENAME",
        documentType: "pdf",
        text: sourceText,
        originalCharacterCount: sourceText.count,
        visibleCharacterCount: sourceText.count,
        wasTruncated: false
    )
    let content = """
    {"observations":[{"appleHealthCategory":"lab","name":"eGFR","value":"TOKEN_AAAA mL/min/TOKEN_AAABmTOKEN_AAAC","unit":"mL/min/TOKEN_AAABmTOKEN_AAAC","sourceText":"\(sourceText)"}]}
    """

    let sanitized = try ExtractionResponsePostprocessor.sanitize(content, document: document)
    let data = try #require(sanitized.data(using: .utf8))
    let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let observations = try #require(root["observations"] as? [[String: Any]])

    #expect(observations.first?["value"] as? String == "TOKEN_AAAA")
    #expect(observations.first?["unit"] as? String == "mL/min/TOKEN_AAABmTOKEN_AAAC")
    #expect(observations.first?["sourceText"] as? String == sourceText)
}

private struct PromptAssertingModelProvider: HealthDataModelProvider {
    let expectedPrompt: String

    func extractAppleHealthData(
        from document: ImportedDocument,
        configuration: LLMConfiguration,
        prompt: ResolvedPrompt
    ) async throws -> String {
        #expect(prompt.content == expectedPrompt)
        #expect(prompt.source.description.contains("explicit file:"))
        #expect(document.fileName == "TOKEN_FILENAME")
        #expect(document.text.contains("TOKEN_"))
        #expect(configuration.model == "test/model")
        return #"{"observations":[]}"#
    }
}

#if !canImport(FoundationModels)
@Test func appleFoundationProviderFailsClearlyWhenFrameworkIsUnavailable() async throws {
    let document = ImportedDocument(
        url: URL(fileURLWithPath: "/tmp/sample.pdf"),
        fileName: "sample.pdf",
        documentType: "pdf",
        text: "Report date 2026-07-05\nHeight 178 cm",
        originalCharacterCount: 40,
        visibleCharacterCount: 40,
        wasTruncated: false
    )
    let configuration = LLMConfiguration(
        provider: .appleFoundation,
        apiKey: "",
        model: "apple-foundation",
        apiKeySource: "test"
    )

    await #expect(throws: LLMClientError.self) {
        _ = try await AppleFoundationModelProvider().extractAppleHealthData(
            from: document,
            configuration: configuration,
            prompt: try PromptResolver.resolve(for: configuration)
        )
    }
}
#endif

#if canImport(FoundationModels)
@Test func appleFoundationCandidateExtractionIncludesAllQuantitativeEvidenceLines() throws {
    guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else {
        return
    }

    let document = ImportedDocument(
        url: URL(fileURLWithPath: "/tmp/sample.pdf"),
        fileName: "TOKEN_FILENAME",
        documentType: "pdf",
        text: "Header\nHeight TOKEN_AAAA cm\nRoutine follow up\nBlood pressure TOKEN_AAAB/TOKEN_AAAC mmHg\nHbA1c TOKEN_AAAD mmol/mol",
        originalCharacterCount: 116,
        visibleCharacterCount: 116,
        wasTruncated: false
    )

    let candidates = try ObservationCandidateExtractor.extract(from: document.text)

    #expect(candidates.map(\.sourceText) == [
        "Height TOKEN_AAAA cm",
        "Blood pressure TOKEN_AAAB/TOKEN_AAAC mmHg",
        "HbA1c TOKEN_AAAD mmol/mol"
    ])
    #expect(candidates.map(\.deterministicName) == [
        "Height", "Blood pressure", "HbA1c"
    ])
}

@Test func appleFoundationPromptRequestsOnlyUnresolvedCandidateClassifications() throws {
    guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else {
        return
    }

    let document = ImportedDocument(
        url: URL(fileURLWithPath: "/tmp/sample.pdf"),
        fileName: "TOKEN_FILENAME",
        documentType: "pdf",
        text: "Header\nWeight TOKEN_AAAA kg\nNovel marker TOKEN_AAAB unit\nFooter without values",
        originalCharacterCount: 73,
        visibleCharacterCount: 73,
        wasTruncated: false
    )

    let candidates = try ObservationCandidateExtractor.extract(from: document.text)
    let prompt = ExtractionPromptBuilder.userPrompt(for: document, candidates: candidates)
    let classificationSection = try #require(
        prompt.components(separatedBy: "OBSERVATION CANDIDATES REQUIRING CLASSIFICATION\n").last?
            .components(separatedBy: "\n\nDOCUMENT TEXT").first
    )

    #expect(classificationSection.contains("CANDIDATE_AAAB | Novel marker"))
    #expect(!classificationSection.contains("Weight"))
    #expect(prompt.contains("Do not extract,\nvalidate, correct, or reproduce any observation value"))
}

@Test func appleFoundationUsesOneMetadataPromptWithStableCandidateIdentifiers() throws {
    guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else {
        return
    }

    let labels = (0..<13).compactMap { UnicodeScalar(65 + $0).map(String.init) }
    let lines = labels.map { "Measurement \($0) TOKEN_AAAA unit" }
    let document = ImportedDocument(
        url: URL(fileURLWithPath: "/tmp/sample.pdf"),
        fileName: "TOKEN_FILENAME",
        documentType: "pdf",
        text: lines.joined(separator: "\n"),
        originalCharacterCount: 300,
        visibleCharacterCount: 300,
        wasTruncated: false
    )

    let primaryPrompt = ExtractionPromptBuilder.userPrompt(for: document)
    let candidates = try ObservationCandidateExtractor.extract(from: document.text)
    let prompt = ExtractionPromptBuilder.userPrompt(for: document, candidates: candidates)

    #expect(primaryPrompt == prompt)
    #expect(candidates.count == 13)
    #expect(candidates.first?.id == "CANDIDATE_AAAA")
    #expect(candidates.last?.id == "CANDIDATE_AAAM")
    #expect(prompt.contains("CANDIDATE_AAAM | Measurement M"))
    #expect(prompt.contains("Swift code has already extracted every numeric observation candidate"))
}

@Test func sharedSourceVerifierRejectsTextualObservationValues() throws {
    #expect(try SourceEvidenceVerifier(catalog: HealthKitMetricCatalog.load()).verify(
        ["name": "Sex", "value": "Not specified", "sourceText": "Sex Not specified"],
        in: "Sex Not specified"
    ) == nil)
}

@Test func appleFoundationRestoresHbA1cTokenAndLaboratoryCategoryFromSourceSection() throws {
    guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else {
        return
    }

    let source = "TOKEN_HEMOGLOBIN_A_ONE_C TOKEN_AAAA mmol/mol < TOKEN_AAAB"
    let documentText = "Laboratory Results\n\(source)\nLifestyle Snapshot"
    let candidates = try ObservationCandidateExtractor.extract(from: documentText)
    let observation = ExtractedObservation(
        appleHealthCategory: "bodyMeasurement",
        name: "Hemoglobin A one C",
        value: "TOKEN_AAAA",
        unit: "mmol/mol",
        referenceRange: nil,
        status: nil,
        date: nil,
        time: nil,
        endDateOrTime: nil,
        sourceText: source
    )

    let sanitized = try normalizeLegacyObservations(
        [observation],
        documentText: documentText
    )

    #expect(sanitized.first?.name == "TOKEN_HEMOGLOBIN_A_ONE_C")
    #expect(sanitized.first?.appleHealthCategory == "lab")
    #expect(candidates.first?.deterministicName == "TOKEN_HEMOGLOBIN_A_ONE_C")
    #expect(candidates.first?.deterministicCategory == "lab")
    #expect(candidates.first?.value == "TOKEN_AAAA")
    #expect(candidates.first?.unit == "mmol/mol")
    #expect(candidates.first?.sourceText == source)
}

@Test func appleFoundationDisambiguatesSemanticNameOnSharedSourceLine() throws {
    guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else {
        return
    }

    let source = "TOKEN_OXYGEN_SATURATION TOKEN_AAAA %; TOKEN_VITAMIN_B_TWELVE TOKEN_AAAB pg/mL"
    let observation = ExtractedObservation(
        appleHealthCategory: "other",
        name: "Cobalamin",
        value: "TOKEN_AAAB",
        unit: "pg/mL",
        referenceRange: nil,
        status: nil,
        date: nil,
        time: nil,
        endDateOrTime: nil,
        sourceText: source
    )

    let repaired = try #require(normalizeLegacyObservations([observation], documentText: source).first)

    #expect(repaired.name == "TOKEN_VITAMIN_B_TWELVE")
    #expect(repaired.appleHealthCategory == "lab")
}

@Test func appleFoundationSemanticFallbackUsesRegistryForOtherClinicalTerms() throws {
    guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else {
        return
    }

    let oxygenSource = "TOKEN_OXYGEN_SATURATION TOKEN_AAAA % Room air"
    let thyroidSource = "TOKEN_THYROID_T_THREE TOKEN_AAAB nmol/L"
    let candidates = try ObservationCandidateExtractor.extract(
        from: "\(oxygenSource)\n\(thyroidSource)"
    )
    let oxygen = candidates.first
    let thyroid = candidates.last

    #expect(oxygen?.deterministicName == "TOKEN_OXYGEN_SATURATION")
    #expect(oxygen?.value == "TOKEN_AAAA")
    #expect(oxygen?.unit == "%")
    #expect(oxygen?.deterministicCategory == "vital")
    #expect(thyroid?.deterministicName == "TOKEN_THYROID_T_THREE")
    #expect(thyroid?.deterministicCategory == "lab")
}

@Test func sharedCandidateRetainsNumericValueAlongsideStatusText() throws {
    let source = "Temperature TOKEN_AAAA C Afebrile"
    let candidates = try ObservationCandidateExtractor.extract(from: source)
    #expect(candidates.count == 1)
    #expect(candidates.first?.value == "TOKEN_AAAA")
    #expect(candidates.first?.sourceText == source)
}

@Test func adapterContractPreservesNullFieldsAndRawResponse() throws {
    let raw = #"{"patient":{"dateOfBirth":null},"observations":[]}"#
    let exchange = try ModelProviderExchange(modelInput: "synthetic input", rawResponse: raw)
    let patient = exchange.response.root["patient"]?.foundationValue as? [String: Any]
    #expect(patient?["dateOfBirth"] is NSNull)
    #expect(exchange.rawResponse == raw)
    #expect(exchange.modelInput == "synthetic input")
}

private func normalizeLegacyObservations(
    _ observations: [ExtractedObservation], documentText: String
) throws -> [ExtractedObservation] {
    let document = ImportedDocument(
        url: URL(fileURLWithPath: "/tmp/synthetic.html"), fileName: "synthetic.html", documentType: "html",
        text: documentText, originalCharacterCount: documentText.count,
        visibleCharacterCount: documentText.count, wasTruncated: false
    )
    var root: [String: Any] = ["observations": observations.map(\.jsonObject)]
    try ExtractionResponsePostprocessor.normalize(&root, document: document)
    return (root["observations"] as? [[String: Any]] ?? []).map(ExtractedObservation.init(fields:))
}
#endif
