import Foundation
import Testing
@testable import HealthDataImporterCore

@Test func responseParserAppliesKnownRepairsOnlyWhenPolicyAllowsThem() throws {
    let repairable = """
    {
      "sourceSummary": {"inferredPrimaryDate": "2026-07-05",},
      "observations": [{"name": "Height", "value": NaN,},],
    }
    """

    #expect(throws: ValidationError.self) {
        try HealthKitResponseParser(repairPolicy: .none).parse(repairable)
    }

    let parsed = try HealthKitResponseParser(repairPolicy: .commonModelIssues).parse(repairable)
    #expect(parsed.observations.count == 1)
    #expect(parsed.fallbackDate == "2026-07-05")

    #expect(throws: ValidationError.self) {
        try HealthKitResponseParser(repairPolicy: .commonModelIssues).parse(#"{"observations":["#)
    }
}

@Test func responseParserRejectsValidJSONThatIsNotAnObject() {
    #expect(throws: ValidationError.self) {
        try HealthKitResponseParser().parse("[]")
    }
}

@Test func responseParserLimitsInvalidOutputPreviewLength() {
    let invalid = "{" + String(repeating: "x", count: 1_600)

    do {
        _ = try HealthKitResponseParser(repairPolicy: .none).parse(invalid)
        Issue.record("Expected malformed JSON to be rejected.")
    } catch ValidationError.invalidLLMJSON(let preview, _) {
        #expect(preview.count == 1_403)
        #expect(preview.hasSuffix("..."))
    } catch {
        Issue.record("Expected invalidLLMJSON, received \(error).")
    }
}

@Test func validatorUsesItsInjectedMetricCatalog() throws {
    let catalog = try testCatalog()
    let validator = HealthKitValidator(catalog: catalog)
    let raw = """
    {
      "observations": [
        {"name":"Height","value":"178","unit":"cm","date":"2026-07-05"},
        {"name":"Custom Metric","value":"4","unit":"widgets","date":"2026-07-05"}
      ]
    }
    """

    let output = try validator.validate(
        rawLLMResponse: raw,
        identityValidation: testIdentityValidation()
    )

    #expect(output.validation.summary.unsupported == 1)
    #expect(output.validation.summary.accepted == 1)
    #expect(output.validation.observations[0].decision == .unsupported)
    #expect(output.validation.observations[1].appleHealthKey == "HKQuantityTypeIdentifier.customMetric")
}

@Test func quantityRuleRejectsUnsupportedUnitAndOutOfRangeValue() throws {
    let catalog = try HealthKitMetricCatalog.load()
    let mapping = try #require(catalog.mapping(for: "Height"))
    let rule = HealthKitQuantityValidationRule()
    let unsupportedUnit = HealthKitObservationInput(
        observation: [
            "name": "Height", "value": "178", "unit": "furlongs", "date": "2026-07-05"
        ],
        fallbackDate: nil
    )
    let outOfRange = HealthKitObservationInput(
        observation: [
            "name": "Height", "value": "999", "unit": "cm", "date": "2026-07-05"
        ],
        fallbackDate: nil
    )

    let unsupportedResult = rule.validate(index: 0, input: unsupportedUnit, mapping: mapping)
    let rangeResult = rule.validate(index: 1, input: outOfRange, mapping: mapping)

    #expect(unsupportedResult.decision == .reject)
    #expect(unsupportedResult.reasons.contains { $0.contains("Unsupported unit 'furlongs'") })
    #expect(rangeResult.decision == .reject)
    #expect(rangeResult.reasons.contains { $0.contains("outside plausible range") })
}

@Test func observationDispatcherRejectsMissingFieldsAndMalformedValues() throws {
    let validator = HealthKitObservationValidator(catalog: try HealthKitMetricCatalog.load())
    let observations: [[String: Any]] = [
        [:],
        ["name": "Height", "value": "not numeric", "unit": "cm", "date": "2026-07-05"],
        ["name": "Height", "value": "178", "date": "2026-07-05"],
        ["name": "Blood pressure", "value": "not a pair", "unit": "mmHg", "date": "2026-07-05"]
    ]

    let results = observations.enumerated().map { index, observation in
        validator.validate(index: index, observation: observation, fallbackDate: nil)
    }

    #expect(results.map(\.decision) == [.reject, .reject, .reject, .reject])
    #expect(results[0].reasons == ["Missing observation name."])
    #expect(results[1].reasons == ["Missing or non-numeric value for Height."])
    #expect(results[2].reasons == ["Missing unit for Height."])
    #expect(results[3].reasons.first?.contains("systolic/diastolic") == true)
}

