import Foundation
import Testing
@testable import HealthDataImporterCore

@Test func bundledHealthKitCatalogOwnsAliasesCategoriesUnitsAndBloodPressureComponents() throws {
    let catalog = try HealthKitMetricCatalog.load()
    let bodyMass = try #require(catalog.mapping(for: "weight"))
    let temperature = try #require(catalog.mapping(for: "temp"))
    let bloodPressure = try #require(catalog.mapping(for: "BP"))

    #expect(bodyMass.displayName == "Body Mass")
    #expect(bodyMass.appleHealthCategory == "bodyMeasurement")
    #expect(bodyMass.sourceUnit(in: "Weight TOKEN_AAAA pounds") == "pounds")
    #expect(bodyMass.components.isEmpty)
    #expect(bodyMass.supportedUnits.contains("kilograms"))
    #expect(temperature.appleHealthCategory == "vital")
    #expect(temperature.sourceUnit(in: "Temperature TOKEN_AAAA C") == "C")
    #expect(catalog.mapping(for: "BMI")?.sourceUnit(in: "BMI TOKEN_AAAA kg/m²") == "kg/m²")
    #expect(bloodPressure.valueKind == .bloodPressure)
    #expect(bloodPressure.healthKitIdentifier == "HKCorrelationTypeIdentifier.bloodPressure")
    #expect(
        bloodPressure.components.first { $0.role == "systolic" }?.healthKitIdentifier
            == "HKQuantityTypeIdentifier.bloodPressureSystolic"
    )
    #expect(
        bloodPressure.components.first { $0.role == "diastolic" }?.healthKitIdentifier
            == "HKQuantityTypeIdentifier.bloodPressureDiastolic"
    )
    #expect(catalog.sourceContainsEquivalentUnit("count", in: "Steps TOKEN_AAAA steps"))
    #expect(!catalog.sourceContainsEquivalentUnit("furlongs", in: "Height TOKEN_AAAA cm"))
}

@Test func bloodPressureCatalogEntryRequiresBothComponents() {
    let data = Data("""
    [
      {
        "displayName": "Blood Pressure",
        "appleHealthCategory": "vital",
        "healthKitIdentifier": "HKCorrelationTypeIdentifier.bloodPressure",
        "aliases": ["blood pressure"],
        "promptNames": ["Blood pressure"],
        "canonicalUnit": "mmHg",
        "minimum": 30,
        "maximum": 260,
        "valueKind": "bloodPressure",
        "components": [
          {"role":"systolic","healthKitIdentifier":"systolic","minimum":50,"maximum":260}
        ],
        "units": [{"unit": "mmHg"}]
      }
    ]
    """.utf8)

    #expect(throws: DecodingError.self) {
        try JSONDecoder().decode([HealthKitMetricMapping].self, from: data)
    }
}

@Test func healthKitCatalogRejectsAliasesSharedByDifferentMetrics() throws {
    let data = Data("""
    [
      {
        "displayName": "First",
        "appleHealthCategory": "vital",
        "healthKitIdentifier": "HKQuantityTypeIdentifier.first",
        "aliases": ["shared"],
        "promptNames": ["First"],
        "canonicalUnit": "count",
        "minimum": 0,
        "maximum": 1,
        "units": [{"unit": "count"}]
      },
      {
        "displayName": "Second",
        "appleHealthCategory": "vital",
        "healthKitIdentifier": "HKQuantityTypeIdentifier.second",
        "aliases": ["shared"],
        "promptNames": ["Second"],
        "canonicalUnit": "count",
        "minimum": 0,
        "maximum": 1,
        "units": [{"unit": "count"}]
      }
    ]
    """.utf8)
    let mappings = try JSONDecoder().decode([HealthKitMetricMapping].self, from: data)

    do {
        _ = try HealthKitMetricCatalog(mappings: mappings)
        Issue.record("Expected duplicate aliases to be rejected.")
    } catch let error as ValidationError {
        #expect(error.errorDescription?.contains("Alias 'shared' is shared") == true)
    }
}

