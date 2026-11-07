import Foundation

#if canImport(Contacts)
import Contacts
#endif

#if canImport(HealthKit)
import HealthKit
#endif

public protocol ActiveUserIdentityProviding: Sendable {
    func activeUserIdentity() async -> ActiveUserIdentity
}

public extension HealthDataImporterEngine {
    static func continueImport(
        _ preparedImport: PreparedImport,
        configuration: LLMConfiguration,
        identityProvider: any ActiveUserIdentityProviding,
        promptInjectionPolicy: PromptInjectionPolicy = .blockSuspiciousContent,
        acceptingPartialInput: Bool = false,
        progress: @escaping ImportProgressHandler = { _ in }
    ) async throws -> ProcessedImport {
        try await continueImport(
            preparedImport,
            configuration: configuration,
            pipeline: .live(
                identityProvider: identityProvider,
                promptInjectionPolicy: promptInjectionPolicy
            ),
            acceptingPartialInput: acceptingPartialInput,
            progress: progress
        )
    }

    static func processImport(
        at fileURL: URL,
        configuration: LLMConfiguration,
        identityProvider: any ActiveUserIdentityProviding,
        promptInjectionPolicy: PromptInjectionPolicy = .blockSuspiciousContent,
        progress: @escaping ImportProgressHandler = { _ in }
    ) async throws -> ProcessedImport {
        try await processImport(
            at: fileURL,
            configuration: configuration,
            pipeline: .live(
                identityProvider: identityProvider,
                promptInjectionPolicy: promptInjectionPolicy
            ),
            progress: progress
        )
    }
}

public struct MacOSActiveUserIdentityProvider: ActiveUserIdentityProviding {
    public init() {}

    public func activeUserIdentity() async -> ActiveUserIdentity {
        #if os(macOS)
        let contacts = await MacOSContactsMeCardReader.read()
        let healthKit = await HealthKitDateOfBirthReader.read()

        return ActiveUserIdentity(
            localAccountFullName: LocalAccountIdentityReader.fullName(),
            contactsMeCardName: contacts.name,
            contactsMeCardDateOfBirth: contacts.dateOfBirth,
            contactsStatus: contacts.status,
            healthKitDateOfBirth: healthKit.dateOfBirth,
            healthKitStatus: healthKit.status
        )
        #else
        return .unavailable(
            contactsStatus: "The macOS identity provider is unavailable on this platform.",
            healthKitStatus: "The macOS identity provider is unavailable on this platform."
        )
        #endif
    }
}

public struct IOSActiveUserIdentityProvider: ActiveUserIdentityProviding {
    public init() {}

    public func activeUserIdentity() async -> ActiveUserIdentity {
        #if os(iOS)
        let healthKit = await HealthKitDateOfBirthReader.read()
        return ActiveUserIdentity(
            localAccountFullName: nil,
            contactsMeCardName: nil,
            contactsMeCardDateOfBirth: nil,
            contactsStatus: "iOS does not expose Contacts My Card lookup, so Contacts identity was skipped.",
            healthKitDateOfBirth: healthKit.dateOfBirth,
            healthKitStatus: healthKit.status
        )
        #else
        return .unavailable(
            contactsStatus: "The iOS identity provider is unavailable on this platform.",
            healthKitStatus: "The iOS identity provider is unavailable on this platform."
        )
        #endif
    }
}

struct PlatformActiveUserIdentityProvider: ActiveUserIdentityProviding {
    func activeUserIdentity() async -> ActiveUserIdentity {
        #if os(macOS)
        return await MacOSActiveUserIdentityProvider().activeUserIdentity()
        #elseif os(iOS)
        return await IOSActiveUserIdentityProvider().activeUserIdentity()
        #else
        return .unavailable(
            contactsStatus: "Active-user identity lookup is unavailable on this platform.",
            healthKitStatus: "Active-user identity lookup is unavailable on this platform."
        )
        #endif
    }
}

private extension ActiveUserIdentity {
    static func unavailable(contactsStatus: String, healthKitStatus: String) -> ActiveUserIdentity {
        ActiveUserIdentity(
            localAccountFullName: nil,
            contactsMeCardName: nil,
            contactsMeCardDateOfBirth: nil,
            contactsStatus: contactsStatus,
            healthKitDateOfBirth: nil,
            healthKitStatus: healthKitStatus
        )
    }
}

private enum LocalAccountIdentityReader {
    static func fullName() -> String? {
        #if os(macOS)
        let name = NSFullUserName().trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
        #else
        return nil
        #endif
    }
}

