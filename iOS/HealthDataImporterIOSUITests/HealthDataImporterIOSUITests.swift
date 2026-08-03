import XCTest

final class HealthDataImporterIOSUITests: XCTestCase {
    private let storedID = "11111111-2222-3333-4444-555555555555"

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testImportedFilesButtonIsConditional() {
        let emptyApp = launch(scenario: "empty")
        XCTAssertTrue(emptyApp.buttons["select-health-document"].waitForExistence(timeout: 5))
        XCTAssertFalse(emptyApp.buttons["imported-files-button"].exists)
        emptyApp.terminate()

        let storedApp = launch(scenario: "stored-files")
        XCTAssertTrue(storedApp.buttons["imported-files-button"].waitForExistence(timeout: 5))
        XCTAssertEqual(storedApp.buttons["imported-files-button"].label, "Imported Files (1)")
    }

    func testStoredFileNavigationMetadataAndShareAction() {
        let app = launch(scenario: "stored-files")
        app.buttons["imported-files-button"].tap()

        XCTAssertTrue(app.navigationBars["Imported Files"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Résumé Report.pdf"].exists)
        let documentDate = app.staticTexts["document-date-\(storedID)"]
        XCTAssertTrue(documentDate.exists)
        XCTAssertEqual(documentDate.label, "2026-07-05")
        XCTAssertTrue(app.staticTexts["uploaded-at-\(storedID)"].exists)

        let share = app.buttons["share-file-\(storedID)"]
        XCTAssertTrue(share.exists)
        XCTAssertTrue(share.isHittable)
    }

    func testStoredFileDeletionUpdatesEmptyState() {
        let app = launch(scenario: "stored-files")
        app.buttons["imported-files-button"].tap()
        let row = app.staticTexts["Résumé Report.pdf"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))

        row.swipeLeft()
        let delete = app.buttons["Delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 3))
        delete.tap()

        XCTAssertTrue(app.staticTexts["No Imported Files"].waitForExistence(timeout: 5))
        XCTAssertFalse(row.exists)
    }

    private func launch(scenario: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["UITEST_SCENARIO"] = scenario
        app.launch()
        return app
    }
}