@Test func healthKitCatalogRejectsEachInvalidCatalogInvariant() throws {
    let valid = try scalarMapping()
    let duplicateIdentifier = try scalarMapping(
        displayName: "Second",
        identifier: valid.healthKitIdentifier,
        aliases: ["second"]
    )
    let cases: [(String, [HealthKitMetricMapping])] = [
        ("at least one metric", []),
        ("requires a display name", [try scalarMapping(displayName: "")]),
        ("minimum greater", [try scalarMapping(minimum: 2, maximum: 1)]),
        ("Duplicate HealthKit identifier", [valid, duplicateIdentifier]),
        ("unsupported category", [try scalarMapping(category: "workout")]),
        ("at least one prompt name", [try scalarMapping(promptNames: [])]),
        ("contains an empty alias", [try scalarMapping(aliases: [""])])
    ]

    for (expectedDetail, mappings) in cases {
        do {
            _ = try HealthKitMetricCatalog(mappings: mappings)
            Issue.record("Expected catalog rejection containing '\(expectedDetail)'.")
        } catch let error as ValidationError {
            #expect(error.errorDescription?.contains(expectedDetail) == true)
        }
    }
}

@Test func scalarCatalogEntryRejectsCorrelationComponents() throws {
    let object = scalarMappingObject()
    var invalid = object
    invalid["components"] = [[
        "role": "systolic",
        "healthKitIdentifier": "systolic",
        "minimum": 50,
        "maximum": 260
    ]]
    let data = try JSONSerialization.data(withJSONObject: invalid)

    #expect(throws: DecodingError.self) {
        try JSONDecoder().decode(HealthKitMetricMapping.self, from: data)
    }
}

@Test func catalogPromptGuidanceOmitsCategoriesWithNoMappedNames() throws {
    let catalog = try HealthKitMetricCatalog(mappings: [try scalarMapping(category: "vital")])

    let prompt = catalog.promptGuidance

    #expect(prompt.contains(#"Use "vital" for: Metric."#))
    #expect(!prompt.contains(#"Use "bodyMeasurement" for:"#))
}

@Test func openRouterPostprocessingUsesCatalogCategoryInsteadOfModelCategory() throws {
    let document = ImportedDocument(
        url: URL(fileURLWithPath: "/tmp/sample.pdf"),
        fileName: "TOKEN_FILENAME",
        documentType: "pdf",
        text: "Weight TOKEN_AAAA kg\nBlood pressure TOKEN_AAAB/TOKEN_AAAC mmHg\nFasting glucose TOKEN_AAAD mmol/L",
        originalCharacterCount: 100,
        visibleCharacterCount: 100,
        wasTruncated: false
    )
    let modelJSON = """
    {
      "observations": [
        {"name":"Weight","value":"TOKEN_AAAA","unit":"kg","appleHealthCategory":"vital"},
        {"name":"Blood pressure","value":"TOKEN_AAAB/TOKEN_AAAC","unit":"mmHg","appleHealthCategory":"nutrition"},
        {"name":"Fasting glucose","value":"TOKEN_AAAD","unit":"mmol/L","appleHealthCategory":"activity"}
      ]
    }
    """

    let sanitized = try OpenRouterExtractionPostprocessor.sanitize(modelJSON, document: document)
    let data = try #require(sanitized.data(using: .utf8))
    let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let observations = try #require(root["observations"] as? [[String: Any]])

    #expect(observations.compactMap { $0["appleHealthCategory"] as? String } == [
        "bodyMeasurement", "vital", "lab"
    ])
}

@Test func promptRendererAppendsCatalogGuidanceWhenTemplateHasNoMarker() throws {
    let catalog = try HealthKitMetricCatalog.load()

    let rendered = Prompt.renderCatalogGuidance(in: "custom base prompt", catalog: catalog)

    #expect(rendered.hasPrefix("custom base prompt\n\n"))
    #expect(rendered.contains("generated from healthkit-metrics.json"))
    #expect(rendered.contains("Blood pressure"))
}

@Test func openRouterPostprocessingCanonicalizesCompositeAliasesForOneMetric() throws {
    let sourceText = "Weight TOKEN_AAAA kg"
    let document = ImportedDocument(
        url: URL(fileURLWithPath: "/tmp/sample.pdf"),
        fileName: "TOKEN_FILENAME",
        documentType: "pdf",
        text: sourceText,
        originalCharacterCount: sourceText.count,
        visibleCharacterCount: sourceText.count,
        wasTruncated: false
    )
    let modelJSON = """
    {
      "observations": [
        {
          "name":"Weight, Body Mass",
          "value":"TOKEN_AAAA",
          "unit":"kg",
          "sourceText":"Weight TOKEN_AAAA kg",
          "appleHealthCategory":"vital"
        }
      ]
    }
    """

    let sanitized = try OpenRouterExtractionPostprocessor.sanitize(modelJSON, document: document)
    let data = try #require(sanitized.data(using: .utf8))
    let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let observations = try #require(root["observations"] as? [[String: Any]])
    let observation = try #require(observations.first)

    #expect(observation["name"] as? String == "Weight")
    #expect(observation["appleHealthCategory"] as? String == "bodyMeasurement")
    #expect(observation["value"] as? String == "TOKEN_AAAA")
    #expect(observation["unit"] as? String == "kg")
    #expect(observation["sourceText"] as? String == sourceText)
}

