import SwiftUI

@main
struct HealthDataImporterIOSApp: App {
    init() {
        SentryImportTelemetry.start()
    }

    var body: some Scene {
        WindowGroup {
            ImportHomeView()
        }
    }
}
