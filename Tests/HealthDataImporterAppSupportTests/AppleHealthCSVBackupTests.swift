import Foundation
@testable import HealthDataImporterAppSupport
import Testing

private struct UnknownMetadataValue: CustomStringConvertible {
    var description: String { "converted-unknown-value" }
}

@Test func appleHealthBackupArtifactPreservesExportResult() {
    let url = URL(fileURLWithPath: "/tmp/apple-health.csv")
    let artifact = AppleHealthBackupArtifact(url: url, recordCount: 42, queriedTypeCount: 150, unavailableTypeCount: 3)
    #expect(artifact.url == url)
    #expect(artifact.recordCount == 42)
    #expect(artifact.queriedTypeCount == 150)
    #expect(artifact.unavailableTypeCount == 3)
}

@Test func appleHealthAuthorizationExcludesProhibitedCorrelationTypes() {
    let prohibited = AppleHealthBackupAuthorizationPolicy.prohibitedReadTypeIdentifiers
    #expect(prohibited == [
        "HKCorrelationTypeIdentifierBloodPressure",
        "HKCorrelationTypeIdentifierFood"
    ])
    #expect(!AppleHealthBackupAuthorizationPolicy.shouldRequestReadAuthorization(
        for: "HKCorrelationTypeIdentifierBloodPressure"
    ))
    #expect(!AppleHealthBackupAuthorizationPolicy.shouldRequestReadAuthorization(
        for: "HKCorrelationTypeIdentifierFood"
    ))
    #expect(AppleHealthBackupAuthorizationPolicy.shouldRequestReadAuthorization(
        for: "HKQuantityTypeIdentifierBloodPressureSystolic"
    ))
    #expect(AppleHealthBackupAuthorizationPolicy.shouldRequestReadAuthorization(
        for: "HKQuantityTypeIdentifierBloodPressureDiastolic"
    ))
    #expect(AppleHealthBackupAuthorizationPolicy.shouldRequestReadAuthorization(
        for: "HKQuantityTypeIdentifierDietaryProtein"
    ))
}

@Test func appleHealthAccessDenialsAllowPartialExportButOtherErrorsRemainFatal() {
    #expect(AppleHealthBackupAccessPolicy.shouldContinueExport(after: .authorizationDenied))
    #expect(AppleHealthBackupAccessPolicy.shouldContinueExport(after: .authorizationNotDetermined))
    #expect(AppleHealthBackupAccessPolicy.shouldContinueExport(after: .healthDataRestricted))
    #expect(!AppleHealthBackupAccessPolicy.shouldContinueExport(after: .other))
}

@Test func appleHealthCSVHasStableSchemaAndRFC4180Rows() throws {
    let date = try #require(ISO8601DateFormatter().date(from: "2026-09-07T12:34:56Z"))
    let record = AppleHealthBackupRecord(
        kind: "quantity",
        sampleUUID: "16F76A84-5C26-4D0A-83D2-530D724B742A",
        typeIdentifier: "HKQuantityTypeIdentifierBodyMass",
        displayName: "Body Mass, measured",
        startDate: date,
        endDate: date,
        value: "72.5",
        unit: "kg",
        sourceName: "Watch \"Primary\"\nSource",
        sourceBundleIdentifier: "com.apple.health",
        sourceVersion: "1.0",
        deviceName: "Apple Watch",
        deviceManufacturer: "Apple",
        deviceModel: "Watch"
    )

    #expect(AppleHealthBackupCSV.header.hasPrefix("record_kind,sample_uuid,type_identifier,display_name,start_date,end_date,value,unit"))
    let row = AppleHealthBackupCSV.row(for: record)
    #expect(row.contains("\"Body Mass, measured\""))
    #expect(row.contains("\"Watch \"\"Primary\"\"\nSource\""))
    #expect(row.contains("2026-09-07T12:34:56.000Z"))
    #expect(row.contains("16F76A84-5C26-4D0A-83D2-530D724B742A"))
    #expect(row.hasSuffix("\r\n"))
}

@Test func appleHealthCSVNeutralizesSpreadsheetFormulasInTextFields() {
    let record = AppleHealthBackupRecord(
        kind: "quantity",
        typeIdentifier: "HKQuantityTypeIdentifierBodyMass",
        displayName: "=HYPERLINK(\"https://example.test\")",
        startDate: .distantPast,
        endDate: .distantPast,
        value: "-12.5",
        sourceName: "+cmd",
        deviceName: "-unsafe-text"
    )

    let row = AppleHealthBackupCSV.row(for: record)
    #expect(row.contains("\"'=HYPERLINK(\"\"https://example.test\"\")\""))
    #expect(row.contains(",'+cmd,"))
    #expect(row.contains(",'-unsafe-text,"))
    #expect(row.contains(",-12.5,"), "Legitimate negative numeric values must stay numeric")
}

@Test func appleHealthMetadataIsDeterministicLosslessJSONBase64() throws {
    let date = Date(timeIntervalSince1970: 0)
    let encoded = AppleHealthBackupCSV.metadataJSONBase64([
        "text": "line one\nline two",
        "count": 3,
        "bytes": Data([0, 1, 2]),
        "date": date,
        "url": URL(string: "https://example.test/health")!,
        "array": ["value", date],
        "null": NSNull(),
        "unknown": UnknownMetadataValue()
    ])
    let data = try #require(Data(base64Encoded: encoded))
    let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(object["text"] as? String == "line one\nline two")
    #expect(object["count"] as? Int == 3)
    #expect(object["bytes"] as? String == "AAEC")
    #expect(object["date"] as? String == "1970-01-01T00:00:00.000Z")
    #expect(object["url"] as? String == "https://example.test/health")
    #expect(object["array"] as? [String] == ["value", "1970-01-01T00:00:00.000Z"])
    #expect(object["null"] is NSNull)
    #expect(object["unknown"] as? String == "converted-unknown-value")
    #expect(AppleHealthBackupCSV.metadataJSONBase64([:]).isEmpty)
    #expect(encoded == AppleHealthBackupCSV.metadataJSONBase64([
        "unknown": UnknownMetadataValue(), "null": NSNull(), "array": ["value", date],
        "url": URL(string: "https://example.test/health")!, "date": date,
        "bytes": Data([0, 1, 2]), "count": 3, "text": "line one\nline two"
    ]))
}

@Test func appleHealthBackupCatalogIsBroadExplicitAndDuplicateFree() {
    let specs = AppleHealthBackupCatalog.quantityTypes + AppleHealthBackupCatalog.categoryTypes
    #expect(specs.count >= 140)
    #expect(Set(specs.map(\.identifier)).count == specs.count)
    #expect(specs.allSatisfy { !$0.displayName.isEmpty && !$0.kind.isEmpty })
    for required in [
        "HKQuantityTypeIdentifierBodyMass",
        "HKQuantityTypeIdentifierBloodGlucose",
        "HKQuantityTypeIdentifierDietaryWater",
        "HKCategoryTypeIdentifierSleepAnalysis",
        "HKCategoryTypeIdentifierPregnancy",
        "HKCategoryTypeIdentifierHeadache"
    ] {
        #expect(specs.contains { $0.identifier == required })
    }
}
