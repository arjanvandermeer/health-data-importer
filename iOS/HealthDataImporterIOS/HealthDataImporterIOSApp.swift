import SwiftUI

@main
struct HealthDataImporterIOSApp: App {
    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if let model = ImportHomeViewModel.uiTestModel(
                scenario: ProcessInfo.processInfo.environment["UITEST_SCENARIO"]
            ) {
                ImportHomeView(model: model)
            } else {
                ImportHomeView()
            }
            #else
            ImportHomeView()
            #endif
        }
    }
}
