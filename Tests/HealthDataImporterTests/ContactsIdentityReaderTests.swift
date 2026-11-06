import Foundation
import Testing
@testable import HealthDataImporterCore

#if os(macOS) && canImport(Contacts)
import Contacts

@Test func contactsIdentityDenialNeverReadsMyCard() async {
    let result = await MacOSContactsMeCardReader.read(
        requestingAccess: { _ in false },
        contactReader: { _, _ in
            Issue.record("My Card must not be read after permission denial.")
            return CNMutableContact()
        }
    )

    #expect(result.name == nil)
    #expect(result.dateOfBirth == nil)
    #expect(result.status == "Contacts permission was not granted, so My Card identity was skipped.")
}

@Test(arguments: ContactsIdentityFailure.allCases)
func contactsIdentityAuthorizationErrorsNeverReadMyCard(failure: ContactsIdentityFailure) async {
    let result = await MacOSContactsMeCardReader.read(
        requestingAccess: { _ in throw failure.error },
        contactReader: { _, _ in
            Issue.record("My Card must not be read after an authorization error.")
            return CNMutableContact()
        }
    )

    #expect(result.name == nil)
    #expect(result.dateOfBirth == nil)
    #expect(result.status == failure.expectedStatus)
    #expect(!result.status.contains("synthetic-private-detail"))
}

@Test(arguments: ContactsIdentityFailure.allCases)
func contactsIdentityReadErrorsRemainUnavailableWithoutLeakingDetails(failure: ContactsIdentityFailure) async {
    var accessGranted = false
    let result = await MacOSContactsMeCardReader.read(
        requestingAccess: { _ in
            accessGranted = true
            return true
        },
        contactReader: { _, _ in
            #expect(accessGranted)
            throw failure.error
        }
    )

    #expect(accessGranted)
    #expect(result.name == nil)
    #expect(result.dateOfBirth == nil)
    #expect(result.status == failure.expectedStatus)
    #expect(!result.status.contains("synthetic-private-detail"))
}

@Test(arguments: ContactsIdentityFixture.allCases)
func contactsIdentityReadsOnlyRequestedFieldsAndPreservesFallbacks(fixture: ContactsIdentityFixture) async {
    var requestedAccess = false
    let result = await MacOSContactsMeCardReader.read(
        requestingAccess: { _ in
            #expect(!requestedAccess)
            requestedAccess = true
            return true
        },
        contactReader: { _, keys in
            #expect(requestedAccess)
            #expect(keys.count == 6)
            for key in [CNContactGivenNameKey, CNContactMiddleNameKey, CNContactFamilyNameKey,
                        CNContactNicknameKey, CNContactOrganizationNameKey, CNContactBirthdayKey] {
                #expect(keys.contains { $0.isEqual(key as NSString) })
            }
            return fixture.contact
        }
    )

    #expect(requestedAccess)
    #expect(result.name == fixture.expectedName)
    #expect(result.dateOfBirth == fixture.expectedBirthday)
    #expect(result.status == fixture.expectedStatus)
}

enum ContactsIdentityFailure: CaseIterable, Sendable {
    case denied, missingCard, otherContactsError, foreignDomain, cancelled

    var error: any Error {
        switch self {
        case .denied:
            NSError(domain: CNErrorDomain, code: CNError.Code.authorizationDenied.rawValue)
        case .missingCard:
            NSError(domain: CNErrorDomain, code: CNError.Code.recordDoesNotExist.rawValue)
        case .otherContactsError:
            NSError(domain: CNErrorDomain, code: CNError.Code.communicationError.rawValue,
                    userInfo: [NSLocalizedDescriptionKey: "synthetic-private-detail"])
        case .foreignDomain:
            NSError(domain: "SyntheticContactsFailure", code: CNError.Code.authorizationDenied.rawValue,
                    userInfo: [NSLocalizedDescriptionKey: "synthetic-private-detail"])
        case .cancelled:
            CancellationError()
        }
    }

    var expectedStatus: String {
        switch self {
        case .denied: "Contacts permission is denied, so My Card identity was skipped."
        case .missingCard: "Contacts My Card was not found."
        case .otherContactsError, .foreignDomain, .cancelled:
            "Contacts My Card could not be read, so that identity source was skipped."
        }
    }
}

enum ContactsIdentityFixture: CaseIterable, Sendable {
    case fullName, fullNameAndBirthday, nickname, nicknameAndBirthday
    case organization, organizationAndBirthday, empty, birthdayOnly
    case yearlessBirthday, missingMonth, missingDay

    var contact: CNContact {
        let contact = CNMutableContact()
        switch self {
        case .fullName, .fullNameAndBirthday:
            contact.givenName = "  Alex "
            contact.middleName = " J "
            contact.familyName = " Sample  "
            contact.nickname = "Lower priority nickname"
            contact.organizationName = "Lower priority organization"
        case .nickname, .nicknameAndBirthday:
            contact.givenName = " \n "
            contact.nickname = "  Synthetic nickname  "
            contact.organizationName = "Lower priority organization"
        case .organization, .organizationAndBirthday:
            contact.nickname = "  "
            contact.organizationName = "  Synthetic organization  "
        case .empty, .birthdayOnly, .yearlessBirthday, .missingMonth, .missingDay:
            break
        }
        switch self {
        case .fullNameAndBirthday, .nicknameAndBirthday, .organizationAndBirthday, .birthdayOnly:
            contact.birthday = DateComponents(year: 1985, month: 1, day: 2)
        case .yearlessBirthday:
            contact.birthday = DateComponents(month: 1, day: 2)
        case .missingMonth:
            contact.birthday = DateComponents(year: 1985, day: 2)
        case .missingDay:
            contact.birthday = DateComponents(year: 1985, month: 1)
        default:
            break
        }
        return contact
    }

    var expectedName: String? {
        switch self {
        case .fullName, .fullNameAndBirthday: "Alex J Sample"
        case .nickname, .nicknameAndBirthday: "Synthetic nickname"
        case .organization, .organizationAndBirthday: "Synthetic organization"
        default: nil
        }
    }

    var expectedBirthday: String? {
        switch self {
        case .fullNameAndBirthday, .nicknameAndBirthday, .organizationAndBirthday, .birthdayOnly:
            "1985-01-02"
        case .yearlessBirthday: "--01-02"
        default: nil
        }
    }

    var expectedStatus: String {
        switch self {
        case .fullName: "Read Contacts My Card name."
        case .fullNameAndBirthday: "Read Contacts My Card name and birthday."
        case .nickname: "Read Contacts My Card nickname."
        case .nicknameAndBirthday: "Read Contacts My Card nickname and birthday."
        case .organization: "Contacts My Card had only an organization name."
        case .organizationAndBirthday: "Contacts My Card had only an organization name and birthday."
        case .birthdayOnly, .yearlessBirthday: "Contacts My Card birthday was available."
        case .empty, .missingMonth, .missingDay:
            "Contacts My Card exists but contains no usable person name or birthday."
        }
    }
}
#endif
