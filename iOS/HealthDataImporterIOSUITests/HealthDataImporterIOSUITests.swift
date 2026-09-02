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
        try assertVisualState("beforeAnalysis", rootIdentifier: "before-analysis-screen") { app in
            XCTAssertTrue(app.buttons["analyze-document"].exists)
            XCTAssertTrue(app.buttons["cancel-before-analysis"].exists)
            XCTAssertTrue(app.buttons["before-analysis-settings"].exists)
            XCTAssertFalse(app.buttons["before-analysis-data-originalOCR"].exists)
        }
        try assertVisualState("processing", rootIdentifier: "processing-screen")
        try assertVisualState("review", rootIdentifier: "import-review-screen") { app in
            XCTAssertTrue(app.buttons["accept-ready-metrics"].exists)
            XCTAssertTrue(app.buttons["reject-import"].exists)
            XCTAssertFalse(app.buttons["processing-data-originalOCR"].exists)
        }
        try assertVisualState("documents", rootIdentifier: "documents-screen")
        try assertVisualState("summary", rootIdentifier: "summary-screen") { app in
            XCTAssertTrue(app.buttons["remove-all-health-data"].exists)
        }
    }

    func testBeforeAnalysisProviderDisclosureAndDebugControls() throws {
        try assertVisualState("beforeAnalysisHosted", rootIdentifier: "before-analysis-screen") { app in
            XCTAssertTrue(app.staticTexts["Gemini"].exists)
            XCTAssertTrue(app.staticTexts["Hosted · Tokenized"].exists)
        }
        try assertVisualState("beforeAnalysisDebug", rootIdentifier: "before-analysis-screen") { app in
            XCTAssertTrue(app.buttons["before-analysis-data-originalOCR"].exists)
            XCTAssertTrue(app.buttons["before-analysis-data-modelInput"].exists)
            app.buttons["before-analysis-data-modelInput"].tap()
            XCTAssertTrue(
                app.descendants(matching: .any)["processing-data-sheet-modelInput"]
                    .waitForExistence(timeout: 5)
            )
        }
    }

    func testProcessingDebugActionsExposeOnlyAvailableRepresentations() throws {
        try assertVisualState("processingDebug", rootIdentifier: "processing-screen") { app in
            XCTAssertTrue(app.buttons["processing-live-data-originalOCR"].isEnabled)
            XCTAssertTrue(app.buttons["processing-live-data-modelInput"].isEnabled)
            XCTAssertFalse(app.buttons["processing-live-data-modelResponse"].isEnabled)
            XCTAssertFalse(app.buttons["processing-live-data-untokenized"].isEnabled)
            XCTAssertTrue(app.buttons["cancel-analysis"].exists)
        }
    }

    func testBeforeAnalysisAdaptsToDarkModeLargeTextAndReducedMotion() throws {
        let profiles: [(String, [String])] = [
            ("dark", ["-AppleInterfaceStyle", "Dark"]),
            (
                "accessibility-text",
                ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge"]
            ),
            ("reduced-motion", ["-UIAccessibilityReduceMotionEnabled", "YES"])
        ]

        for profile in profiles {
            let app = XCUIApplication()
            app.launchEnvironment["UI_TEST_SCENARIO"] = "beforeAnalysis"
            app.launchArguments += profile.1
            app.launch()
            XCTAssertTrue(app.descendants(matching: .any)["before-analysis-screen"].waitForExistence(timeout: 10))
            XCTAssertTrue(app.buttons["analyze-document"].exists)

            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "before-analysis-\(profile.0)"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            app.terminate()
        }
    }

    func testSettingsScreenMatchesApprovedControls() throws {
        try assertVisualState("settings", rootIdentifier: "settings-screen") { app in
            XCTAssertTrue(app.descendants(matching: .any)["model-appleFoundation"].exists)
            XCTAssertTrue(app.descendants(matching: .any)["model-hosted"].exists)
            XCTAssertTrue(app.switches["require-import-review"].exists)
            XCTAssertTrue(app.switches["show-processing-debug-buttons"].exists)
        }
    }

    func testHostedSelectionRequiresPrivacyConfirmation() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "settings"
        app.launch()

        XCTAssertTrue(app.descendants(matching: .any)["settings-screen"].waitForExistence(timeout: 10))
        app.buttons["model-hosted"].tap()

        XCTAssertTrue(app.alerts["Use Hosted Model?"].waitForExistence(timeout: 3))
        app.alerts["Use Hosted Model?"].buttons["Use Hosted Model"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["hosted-model-disclosure"].waitForExistence(timeout: 3))
    }

    func testDisablingReviewRequiresAutomaticImportConfirmation() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "settings"
        app.launch()

        XCTAssertTrue(app.descendants(matching: .any)["settings-screen"].waitForExistence(timeout: 10))
        app.switches["require-import-review"].tap()

        XCTAssertTrue(app.alerts["Turn Off Import Review?"].waitForExistence(timeout: 3))
        app.alerts["Turn Off Import Review?"].buttons["Turn Off Review"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["automatic-import-disclosure"].waitForExistence(timeout: 3))
    }

    func testHostedModelShowsProcessingDisclosure() throws {
        try assertVisualState("processingHosted", rootIdentifier: "processing-screen") { app in
            XCTAssertTrue(app.descendants(matching: .any)["hosted-model-disclosure"].exists)
        }
    }

    func testAutomaticImportShowsProcessingDisclosure() throws {
        try assertVisualState("processingAutomatic", rootIdentifier: "processing-screen") { app in
            XCTAssertTrue(app.descendants(matching: .any)["automatic-import-disclosure"].exists)
        }
    }

    func testProcessingDataSheets() throws {
        for sheet in ["originalOCR", "modelInput", "modelResponse", "untokenized"] {
            let app = XCUIApplication()
            app.launchEnvironment["UI_TEST_SCENARIO"] = "reviewDebug"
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

    func testSettingsInstallsBundledSampleFilesAndShowsAccessibleFeedback() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "settings"
        app.launch()

        XCTAssertTrue(app.descendants(matching: .any)["settings-screen"].waitForExistence(timeout: 10))
        let install = app.buttons["install-sample-files"]
        XCTAssertTrue(reveal(install, in: app))
        XCTAssertTrue(app.staticTexts["Copies bundled fictional reports to this device for testing."].exists)
        install.tap()
        XCTAssertTrue(app.descendants(matching: .any)["sample-files-installed"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["3 sample files installed on this device."].exists)
    }

    func testSettingsSampleInstallationFailureUsesExplicitErrorText() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "settingsError"
        app.launch()

        XCTAssertTrue(app.descendants(matching: .any)["settings-screen"].waitForExistence(timeout: 10))
        let install = app.buttons["install-sample-files"]
        XCTAssertTrue(reveal(install, in: app))
        install.tap()
        XCTAssertTrue(app.descendants(matching: .any)["sample-files-install-error"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Try again."].exists)
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        for _ in 0..<4 where !element.exists {
            app.swipeUp()
        }
        return element.exists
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
