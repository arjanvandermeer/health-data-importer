import Foundation
import Testing
@testable import HealthDataImporterCore

@Test func verifiedTimesSurviveValidationAndSerializationForRepeatedMeasurements() throws {
    let source = "Measurement date 2026-07-05\nWeight 78 kg at 08:30Z\nWeight 78 kg at 09:30Z"
    let parsed = try HealthKitResponseParser.parseProviderResponse(#"{"observations":[{"name":"Weight","value":"78","unit":"kg","sourceText":"Weight 78 kg","time":"23:59"},{"name":"Weight","value":"78","unit":"kg","sourceText":"Weight 78 kg","time":"23:59"}]}"#)
    let dated = try SourceDatePolicy.apply(to: parsed, source: source)
    let identity = IdentityValidationReport(decision: .unableToVerify,
        extractedPatient: .init(name: nil, dateOfBirth: nil),
        activeUser: .init(localAccountFullName: nil, contactsMeCardName: nil, contactsMeCardDateOfBirth: nil,
                          contactsStatus: "not tested", healthKitDateOfBirth: nil, healthKitStatus: "not tested"),
        checks: [], reasons: [])
    let output = try HealthKitValidator.validate(rawLLMResponse: dated.serialized(), identityValidation: identity)
    let verified = try SourceEvidenceVerifier(catalog: HealthKitMetricCatalog.load()).validate(output, source: source)
    #expect(verified.validation.observations.map(\.time) == ["08:30Z", "09:30Z"])
    #expect(verified.validation.summary.accepted == 2)
    #expect(Set(verified.validation.observations.compactMap { $0.sourceEvidence?.occurrenceID }).count == 2)
    let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(verified)) as? [String: Any])
    let rows = try #require((json["validation"] as? [String: Any])?["observations"] as? [[String: Any]])
    #expect(rows.map { $0["time"] as? String } == ["08:30Z", "09:30Z"])
}

@Test func sourceTimesComeFromEvidenceNotTheModel() throws {
    for (source, expected) in [
        ("Report date 2026-07-05 08:30\nWeight 78 kg", "08:30"),
        ("Report date 2026-07-05T08:30:00Z\nWeight 78 kg", "08:30:00Z"),
        ("Report date 2026-07-05 08:30\nWeight 78 kg at 09:15:30Z", "09:15:30Z"),
        ("Report date 2026-07-05\nWeight 78 kg at 08:30+02:00", "08:30+02:00"),
        ("Report date 2026-07-05\nWeight 78 kg at 08:30 and 09:30", ""),
        ("Report date 2026-07-05\nWeight 78 kg", ""),
        ("Report date 2026-07-05\nWeight 78 kg at 99:30", ""),
        ("Report date 2026-07-05\nWeight 78 kg at 08:30+25:00", ""),
        ("Report date 2026-07-05\nWeight 78 kg at 99:30+02:00", ""),
        ("Report date 2026-07-05\nWeight 78 kg at 09:30 PM", ""),
        ("Report date 2026-07-05\nWeight 78 kg at 09:30p.m.", ""),
        ("Report date 2026-07-05\nWeight 78 kg at 09:30 UTC", ""),
        ("Report date 2026-07-05\nWeight 78 kg at 09:30UTC", ""),
        ("Report date 2026-07-05\nWeight 78 kg at 09:30:00.125Z", ""),
        ("Report date 2026-07-05 07:00\nWeight 78 kg at 09:30PM", ""),
        ("Report date 2026-07-05 07:00\nWeight 78 kg at 09:30 and 99:30", "")
    ] {
        let response = try HealthKitResponseParser.parseProviderResponse(#"{"observations":[{"name":"Weight","value":"78","unit":"kg","sourceText":"Weight 78 kg","time":"23:59"}]}"#)
        let result = try SourceDatePolicy.apply(to: response, source: source)
        let rows = try #require(result.root["observations"]?.foundationValue as? [[String: Any]])
        #expect((rows[0]["time"] as? String ?? "") == expected)
        if !expected.isEmpty {
            let evidence = try #require((rows[0]["sourceEvidence"] as? [String: Any])?["timeEvidence"] as? [String: Any])
            let offset = Int(try #require(evidence["sourceOffset"] as? Double))
            let length = Int(try #require(evidence["sourceLength"] as? Double))
            #expect((source as NSString).substring(with: NSRange(location: offset, length: length)) == expected)
        }
    }
}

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
