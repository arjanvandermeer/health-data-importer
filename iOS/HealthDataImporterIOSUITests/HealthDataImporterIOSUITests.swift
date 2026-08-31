import XCTest

final class HealthDataImporterIOSUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testPrincipalVisualStates() throws {
        try assertVisualState("upload", rootIdentifier: "upload-screen") { app in
            XCTAssertTrue(app.buttons["cancel-upload"].exists)
            XCTAssertTrue(app.buttons["upload-health-document"].exists)
            XCTAssertTrue(app.buttons["view-uploaded-documents"].exists)
        }
        try assertVisualState("processing", rootIdentifier: "processing-screen")
        try assertVisualState("documents", rootIdentifier: "documents-screen")
        try assertVisualState("summary", rootIdentifier: "summary-screen") { app in
            XCTAssertTrue(app.buttons["remove-all-health-data"].exists)
        }
    }

    private func assertVisualState(
        _ scenario: String,
        rootIdentifier: String,
        assertions: (XCUIApplication) -> Void = { _ in }
    ) throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = scenario
        app.launch()

        XCTAssertTrue(
            app.descendants(matching: .any)[rootIdentifier].waitForExistence(timeout: 10),
            "The \(scenario) visual state did not appear."
        )
        assertions(app)

        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "\(scenario)-screen"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.terminate()
    }
}