@Test func catalogDoesNotResolveCompositeNamesAcrossDifferentMetrics() throws {
    let catalog = try HealthKitMetricCatalog.load()

    #expect(catalog.mappingForCompositeAliases(for: "Weight, Body Mass")?.healthKitIdentifier
        == "HKQuantityTypeIdentifier.bodyMass")
    #expect(catalog.mappingForCompositeAliases(for: "Weight") == nil)
    #expect(catalog.mappingForCompositeAliases(for: "Unknown measurement") == nil)
    #expect(catalog.mappingForCompositeAliases(for: "Weight, BMI") == nil)
    #expect(catalog.mappingForCompositeAliases(for: "Weight, Unknown measurement") == nil)
}

@Test func bloodPressureValidationRejectsUnitsOutsideItsCatalogEntry() throws {
    let raw = """
    {
      "observations": [
        {"appleHealthCategory":"nutrition","name":"Blood pressure","value":"122/78","unit":"kPa","date":"2026-07-05"}
      ]
    }
    """

    let output = try HealthKitValidator.validate(
        rawLLMResponse: raw,
        identityValidation: IdentityValidationReport(
            decision: .unableToVerify,
            extractedPatient: .init(name: nil, dateOfBirth: nil),
            activeUser: .init(
                localAccountFullName: nil,
                contactsMeCardName: nil,
                contactsMeCardDateOfBirth: nil,
                contactsStatus: "test",
                healthKitDateOfBirth: nil,
                healthKitStatus: "test"
            ),
            checks: [],
            reasons: []
        )
    )

    #expect(output.validation.summary.rejected == 1)
    #expect(output.validation.observations.first?.reasons == ["Blood pressure requires unit mmHg."])
}

#if canImport(FoundationModels)
@Test func appleAndOpenRouterProviderPathsResolveTheSameCatalogCategories() throws {
    guard #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) else {
        return
    }

    let text = """
    Weight TOKEN_AAAA kg
    Blood pressure TOKEN_AAAB/TOKEN_AAAC mmHg
    Fasting glucose TOKEN_AAAD mmol/L
    """
    let candidates = try AppleFoundationObservationCandidateExtractor.extract(from: text)
    let catalog = try HealthKitMetricCatalog.load()

    #expect(candidates.map(\.deterministicCategory) == ["bodyMeasurement", "vital", "lab"])
    for candidate in candidates {
        #expect(
            candidate.deterministicCategory == catalog.category(for: candidate.rawLabel),
            "Apple candidate category drifted for \(candidate.rawLabel)."
        )
    }
}
#endif

private func scalarMapping(
    displayName: String = "Metric",
    identifier: String = "HKQuantityTypeIdentifier.metric",
    category: String = "vital",
    aliases: [String] = ["metric"],
    promptNames: [String] = ["Metric"],
    minimum: Double = 0,
    maximum: Double = 10
) throws -> HealthKitMetricMapping {
    var object = scalarMappingObject()
    object["displayName"] = displayName
    object["healthKitIdentifier"] = identifier
    object["appleHealthCategory"] = category
    object["aliases"] = aliases
    object["promptNames"] = promptNames
    object["minimum"] = minimum
    object["maximum"] = maximum
    let data = try JSONSerialization.data(withJSONObject: object)
    return try JSONDecoder().decode(HealthKitMetricMapping.self, from: data)
}

private func scalarMappingObject() -> [String: Any] {
    [
        "displayName": "Metric",
        "appleHealthCategory": "vital",
        "healthKitIdentifier": "HKQuantityTypeIdentifier.metric",
        "aliases": ["metric"],
        "promptNames": ["Metric"],
        "canonicalUnit": "count",
        "minimum": 0,
        "maximum": 10,
        "units": [["unit": "count"]]
    ]
}
