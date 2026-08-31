import Foundation
import HealthDataImporterAppSupport
import Sentry

enum SentryImportTelemetry {
    private static let eventName = "health_import_finished"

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

    static let record: @Sendable (ImportTelemetryEvent) -> Void = { telemetry in
        guard SentrySDK.isEnabled else {
            return
        }

        let event = Event(level: eventLevel(for: telemetry.outcome))
        event.message = SentryMessage(formatted: eventName)
        event.tags = [
            "outcome": telemetry.outcome.rawValue,
            "last_stage": telemetry.lastStage,
            "provider": telemetry.provider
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
