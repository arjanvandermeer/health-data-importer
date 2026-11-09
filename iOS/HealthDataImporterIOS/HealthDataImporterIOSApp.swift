import SwiftUI

@main
struct HealthDataImporterIOSApp: App {
    init() {
#if DEBUG
        if ImportUITestScenario.current != nil,
           ProcessInfo.processInfo.environment["UI_TEST_LEGACY_REVIEW_OPT_OUT"] == "1" {
            UserDefaults.standard.set(false, forKey: "health-data-importer.settings.v1.requireImportReview")
        }
#endif
        SentryImportTelemetry.start()
        SentryImportTelemetry.recordAppLaunch()
    }

    var body: some Scene {
        WindowGroup {
#if DEBUG
            if let scenario = ImportUITestScenario.current {
                ImportUITestScenarioView(scenario: scenario)
            } else {
                ImportHomeView()
            }
#else
            ImportHomeView()
#endif
        }
    }
}
