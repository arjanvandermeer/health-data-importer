import Foundation
import HealthDataImporterAppSupport
import Sentry

enum SentryImportTelemetry {
    private static let eventName = "health_import_finished"

    static let recorder: @Sendable (ImportTelemetryEvent) -> Void = { telemetry in
        record(telemetry)
    }

    static func start() {
        guard let dsn = Bundle.main.object(forInfoDictionaryKey: "SentryDSN") as? String,
              dsn.hasPrefix("https://") else {
            return
        }

        SentrySDK.start { options in
            options.dsn = dsn
            options.sendDefaultPii = false
            options.attachScreenshot = false
            options.attachViewHierarchy = false
            options.enableMemoryIntrospection = false
            options.tracesSampleRate = 0
        }
    }

    private static func record(_ telemetry: ImportTelemetryEvent) {
        guard SentrySDK.isEnabled else {
            return
        }

        let event = Event(level: eventLevel(for: telemetry.outcome))
        event.message = SentryMessage(formatted: eventName)
        event.tags = [
            "outcome": telemetry.outcome.rawValue,
            "last_stage": telemetry.lastStage,
            "provider": telemetry.provider,
            "app_build": AppBuildIdentity.buildNumber,
            "git_commit": AppBuildIdentity.shortCommit ?? "local"
        ]
        event.extra = ["duration_ms": telemetry.durationMilliseconds]
        SentrySDK.capture(event: event)
    }

    private static func eventLevel(for outcome: ImportTerminalOutcome) -> SentryLevel {
        switch outcome {
        case .succeeded:
            return .info
        case .cancelled:
            return .warning
        case .failed, .timedOut:
            return .error
        }
    }
}

enum AppBuildIdentity {
    private static let commitKey = "GitCommitSHA"

    static var buildNumber: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
    }

    static var shortCommit: String? {
        guard let commit = Bundle.main.object(forInfoDictionaryKey: commitKey) as? String,
              !commit.isEmpty else {
            return nil
        }
        return String(commit.prefix(7))
    }

    static var displayName: String {
        ["Build \(buildNumber)", shortCommit]
            .compactMap { $0 }
            .joined(separator: " · ")
    }
}
