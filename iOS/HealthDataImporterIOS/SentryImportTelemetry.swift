import Foundation
import HealthDataImporterAppSupport
import Sentry

enum SentryImportTelemetry {
    private static let importTransactionName = "Health document import"

    static let recorder: @Sendable (ImportTelemetryEvent) -> Void = { telemetry in
        record(telemetry)
    }

    static func start() {
        var configuredDSN = Bundle.main.object(forInfoDictionaryKey: "SentryDSN") as? String
#if DEBUG
        if ProcessInfo.processInfo.environment["UI_TEST_MOBILE_VITALS"] == "1" {
            configuredDSN = "https://public@127.0.0.1/1"
            UserDefaults.standard.removeObject(forKey: "ui-test.mobile-vitals")
        }
#endif
        guard let dsn = configuredDSN, dsn.hasPrefix("https://") else {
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
            options.enableLogs = true
            options.enableMetrics = true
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
                // In Sentry 9.24 the launch profiler reparents SwiftUI ui.load spans,
                // preventing its root-only TTID/TTFD tracker from attaching.
                // Keep normal trace profiling and app-start tracing enabled.
                $0.profileAppStarts = false
            }

#if DEBUG
            options.debug = true
            options.environment = "development"
            if ProcessInfo.processInfo.environment["UI_TEST_MOBILE_VITALS"] == "1" {
                // Inspect synthetic SDK output locally; never send this test to Sentry.
                options.debug = false
                options.enableAutoSessionTracking = false
                options.enableLogs = false
                options.enableMetrics = false
                options.beforeSend = { event in
                    let payload = event.serialize()
                    if payload["transaction"] as? String == "Import Home",
                       let measurements = payload["measurements"] as? [String: Any] {
                        UserDefaults.standard.set(
                            measurements.keys.sorted().joined(separator: ","),
                            forKey: "ui-test.mobile-vitals"
                        )
                    }
                    return nil
                }
            }
#else
            options.debug = false
            options.environment = "production"
#endif
        }
    }

    static func recordAppLaunch() {
        guard SentrySDK.isEnabled else {
            return
        }

        let attributes = buildAttributes
        SentrySDK.logger.info("mobile.app.launched", attributes: attributes)
        SentrySDK.metrics.count(
            key: "mobile.app.launch",
            attributes: metricBuildAttributes
        )
    }

    static func recordAppState(_ state: String) {
        guard SentrySDK.isEnabled else {
            return
        }

        let attributes = buildAttributes.merging(["state": state]) { _, new in new }
        SentrySDK.logger.info("mobile.app.lifecycle", attributes: attributes)
        SentrySDK.metrics.count(
            key: "mobile.app.lifecycle",
            attributes: metricBuildAttributes.merging(["state": state]) { _, new in new }
        )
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

        let attributes = buildAttributes.merging(["action": action]) { _, new in new }
        SentrySDK.logger.info("mobile.ui.action", attributes: attributes)
        SentrySDK.metrics.count(
            key: "mobile.ui.action",
            attributes: metricBuildAttributes.merging(["action": action]) { _, new in new }
        )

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

        let breadcrumb = Breadcrumb(level: breadcrumbLevel(for: telemetry), category: "health_import")
        breadcrumb.message = telemetry.kind.rawValue
        breadcrumb.setData(value: telemetry.kind.rawValue, key: "event")
        if let outcome = telemetry.outcome {
            breadcrumb.setData(value: outcome.rawValue, key: "outcome")
        }
        breadcrumb.setData(value: telemetry.lastStage, key: "last_stage")
        breadcrumb.setData(value: telemetry.provider, key: "provider")
        breadcrumb.setData(value: telemetry.durationMilliseconds, key: "duration_ms")
        breadcrumb.setData(value: AppBuildIdentity.buildNumber, key: "app_build")
        breadcrumb.setData(value: AppBuildIdentity.shortCommit ?? "local", key: "git_commit")
        SentrySDK.addBreadcrumb(breadcrumb)

        recordLog(for: telemetry)
        recordMetrics(for: telemetry)

        guard telemetry.kind == .finished, let outcome = telemetry.outcome else {
            return
        }

        let transaction = SentrySDK.startTransaction(
            name: importTransactionName,
            operation: "health.import"
        )
        transaction.startTimestamp = Date(
            timeIntervalSinceNow: -Double(telemetry.durationMilliseconds) / 1_000
        )
        transaction.setData(value: outcome.rawValue, key: "outcome")
        transaction.setData(value: telemetry.lastStage, key: "last_stage")
        transaction.setData(value: telemetry.provider, key: "provider")
        transaction.setData(value: telemetry.durationMilliseconds, key: "duration_ms")
        transaction.setData(value: AppBuildIdentity.buildNumber, key: "app_build")
        transaction.setData(value: AppBuildIdentity.shortCommit ?? "local", key: "git_commit")
        transaction.setMeasurement(
            name: "import.duration",
            value: NSNumber(value: telemetry.durationMilliseconds),
            unit: MeasurementUnitDuration.millisecond
        )
        for (stage, duration) in aggregatedStageDurations(telemetry.stageMeasurements) {
            transaction.setMeasurement(
                name: "stage.\(stage).duration",
                value: NSNumber(value: duration),
                unit: MeasurementUnitDuration.millisecond
            )
        }
        transaction.finish(status: spanStatus(for: outcome))

        guard outcome == .failed || outcome == .timedOut else {
            return
        }

        let event = Event(level: .error)
        event.message = SentryMessage(formatted: "Health document import failed")
        event.tags = [
            "outcome": outcome.rawValue,
            "last_stage": telemetry.lastStage,
            "provider": telemetry.provider,
            "app_build": AppBuildIdentity.buildNumber,
            "git_commit": AppBuildIdentity.shortCommit ?? "local"
        ]
        event.extra = [
            "duration_ms": telemetry.durationMilliseconds,
            "stage_durations_ms": aggregatedStageDurations(telemetry.stageMeasurements)
        ]
        SentrySDK.capture(event: event)
    }

    private static func recordLog(for telemetry: ImportTelemetryEvent) {
        var attributes = buildAttributes.merging([
            "event": telemetry.kind.rawValue,
            "provider": telemetry.provider,
            "last_stage": telemetry.lastStage,
            "duration_ms": telemetry.durationMilliseconds
        ]) { _, new in new }
        if let outcome = telemetry.outcome {
            attributes["outcome"] = outcome.rawValue
        }
        if let measurement = telemetry.stageMeasurements.first, telemetry.kind == .stageCompleted {
            attributes["stage_duration_ms"] = measurement.durationMilliseconds
        }

        switch telemetry.outcome {
        case .failed, .timedOut:
            SentrySDK.logger.error("mobile.health_import", attributes: attributes)
        case .cancelled, .duplicate:
            SentrySDK.logger.warn("mobile.health_import", attributes: attributes)
        case .succeeded, .none:
            SentrySDK.logger.info("mobile.health_import", attributes: attributes)
        }
    }

    private static func recordMetrics(for telemetry: ImportTelemetryEvent) {
        var attributes = metricBuildAttributes.merging([
            "event": telemetry.kind.rawValue,
            "provider": telemetry.provider,
            "last_stage": telemetry.lastStage
        ]) { _, new in new }
        if let outcome = telemetry.outcome {
            attributes["outcome"] = outcome.rawValue
        }
        if let measurement = telemetry.stageMeasurements.first, telemetry.kind == .stageCompleted {
            attributes["stage"] = measurement.stage
            attributes["stage_duration_ms"] = Int(measurement.durationMilliseconds)
        }

        SentrySDK.metrics.count(key: "health.import.event", attributes: attributes)
        if telemetry.kind == .stageCompleted, let measurement = telemetry.stageMeasurements.first {
            SentrySDK.metrics.distribution(
                key: "health.import.stage.duration",
                value: Double(measurement.durationMilliseconds),
                unit: .millisecond,
                attributes: attributes
            )
        }
        if telemetry.kind == .finished {
            SentrySDK.metrics.distribution(
                key: "health.import.duration",
                value: Double(telemetry.durationMilliseconds),
                unit: .millisecond,
                attributes: attributes
            )
        }
    }

    private static func breadcrumbLevel(for telemetry: ImportTelemetryEvent) -> SentryLevel {
        switch telemetry.outcome {
        case .succeeded, .none:
            return .info
        case .duplicate:
            return .info
        case .cancelled:
            return .warning
        case .failed, .timedOut:
            return .error
        }
    }

    private static var buildAttributes: [String: Any] {
        [
            "app_build": AppBuildIdentity.buildNumber,
            "git_commit": AppBuildIdentity.shortCommit ?? "local"
        ]
    }

    private static var metricBuildAttributes: [String: SentryAttributeValue] {
        [
            "app_build": AppBuildIdentity.buildNumber,
            "git_commit": AppBuildIdentity.shortCommit ?? "local"
        ]
    }

    private static func aggregatedStageDurations(
        _ measurements: [ImportStageMeasurement]
    ) -> [String: Int64] {
        measurements.reduce(into: [:]) { durations, measurement in
            durations[measurement.stage, default: 0] += measurement.durationMilliseconds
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
