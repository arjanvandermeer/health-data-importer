import Foundation
import HealthDataImporterAppSupport
import Sentry

enum SentryImportTelemetry {
    private static let importTransactionName = "Health document import"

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
            options.releaseName = releaseName
            options.sampleRate = 1.0
            options.sendDefaultPii = false
            options.attachScreenshot = false
            options.attachViewHierarchy = false
            options.enableMemoryIntrospection = false
            options.enableAutoSessionTracking = true
            options.enableCrashHandler = true
            options.enableAppHangTracking = true
            options.enableWatchdogTerminationTracking = true
            options.enableMetricKit = true
            options.enableMetricKitRawPayload = false
            options.enableAutoPerformanceTracing = true
            options.enableUserInteractionTracing = true
            options.enableNetworkTracking = true
            options.enableFileIOTracing = true
            options.enableFileManagerSwizzling = true
            options.enableCoreDataTracing = true
            options.enableTimeToFullDisplayTracing = true
            options.enablePreWarmedAppStartTracing = true
            options.enableCaptureFailedRequests = true
            options.tracesSampleRate = 1.0
            options.configureProfiling = {
                $0.sessionSampleRate = 1.0
                $0.lifecycle = .trace
                $0.profileAppStarts = true
            }

#if DEBUG
            options.debug = true
            options.environment = "development"
#else
            options.debug = false
            options.environment = "production"
#endif
        }
    }

    static func recordAction(_ action: String) {
        guard SentrySDK.isEnabled else {
            return
        }

        let breadcrumb = Breadcrumb(level: .info, category: "ui.action")
        breadcrumb.type = "user"
        breadcrumb.message = action
        breadcrumb.setData(value: action, key: "action")
        SentrySDK.addBreadcrumb(breadcrumb)

        let transaction = SentrySDK.startTransaction(
            name: "UI action: \(action)",
            operation: "ui.action"
        )
        transaction.setData(value: action, key: "action")
        transaction.finish(status: .ok)
    }

    static func record(_ telemetry: ImportTelemetryEvent) {
        guard SentrySDK.isEnabled else {
            return
        }

        let breadcrumb = Breadcrumb(level: breadcrumbLevel(for: telemetry.outcome), category: "health_import")
        breadcrumb.message = "finished"
        breadcrumb.setData(value: telemetry.outcome.rawValue, key: "outcome")
        breadcrumb.setData(value: telemetry.lastStage, key: "last_stage")
        breadcrumb.setData(value: telemetry.provider, key: "provider")
        breadcrumb.setData(value: telemetry.durationMilliseconds, key: "duration_ms")
        breadcrumb.setData(value: AppBuildIdentity.buildNumber, key: "app_build")
        breadcrumb.setData(value: AppBuildIdentity.shortCommit ?? "local", key: "git_commit")
        SentrySDK.addBreadcrumb(breadcrumb)

        let transaction = SentrySDK.startTransaction(
            name: importTransactionName,
            operation: "health.import"
        )
        transaction.startTimestamp = Date(
            timeIntervalSinceNow: -Double(telemetry.durationMilliseconds) / 1_000
        )
        transaction.setData(value: telemetry.outcome.rawValue, key: "outcome")
        transaction.setData(value: telemetry.lastStage, key: "last_stage")
        transaction.setData(value: telemetry.provider, key: "provider")
        transaction.setData(value: telemetry.durationMilliseconds, key: "duration_ms")
        transaction.setData(value: AppBuildIdentity.buildNumber, key: "app_build")
        transaction.setData(value: AppBuildIdentity.shortCommit ?? "local", key: "git_commit")
        transaction.finish(status: spanStatus(for: telemetry.outcome))

        guard telemetry.outcome == .failed || telemetry.outcome == .timedOut else {
            return
        }

        let event = Event(level: .error)
        event.message = SentryMessage(formatted: "Health document import failed")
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

    private static func breadcrumbLevel(for outcome: ImportTerminalOutcome) -> SentryLevel {
        switch outcome {
        case .succeeded:
            return .info
        case .duplicate:
            return .info
        case .cancelled:
            return .warning
        case .failed, .timedOut:
            return .error
        }
    }

    private static func spanStatus(for outcome: ImportTerminalOutcome) -> SentrySpanStatus {
        switch outcome {
        case .succeeded:
            return .ok
        case .duplicate:
            return .ok
        case .cancelled:
            return .cancelled
        case .failed:
            return .unknownError
        case .timedOut:
            return .deadlineExceeded
        }
    }

    private static var releaseName: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = info["CFBundleVersion"] as? String ?? "unknown"
        return "health-report-importer@\(version)+\(build)"
    }
}

enum AppBuildIdentity {
    private static let commitKey = "GitCommitSHA"

    static var buildNumber: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
    }

    static var shortCommit: String? {
        guard let rawCommit = Bundle.main.object(forInfoDictionaryKey: commitKey) as? String else {
            return nil
        }
        let commit = rawCommit.trimmingCharacters(in: .whitespacesAndNewlines)
        let hexadecimal = CharacterSet(charactersIn: "0123456789abcdefABCDEF")
        guard commit.count >= 7,
              commit.unicodeScalars.allSatisfy(hexadecimal.contains) else {
            return nil
        }
        return String(commit.prefix(7)).lowercased()
    }

    static var displayName: String {
        ["Build \(buildNumber)", shortCommit]
            .compactMap { $0 }
            .joined(separator: " · ")
    }
}
