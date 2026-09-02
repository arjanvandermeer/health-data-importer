import XCTest

final class HealthDataImporterIOSUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testPrincipalVisualStates() throws {
        try assertVisualState("upload", rootIdentifier: "upload-screen") { app in
            XCTAssertFalse(app.buttons["cancel-upload"].exists)
            XCTAssertTrue(app.buttons["upload-health-document"].exists)
            XCTAssertTrue(app.buttons["view-uploaded-documents"].exists)
        }
        try assertVisualState("processing", rootIdentifier: "processing-screen")
        try assertVisualState("review", rootIdentifier: "import-review-screen") { app in
            XCTAssertTrue(app.buttons["accept-ready-metrics"].exists)
            XCTAssertTrue(app.buttons["reject-import"].exists)
        }
        try assertVisualState("documents", rootIdentifier: "documents-screen")
        try assertVisualState("summary", rootIdentifier: "summary-screen") { app in
            XCTAssertTrue(app.buttons["remove-all-health-data"].exists)
        }
    }

    func testProcessingDataSheets() throws {
        for sheet in ["originalOCR", "modelInput", "modelResponse", "untokenized"] {
            let app = XCUIApplication()
            app.launchEnvironment["UI_TEST_SCENARIO"] = "review"
            app.launch()

            XCTAssertTrue(app.descendants(matching: .any)["import-review-screen"].waitForExistence(timeout: 10))
            let button = app.buttons["processing-data-\(sheet)"]
            XCTAssertTrue(button.waitForExistence(timeout: 5))
            button.tap()
            XCTAssertTrue(
                app.descendants(matching: .any)["processing-data-sheet-\(sheet)"].waitForExistence(timeout: 5)
            )

            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "processing-data-\(sheet)"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            app.terminate()
        }
    }

    func testReviewOutcomeFiltersKeepCountsAndReadyDecisionScope() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "reviewDebugOff"
        app.launch()

        let root = app.descendants(matching: .any)["import-review-screen"]
        XCTAssertTrue(root.waitForExistence(timeout: 10))

        let ready = app.buttons["review-filter-ready"]
        let rejected = app.buttons["review-filter-rejected"]
        let unsupported = app.buttons["review-filter-unsupported"]
        XCTAssertTrue(ready.exists)
        XCTAssertTrue(rejected.exists)
        XCTAssertTrue(unsupported.exists)
        XCTAssertTrue(ready.isSelected)
        XCTAssertTrue(app.descendants(matching: .any)["review-observation-0"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["review-observation-1"].exists)

        rejected.tap()
        XCTAssertTrue(rejected.isSelected)
        XCTAssertTrue(app.descendants(matching: .any)["review-observation-1"].waitForExistence(timeout: 2))
        XCTAssertFalse(app.descendants(matching: .any)["review-observation-0"].exists)
        XCTAssertEqual(app.buttons["accept-ready-metrics"].label, "Accept 1 Ready Metric")
        XCTAssertTrue(app.buttons["accept-ready-metrics"].isEnabled)

        unsupported.tap()
        XCTAssertTrue(unsupported.isSelected)
        XCTAssertTrue(app.descendants(matching: .any)["review-observation-2"].waitForExistence(timeout: 2))
        XCTAssertFalse(app.descendants(matching: .any)["review-observation-1"].exists)

        let accept = app.buttons["accept-ready-metrics"]
        let reject = app.buttons["reject-import"]
        XCTAssertGreaterThanOrEqual(accept.frame.height, 44)
        XCTAssertGreaterThanOrEqual(reject.frame.height, 44)
        XCTAssertGreaterThanOrEqual(accept.frame.width, root.frame.width - 40)
        XCTAssertEqual(accept.frame.width, reject.frame.width, accuracy: 1)
    }

    func testReviewEmptyFilterAndDebugVisibilityStates() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "reviewReadyOnly"
        app.launch()

        XCTAssertTrue(app.descendants(matching: .any)["import-review-screen"].waitForExistence(timeout: 10))
        app.buttons["review-filter-rejected"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["empty-review-filter"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts["No Rejected Metrics"].exists)

        for sheet in ["originalOCR", "modelInput", "modelResponse", "untokenized"] {
            XCTAssertFalse(app.buttons["processing-data-\(sheet)"].exists)
        }
    }

    func testReviewAdaptsToDarkModeLargeTextAndReducedMotion() throws {
        let profiles: [(name: String, arguments: [String])] = [
            ("dark", ["-AppleInterfaceStyle", "Dark"]),
            (
                "accessibility-text",
                [
                    "-UIPreferredContentSizeCategoryName",
                    "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge"
                ]
            ),
            ("reduced-motion", ["-UIAccessibilityReduceMotionEnabled", "YES"])
        ]

        for profile in profiles {
            let app = XCUIApplication()
            app.launchEnvironment["UI_TEST_SCENARIO"] = "review"
            app.launchArguments += profile.arguments
            app.launch()

            XCTAssertTrue(app.descendants(matching: .any)["import-review-screen"].waitForExistence(timeout: 10))
            XCTAssertTrue(app.buttons["reject-import"].exists)

            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "review-\(profile.name)"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            app.terminate()
        }
    }

    func testUploadOmitsCancelAcrossAccessibilityProfiles() throws {
        let profiles: [(name: String, arguments: [String])] = [
            ("dark", ["-AppleInterfaceStyle", "Dark"]),
            (
                "accessibility-text",
                [
                    "-UIPreferredContentSizeCategoryName",
                    "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge"
                ]
            ),
            ("reduced-motion", ["-UIAccessibilityReduceMotionEnabled", "YES"])
        ]

        for profile in profiles {
            let app = XCUIApplication()
            app.launchEnvironment["UI_TEST_SCENARIO"] = "upload"
            app.launchArguments += profile.arguments
            app.launch()

            XCTAssertTrue(app.descendants(matching: .any)["upload-screen"].waitForExistence(timeout: 10))
            XCTAssertFalse(app.buttons["cancel-upload"].exists)
            XCTAssertTrue(app.buttons["upload-health-document"].exists)

            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "upload-\(profile.name)"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            app.terminate()
        }
    }

    func testDocumentsSortAndSwipeActionsRequireExplicitDestructiveConfirmation() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "documents"
        app.launch()

        XCTAssertTrue(app.descendants(matching: .any)["documents-screen"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["documents-sort-order"].exists)

        let row = app.buttons["document-8F7367B4-8B8F-4C2C-A2D3-1CC0B71A3210"]
        XCTAssertTrue(row.exists)
        row.swipeRight()
        XCTAssertTrue(app.buttons["view-original-8F7367B4-8B8F-4C2C-A2D3-1CC0B71A3210"].exists)

        row.swipeLeft()
        row.swipeLeft(velocity: .slow)
        let delete = app.buttons["delete-document-data-8F7367B4-8B8F-4C2C-A2D3-1CC0B71A3210"]
        XCTAssertTrue(delete.exists)
        delete.tap()
        XCTAssertTrue(app.buttons["Delete Document & Data"].exists)
        app.swipeDown()
        XCTAssertTrue(row.exists)
    }

    func testDocumentsAdaptsToDarkModeAndAccessibilityText() throws {
        let profiles: [(String, [String])] = [
            ("dark", ["-AppleInterfaceStyle", "Dark"]),
            (
                "accessibility-text",
                ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge"]
            )
        ]

        for profile in profiles {
            let app = XCUIApplication()
            app.launchEnvironment["UI_TEST_SCENARIO"] = "documents"
            app.launchArguments += profile.1
            app.launch()
            XCTAssertTrue(app.descendants(matching: .any)["documents-screen"].waitForExistence(timeout: 10))
            XCTAssertTrue(app.staticTexts["A very long specialist health report filename for accessibility testing.html"].exists)

            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "documents-\(profile.0)"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            app.terminate()
        }
    }

    func testDocumentsEmptyAndSingleRowStates() throws {
        let states = [
            (scenario: "documentsEmpty", screenshot: "documents-empty"),
            (scenario: "documentsSingle", screenshot: "documents-single")
        ]

        for state in states {
            let app = XCUIApplication()
            app.launchEnvironment["UI_TEST_SCENARIO"] = state.scenario
            app.launch()
            XCTAssertTrue(app.descendants(matching: .any)["documents-screen"].waitForExistence(timeout: 10))

            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = state.screenshot
            screenshot.lifetime = .keepAlways
            add(screenshot)
            app.terminate()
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
