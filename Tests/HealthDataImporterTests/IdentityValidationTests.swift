import Foundation
import Testing
@testable import HealthDataImporterCore

@Test func matchesCommonNameVariants() {
    let matcher = NameMatcher()

    #expect(matcher.matches("Alex Sample", "Alexander Sample"))
    #expect(matcher.matches("Lex Sample", "Alexander Sample"))
    #expect(matcher.matches("Jeff Smith", "Geoffrey Smith"))
    #expect(matcher.matches("A Sample", "Alexander Sample"))
    #expect(matcher.matches("Alexander J Sample", "A Sample"))
    #expect(!matcher.matches("Alex Sample", "Arjan van der Meer"))
    #expect(!matcher.matches("A Sample", "Brenda Sample"))
    #expect(!matcher.matches("A", "Alexander"))
}

@Test func parsesCommonDateFormatsToISO() {
    #expect(DateParser.isoDate(from: "01 Jan 1985") == "1985-01-01")
    #expect(DateParser.isoDate(from: "1985-01-01") == "1985-01-01")
}

@Test func injectedIdentityProviderIsUsedWithoutPlatformFrameworks() async {
    let activeUser = availableIdentity()
    let validator = PatientIdentityValidator(identityProvider: StubIdentityProvider(identity: activeUser))

    let report = await validator.validate(rawLLMResponse: patientJSON(
        name: "Alex Sample",
        dateOfBirth: "01 Jan 1985"
    ))

    #expect(report.decision == .accept)
    #expect(report.activeUser.contactsMeCardName == "Alexander Sample")
    #expect(report.activeUser.healthKitDateOfBirth == "1985-01-01")
    #expect(report.checks.map(\.decision) == [.accept, .accept])
}

@Test func missingDocumentDateOfBirthIsReportedAlongsideAcceptedName() {
    let report = PatientIdentityValidator.validate(
        rawLLMResponse: patientJSON(name: "Alex Sample", dateOfBirth: nil),
        activeUser: availableIdentity()
    )

    #expect(report.decision == .unableToVerify)
    #expect(report.checks.first { $0.field == "name" }?.decision == .accept)
    #expect(report.checks.first { $0.field == "dateOfBirth" }?.decision == .unableToVerify)
    #expect(report.reasons == ["The document did not contain a patient date of birth."])
}

@Test func conflictingDocumentDateOfBirthRejectsIdentity() {
    let report = PatientIdentityValidator.validate(
        rawLLMResponse: patientJSON(name: "Alex Sample", dateOfBirth: "1986-01-01"),
        activeUser: availableIdentity()
    )

    #expect(report.decision == .reject)
    #expect(report.checks.first { $0.field == "name" }?.decision == .accept)
    #expect(report.checks.first { $0.field == "dateOfBirth" }?.decision == .reject)
    #expect(report.reasons.first?.contains("does not match active-user date of birth") == true)
}

@Test func conflictingActiveUserDatesOfBirthCannotVerifyIdentity() {
    let activeUser = ActiveUserIdentity(
        localAccountFullName: nil,
        contactsMeCardName: "Alexander Sample",
        contactsMeCardDateOfBirth: "1984-01-01",
        contactsStatus: "available",
        healthKitDateOfBirth: "1985-01-01",
        healthKitStatus: "available"
    )

    let report = PatientIdentityValidator.validate(
        rawLLMResponse: patientJSON(name: "Alex Sample", dateOfBirth: "1985-01-01"),
        activeUser: activeUser
    )

    #expect(report.decision == .unableToVerify)
    #expect(report.checks.first { $0.field == "dateOfBirth" }?.decision == .unableToVerify)
    #expect(report.reasons.first?.contains("sources conflict") == true)
}

@Test func unavailableIdentitySourcesProduceActionableUnableReport() {
    let activeUser = ActiveUserIdentity(
        localAccountFullName: nil,
        contactsMeCardName: nil,
        contactsMeCardDateOfBirth: nil,
        contactsStatus: "Contacts unavailable in test.",
        healthKitDateOfBirth: nil,
        healthKitStatus: "HealthKit unavailable in test."
    )

    let report = PatientIdentityValidator.validate(
        rawLLMResponse: patientJSON(name: "Alex Sample", dateOfBirth: "1985-01-01"),
        activeUser: activeUser
    )

    #expect(report.decision == .unableToVerify)
    #expect(report.checks.map(\.decision) == [.unableToVerify, .unableToVerify])
    #expect(report.checks[0].reason.contains("Contacts unavailable in test."))
    #expect(report.checks[1].reason.contains("HealthKit unavailable in test."))
}

@Test func iOSProviderNeverUsesTheLocalAccountName() async {
    let identity = await IOSActiveUserIdentityProvider().activeUserIdentity()

    #expect(identity.localAccountFullName == nil)
}

private struct StubIdentityProvider: ActiveUserIdentityProviding {
    let identity: ActiveUserIdentity

    func activeUserIdentity() async -> ActiveUserIdentity {
        identity
    }
}

private func availableIdentity() -> ActiveUserIdentity {
    ActiveUserIdentity(
        localAccountFullName: nil,
        contactsMeCardName: "Alexander Sample",
        contactsMeCardDateOfBirth: "1985-01-01",
        contactsStatus: "available",
        healthKitDateOfBirth: "1985-01-01",
        healthKitStatus: "available"
    )
}

private func patientJSON(name: String?, dateOfBirth: String?) -> String {
    let patient: [String: Any] = [
        "name": name.map { $0 as Any } ?? NSNull(),
        "dateOfBirth": dateOfBirth.map { $0 as Any } ?? NSNull()
    ]
    let data = try! JSONSerialization.data(withJSONObject: ["patient": patient])
    return String(decoding: data, as: UTF8.self)
}
