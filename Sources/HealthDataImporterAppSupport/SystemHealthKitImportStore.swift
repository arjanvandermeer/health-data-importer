import Foundation

#if canImport(HealthKit) && os(iOS)
import CryptoKit
import HealthKit

struct SystemHealthKitImportStore: HealthKitImportStore, @unchecked Sendable {
    private enum MetadataKey {
        static let sourceDocumentReference = "com.arjanvandermeer.health-data-importer.source-document-sha256"
        static let sourceEvidenceReference = "com.arjanvandermeer.health-data-importer.source-evidence-sha256"
        static let originalValue = "com.arjanvandermeer.health-data-importer.original-value"
        static let originalUnit = "com.arjanvandermeer.health-data-importer.original-unit"
        static let observationIndex = "com.arjanvandermeer.health-data-importer.observation-index"
    }

    private let healthStore: HKHealthStore

    init(healthStore: HKHealthStore = HKHealthStore()) {
        self.healthStore = healthStore
    }

    func isHealthDataAvailable() async -> Bool {
        HKHealthStore.isHealthDataAvailable()
    }

    func authorizationStatus(for typeIdentifier: String) async throws -> HealthKitWriteAuthorization {
        switch healthStore.authorizationStatus(for: try sampleType(for: typeIdentifier)) {
        case .notDetermined:
            .notDetermined
        case .sharingDenied:
            .denied
        case .sharingAuthorized:
            .authorized
        @unknown default:
            .denied
        }
    }

    func requestAuthorization(toShare typeIdentifiers: Set<String>) async throws {
        let types = try Set(typeIdentifiers.map(sampleType(for:)))
        do {
            try await healthStore.requestAuthorization(toShare: types, read: [])
        } catch {
            throw mapped(error)
        }
    }

