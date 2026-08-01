import Foundation
import Testing
@testable import HealthDataImporterCore

@Test func promptKeepsExtractionSeparateFromValidation() {
    #expect(Prompt.system.contains("Extract only. Do not validate"))
    #expect(Prompt.system.contains("Swift code validates them later"))
}

@Test func promptDefinesDeterministicObservationCategories() {
    #expect(Prompt.system.contains(#"Use "bodyMeasurement" for: Height, Weight, Body Mass, BMI, Body Fat Percentage, Waist Circumference."#))
    #expect(Prompt.system.contains(#"Use "vital" for: Heart Rate, Resting Heart Rate, Resting pulse, HRV, Blood pressure, Respiratory Rate, Oxygen saturation, Temperature."#))
    #expect(Prompt.system.contains(#"Use "activity" for: Step Count, Steps."#))
    #expect(Prompt.system.contains(#"Use "nutrition" for: Dietary Energy, Calories, Water."#))
    #expect(Prompt.system.contains(#"Use "lab" for: Fasting glucose, Blood glucose."#))
    #expect(Prompt.system.contains("Do not choose a category from clinical interpretation"))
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

@Test func llmProviderParsesOpenRouterAndAppleFoundationAliases() {
    #expect(LLMProvider(configuredValue: "openrouter") == .openRouter)
    #expect(LLMProvider(configuredValue: "open-router") == .openRouter)
    #expect(LLMProvider(configuredValue: "apple-foundation") == .appleFoundation)
    #expect(LLMProvider(configuredValue: "Apple Foundation Models") == .appleFoundation)
    #expect(LLMProvider(configuredValue: "unsupported-provider") == nil)
}

@Test func appleFoundationUsesCompactBundledPrompt() {
    let configuration = LLMConfiguration(
        provider: .appleFoundation,
        apiKey: "",
        model: "apple-foundation",
        apiKeySource: "test"
    )

    let prompt = PromptResolver.systemPrompt(for: configuration)

    #expect(prompt.contains("You extract Apple Health import data"))
    #expect(prompt.contains("Use the FoundationModels guided Swift structure supplied by the app"))
    #expect(prompt.contains("Only emit an observation when the document text contains a concrete value"))
    #expect(prompt.contains("Do not emit observations with value nil."))
    #expect(prompt.contains("Do not emit observations with sourceText nil."))
    #expect(prompt.contains("Never invent a fallback date such as 2000-01-01."))
    #expect(prompt.contains("Use ISO calendar dates as YYYY-MM-DD"))
    #expect(prompt.contains("Swift code performs deterministic validation after extraction."))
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

    #expect(PromptResolver.systemPrompt(for: configuration) == "custom test prompt")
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
            configuration: configuration
        )
    }
}
#endif

#if canImport(FoundationModels)
@Test func appleFoundationPostprocessorDropsUntraceableObservations() throws {
    guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else {
        return
    }

    let document = ImportedDocument(
        url: URL(fileURLWithPath: "/tmp/sample.pdf"),
        fileName: "TOKEN_FILENAME",
        documentType: "pdf",
        text: "Report date TOKEN_AAAA July TOKEN_AAAB\nHeight TOKEN_AAAC cm",
        originalCharacterCount: 64,
        visibleCharacterCount: 64,
        wasTruncated: false
    )
    let extraction = appleFoundationExtraction(
        observations: [
            AppleFoundationObservation(
                appleHealthCategory: "bodyMeasurement",
                name: "Height",
                value: "TOKEN_AAAC",
                unit: "cm",
                referenceRange: nil,
                status: nil,
                date: nil,
                time: nil,
                endDateOrTime: nil,
                sourceText: "Height TOKEN_AAAC cm"
            ),
            AppleFoundationObservation(
                appleHealthCategory: "bodyMeasurement",
                name: "Weight",
                value: "TOKEN_AAAD",
                unit: "kg",
                referenceRange: nil,
                status: nil,
                date: nil,
                time: nil,
                endDateOrTime: nil,
                sourceText: "Weight TOKEN_AAAD kg"
            ),
            AppleFoundationObservation(
                appleHealthCategory: "vital",
                name: "Temperature",
                value: nil,
                unit: "C",
                referenceRange: nil,
                status: nil,
                date: nil,
                time: nil,
                endDateOrTime: nil,
                sourceText: "Temperature TOKEN_AAAE C"
            )
        ]
    )

    let sanitized = AppleFoundationExtractionPostprocessor.sanitize(extraction, document: document)

    #expect(sanitized.sourceSummary.fileName == "TOKEN_FILENAME")
    #expect(sanitized.observations.map(\.name) == ["Height"])
    #expect(sanitized.warnings.contains {
        $0.contains("2 observations without source-traceable values")
    })
}

