import Foundation
import Testing
@testable import HealthDataImporterCore

@Test func sourceDatePolicyOverridesModelDatesAndRejectsDuplicateSourceClaims() throws {
    let source = "Measurement date 2026-07-01\nWeight 78 kg"
    let observation: [String: JSONValue] = [
        "name": .string("Weight"), "value": .string("78"), "unit": .string("kg"),
        "sourceText": .string("Weight 78 kg"), "date": .string("2099-01-01"),
        "sourceEvidence": .object(["occurrenceID": .string("forged")])
    ]
    let response = ParsedHealthKitResponse(root: [
        "observations": .array([.object(observation), .object(observation)]),
        "sourceSummary": .object([:])
    ])
    let result = try SourceDatePolicy.apply(to: response, source: source)
    let rows = try #require(result.root["observations"]?.foundationValue as? [[String: Any]])
    #expect(rows[0]["date"] as? String == "2026-07-01")
    #expect(rows[1]["date"] is NSNull)
    #expect(rows[1]["sourceDateStatus"] as? String == "unverifiedOrDuplicateSource")
    #expect(try SourceDatePolicy.apply(to: result, source: source).root == result.root)
    let restored = try SourceDatePolicy.apply(to: HealthKitResponseParser.parseProviderResponse(result.serialized()), source: source)
    #expect(restored.root == result.root)
}

@Test func sourceDatePolicyRequiresARealDateEvenWhenModelProvidesOne() throws {
    let source = "DOB 1985-01-01 Weight 78 kg"
    let response = try HealthKitResponseParser.parseProviderResponse(#"{"observations":[{"name":"Weight","value":"78","unit":"kg","sourceText":"Weight 78 kg","date":"2026-07-01"}]}"#)
    let result = try SourceDatePolicy.apply(to: response, source: source)
    let rows = try #require(result.root["observations"]?.foundationValue as? [[String: Any]])
    #expect(rows[0]["date"] is NSNull)
    #expect(rows[0]["sourceDateStatus"] as? String == "missingOrAmbiguous")
}

@Test func sourceDatePolicyRetainsExactCompositeValueAndNamedDate() throws {
    let source = "Report date 5 July 2026\nBlood pressure 122 / 78 mmHg"
    let response = try HealthKitResponseParser.parseProviderResponse(#"{"observations":[{"name":"Blood Pressure","value":"122/78","unit":"mmHg","sourceText":"Blood pressure 122 / 78 mmHg"}]}"#)
    let result = try SourceDatePolicy.apply(to: response, source: source)
    let rows = try #require(result.root["observations"]?.foundationValue as? [[String: Any]])
    #expect(rows[0]["value"] as? String == "122 / 78")
    #expect(rows[0]["date"] as? String == "2026-07-05")
    let evidence = try #require(rows[0]["sourceEvidence"] as? [String: Any])
    let date = try #require(evidence["dateEvidence"] as? [String: Any])
    #expect(date["originalText"] as? String == "5 July 2026")
}