    func containsSample(externalUUID: UUID, typeIdentifier: String) async throws -> Bool {
        let type = try sampleType(for: typeIdentifier)
        let predicate = HKQuery.predicateForObjects(
            withMetadataKey: HKMetadataKeyExternalUUID,
            allowedValues: [externalUUID.uuidString]
        )
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: type,
                predicate: predicate,
                limit: 1,
                sortDescriptors: nil
            ) { _, samples, error in
                if let error {
                    continuation.resume(throwing: mapped(error))
                } else {
                    continuation.resume(returning: samples?.isEmpty == false)
                }
            }
            healthStore.execute(query)
        }
    }

    func save(_ request: HealthKitWriteRequest) async throws {
        do {
            try await healthStore.save(makeSample(for: request))
        } catch {
            throw mapped(error)
        }
    }

    func deleteSample(externalUUID: UUID, typeIdentifier: String) async throws -> Int {
        let type = try sampleType(for: typeIdentifier)
        let predicate = HKQuery.predicateForObjects(
            withMetadataKey: HKMetadataKeyExternalUUID,
            allowedValues: [externalUUID.uuidString]
        )
        return try await withCheckedThrowingContinuation { continuation in
            healthStore.deleteObjects(of: type, predicate: predicate) { success, count, error in
                if let error {
                    continuation.resume(throwing: mapped(error))
                } else if success {
                    continuation.resume(returning: count)
                } else {
                    continuation.resume(throwing: SystemHealthKitImportStoreError.deletionFailed)
                }
            }
        }
    }

    private func makeSample(for request: HealthKitWriteRequest) throws -> HKSample {
        switch request.payload {
        case .quantity(let identifier, let value, let unitString):
            guard let type = try sampleType(for: identifier) as? HKQuantityType else {
                throw SystemHealthKitImportStoreError.invalidTypeIdentifier(identifier)
            }
            return HKQuantitySample(
                type: type,
                quantity: HKQuantity(unit: HKUnit(from: unitString), doubleValue: value),
                start: request.date,
                end: request.date,
                metadata: metadata(for: request, externalUUID: request.externalUUID)
            )

        case .bloodPressure(
            let correlationIdentifier,
            let systolicIdentifier,
            let diastolicIdentifier,
            let systolicValue,
            let diastolicValue,
            let unitString
        ):
            guard let correlationType = try sampleType(for: correlationIdentifier) as? HKCorrelationType,
                  let systolicType = try sampleType(for: systolicIdentifier) as? HKQuantityType,
                  let diastolicType = try sampleType(for: diastolicIdentifier) as? HKQuantityType else {
                throw SystemHealthKitImportStoreError.invalidTypeIdentifier(correlationIdentifier)
            }
            let unit = HKUnit(from: unitString)
            let systolic = HKQuantitySample(
                type: systolicType,
                quantity: HKQuantity(unit: unit, doubleValue: systolicValue),
                start: request.date,
                end: request.date,
                metadata: metadata(
                    for: request,
                    externalUUID: componentUUID(for: request.externalUUID, role: "systolic")
                )
            )
            let diastolic = HKQuantitySample(
                type: diastolicType,
                quantity: HKQuantity(unit: unit, doubleValue: diastolicValue),
                start: request.date,
                end: request.date,
                metadata: metadata(
                    for: request,
                    externalUUID: componentUUID(for: request.externalUUID, role: "diastolic")
                )
            )
            return HKCorrelation(
                type: correlationType,
                start: request.date,
                end: request.date,
                objects: [systolic, diastolic],
                metadata: metadata(for: request, externalUUID: request.externalUUID)
            )
        }
    }

    private func sampleType(for identifier: String) throws -> HKSampleType {
        if let suffix = identifier.removingPrefix("HKQuantityTypeIdentifier."),
           let first = suffix.first {
            let rawValue = "HKQuantityTypeIdentifier" + first.uppercased() + suffix.dropFirst()
            let healthKitIdentifier = HKQuantityTypeIdentifier(rawValue: rawValue)
            guard let type = HKObjectType.quantityType(forIdentifier: healthKitIdentifier) else {
                throw SystemHealthKitImportStoreError.invalidTypeIdentifier(identifier)
            }
            return type
        }
        if let suffix = identifier.removingPrefix("HKCorrelationTypeIdentifier."),
           let first = suffix.first {
            let rawValue = "HKCorrelationTypeIdentifier" + first.uppercased() + suffix.dropFirst()
            let healthKitIdentifier = HKCorrelationTypeIdentifier(rawValue: rawValue)
            guard let type = HKObjectType.correlationType(forIdentifier: healthKitIdentifier) else {
                throw SystemHealthKitImportStoreError.invalidTypeIdentifier(identifier)
            }
            return type
        }
        throw SystemHealthKitImportStoreError.invalidTypeIdentifier(identifier)
    }

    private func metadata(for request: HealthKitWriteRequest, externalUUID: UUID) -> [String: Any] {
        [
            HKMetadataKeyExternalUUID: externalUUID.uuidString,
            HKMetadataKeyWasUserEntered: true,
            MetadataKey.sourceDocumentReference: request.sourceDocumentReference,
            MetadataKey.sourceEvidenceReference: request.sourceEvidenceReference,
            MetadataKey.originalValue: request.originalValue,
            MetadataKey.originalUnit: request.originalUnit,
            MetadataKey.observationIndex: request.observationIndex
        ]
    }

    private func componentUUID(for parent: UUID, role: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data("\(parent.uuidString)|\(role)".utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    private func mapped(_ error: Error) -> Error {
        let nsError = error as NSError
        guard nsError.domain == HKErrorDomain,
              let code = HKError.Code(rawValue: nsError.code) else {
            return error
        }
        switch code {
        case .errorHealthDataUnavailable:
            return SystemHealthKitImportStoreError.healthDataUnavailable
        case .errorHealthDataRestricted:
            return SystemHealthKitImportStoreError.healthDataRestricted
        case .errorAuthorizationDenied:
            return SystemHealthKitImportStoreError.authorizationDenied
        case .errorAuthorizationNotDetermined:
            return SystemHealthKitImportStoreError.authorizationNotDetermined
        default:
            return error
        }
    }
}

private enum SystemHealthKitImportStoreError: LocalizedError {
    case authorizationDenied
    case authorizationNotDetermined
    case healthDataRestricted
    case healthDataUnavailable
    case invalidTypeIdentifier(String)
    case deletionFailed

    var errorDescription: String? {
        switch self {
        case .authorizationDenied:
            "Apple Health denied permission to save this metric."
        case .authorizationNotDetermined:
            "Apple Health permission has not been decided yet."
        case .healthDataRestricted:
            "Apple Health access is restricted on this device."
        case .healthDataUnavailable:
            "Apple Health data is unavailable on this device."
        case .invalidTypeIdentifier(let identifier):
            "The validated Apple Health type \(identifier) is unavailable on this device."
        case .deletionFailed:
            "Apple Health did not confirm that the imported data was removed."
        }
    }
}

private extension String {
    func removingPrefix(_ prefix: String) -> Substring? {
        guard hasPrefix(prefix) else {
            return nil
        }
        return dropFirst(prefix.count)
    }
}
#else
struct SystemHealthKitImportStore: HealthKitImportStore {
    func isHealthDataAvailable() async -> Bool { false }

    func authorizationStatus(for typeIdentifier: String) async throws -> HealthKitWriteAuthorization {
        .denied
    }

    func requestAuthorization(toShare typeIdentifiers: Set<String>) async throws {
        throw HealthKitMetricImportError.unavailable
    }

    func containsSample(externalUUID: UUID, typeIdentifier: String) async throws -> Bool {
        false
    }

    func save(_ request: HealthKitWriteRequest) async throws {
        throw HealthKitMetricImportError.unavailable
    }

    func deleteSample(externalUUID: UUID, typeIdentifier: String) async throws -> Int {
        throw HealthKitMetricImportError.unavailable
    }
}
#endif
