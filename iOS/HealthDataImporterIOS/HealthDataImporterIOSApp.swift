import SwiftUI

@main
struct HealthDataImporterIOSApp: App {
    init() {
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
