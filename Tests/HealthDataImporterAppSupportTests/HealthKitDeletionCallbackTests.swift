#if canImport(HealthKit)
import Foundation
import HealthKit
import Testing
@testable import HealthDataImporterAppSupport

@Test(arguments: [0, 1, 4])
func confirmedHealthKitDeletionReturnsTheExactCallbackCount(count: Int) async throws {
    let deleted = try await awaitHealthKitDeletion { complete in
        _ = Task.detached { complete(true, count, nil) }
    }

    #expect(deleted == count)
}

@Test(arguments: [0, 4])
func unconfirmedHealthKitDeletionDoesNotTrustTheCallbackCount(count: Int) async throws {
    let error = try await #require(throws: (any Error).self) {
        try await awaitHealthKitDeletion { $0(false, count, nil) }
    }

    #expect(error.localizedDescription == "Apple Health did not confirm that the imported data was removed.")
}

@Test(arguments: [
    (HKError.Code.errorAuthorizationDenied, "Apple Health denied permission to save this metric."),
    (.errorAuthorizationNotDetermined, "Apple Health permission has not been decided yet."),
    (.errorHealthDataRestricted, "Apple Health access is restricted on this device."),
    (.errorHealthDataUnavailable, "Apple Health data is unavailable on this device.")
])
func healthKitDeletionMapsAnErrorEvenWhenTheCallbackReportsSuccess(
    code: HKError.Code,
    message: String
) async throws {
    let injected = NSError(domain: HKErrorDomain, code: code.rawValue, userInfo: [
        NSLocalizedDescriptionKey: "Synthetic framework error detail"
    ])
    let error = try await #require(throws: (any Error).self) {
        try await awaitHealthKitDeletion { $0(true, 4, injected) }
    }

    #expect(error.localizedDescription == message)
}

@Test(arguments: [
    ("SyntheticDeletionFailure", HKError.Code.errorAuthorizationDenied.rawValue),
    (HKErrorDomain, HKError.Code.errorInvalidArgument.rawValue),
    (HKErrorDomain, Int.max)
])
func healthKitDeletionPreservesErrorsOutsideTheMapping(domain: String, code: Int) async throws {
    let details = "Synthetic deletion failure detail"
    let injected = NSError(domain: domain, code: code, userInfo: [NSLocalizedDescriptionKey: details])
    let error = try await #require(throws: (any Error).self) {
        try await awaitHealthKitDeletion { $0(false, 4, injected) }
    }

    let received = error as NSError
    #expect(received.domain == domain)
    #expect(received.code == code)
    #expect(received.localizedDescription == details)
}
#endif
