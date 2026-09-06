import CryptoKit
import Foundation
import HealthDataImporterCore

enum HealthKitWriteAuthorization: Sendable {
    case notDetermined
    case denied
    case authorized
}

enum HealthKitWritePayload: Hashable, Sendable {
    case quantity(typeIdentifier: String, value: Double, unit: String)
    case bloodPressure(
        correlationIdentifier: String,
        systolicIdentifier: String,
        diastolicIdentifier: String,
        systolic: Double,
        diastolic: Double,
        unit: String
    )

    var primaryTypeIdentifier: String {
        switch self {
        case .quantity(let typeIdentifier, _, _):
            typeIdentifier
        case .bloodPressure(let correlationIdentifier, _, _, _, _, _):
            correlationIdentifier
        }
    }

    var authorizationTypeIdentifiers: Set<String> {
        switch self {
        case .quantity(let typeIdentifier, _, _):
            [typeIdentifier]
        case .bloodPressure(
            let correlationIdentifier,
            let systolicIdentifier,
            let diastolicIdentifier,
            _,
            _,
            _
        ):
            [correlationIdentifier, systolicIdentifier, diastolicIdentifier]
        }
    }
}

struct HealthKitWriteRequest: Hashable, Sendable {
    let observationIndex: Int
    let displayName: String
    let externalUUID: UUID
    let date: Date
    let payload: HealthKitWritePayload
    let sourceDocumentReference: String
    let sourceEvidenceReference: String
    let originalValue: String
    let originalUnit: String
}

protocol HealthKitImportStore: Sendable {
    func isHealthDataAvailable() async -> Bool
    func authorizationStatus(for typeIdentifier: String) async throws -> HealthKitWriteAuthorization
    func requestAuthorization(toShare typeIdentifiers: Set<String>) async throws
    func containsSample(externalUUID: UUID, typeIdentifier: String) async throws -> Bool
    func save(_ request: HealthKitWriteRequest) async throws
    func deleteSample(externalUUID: UUID, typeIdentifier: String) async throws -> Int
}

struct HealthKitMetricWriteFailure: Hashable, Sendable {
    let observationIndex: Int
    let displayName: String
    let reason: String
}

enum HealthKitMetricImportError: LocalizedError, Sendable {
    case unavailable
    case invalidReview([String])
    case authorizationFailed(String)
    case authorizationDenied([String])
    case writeFailed(completed: Int, failures: [HealthKitMetricWriteFailure])

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "Apple Health is not available on this device. Your reviewed results have been kept for retry."
        case .invalidReview(let reasons):
            return "The reviewed metrics could not be prepared for Apple Health: \(reasons.joined(separator: "; "))."
        case .authorizationFailed(let reason):
            return "Apple Health authorization could not be completed. Your reviewed results have been kept for retry. \(reason)"
        case .authorizationDenied(let typeIdentifiers):
            return "Apple Health write access was not granted for \(typeIdentifiers.sorted().joined(separator: ", ")). Your reviewed results have been kept for retry."
        case .writeFailed(let completed, let failures):
            let details = failures
                .map { "\($0.displayName): \($0.reason)" }
                .joined(separator: "; ")
            return "Apple Health saved \(completed) reviewed metric(s), but \(failures.count) could not be saved. Retry to continue without duplicating completed metrics. \(details)"
        }
    }
}

struct HealthKitImportPlanner: Sendable {
    func makeRequests(for pendingImport: PendingHealthImport) throws -> [HealthKitWriteRequest] {
        var failures: [String] = []
        var requests: [HealthKitWriteRequest] = []

        guard Self.isSHA256(pendingImport.sourceDocumentReference) else {
            throw HealthKitMetricImportError.invalidReview(["The source document reference is invalid"])
        }

        for observation in pendingImport.observations {
            do {
                requests.append(
                    try makeRequest(
                        observation,
                        documentDate: pendingImport.documentDate,
                        sourceDocumentReference: pendingImport.sourceDocumentReference
                    )
                )
            } catch let error as HealthKitMetricImportError {
                if case .invalidReview(let reasons) = error {
                    failures.append(contentsOf: reasons)
                } else {
                    failures.append(error.errorDescription ?? "Observation \(observation.index) is invalid")
                }
            } catch {
                failures.append("Observation \(observation.index) is invalid")
            }
        }

        guard failures.isEmpty else {
            throw HealthKitMetricImportError.invalidReview(failures)
        }
        guard !requests.isEmpty else {
            throw HealthKitMetricImportError.invalidReview(["No accepted metrics were supplied"])
        }
        return requests
    }

