import Foundation
import Testing
@testable import HealthDataImporterCore

#if canImport(HealthKit)
import HealthKit

@Test func healthKitIdentityUnavailableDataNeverResolvesTypeOrReads() async {
    let result = await HealthKitDateOfBirthReader.read(
        isHealthDataAvailable: { false },
        characteristicType: {
            Issue.record("Unavailable data must not resolve a characteristic type.")
            return HKObjectType.characteristicType(forIdentifier: .dateOfBirth)
        },
        requestingAuthorization: { _, _, _ in
            Issue.record("Unavailable data must not request authorization.")
        },
        componentsReader: { _ in
            Issue.record("Unavailable data must not read a birthday.")
            return DateComponents(year: 1985, month: 1, day: 2)
        }
    )

    #expect(result.dateOfBirth == nil)
    #expect(result.status == "HealthKit data is not available on this device.")
}

@Test func healthKitIdentityUnavailableTypeNeverAuthorizesOrReads() async {
    let result = await HealthKitDateOfBirthReader.read(
        isHealthDataAvailable: { true }, characteristicType: { nil },
        requestingAuthorization: { _, _, _ in
            Issue.record("An unavailable characteristic must not request authorization.")
        },
        componentsReader: { _ in
            Issue.record("An unavailable characteristic must not read a birthday.")
            return DateComponents(year: 1985, month: 1, day: 2)
        }
    )

    #expect(result.dateOfBirth == nil)
    #expect(result.status == "HealthKit date of birth characteristic type is unavailable.")
}

@Test func healthKitIdentityDefaultAvailabilityUsesTheSDKCapabilityCheck() async {
    let available = HKHealthStore.isHealthDataAvailable()
    var typeLookups = 0
    let result = await HealthKitDateOfBirthReader.read(
        characteristicType: {
            typeLookups += 1
            return nil
        },
        requestingAuthorization: { _, _, _ in
            Issue.record("This capability-only check must not request authorization.")
        },
        componentsReader: { _ in
            Issue.record("This capability-only check must not read a birthday.")
            return DateComponents(year: 1985, month: 1, day: 2)
        }
    )

    #expect(typeLookups == (available ? 1 : 0))
    #expect(result.dateOfBirth == nil)
    #expect(result.status == (available
        ? "HealthKit date of birth characteristic type is unavailable."
        : "HealthKit data is not available on this device."))
}

@Test(arguments: HealthKitIdentityFailure.allCases)
func healthKitIdentityAuthorizationErrorsNeverReadOrExposeDetails(failure: HealthKitIdentityFailure) async {
    var authorizationCount = 0
    let result = await HealthKitDateOfBirthReader.read(
        isHealthDataAvailable: { true },
        requestingAuthorization: { _, sharing, reading in
            authorizationCount += 1
            expectBirthdayOnlyPermission(sharing: sharing, reading: reading)
            throw failure.error
        },
        componentsReader: { _ in
            Issue.record("An authorization error must prevent birthday access.")
            return DateComponents(year: 1985, month: 1, day: 2)
        }
    )

    #expect(authorizationCount == 1)
    expectPrivateHealthKitFailure(result)
}

@Test(arguments: HealthKitIdentityFailure.allCases)
func healthKitIdentityReadErrorsDoNotExposeDetails(failure: HealthKitIdentityFailure) async {
    var authorizedStore: HKHealthStore?
    var readCount = 0
    let result = await HealthKitDateOfBirthReader.read(
        isHealthDataAvailable: { true },
        requestingAuthorization: { store, sharing, reading in
            #expect(authorizedStore == nil)
            expectBirthdayOnlyPermission(sharing: sharing, reading: reading)
            authorizedStore = store
        },
        componentsReader: { store in
            #expect(store === authorizedStore)
            readCount += 1
            throw failure.error
        }
    )

    #expect(authorizedStore != nil)
    #expect(readCount == 1)
    expectPrivateHealthKitFailure(result)
}

@Test(arguments: Array(0..<7))
func healthKitIdentityIncompleteComponentsNeverInventADate(mask: Int) async {
    var authorizationCount = 0
    var readCount = 0
    let result = await HealthKitDateOfBirthReader.read(
        isHealthDataAvailable: { true },
        requestingAuthorization: { _, sharing, reading in
            authorizationCount += 1
            expectBirthdayOnlyPermission(sharing: sharing, reading: reading)
        },
        componentsReader: { _ in
            #expect(authorizationCount == 1)
            readCount += 1
            return DateComponents(
                year: mask & 1 == 0 ? nil : 1985,
                month: mask & 2 == 0 ? nil : 1,
                day: mask & 4 == 0 ? nil : 2
            )
        }
    )

    #expect(authorizationCount == 1)
    #expect(readCount == 1)
    #expect(result.dateOfBirth == nil)
    #expect(result.status == "HealthKit returned incomplete date of birth components.")
}

