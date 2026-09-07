import Foundation

#if canImport(HealthKit)
import HealthKit

enum HealthKitSampleMetadata {
    // Health displays custom dictionary keys verbatim. Identity uses Apple's external UUID, not these labels.
    static func make(for request: HealthKitWriteRequest, externalUUID: UUID) -> [String: Any] {
        [
            HKMetadataKeyExternalUUID: externalUUID.uuidString,
            HKMetadataKeyWasUserEntered: true,
            "Source Document Reference": request.sourceDocumentReference,
            "Source Evidence Reference": request.sourceEvidenceReference,
            "Original Value": request.originalValue,
            "Original Unit": request.originalUnit,
            "Observation Index": request.observationIndex
        ]
    }
}
#endif
