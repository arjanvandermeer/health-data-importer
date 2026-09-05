import Foundation
import Testing
@testable import HealthDataImporterCore
@testable import HealthDataImporterAppSupport

@Test(arguments: [false, true], TraceabilityCase.allCases)
func productionImportRequiresMatchingSourceEvidence(openRouter: Bool, scenario: TraceabilityCase) async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("synthetic.html")
    try "<p>Report date 2026-07-05</p><p>Height 178 cm</p><p>Weight 78 kg</p>".write(
        to: file, atomically: true, encoding: .utf8
    )
    let pipeline = HealthDataImportPipeline.live(
        identityProvider: TraceabilityIdentity(),
        providerOverride: TraceabilityProvider(openRouter: openRouter, scenario: scenario)
    )
    let processed = try await pipeline.processImport(
        at: file,
        configuration: LLMConfiguration(
            provider: openRouter ? .openRouter : .appleFoundation,
            apiKey: "test", model: "test", apiKeySource: "test"
        )
    )
    let presentation = try ImportResultPresentation(processedImport: processed)
    let expectedCount = scenario == .valid ? 1 : 0
    #expect(presentation.readyObservations.count == expectedCount)
    let pending = PendingHealthImport(
        documentDate: processed.documentDate,
        observations: presentation.readyObservations,
        sourceDocumentReference: String(repeating: "a", count: 64)
    )
    if scenario != .valid {
        #expect(throws: HealthKitMetricImportError.self) {
            _ = try HealthKitImportPlanner().makeRequests(for: pending)
        }
    } else {
        let requests = try HealthKitImportPlanner().makeRequests(for: pending)
        #expect(requests.count == 1)
        #expect(requests.first?.originalValue == "178")
        #expect(requests.first?.originalUnit == "cm")
    }
}

enum TraceabilityCase: CaseIterable, Sendable {
    case valid, fabricatedQuote, wrongValue, wrongUnit, wrongMetric, missingQuote, unknownToken, numericSubstring
}

private struct TraceabilityProvider: HealthDataModelProvider {
    let openRouter: Bool
    let scenario: TraceabilityCase

    func extractAppleHealthData(
        from document: ImportedDocument,
        configuration: LLMConfiguration,
        prompt: ResolvedPrompt
    ) async throws -> String {
        let line = try #require(document.text.components(separatedBy: .newlines).first { $0.contains("Height") })
        let tokens = line.split(whereSeparator: \.isWhitespace).map(String.init)
        var observation: [String: Any] = [
            "name": "Height", "value": tokens[1], "unit": tokens[2], "sourceText": line
        ]
        switch scenario {
        case .valid: break
        case .fabricatedQuote: observation["sourceText"] = "Height 179 cm"
        case .wrongValue: observation["value"] = "179"
        case .wrongUnit: observation["unit"] = "m"
        case .wrongMetric: observation["name"] = "Waist Circumference"
        case .missingQuote: observation["sourceText"] = NSNull()
        case .unknownToken: observation["value"] = "TOKEN_ZZZZ"
        case .numericSubstring: observation["value"] = "78"
        }
        let data = try JSONSerialization.data(withJSONObject: ["observations": [observation]])
        return String(decoding: data, as: UTF8.self)
    }
}

private struct TraceabilityIdentity: ActiveUserIdentityProviding {
    func activeUserIdentity() async -> ActiveUserIdentity {
        ActiveUserIdentity(
            localAccountFullName: nil, contactsMeCardName: nil, contactsMeCardDateOfBirth: nil,
            contactsStatus: "test", healthKitDateOfBirth: nil, healthKitStatus: "test"
        )
    }
}

@Test func sourcePositionsAndOriginalDebugTextReferToUncompressedDocument() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("synthetic.html")
    let filler = String(repeating: "<p>Background narrative without measurements.</p>", count: 3_000)
    try ("<p>Report date 2026-07-05</p>" + filler + "<p>Height 178 cm</p>").write(
        to: file, atomically: true, encoding: .utf8
    )
    let document = try DocumentReader.importDocument(from: file)
    #expect(document.wasTruncated)
    let processed = try await HealthDataImportPipeline.live(
        identityProvider: TraceabilityIdentity(),
        providerOverride: TraceabilityProvider(openRouter: true, scenario: .valid)
    ).processImport(at: file, configuration: LLMConfiguration(apiKey: "test", model: "test", apiKeySource: "test"))
    let root = try #require(JSONSerialization.jsonObject(with: Data(processed.output.utf8)) as? [String: Any])
    let validation = try #require(root["validation"] as? [String: Any])
    let observation = try #require((validation["observations"] as? [[String: Any]])?.first)
    let evidence = try #require(observation["sourceEvidence"] as? [String: Any])
    let expectedOffset = (document.securityScanText as NSString).range(of: "Height 178 cm").location
    #expect(evidence["sourceOffset"] as? Int == expectedOffset)
    #expect(evidence["occurrenceID"] as? String == "source:\(expectedOffset):13")
    #expect(processed.processingData?.originalOCRData == document.securityScanText)
}