enum MacOSContactsMeCardReader {
    #if os(macOS) && canImport(Contacts)
    static func read(
        requestingAccess: ((CNContactStore) async throws -> Bool)? = nil,
        contactReader: ((CNContactStore, [CNKeyDescriptor]) throws -> CNContact)? = nil
    ) async -> (name: String?, dateOfBirth: String?, status: String) {
        let store = CNContactStore()

        do {
            let granted = try await (requestingAccess ?? requestAccess(store:))(store)
            guard granted else {
                return (nil, nil, "Contacts permission was not granted, so My Card identity was skipped.")
            }

            let keys = [
                CNContactGivenNameKey,
                CNContactMiddleNameKey,
                CNContactFamilyNameKey,
                CNContactNicknameKey,
                CNContactOrganizationNameKey,
                CNContactBirthdayKey
            ] as [CNKeyDescriptor]

            let contact = try (contactReader ?? { try $0.unifiedMeContactWithKeys(toFetch: $1) })(store, keys)
            let birthday = isoDate(from: contact.birthday)
            let name = [contact.givenName, contact.middleName, contact.familyName]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")

            if !name.isEmpty {
                let status = birthday == nil
                    ? "Read Contacts My Card name."
                    : "Read Contacts My Card name and birthday."
                return (name, birthday, status)
            }

            let nickname = contact.nickname.trimmingCharacters(in: .whitespacesAndNewlines)
            if !nickname.isEmpty {
                let status = birthday == nil
                    ? "Read Contacts My Card nickname."
                    : "Read Contacts My Card nickname and birthday."
                return (nickname, birthday, status)
            }

            let organization = contact.organizationName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !organization.isEmpty {
                let status = birthday == nil
                    ? "Contacts My Card had only an organization name."
                    : "Contacts My Card had only an organization name and birthday."
                return (organization, birthday, status)
            }

            let status = birthday == nil
                ? "Contacts My Card exists but contains no usable person name or birthday."
                : "Contacts My Card birthday was available."
            return (nil, birthday, status)
        } catch {
            return (nil, nil, friendlyStatus(for: error))
        }
    }

    private static func isoDate(from components: DateComponents?) -> String? {
        guard let components,
              let month = components.month,
              let day = components.day else {
            return nil
        }

        guard let year = components.year else {
            return String(format: "--%02d-%02d", month, day)
        }

        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    private static func friendlyStatus(for error: Error) -> String {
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

    private static func requestAccess(store: CNContactStore) async throws -> Bool {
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
    #else
    static func read() async -> (name: String?, dateOfBirth: String?, status: String) {
        (nil, nil, "Contacts My Card lookup is unavailable for this build target.")
    }
    #endif
}

enum HealthKitDateOfBirthReader {
    #if canImport(HealthKit)
    static func read(
        isHealthDataAvailable: () -> Bool = HKHealthStore.isHealthDataAvailable,
        characteristicType: () -> HKCharacteristicType? = {
            HKObjectType.characteristicType(forIdentifier: .dateOfBirth)
        },
        storeFactory: () -> HKHealthStore = HKHealthStore.init,
        requestingAuthorization: ((HKHealthStore, Set<HKSampleType>, Set<HKObjectType>) async throws -> Void)? = nil,
        componentsReader: ((HKHealthStore) throws -> DateComponents)? = nil
    ) async -> (dateOfBirth: String?, status: String) {
        guard isHealthDataAvailable() else {
            return (nil, "HealthKit data is not available on this device.")
        }

        guard let dateOfBirthType = characteristicType() else {
            return (nil, "HealthKit date of birth characteristic type is unavailable.")
        }

        let healthStore = storeFactory()
        do {
            try await (requestingAuthorization ?? { try await $0.requestAuthorization(toShare: $1, read: $2) })(
                healthStore, [], [dateOfBirthType]
            )
            let components = try (componentsReader ?? { try $0.dateOfBirthComponents() })(healthStore)
            guard let year = components.year,
                  let month = components.month,
                  let day = components.day else {
                return (nil, "HealthKit returned incomplete date of birth components.")
            }

            return (String(format: "%04d-%02d-%02d", year, month, day), "Read HealthKit date of birth.")
        } catch {
            return (nil, "HealthKit date of birth could not be read, so that identity source was skipped.")
        }
    }
    #else
    static func read() async -> (dateOfBirth: String?, status: String) {
        return (nil, "HealthKit framework is not available for this build target.")
    }
    #endif
}