@Test func observationInputAcceptsNumericJSONValues() throws {
    let validator = HealthKitObservationValidator(catalog: try HealthKitMetricCatalog.load())

    let result = validator.validate(
        index: 0,
        observation: [
            "name": "Height",
            "value": NSNumber(value: 178),
            "unit": "cm",
            "date": "2026-07-05"
        ],
        fallbackDate: nil
    )

    #expect(result.decision == .accept)
    #expect(result.value == "178")
}

@Test func bloodPressureRuleRejectsReversedComponentPair() throws {
    let catalog = try HealthKitMetricCatalog.load()
    let mapping = try #require(catalog.mapping(for: "Blood pressure"))
    guard case .bloodPressure(let systolic, let diastolic) = mapping.valueDefinition else {
        Issue.record("Blood pressure catalog entry did not provide component metadata.")
        return
    }
    let input = HealthKitObservationInput(
        observation: [
            "name": "Blood pressure", "value": "70/90", "unit": "mmHg", "date": "2026-07-05"
        ],
        fallbackDate: nil
    )

    let result = HealthKitBloodPressureValidationRule().validate(
        index: 0,
        input: input,
        mapping: mapping,
        systolic: systolic,
        diastolic: diastolic
    )

    #expect(result.decision == .reject)
    #expect(result.reasons.contains("Diastolic pressure must be lower than systolic pressure."))
}

@Test func reportBuilderCountsEveryValidationDecision() {
    let observations = [
        testObservationValidation(index: 0, decision: .accept),
        testObservationValidation(index: 1, decision: .unsupported),
        testObservationValidation(index: 2, decision: .reject)
    ]

    let report = HealthKitValidationReportBuilder().build(
        totalObservationCount: observations.count,
        observations: observations
    )

    #expect(report.summary.totalObservations == 3)
    #expect(report.summary.accepted == 1)
    #expect(report.summary.unsupported == 1)
    #expect(report.summary.rejected == 1)
}

@Test func jsonValueConvertsAndEncodesEverySupportedShape() throws {
    let converted = try JSONValue(any: [
        "values": [true, NSNull(), NSNumber(value: 3.5), "text"]
    ])

    let data = try JSONEncoder().encode(converted)
    let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let values = try #require(object["values"] as? [Any])

    #expect(values.count == 4)
    #expect(values[0] as? Bool == true)
    #expect(values[1] is NSNull)
    #expect(values[2] as? Double == 3.5)
    #expect(values[3] as? String == "text")
    #expect(throws: ValidationError.self) {
        try JSONValue(any: Date())
    }
}

@Test func validationErrorsKeepActionableDescriptions() {
    let descriptions = [
        ValidationError.expectedObject.errorDescription,
        ValidationError.invalidLLMJSON("preview", "detail").errorDescription,
        ValidationError.invalidMappingResource("catalog.json", "detail").errorDescription,
        ValidationError.invalidUTF8.errorDescription,
        ValidationError.missingMappingResource.errorDescription,
        ValidationError.unsupportedJSONValue.errorDescription
    ]

    #expect(descriptions.allSatisfy { $0?.isEmpty == false })
    #expect(descriptions[1]?.contains("preview") == true)
    #expect(descriptions[2]?.contains("catalog.json") == true)
}

private func testCatalog() throws -> HealthKitMetricCatalog {
    let data = Data("""
    [
      {
        "displayName": "Custom Metric",
        "appleHealthCategory": "vital",
        "healthKitIdentifier": "HKQuantityTypeIdentifier.customMetric",
        "aliases": ["custom metric"],
        "promptNames": ["Custom Metric"],
        "canonicalUnit": "widgets",
        "minimum": 0,
        "maximum": 10,
        "units": [{"unit": "widgets"}]
      }
    ]
    """.utf8)
    let mappings = try JSONDecoder().decode([HealthKitMetricMapping].self, from: data)
    return try HealthKitMetricCatalog(mappings: mappings)
}

private func testIdentityValidation() -> IdentityValidationReport {
    IdentityValidationReport(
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
}

private func testObservationValidation(
    index: Int,
    decision: ValidationDecision
) -> ObservationValidation {
    ObservationValidation(
        index: index,
        name: nil,
        value: nil,
        unit: nil,
        date: nil,
        appleHealthCategory: nil,
        decision: decision,
        appleHealthKey: nil,
        canonicalValue: nil,
        canonicalUnit: nil,
        reasons: []
    )
}
