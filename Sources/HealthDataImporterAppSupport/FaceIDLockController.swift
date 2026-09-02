import Foundation
import Observation

public struct FaceIDAvailability: Equatable, Sendable {
    public let isAvailable: Bool
    public let unavailableReason: String?

    public static let available = FaceIDAvailability(
        isAvailable: true,
        unavailableReason: nil
    )

    public static func unavailable(reason: String) -> FaceIDAvailability {
        FaceIDAvailability(isAvailable: false, unavailableReason: reason)
    }
}

@MainActor
public protocol FaceIDAuthenticating: AnyObject {
    var availability: FaceIDAvailability { get }
    func authenticate(reason: String) async -> Bool
}

@MainActor
@Observable
public final class FaceIDLockController {
    public private(set) var availability: FaceIDAvailability
    public private(set) var isLocked: Bool
    public private(set) var isAuthenticating = false
    public private(set) var failureMessage: String?

    @ObservationIgnored private let settings: ImportSettingsStore
    @ObservationIgnored private let authenticator: any FaceIDAuthenticating
    @ObservationIgnored private var authenticationGeneration = 0

    public init(
        settings: ImportSettingsStore,
        authenticator: any FaceIDAuthenticating
    ) {
        self.settings = settings
        self.authenticator = authenticator
        availability = authenticator.availability
        isLocked = settings.requireFaceID
    }

    public func setRequirement(_ required: Bool) async {
        if !required {
            authenticationGeneration += 1
            settings.requireFaceID = false
            isLocked = false
            isAuthenticating = false
            failureMessage = nil
            return
        }

        availability = authenticator.availability
        guard availability.isAvailable else {
            settings.requireFaceID = false
            failureMessage = availability.unavailableReason
            return
        }
        guard !isAuthenticating else {
            return
        }

        let authenticated = await performAuthentication(
            reason: "Enable Face ID to protect your health data."
        )
        if authenticated {
            settings.requireFaceID = true
            isLocked = false
            failureMessage = nil
        } else {
            settings.requireFaceID = false
            failureMessage = "Face ID was not enabled. Try again when you're ready."
        }
    }

    public func lockForPrivacy() {
        guard settings.requireFaceID else {
            return
        }
        isLocked = true
    }

    public func enterBackground() {
        guard settings.requireFaceID else {
            return
        }
        authenticationGeneration += 1
        isAuthenticating = false
        isLocked = true
    }

    @discardableResult
    public func unlockIfNeeded() async -> Bool {
        guard settings.requireFaceID, isLocked else {
            return true
        }

        availability = authenticator.availability
        guard availability.isAvailable else {
            failureMessage = availability.unavailableReason
            return false
        }
        guard !isAuthenticating else {
            return false
        }

        let authenticated = await performAuthentication(
            reason: "Unlock Health Importer to view your health data."
        )
        if authenticated {
            isLocked = false
            failureMessage = nil
        } else {
            isLocked = true
            failureMessage = "Face ID couldn't verify your identity."
        }
        return authenticated
    }

    private func performAuthentication(reason: String) async -> Bool {
        authenticationGeneration += 1
        let generation = authenticationGeneration
        isAuthenticating = true
        defer {
            if authenticationGeneration == generation {
                isAuthenticating = false
            }
        }

        let authenticated = await authenticator.authenticate(reason: reason)
        return authenticated && authenticationGeneration == generation
    }
}
