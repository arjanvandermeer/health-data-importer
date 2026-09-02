import HealthDataImporterAppSupport
import LocalAuthentication
import SwiftUI

@MainActor
final class LocalFaceIDAuthenticator: FaceIDAuthenticating {
    var availability: FaceIDAvailability {
        let context = LAContext()
        var error: NSError?
        let canAuthenticate = context.canEvaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics,
            error: &error
        )

        guard canAuthenticate, context.biometryType == .faceID else {
            return .unavailable(reason: Self.unavailableReason(for: error))
        }
        return .available
    }

    func authenticate(reason: String) async -> Bool {
        let context = LAContext()
        context.localizedCancelTitle = "Not Now"
        var error: NSError?
        guard context.canEvaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics,
            error: &error
        ), context.biometryType == .faceID else {
            return false
        }

        do {
            return try await context.evaluatePolicy(
                .deviceOwnerAuthenticationWithBiometrics,
                localizedReason: reason
            )
        } catch {
            return false
        }
    }

    private static func unavailableReason(for error: NSError?) -> String {
        guard let error, let code = LAError.Code(rawValue: error.code) else {
            return "Face ID isn't available on this device."
        }

        switch code {
        case .biometryNotEnrolled:
            return "Set up Face ID in Settings to enable this option."
        case .passcodeNotSet:
            return "Set a device passcode before enabling Face ID."
        default:
            return "Face ID isn't available on this device."
        }
    }
}

struct FaceIDLockScreen: View {
    let isAuthenticating: Bool
    let failureMessage: String?
    let unlock: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "faceid")
                .font(.system(.largeTitle, design: .rounded, weight: .semibold))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)

            VStack(spacing: 8) {
                Text("Health Importer Locked")
                    .font(.title2.weight(.bold))
                Text("Use Face ID to view your health documents and extracted data.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            if let failureMessage {
                Text(failureMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("face-id-lock-failure")
            }

            Button(action: unlock) {
                HStack(spacing: 8) {
                    if isAuthenticating {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: "faceid")
                    }
                    Text(isAuthenticating ? "Unlocking" : "Unlock with Face ID")
                }
                .frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(.borderedProminent)
            .disabled(isAuthenticating)
            .accessibilityIdentifier("unlock-with-face-id")
        }
        .padding()
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
        .ignoresSafeArea()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("face-id-lock-screen")
    }
}

struct LifecyclePrivacyScreen: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "heart.text.square.fill")
                .font(.system(.largeTitle, design: .rounded, weight: .semibold))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)

            Text("Health Importer")
                .font(.title2.weight(.bold))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
        .ignoresSafeArea()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("lifecycle-privacy-screen")
    }
}
