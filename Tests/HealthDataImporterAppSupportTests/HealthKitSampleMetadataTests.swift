import Foundation
import Testing
@testable import HealthDataImporterAppSupport

#if canImport(HealthKit)
import HealthKit

@Test func readableMetadataPreservesExactValuesInNativeQuantityAndPressureSamples() throws {
    let request = HealthKitWriteRequest(observationIndex: 7, displayName: "Blood pressure", externalUUID: UUID(),
        date: Date(timeIntervalSince1970: 100),
        payload: .quantity(typeIdentifier: "HKQuantityTypeIdentifier.bodyMass", value: 78, unit: "kg"),
        sourceDocumentReference: String(repeating: "a", count: 64), sourceEvidenceReference: String(repeating: "b", count: 64),
        originalValue: "122 / 78", originalUnit: "mmHg")
    let systolicID = UUID(), diastolicID = UUID()
    let systolic = HKQuantitySample(type: HKQuantityType(.bloodPressureSystolic), quantity: .init(unit: .millimeterOfMercury(), doubleValue: 122),
        start: request.date, end: request.date, metadata: HealthKitSampleMetadata.make(for: request, externalUUID: systolicID))
    let diastolic = HKQuantitySample(type: HKQuantityType(.bloodPressureDiastolic), quantity: .init(unit: .millimeterOfMercury(), doubleValue: 78),
        start: request.date, end: request.date, metadata: HealthKitSampleMetadata.make(for: request, externalUUID: diastolicID))
    let pressure = HKCorrelation(type: HKCorrelationType(.bloodPressure), start: request.date, end: request.date,
        objects: [systolic, diastolic], metadata: HealthKitSampleMetadata.make(for: request, externalUUID: request.externalUUID))
    let quantity = HKQuantitySample(type: HKQuantityType(.bodyMass), quantity: .init(unit: .gramUnit(with: .kilo), doubleValue: 78),
        start: request.date, end: request.date, metadata: HealthKitSampleMetadata.make(for: request, externalUUID: request.externalUUID))
    let expectedKeys: Set<String> = ["Source Document Reference", "Source Evidence Reference", "Original Value", "Original Unit", "Observation Index", HKMetadataKeyExternalUUID, HKMetadataKeyWasUserEntered]
    for (sample, id) in [(systolic as HKSample, systolicID), (diastolic as HKSample, diastolicID), (pressure as HKSample, request.externalUUID), (quantity as HKSample, request.externalUUID)] {
        let metadata = try #require(sample.metadata)
        #expect(Set(metadata.keys) == expectedKeys)
        #expect(metadata["Source Document Reference"] as? String == request.sourceDocumentReference)
        #expect(metadata["Source Evidence Reference"] as? String == request.sourceEvidenceReference)
        #expect(metadata["Original Value"] as? String == "122 / 78")
        #expect(metadata["Original Unit"] as? String == "mmHg")
        #expect(metadata["Observation Index"] as? Int == 7)
        #expect(metadata[HKMetadataKeyExternalUUID] as? String == id.uuidString)
        #expect(metadata[HKMetadataKeyWasUserEntered] as? Bool == true)
        #expect(sample.startDate == request.date)
    }
}

@Test func legacyMetadataAndRetryIdentityRemainUnmodified() throws {
    let id = UUID()
    let legacy = [HKMetadataKeyExternalUUID: id.uuidString,
                  "com.arjanvandermeer.health-data-importer.original-value": "078.00"]
    let old = HKQuantitySample(type: HKQuantityType(.bodyMass), quantity: .init(unit: .gramUnit(with: .kilo), doubleValue: 78),
        start: Date(timeIntervalSince1970: 1), end: Date(timeIntervalSince1970: 1), metadata: legacy)
    let request = HealthKitWriteRequest(observationIndex: 2, displayName: "Weight", externalUUID: id,
        date: old.startDate, payload: .quantity(typeIdentifier: "HKQuantityTypeIdentifier.bodyMass", value: 78, unit: "kg"),
        sourceDocumentReference: "document", sourceEvidenceReference: "evidence", originalValue: "078.00", originalUnit: "kg")
    let first = HealthKitSampleMetadata.make(for: request, externalUUID: id)
    let retry = HealthKitSampleMetadata.make(for: request, externalUUID: id)
    #expect(NSDictionary(dictionary: first).isEqual(to: retry))
    #expect(old.metadata?[HKMetadataKeyExternalUUID] as? String == first[HKMetadataKeyExternalUUID] as? String)
    #expect(old.metadata?["com.arjanvandermeer.health-data-importer.original-value"] as? String == "078.00")
    #expect(old.metadata?["Original Value"] == nil)
}
#endif

@Test func systemStoreUsesSharedMetadataAndAppleIdentityForLookupAndDeletion() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let source = try String(contentsOf: root.appendingPathComponent("Sources/HealthDataImporterAppSupport/SystemHealthKitImportStore.swift"), encoding: .utf8)
    #expect(source.contains("HealthKitSampleMetadata.make(for: request, externalUUID: externalUUID)"))
    #expect(source.components(separatedBy: "withMetadataKey: HKMetadataKeyExternalUUID").count == 3)
    #expect(source.components(separatedBy: "metadata: metadata(").count == 5)
    #expect(!source.contains("com.arjanvandermeer.health-data-importer."))
}