@Test(arguments: [
    HealthKitBirthdayFixture(components: DateComponents(year: 1985, month: 1, day: 2), expected: "1985-01-02"),
    HealthKitBirthdayFixture(components: DateComponents(year: 2000, month: 2, day: 29), expected: "2000-02-29"),
    HealthKitBirthdayFixture(components: DateComponents(year: 1970, month: 12, day: 31), expected: "1970-12-31")
])
func healthKitIdentityReadsExactBirthdayAfterNarrowAuthorization(fixture: HealthKitBirthdayFixture) async {
    var authorizedStore: HKHealthStore?
    var readCount = 0
    let result = await HealthKitDateOfBirthReader.read(
        isHealthDataAvailable: { true },
        requestingAuthorization: { store, sharing, reading in
            #expect(authorizedStore == nil)
            expectBirthdayOnlyPermission(sharing: sharing, reading: reading)
            authorizedStore = store
        },
        componentsReader: { store in
            #expect(store === authorizedStore)
            readCount += 1
            return fixture.components
        }
    )

    #expect(authorizedStore != nil)
    #expect(readCount == 1)
    #expect(result.dateOfBirth == fixture.expected)
    #expect(result.status == "Read HealthKit date of birth.")
}

@Test func healthKitIdentityDefaultOperationsUseTheSDKStoreInOrder() async {
    let store = SyntheticHealthKitIdentityStore()
    let result = await HealthKitDateOfBirthReader.read(
        isHealthDataAvailable: { true }, storeFactory: { store }
    )

    #expect(store.events == ["authorization", "components"])
    #expect(result.dateOfBirth == "1985-01-02")
    #expect(result.status == "Read HealthKit date of birth.")
}

private func expectBirthdayOnlyPermission(sharing: Set<HKSampleType>, reading: Set<HKObjectType>) {
    #expect(sharing.isEmpty)
    #expect(reading.count == 1)
    #expect(reading.first?.identifier == HKCharacteristicTypeIdentifier.dateOfBirth.rawValue)
}

private func expectPrivateHealthKitFailure(_ result: (dateOfBirth: String?, status: String)) {
    #expect(result.dateOfBirth == nil)
    #expect(result.status == "HealthKit date of birth could not be read, so that identity source was skipped.")
    #expect(!result.status.contains("synthetic-private-detail"))
    #expect(!result.status.contains("1985-01-02"))
    #expect(!result.status.contains("patient.txt"))
}

struct HealthKitBirthdayFixture: Sendable {
    let components: DateComponents
    let expected: String
}

private final class SyntheticHealthKitIdentityStore: HKHealthStore, @unchecked Sendable {
    private let lock = NSLock()
    private var recordedEvents: [String] = []

    var events: [String] { lock.withLock { recordedEvents } }

    override func requestAuthorization(
        toShare typesToShare: Set<HKSampleType>?, read typesToRead: Set<HKObjectType>?,
        completion: @escaping @Sendable (Bool, (any Error)?) -> Void
    ) {
        lock.withLock { recordedEvents.append("authorization") }
        expectBirthdayOnlyPermission(sharing: typesToShare ?? [], reading: typesToRead ?? [])
        completion(true, nil)
    }

    override func dateOfBirthComponents() throws -> DateComponents {
        lock.withLock { recordedEvents.append("components") }
        return DateComponents(year: 1985, month: 1, day: 2)
    }
}

enum HealthKitIdentityFailure: CaseIterable, Sendable {
    case denied, unavailable, foreignDomain, cancelled

    var error: any Error {
        if self == .cancelled { return CancellationError() }
        let code = self == .unavailable ? HKError.Code.errorHealthDataUnavailable : .errorAuthorizationDenied
        return NSError(
            domain: self == .foreignDomain ? "SyntheticHealthKitFailure" : HKErrorDomain,
            code: code.rawValue,
            userInfo: [NSLocalizedDescriptionKey: "synthetic-private-detail 1985-01-02 /private/patient.txt"]
        )
    }
}
#endif
