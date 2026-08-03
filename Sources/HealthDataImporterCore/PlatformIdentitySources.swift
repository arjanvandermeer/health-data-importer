import Foundation

#if canImport(Contacts)
import Contacts
#endif

#if canImport(HealthKit)
import HealthKit
#endif

struct LocalAccountIdentityReader: LocalAccountIdentitySource {
    func fullName() async -> String? {
        #if os(macOS)
        let name = NSFullUserName().trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
        #else
        return nil
        #endif
    }
}

struct ContactsMeCardReader: ContactsIdentitySource {
    func readIdentity() async -> ContactsIdentityEvidence {
        #if os(macOS) && canImport(Contacts)
        let store = CNContactStore()

        do {
            let granted = try await requestAccess(store: store)
            guard granted else {
                return ContactsIdentityEvidence(
                    name: nil,
                    dateOfBirth: nil,
                    status: "Contacts permission was not granted, so My Card identity was skipped."
                )
            }

            let keys = [
                CNContactGivenNameKey,
                CNContactMiddleNameKey,
                CNContactFamilyNameKey,
                CNContactNicknameKey,
                CNContactOrganizationNameKey,
                CNContactBirthdayKey
            ] as [CNKeyDescriptor]

            let contact = try store.unifiedMeContactWithKeys(toFetch: keys)
            let birthday = isoDate(from: contact.birthday)
            let name = [contact.givenName, contact.middleName, contact.familyName]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")

            if !name.isEmpty {
                return ContactsIdentityEvidence(
                    name: name,
                    dateOfBirth: birthday,
                    status: birthday == nil ? "Read Contacts My Card name." : "Read Contacts My Card name and birthday."
                )
            }

            let nickname = contact.nickname.trimmingCharacters(in: .whitespacesAndNewlines)
            if !nickname.isEmpty {
                return ContactsIdentityEvidence(
                    name: nickname,
                    dateOfBirth: birthday,
                    status: birthday == nil ? "Read Contacts My Card nickname." : "Read Contacts My Card nickname and birthday."
                )
            }

            let organization = contact.organizationName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !organization.isEmpty {
                return ContactsIdentityEvidence(
                    name: organization,
                    dateOfBirth: birthday,
                    status: birthday == nil
                        ? "Contacts My Card had only an organization name."
                        : "Contacts My Card had only an organization name and birthday."
                )
            }

            return ContactsIdentityEvidence(
                name: nil,
                dateOfBirth: birthday,
                status: birthday == nil
                    ? "Contacts My Card exists but contains no usable person name or birthday."
                    : "Contacts My Card birthday was available."
            )
        } catch {
            return ContactsIdentityEvidence(name: nil, dateOfBirth: nil, status: friendlyContactsStatus(for: error))
        }
        #elseif canImport(Contacts)
        return ContactsIdentityEvidence(
            name: nil,
            dateOfBirth: nil,
            status: "Contacts My Card lookup is not available on this platform, so Contacts identity was skipped."
        )
        #else
        return ContactsIdentityEvidence(
            name: nil,
            dateOfBirth: nil,
            status: "Contacts framework is not available for this build target."
        )
        #endif
    }

    #if canImport(Contacts)
    private func isoDate(from components: DateComponents?) -> String? {
        guard let components, let month = components.month, let day = components.day else {
            return nil
        }
        guard let year = components.year else {
            return String(format: "--%02d-%02d", month, day)
        }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    private func friendlyContactsStatus(for error: Error) -> String {
        let nsError = error as NSError
        if nsError.domain == CNErrorDomain {
            switch CNError.Code(rawValue: nsError.code) {
            case .authorizationDenied:
                return "Contacts permission is denied, so My Card identity was skipped."
            case .recordDoesNotExist:
                return "Contacts My Card was not found."
            default:
                break
            }
        }
        return "Contacts My Card could not be read, so that identity source was skipped."
    }

    private func requestAccess(store: CNContactStore) async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            store.requestAccess(for: .contacts) { granted, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: granted)
                }
            }
        }
    }
    #endif
}

struct HealthKitDateOfBirthReader: HealthKitIdentitySource {
    func readIdentity() async -> HealthKitIdentityEvidence {
        #if canImport(HealthKit)
        guard HKHealthStore.isHealthDataAvailable() else {
            return HealthKitIdentityEvidence(dateOfBirth: nil, status: "HealthKit data is not available on this device.")
        }
        guard let dateOfBirthType = HKObjectType.characteristicType(forIdentifier: .dateOfBirth) else {
            return HealthKitIdentityEvidence(
                dateOfBirth: nil,
                status: "HealthKit date of birth characteristic type is unavailable."
            )
        }

        let healthStore = HKHealthStore()
        do {
            try await healthStore.requestAuthorization(toShare: [], read: [dateOfBirthType])
            let components = try healthStore.dateOfBirthComponents()
            guard let year = components.year, let month = components.month, let day = components.day else {
                return HealthKitIdentityEvidence(
                    dateOfBirth: nil,
                    status: "HealthKit returned incomplete date of birth components."
                )
            }
            return HealthKitIdentityEvidence(
                dateOfBirth: String(format: "%04d-%02d-%02d", year, month, day),
                status: "Read HealthKit date of birth."
            )
        } catch {
            return HealthKitIdentityEvidence(
                dateOfBirth: nil,
                status: "Could not read HealthKit date of birth: \(error.localizedDescription)"
            )
        }
        #else
        return HealthKitIdentityEvidence(
            dateOfBirth: nil,
            status: "HealthKit framework is not available for this build target."
        )
        #endif
    }
}