    private func makeRequest(
        _ observation: ImportObservationPresentation,
        documentDate: String?,
        sourceDocumentReference: String
    ) throws -> HealthKitWriteRequest {
        guard observation.decision == .accepted else {
            throw HealthKitMetricImportError.invalidReview([
                "\(observation.name) is not accepted and cannot be written"
            ])
        }
        guard let healthKitKey = observation.appleHealthKey,
              let canonicalUnit = observation.canonicalUnit,
              let originalValue = observation.value,
              let originalUnit = observation.unit,
              let sourceText = observation.sourceText,
              let dateText = observation.date,
              let date = Self.parseDate(dateText) else {
            throw HealthKitMetricImportError.invalidReview([
                "\(observation.name) is missing validated value, unit, date, mapping, or source evidence"
            ])
        }

        guard let approvedMapping = try HealthKitWriteCatalog.mapping(
            forHealthKitIdentifier: healthKitKey
        ), approvedMapping.canonicalUnit == canonicalUnit else {
            throw HealthKitMetricImportError.invalidReview([
                "\(observation.name) does not match the approved HealthKit catalog"
            ])
        }

        let payload: HealthKitWritePayload
        switch approvedMapping.valueKind {
        case .bloodPressure:
            guard let values = Self.bloodPressureComponents(from: originalValue),
                  approvedMapping.componentIdentifiers.count == 2 else {
                throw HealthKitMetricImportError.invalidReview([
                    "\(observation.name) does not contain validated blood-pressure components"
                ])
            }
            payload = .bloodPressure(
                correlationIdentifier: healthKitKey,
                systolicIdentifier: approvedMapping.componentIdentifiers[0],
                diastolicIdentifier: approvedMapping.componentIdentifiers[1],
                systolic: values.systolic,
                diastolic: values.diastolic,
                unit: canonicalUnit
            )
        case .quantity:
            guard let canonicalValueText = observation.canonicalValue,
                  let canonicalValue = Double(canonicalValueText),
                  canonicalValue.isFinite else {
                throw HealthKitMetricImportError.invalidReview([
                    "\(observation.name) does not contain a validated HealthKit quantity"
                ])
            }
            // Review/catalog values use percentage points; HealthKit percent quantities use fractions.
            // Convert only the outgoing payload, leaving evidence and stable identity unchanged.
            payload = .quantity(
                typeIdentifier: healthKitKey,
                value: canonicalUnit == "%" ? canonicalValue / 100 : canonicalValue,
                unit: canonicalUnit
            )
        }

        let evidenceReference = Self.sha256(sourceText)
        let idMaterial = [
            "health-import-v1",
            sourceDocumentReference,
            observation.sourceOccurrenceID ?? String(observation.index),
            healthKitKey,
            observation.canonicalValue ?? originalValue,
            canonicalUnit,
            dateText,
            evidenceReference
        ].joined(separator: "|")

        return HealthKitWriteRequest(
            observationIndex: observation.index,
            displayName: observation.name,
            externalUUID: Self.stableUUID(for: idMaterial),
            date: date,
            payload: payload,
            sourceDocumentReference: sourceDocumentReference,
            sourceEvidenceReference: evidenceReference,
            originalValue: originalValue,
            originalUnit: originalUnit
        )
    }

    static func sourceDocumentReference(for processedImport: ProcessedImport) -> String {
        let source = processedImport.processingData?.originalOCRData ?? processedImport.output
        return sha256(source)
    }

