import Foundation
import Testing
@testable import HealthDataImporterCore

@Test func matchesCommonNameVariants() {
    let matcher = NameMatcher()

    #expect(matcher.matches("Alex Sample", "Alexander Sample"))
    #expect(matcher.matches("Lex Sample", "Alexander Sample"))
    #expect(matcher.matches("Jeff Smith", "Geoffrey Smith"))
    #expect(matcher.matches("Álex Sample", "Alex Sample"))
    #expect(matcher.matches("Alex Sample", "Sample, Alexander"))
    #expect(matcher.matches("Ale Sample", "Alexander Sample"))
    #expect(matcher.matches("Alex", "Alexander Sample"))
    #expect(!matcher.matches("Al Sample", "Alexander Sample"))
    #expect(!matcher.matches("", "Alexander Sample"))
    #expect(!matcher.matches("Alex Sample", "Arjan van der Meer"))
}

@Test func parsesCommonDateFormatsToISO() {
    #expect(DateParser.isoDate(from: "01 Jan 1985") == "1985-01-01")
    #expect(DateParser.isoDate(from: "1985-01-01") == "1985-01-01")
    #expect(DateParser.isoDate(from: "1 January 1985") == "1985-01-01")
    #expect(DateParser.isoDate(from: "01/31/1985") == "1985-01-31")
    #expect(DateParser.isoDate(from: "31/01/1985") == "1985-01-31")
    #expect(DateParser.isoDate(from: "31 February 1985") == nil)
    #expect(DateParser.isoDate(from: "not-a-date") == nil)
}

@Test func activeUserReaderCombinesInjectedSourcesWithoutPlatformAccess() async {
    let reader = ActiveUserIdentityReader(
        localAccount: StubLocalAccountSource(name: "Local User"),
        contacts: StubContactsSource(
            evidence: ContactsIdentityEvidence(
                name: "Contact User",
                dateOfBirth: "1985-01-01",
                status: "contacts fixture"
            )
        ),
        healthKit: StubHealthKitSource(
            evidence: HealthKitIdentityEvidence(
                dateOfBirth: "1985-01-01",
                status: "health fixture"
            )
        )
    )

    let identity = await reader.read()

    #expect(identity.localAccountFullName == "Local User")
    #expect(identity.contactsMeCardName == "Contact User")
    #expect(identity.contactsMeCardDateOfBirth == "1985-01-01")
    #expect(identity.contactsStatus == "contacts fixture")
    #expect(identity.healthKitDateOfBirth == "1985-01-01")
    #expect(identity.healthKitStatus == "health fixture")
}

@Test func identityAcceptsAliasesAccentsReorderedNamesAndMatchingBirthDate() async {
    let active = activeIdentity(
        localName: "Sample, Alexander",
        contactName: "Álex Sample",
        contactDateOfBirth: "01 Jan 1985",
        healthDateOfBirth: "1985-01-01"
    )

    let report = await validatePatient(
        name: "Alex Sample",
        dateOfBirth: "1 January 1985",
        active: active
    )

    #expect(report.decision == .accept)
    #expect(report.checks.map(\.decision) == [.accept, .accept])
    #expect(report.reasons.count == 1)
}

@Test func identityAcceptsPartialNameAndOneOfMultipleCandidates() async {
    let active = activeIdentity(
        localName: "Completely Different",
        contactName: "Alexander Sample",
        contactDateOfBirth: "malformed active date",
        healthDateOfBirth: "1985-01-01"
    )

    let report = await validatePatient(
        name: "Ale Sample",
        dateOfBirth: "1985-01-01",
        active: active
    )

    #expect(report.decision == .accept)
    #expect(report.checks[0].reason.contains("Contacts My Card"))
    #expect(report.checks[1].reason.contains("HealthKit"))
}

@Test func identityRejectsWhenAnyVerifiedFieldConflicts() async {
    let report = await validatePatient(
        name: "Other Person",
        dateOfBirth: "1985-01-01",
        active: activeIdentity(
            localName: "Alex Sample",
            contactName: "Alexander Sample",
            contactDateOfBirth: "1985-01-01",
            healthDateOfBirth: "1985-01-01"
        )
    )

    #expect(report.decision == .reject)
    #expect(report.checks[0].decision == .reject)
    #expect(report.checks[1].decision == .accept)
    #expect(report.reasons == [report.checks[0].reason])
}

@Test func identityRejectsConflictingBirthDateEvenWhenNameMatches() async {
    let report = await validatePatient(
        name: "Alex Sample",
        dateOfBirth: "1986-02-02",
        active: activeIdentity(
            localName: "Alex Sample",
            contactDateOfBirth: "1985-01-01",
            healthDateOfBirth: "1985-01-01"
        )
    )

    #expect(report.decision == .reject)
    #expect(report.checks[0].decision == .accept)
    #expect(report.checks[1].decision == .reject)
    #expect(report.checks[1].reason.contains("HealthKit=1985-01-01"))
    #expect(report.checks[1].reason.contains("Contacts My Card=1985-01-01"))
}

