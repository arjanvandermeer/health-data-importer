import Foundation

#if canImport(FoundationModels)
import FoundationModels

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
@Generable
struct AppleFoundationMetadataExtraction: Sendable {
    var sourceSummary: AppleFoundationSourceSummary
    var patient: AppleFoundationPatient
    var clinician: AppleFoundationClinician
    var organization: AppleFoundationOrganization
    var encounter: AppleFoundationEncounter
    @Guide(.maximumCount(30))
    var medications: [String]
    @Guide(.maximumCount(30))
    var conditions: [String]
    @Guide(.maximumCount(30))
    var allergies: [String]
    @Guide(.maximumCount(30))
    var immunizations: [String]
    @Guide(.maximumCount(30))
    var procedures: [String]
    @Guide(.maximumCount(30))
    var appointments: [String]
    @Guide(.maximumCount(20))
    var warnings: [String]
    @Guide(.maximumCount(40))
    var observationClassifications: [AppleFoundationGeneratedObservationClassification]
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
extension AppleFoundationMetadataExtraction {
    var healthExtraction: AppleFoundationHealthExtraction {
        AppleFoundationHealthExtraction(
            sourceSummary: sourceSummary,
            patient: patient,
            clinician: clinician,
            organization: organization,
            encounter: encounter,
            observations: [],
            medications: medications,
            conditions: conditions,
            allergies: allergies,
            immunizations: immunizations,
            procedures: procedures,
            appointments: appointments,
            warnings: warnings
        )
    }
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
@Generable
struct AppleFoundationHealthExtraction: Sendable {
    var sourceSummary: AppleFoundationSourceSummary
    var patient: AppleFoundationPatient
    var clinician: AppleFoundationClinician
    var organization: AppleFoundationOrganization
    var encounter: AppleFoundationEncounter
    @Guide(.maximumCount(30))
    var observations: [AppleFoundationObservation]
    @Guide(.maximumCount(30))
    var medications: [String]
    @Guide(.maximumCount(30))
    var conditions: [String]
    @Guide(.maximumCount(30))
    var allergies: [String]
    @Guide(.maximumCount(30))
    var immunizations: [String]
    @Guide(.maximumCount(30))
    var procedures: [String]
    @Guide(.maximumCount(30))
    var appointments: [String]
    @Guide(.maximumCount(20))
    var warnings: [String]
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
@Generable
struct AppleFoundationGeneratedObservationClassification: Sendable {
    var candidateID: String
    var name: String
    var appleHealthCategory: String
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
@Generable
struct AppleFoundationSourceSummary: Sendable {
    var fileName: String?
    var documentType: String?
    var inferredPrimaryDate: String?
    var primaryDateBasis: String
    var dateRangeFound: Bool?
    var truncated: Bool
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
@Generable
struct AppleFoundationPatientIdentifier: Sendable {
    var type: String
    var value: String
    var sourceText: String?
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
@Generable
struct AppleFoundationPatient: Sendable {
    var name: String?
    var age: String?
    var dateOfBirth: String?
    var sex: String?
    @Guide(.maximumCount(12))
    var identifiers: [AppleFoundationPatientIdentifier]
    var sourceText: String?
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
@Generable
struct AppleFoundationClinician: Sendable {
    var name: String?
    var role: String?
    var specialty: String?
    var identifier: String?
    var sourceText: String?
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
@Generable
struct AppleFoundationOrganization: Sendable {
    var name: String?
    var address: String?
    var phone: String?
    var sourceText: String?
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
@Generable
struct AppleFoundationEncounter: Sendable {
    var date: String?
    var type: String?
    var reason: String?
    var sourceText: String?
}

@available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
@Generable
struct AppleFoundationObservation: Sendable {
    var appleHealthCategory: String
    var name: String
    var value: String?
    var unit: String?
    var referenceRange: String?
    var status: String?
    var date: String?
    var time: String?
    var endDateOrTime: String?
    var sourceText: String?
}
#endif