    private static func parseDate(_ value: String) -> Date? {
        let formats = [
            "yyyy-MM-dd",
            "dd MMM yyyy",
            "d MMM yyyy",
            "dd MMMM yyyy",
            "d MMMM yyyy",
            "yyyy/MM/dd"
        ]
        for format in formats {
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = .current
            formatter.dateFormat = format
            formatter.isLenient = false
            if let date = formatter.date(from: value.trimmingCharacters(in: .whitespacesAndNewlines)) {
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = .current
                return calendar.date(bySettingHour: 12, minute: 0, second: 0, of: date)
            }
        }
        return nil
    }

    private static func bloodPressureComponents(from value: String) -> (systolic: Double, diastolic: Double)? {
        let parts = value.split(separator: "/", maxSplits: 1).map {
            Double($0.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "."))
        }
        guard parts.count == 2, let systolic = parts[0], let diastolic = parts[1] else {
            return nil
        }
        return (systolic, diastolic)
    }

    private static func sha256(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func stableUUID(for value: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data(value.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    private static func isSHA256(_ value: String) -> Bool {
        value.count == 64 && value.unicodeScalars.allSatisfy {
            CharacterSet(charactersIn: "0123456789abcdef").contains($0)
        }
    }
}

actor HealthKitReadyMetricImporter {
    static let live = HealthKitReadyMetricImporter(store: SystemHealthKitImportStore())

    private let store: any HealthKitImportStore
    private let planner: HealthKitImportPlanner

    init(
        store: any HealthKitImportStore,
        planner: HealthKitImportPlanner = HealthKitImportPlanner()
    ) {
        self.store = store
        self.planner = planner
    }

    func importMetrics(_ pendingImport: PendingHealthImport) async throws -> HealthKitImportReceipt {
        let requests = try planner.makeRequests(for: pendingImport)
        try Task.checkCancellation()

        guard await store.isHealthDataAvailable() else {
            throw HealthKitMetricImportError.unavailable
        }

        let typeIdentifiers = requests.reduce(into: Set<String>()) {
            $0.formUnion($1.payload.authorizationTypeIdentifiers)
        }
        var statuses = try await authorizationStatuses(for: typeIdentifiers)
        if statuses.values.contains(.notDetermined) {
            let undetermined = Set(statuses.compactMap { identifier, status in
                status == .notDetermined ? identifier : nil
            })
            do {
                try await store.requestAuthorization(toShare: undetermined)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw HealthKitMetricImportError.authorizationFailed(error.localizedDescription)
            }
            try Task.checkCancellation()
            statuses = try await authorizationStatuses(for: typeIdentifiers)
        }

        let denied = statuses.compactMap { identifier, status in
            status == .authorized ? nil : identifier
        }
        guard denied.isEmpty else {
            throw HealthKitMetricImportError.authorizationDenied(denied)
        }

        var completed = 0
        var failures: [HealthKitMetricWriteFailure] = []
        for request in requests {
            try Task.checkCancellation()
            do {
                if try await store.containsSample(
                    externalUUID: request.externalUUID,
                    typeIdentifier: request.payload.primaryTypeIdentifier
                ) {
                    completed += 1
                    continue
                }
                try await store.save(request)
                completed += 1
                try Task.checkCancellation()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failures.append(
                    HealthKitMetricWriteFailure(
                        observationIndex: request.observationIndex,
                        displayName: request.displayName,
                        reason: error.localizedDescription
                    )
                )
            }
        }

        guard failures.isEmpty else {
            throw HealthKitMetricImportError.writeFailed(completed: completed, failures: failures)
        }
        return HealthKitImportReceipt(
            objects: requests.map {
                HealthKitImportedObjectReference(
                    externalUUID: $0.externalUUID,
                    typeIdentifier: $0.payload.primaryTypeIdentifier
                )
            }
        )
    }

    private func authorizationStatuses(
        for identifiers: Set<String>
    ) async throws -> [String: HealthKitWriteAuthorization] {
        var statuses: [String: HealthKitWriteAuthorization] = [:]
        for identifier in identifiers {
            try Task.checkCancellation()
            statuses[identifier] = try await store.authorizationStatus(for: identifier)
        }
        return statuses
    }
}