@Test func appleFoundationPostprocessorClearsUntraceablePatientMetadata() throws {
    guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else {
        return
    }

    let document = ImportedDocument(
        url: URL(fileURLWithPath: "/tmp/sample.pdf"),
        fileName: "TOKEN_FILENAME",
        documentType: "pdf",
        text: "Patient name TOKEN_AAAA\nReport date TOKEN_AAAB July TOKEN_AAAC",
        originalCharacterCount: 63,
        visibleCharacterCount: 63,
        wasTruncated: false
    )
    var extraction = appleFoundationExtraction(observations: [])
    extraction.patient.name = "Invented Patient"
    extraction.patient.dateOfBirth = "2000-01-01"
    extraction.patient.sourceText = "Patient name TOKEN_AAAA"

    let sanitized = AppleFoundationExtractionPostprocessor.sanitize(extraction, document: document)

    #expect(sanitized.patient.name == nil)
    #expect(sanitized.patient.dateOfBirth == nil)
    #expect(sanitized.warnings.contains {
        $0.contains("patient metadata that was not present")
    })
}

@Test func appleFoundationPostprocessorRepairsSourceTextFromEvidenceLine() throws {
    guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else {
        return
    }

    let document = ImportedDocument(
        url: URL(fileURLWithPath: "/tmp/sample.pdf"),
        fileName: "TOKEN_FILENAME",
        documentType: "pdf",
        text: "Vital Signs\nWeight TOKEN_AAAA kg BMI TOKEN_AAAB kg/m2",
        originalCharacterCount: 58,
        visibleCharacterCount: 58,
        wasTruncated: false
    )
    let extraction = appleFoundationExtraction(
        observations: [
            AppleFoundationObservation(
                appleHealthCategory: "bodyMeasurement",
                name: "Weight",
                value: "TOKEN_AAAA",
                unit: "kg",
                referenceRange: nil,
                status: nil,
                date: nil,
                time: nil,
                endDateOrTime: nil,
                sourceText: "Weight reading TOKEN_AAAA kg"
            )
        ]
    )

    let sanitized = AppleFoundationExtractionPostprocessor.sanitize(extraction, document: document)

    #expect(sanitized.observations.count == 1)
    #expect(sanitized.observations.first?.sourceText == "Weight TOKEN_AAAA kg BMI TOKEN_AAAB kg/m2")
}

@Test func appleFoundationJSONEncoderPreservesNullShape() throws {
    guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else {
        return
    }

    let json = try AppleFoundationJSONEncoder.encode(appleFoundationExtraction(observations: []))
    let root = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    let patient = try #require(root["patient"] as? [String: Any])
    let sourceSummary = try #require(root["sourceSummary"] as? [String: Any])

    #expect(patient.keys.contains("dateOfBirth"))
    #expect(patient["dateOfBirth"] is NSNull)
    #expect(sourceSummary["fileName"] as? String == "TOKEN_FILENAME")
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
private func appleFoundationExtraction(observations: [AppleFoundationObservation]) -> AppleFoundationHealthExtraction {
    AppleFoundationHealthExtraction(
        sourceSummary: AppleFoundationSourceSummary(
            fileName: "TOKEN_FILENAME",
            documentType: "pdf",
            inferredPrimaryDate: nil,
            primaryDateBasis: "unknown",
            dateRangeFound: nil,
            truncated: false
        ),
        patient: AppleFoundationPatient(
            name: nil,
            age: nil,
            dateOfBirth: nil,
            sex: nil,
            identifiers: [],
            sourceText: nil
        ),
        clinician: AppleFoundationClinician(
            name: nil,
            role: nil,
            specialty: nil,
            identifier: nil,
            sourceText: nil
        ),
        organization: AppleFoundationOrganization(
            name: nil,
            address: nil,
            phone: nil,
            sourceText: nil
        ),
        encounter: AppleFoundationEncounter(
            date: nil,
            type: nil,
            reason: nil,
            sourceText: nil
        ),
        observations: observations,
        medications: [],
        conditions: [],
        allergies: [],
        immunizations: [],
        procedures: [],
        appointments: [],
        warnings: []
    )
}
#endif
