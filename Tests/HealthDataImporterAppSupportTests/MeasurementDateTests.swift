import Foundation
import Testing
@testable import HealthDataImporterCore
@testable import HealthDataImporterAppSupport

@Test(arguments: [false, true], MeasurementDateCase.allCases)
func productionImportAssociatesEachMeasurementWithItsSourceDate(openRouter: Bool, scenario: MeasurementDateCase) async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("dates.html")
    let html = scenario.text.components(separatedBy: "\n").map { "<p>\($0)</p>" }.joined()
    try html.write(to: file, atomically: true, encoding: .utf8)
    let processed = try await HealthDataImportPipeline.live(
        identityProvider: DateTestIdentity(), providerOverride: DateTestProvider()
    ).processImport(at: file, configuration: LLMConfiguration(
        provider: openRouter ? .openRouter : .appleFoundation,
        apiKey: "test", model: "test", apiKeySource: "test"
    ))
    let presentation = try ImportResultPresentation(processedImport: processed)
    #expect(presentation.readyObservations.compactMap(\.date) == scenario.expectedDates)
    if scenario == .unknownDateRepeatedValue {
        #expect(presentation.readyObservations.map(\.index) == [0])
    }
    let saved = try ImportResultPresentation(processedImport: ProcessedImport(output: processed.output, documentDate: processed.documentDate))
    #expect(saved.observations == presentation.observations)
    let root = try #require(JSONSerialization.jsonObject(with: Data(processed.output.utf8)) as? [String: Any])
    let validation = try #require(root["validation"] as? [String: Any])
    let observations = try #require(validation["observations"] as? [[String: Any]])
    for observation in observations where observation["decision"] as? String == "accept" {
        let evidence = try #require(observation["sourceEvidence"] as? [String: Any])
        let date = try #require(evidence["dateEvidence"] as? [String: Any])
        let offset = try #require(date["sourceOffset"] as? Int)
        let length = try #require(date["sourceLength"] as? Int)
        let source = try #require(processed.processingData?.originalOCRData) as NSString
        #expect(source.substring(with: NSRange(location: offset, length: length)) == date["originalText"] as? String)
        #expect(date["date"] as? String == observation["date"] as? String)
    }
    if !scenario.expectedDates.isEmpty {
        let pending = PendingHealthImport(
            documentDate: processed.documentDate, observations: presentation.readyObservations,
            sourceDocumentReference: String(repeating: "b", count: 64)
        )
        let requests = try HealthKitImportPlanner().makeRequests(for: pending)
        let repeated = try HealthKitImportPlanner().makeRequests(for: pending)
        #expect(requests.count == scenario.expectedDates.count)
        #expect(Set(requests.map(\.externalUUID)).count == requests.count)
        #expect(requests.map(\.externalUUID) == repeated.map(\.externalUUID))
        #expect(Set(presentation.readyObservations.compactMap(\.sourceOccurrenceID)).count == requests.count)
    }
}

enum MeasurementDateCase: CaseIterable, Sendable {
    case repeatedValuesAcrossDates, datesOnRows, narrativeDate, specimenBeforeReport
    case reportFallback, missingDate, birthDateOnly, ambiguousDate, invalidDate, explicitlyUnknownDate
    case competingDates, sameDateRepeatedValues, unknownDateRepeatedValue

    var text: String {
        switch self {
        case .repeatedValuesAcrossDates:
            "Report date 2026-07-05\nMeasurement date 2026-07-01\nWeight 78 kg\nMeasurement date 2026-07-02\nWeight 78 kg"
        case .datesOnRows:
            "2026-07-01 Weight 78 kg\n2026-07-02 Weight 79 kg"
        case .narrativeDate:
            "Her weight was 78 kg on 2026-07-01"
        case .specimenBeforeReport:
            "Specimen date 2026-07-01\nReport date 2026-07-05\nFasting glucose 5.1 mmol/L"
        case .reportFallback:
            "Report date 2026-07-05\nWeight 78 kg"
        case .missingDate:
            "Weight 78 kg"
        case .birthDateOnly:
            "Date of birth 01 Jan 1985\nWeight 78 kg"
        case .ambiguousDate:
            "Measurement date 05/07/2026\nWeight 78 kg"
        case .invalidDate:
            "Measurement date 2026-02-30\nWeight 78 kg"
        case .explicitlyUnknownDate:
            "Measurement date 2026-07-01\nWeight 78 kg\nMeasurement date unknown\nWeight 79 kg"
        case .competingDates:
            "Measurements 2026-07-01 and 2026-07-02\nWeight 78 kg"
        case .sameDateRepeatedValues:
            "Measurement date 2026-07-01\nWeight 78 kg\nWeight 78 kg"
        case .unknownDateRepeatedValue:
            "Measurement date 2026-07-01\nWeight 78 kg\nMeasurement date unknown\nWeight 78 kg"
        }
    }

    var expectedDates: [String] {
        switch self {
        case .repeatedValuesAcrossDates, .datesOnRows: ["2026-07-01", "2026-07-02"]
        case .narrativeDate, .specimenBeforeReport, .explicitlyUnknownDate, .unknownDateRepeatedValue: ["2026-07-01"]
        case .reportFallback: ["2026-07-05"]
        case .missingDate, .birthDateOnly, .ambiguousDate, .invalidDate, .competingDates: []
        case .sameDateRepeatedValues: ["2026-07-01", "2026-07-01"]
        }
    }
}

private struct DateTestProvider: HealthDataModelProvider {
    func extractAppleHealthData(
        from document: ImportedDocument, configuration: LLMConfiguration, prompt: ResolvedPrompt
    ) async throws -> String {
        #"{"observationClassifications":[]}"#
    }
}

private struct DateTestIdentity: ActiveUserIdentityProviding {
    func activeUserIdentity() async -> ActiveUserIdentity {
        ActiveUserIdentity(
            localAccountFullName: nil, contactsMeCardName: nil, contactsMeCardDateOfBirth: nil,
            contactsStatus: "test", healthKitDateOfBirth: nil, healthKitStatus: "test"
        )
    }
}
