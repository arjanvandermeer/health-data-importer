import Foundation

#if canImport(FoundationModels)
@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
extension AppleFoundationHealthExtraction {
    var jsonObject: [String: Any] {
        [
            "sourceSummary": sourceSummary.jsonObject,
            "patient": patient.jsonObject,
            "clinician": clinician.jsonObject,
            "organization": organization.jsonObject,
            "encounter": encounter.jsonObject,
            "observations": observations.map(\.jsonObject),
            "medications": medications,
            "conditions": conditions,
            "allergies": allergies,
            "immunizations": immunizations,
            "procedures": procedures,
            "appointments": appointments,
            "warnings": warnings
        ]
    }
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
extension AppleFoundationSourceSummary {
    var jsonObject: [String: Any] {
        [
            "fileName": fileName ?? NSNull(),
            "documentType": documentType ?? NSNull(),
            "inferredPrimaryDate": inferredPrimaryDate ?? NSNull(),
            "primaryDateBasis": primaryDateBasis,
            "dateRangeFound": dateRangeFound ?? NSNull(),
            "truncated": truncated
        ]
    }
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
extension AppleFoundationPatientIdentifier {
    var jsonObject: [String: Any] {
        [
            "type": type,
            "value": value,
            "sourceText": sourceText ?? NSNull()
        ]
    }
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
extension AppleFoundationPatient {
    var jsonObject: [String: Any] {
        [
            "name": name ?? NSNull(),
            "age": age ?? NSNull(),
            "dateOfBirth": dateOfBirth ?? NSNull(),
            "sex": sex ?? NSNull(),
            "identifiers": identifiers.map(\.jsonObject),
            "sourceText": sourceText ?? NSNull()
        ]
    }
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
extension AppleFoundationClinician {
    var jsonObject: [String: Any] {
        [
            "name": name ?? NSNull(),
            "role": role ?? NSNull(),
            "specialty": specialty ?? NSNull(),
            "identifier": identifier ?? NSNull(),
            "sourceText": sourceText ?? NSNull()
        ]
    }
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
extension AppleFoundationOrganization {
    var jsonObject: [String: Any] {
        [
            "name": name ?? NSNull(),
            "address": address ?? NSNull(),
            "phone": phone ?? NSNull(),
            "sourceText": sourceText ?? NSNull()
        ]
    }
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
extension AppleFoundationEncounter {
    var jsonObject: [String: Any] {
        [
            "date": date ?? NSNull(),
            "type": type ?? NSNull(),
            "reason": reason ?? NSNull(),
            "sourceText": sourceText ?? NSNull()
        ]
    }
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
extension AppleFoundationObservation {
    var jsonObject: [String: Any] {
        [
            "appleHealthCategory": appleHealthCategory,
            "name": name,
            "value": value ?? NSNull(),
            "unit": unit ?? NSNull(),
            "referenceRange": referenceRange ?? NSNull(),
            "status": status ?? NSNull(),
            "date": date ?? NSNull(),
            "time": time ?? NSNull(),
            "endDateOrTime": endDateOrTime ?? NSNull(),
            "sourceText": sourceText ?? NSNull()
        ]
    }
}
#endif