@Test func identityIsUnableToVerifyWhenPermissionsAreDeniedOrSourcesUnavailable() async {
    let active = activeIdentity(
        contactsStatus: "Contacts permission is denied.",
        healthKitStatus: "HealthKit data is unavailable."
    )

    let report = await validatePatient(
        name: "Alex Sample",
        dateOfBirth: "1985-01-01",
        active: active
    )

    #expect(report.decision == .unableToVerify)
    #expect(report.checks.map(\.decision) == [.unableToVerify, .unableToVerify])
    #expect(report.checks[0].reason.contains("Contacts permission is denied"))
    #expect(report.checks[1].reason.contains("HealthKit data is unavailable"))
}

@Test func identityIsUnableToVerifyEmptyDocumentEvidence() async {
    let report = await validateRawPatient(
        #"{"patient":{"name":"   ","dateOfBirth":null}}"#,
        active: activeIdentity(localName: "Alex Sample", healthDateOfBirth: "1985-01-01")
    )

    #expect(report.decision == .unableToVerify)
    #expect(report.extractedPatient.name == nil)
    #expect(report.extractedPatient.dateOfBirth == nil)
    #expect(report.checks[0].reason == "The document did not contain a patient name.")
    #expect(report.checks[1].reason == "The document did not contain a patient date of birth.")
}

@Test func identityIsUnableToVerifyMalformedDocumentBirthDate() async {
    let report = await validatePatient(
        name: "Alex Sample",
        dateOfBirth: "31 February 1985",
        active: activeIdentity(localName: "Alex Sample", healthDateOfBirth: "1985-01-01")
    )

    #expect(report.decision == .unableToVerify)
    #expect(report.checks[0].decision == .accept)
    #expect(report.checks[1].decision == .unableToVerify)
    #expect(report.checks[1].reason.contains("Could not parse document date of birth"))
}

@Test func identityIsUnableToVerifyWhenAllActiveBirthDatesAreMalformed() async {
    let report = await validatePatient(
        name: "Alex Sample",
        dateOfBirth: "1985-01-01",
        active: activeIdentity(
            localName: "Alex Sample",
            contactDateOfBirth: "bad-contact-date",
            healthDateOfBirth: "bad-health-date"
        )
    )

    #expect(report.decision == .unableToVerify)
    #expect(report.checks[1].reason == "Could not parse any active-user date of birth source.")
}

@Test func identityExtractionHandlesInvalidJSONAndNumericScalars() async {
    let unavailable = activeIdentity()
    let invalid = await validateRawPatient("not JSON", active: unavailable)
    #expect(invalid.extractedPatient.name == nil)
    #expect(invalid.extractedPatient.dateOfBirth == nil)

    let numeric = await validateRawPatient(
        #"{"patient":{"name":123,"dateOfBirth":1985}}"#,
        active: unavailable
    )
    #expect(numeric.extractedPatient.name == "123")
    #expect(numeric.extractedPatient.dateOfBirth == "1985")
}

private func validatePatient(
    name: String?,
    dateOfBirth: String?,
    active: ActiveUserIdentity
) async -> IdentityValidationReport {
    var patient: [String: Any] = [:]
    patient["name"] = name ?? NSNull()
    patient["dateOfBirth"] = dateOfBirth ?? NSNull()
    let data = try! JSONSerialization.data(withJSONObject: ["patient": patient])
    return await validateRawPatient(String(decoding: data, as: UTF8.self), active: active)
}

private func validateRawPatient(
    _ raw: String,
    active: ActiveUserIdentity
) async -> IdentityValidationReport {
    await PatientIdentityValidator.validate(
        rawLLMResponse: raw,
        activeUserSource: StubActiveUserIdentitySource(identity: active)
    )
}

private func activeIdentity(
    localName: String? = nil,
    contactName: String? = nil,
    contactDateOfBirth: String? = nil,
    contactsStatus: String = "Contacts unavailable.",
    healthDateOfBirth: String? = nil,
    healthKitStatus: String = "HealthKit unavailable."
) -> ActiveUserIdentity {
    ActiveUserIdentity(
        localAccountFullName: localName,
        contactsMeCardName: contactName,
        contactsMeCardDateOfBirth: contactDateOfBirth,
        contactsStatus: contactsStatus,
        healthKitDateOfBirth: healthDateOfBirth,
        healthKitStatus: healthKitStatus
    )
}

private struct StubActiveUserIdentitySource: ActiveUserIdentitySource {
    let identity: ActiveUserIdentity

    func read() async -> ActiveUserIdentity {
        identity
    }
}

private struct StubLocalAccountSource: LocalAccountIdentitySource {
    let name: String?

    func fullName() async -> String? {
        name
    }
}

private struct StubContactsSource: ContactsIdentitySource {
    let evidence: ContactsIdentityEvidence

    func readIdentity() async -> ContactsIdentityEvidence {
        evidence
    }
}

private struct StubHealthKitSource: HealthKitIdentitySource {
    let evidence: HealthKitIdentityEvidence

    func readIdentity() async -> HealthKitIdentityEvidence {
        evidence
    }
}
