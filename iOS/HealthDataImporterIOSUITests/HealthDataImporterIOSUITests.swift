import XCTest

final class HealthDataImporterIOSUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testModelSelectionOnlyShowsControlsForSelectedState() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "settings"
        app.launch()
        defer { app.terminate() }
        let configureChoice = app.buttons["model-configure"]
        XCTAssertTrue(configureChoice.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["configure-own-model"].exists)
        XCTAssertFalse(app.buttons["hosted-model-picker"].exists)
        XCTAssertFalse(app.switches["use-own-model"].exists)
        configureChoice.tap()
        XCTAssertEqual(configureChoice.value as? String, "Selected")
        XCTAssertTrue(app.buttons["configure-own-model"].exists)
        XCTAssertFalse(app.buttons["hosted-model-picker"].exists)
        app.buttons["model-hosted"].tap()
        let consent = app.alerts["Use Hosted Model?"]
        XCTAssertTrue(consent.waitForExistence(timeout: 3))
        consent.buttons["Cancel"].tap()
        XCTAssertEqual(configureChoice.value as? String, "Selected")
        app.buttons["model-hosted"].tap()
        consent.buttons["Use Hosted Model"].tap()
        XCTAssertTrue(app.buttons["hosted-model-picker"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["configure-own-model"].exists)
        configureChoice.tap()
        XCTAssertFalse(app.buttons["hosted-model-picker"].exists)
        XCTAssertTrue(app.buttons["configure-own-model"].exists)
        app.buttons["model-appleFoundation"].tap()
        XCTAssertFalse(app.buttons["configure-own-model"].exists)
        XCTAssertFalse(app.buttons["hosted-model-picker"].exists)
    }

    func testActiveOwnModelReplacesConfigureChoiceUntilExplicitProviderSwitch() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "settings"
        app.launchEnvironment["UI_TEST_ACTIVE_OWN_MODEL"] = "1"
        app.launch()
        defer { app.terminate() }
        let choice = app.buttons["model-configure"]
        XCTAssertTrue(choice.waitForExistence(timeout: 10))
        XCTAssertTrue(choice.label.contains("Your Model"))
        XCTAssertEqual(choice.value as? String, "Selected")
        XCTAssertTrue(app.buttons["configure-own-model"].label.contains("Manage Model"))
        XCTAssertFalse(app.buttons["hosted-model-picker"].exists)
        app.buttons["model-hosted"].tap()
        let consent = app.alerts["Use Hosted Model?"]
        XCTAssertTrue(consent.waitForExistence(timeout: 3))
        consent.buttons["Cancel"].tap()
        XCTAssertTrue(choice.label.contains("Your Model"))
        app.buttons["model-appleFoundation"].tap()
        XCTAssertTrue(choice.label.contains("Configure Model"))
        XCTAssertFalse(choice.label.contains("Your Model"))
        XCTAssertFalse(app.buttons["configure-own-model"].exists)
        XCTAssertEqual(app.buttons["model-appleFoundation"].value as? String, "Selected")
    }

    func testOwnModelDiscoveryRequiresSeparateConsentWithoutModelSelection() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "settings"
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["model-configure"].waitForExistence(timeout: 10))
        app.buttons["model-configure"].tap()
        let configure = app.buttons["configure-own-model"]
        XCTAssertTrue(configure.waitForExistence(timeout: 10))
        configure.tap()
        let find = app.buttons["own-find-models"]
        XCTAssertTrue(reveal(find, in: app))
        find.tap()
        XCTAssertFalse(app.alerts["List your OpenRouter models?"].exists)
        let key = app.secureTextFields["own-api-key"]
        XCTAssertTrue(reveal(key, in: app))
        key.tap()
        key.typeText("fictional-ui-key")
        XCTAssertTrue(reveal(find, in: app))
        find.tap()
        let consent = app.alerts["List your OpenRouter models?"]
        XCTAssertTrue(consent.waitForExistence(timeout: 3))
        XCTAssertTrue(consent.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "/models/user")).firstMatch.exists)
        XCTAssertTrue(consent.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "No documents")).firstMatch.exists)
        consent.buttons["Cancel"].tap()
        XCTAssertFalse(app.buttons["own-discovered-models"].exists)
        let save = app.buttons["own-save-configuration"]
        XCTAssertTrue(reveal(save, in: app))
        XCTAssertFalse(save.isEnabled)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "own-model-discovery-consent-cancelled"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testOwnModelSaveUsesStandardActionSizeAndRemainsDisabledWithoutVerification() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "settings"
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["model-configure"].waitForExistence(timeout: 10))
        app.buttons["model-configure"].tap()
        app.buttons["configure-own-model"].tap()

        let testConnection = app.buttons["own-test-connection"]
        XCTAssertTrue(revealFully(testConnection, in: app))
        let standardWidth = testConnection.frame.width
        let standardHeight = testConnection.frame.height
        XCTAssertGreaterThanOrEqual(standardHeight, 50)
        let save = app.buttons["own-save-configuration"]
        XCTAssertTrue(revealFully(save, in: app))
        XCTAssertEqual(save.label, "Save Configuration")
        XCTAssertFalse(save.isEnabled)
        XCTAssertEqual(save.frame.width, standardWidth, accuracy: 1)
        XCTAssertEqual(save.frame.height, standardHeight, accuracy: 1)
        XCTAssertGreaterThanOrEqual(save.frame.width, app.frame.width - 120)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "issue-255-standard-save-button"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testOwnModelSetupRequiresConsentAndClearsDraftOnBack() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "settings"
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["model-configure"].waitForExistence(timeout: 10))
        app.buttons["model-configure"].tap()
        let configure = app.buttons["configure-own-model"]
        XCTAssertTrue(configure.waitForExistence(timeout: 10))
        configure.tap()
        let save = app.buttons["own-save-configuration"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled)
        let key = app.secureTextFields["own-api-key"]
        key.tap()
        key.typeText("fictional-ui-key")
        let model = app.textFields["own-model-id"]
        model.tap()
        model.typeText("fictional/model\n")
        let test = app.buttons["own-test-connection"]
        XCTAssertTrue(reveal(test, in: app))
        test.tap()
        let consent = app.alerts["Test this provider?"]
        XCTAssertTrue(consent.waitForExistence(timeout: 3))
        XCTAssertTrue(consent.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "fictional measurements")).firstMatch.exists)
        XCTAssertTrue(consent.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "openrouter.ai")).firstMatch.exists)
        consent.buttons["Cancel"].tap()
        XCTAssertFalse(save.isEnabled)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "own-model-setup-consent-cancelled"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(configure.waitForExistence(timeout: 3))
        configure.tap()
        XCTAssertTrue(key.waitForExistence(timeout: 3))
        XCTAssertEqual(key.value as? String, "API key")
        XCTAssertFalse(app.buttons["own-save-configuration"].isEnabled)
    }

    func testOwnModelSetupRejectsMissingCredentialsWithoutSendingRequests() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "settings"
        app.launchEnvironment["UI_TEST_DYNAMIC_TYPE_SIZE"] = "accessibility5"
        app.launchEnvironment["UI_TEST_COLOR_SCHEME"] = "dark"
        app.launch()
        defer { app.terminate() }
        let configureChoice = app.buttons["model-configure"]
        XCTAssertTrue(reveal(configureChoice, in: app))
        configureChoice.tap()
        let configure = app.buttons["configure-own-model"]
        XCTAssertTrue(reveal(configure, in: app))
        configure.tap()
        let test = app.buttons["own-test-connection"]
        XCTAssertTrue(reveal(test, in: app))
        test.tap()
        XCTAssertTrue(app.staticTexts["own-setup-error"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["own-setup-error"].isHittable)
        XCTAssertFalse(app.alerts["Test this provider?"].exists)
        let twoLineHeight = test.frame.height
        let save = app.buttons["own-save-configuration"]
        XCTAssertTrue(revealFully(save, in: app))
        XCTAssertFalse(save.isEnabled)
        XCTAssertEqual(save.label, "Save Configuration")
        XCTAssertLessThanOrEqual(save.frame.height, twoLineHeight + 1)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "own-model-setup-dark-accessibility"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testOwnModelSetupRevealsRepeatedValidationFailureAtLowerViewportEdge() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "settings"
        app.launchEnvironment["UI_TEST_DYNAMIC_TYPE_SIZE"] = "accessibility5"
        app.launchEnvironment["UI_TEST_COLOR_SCHEME"] = "dark"
        app.launch()
        defer { app.terminate() }
        let configureChoice = app.buttons["model-configure"]
        XCTAssertTrue(reveal(configureChoice, in: app))
        configureChoice.tap()
        let configure = app.buttons["configure-own-model"]
        XCTAssertTrue(reveal(configure, in: app))
        configure.tap()
        let test = app.buttons["own-test-connection"]
        XCTAssertTrue(reveal(test, in: app))
        let error = app.staticTexts["own-setup-error"]
        var firstMessage: String?

        func dragContent(by distance: CGFloat, viewportHeight: CGFloat) {
            let travel = ownModelPositioningTravel(distance: distance, viewportHeight: viewportHeight)
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: travel)),
                        withVelocity: .slow, thenHoldForDuration: 0.2)
        }

        for attempt in 0..<2 {
            // Keep the action hittable while its following error row is below the viewport.
            for _ in 0..<6 {
                let frames = try settledOwnModelFrames(in: app, identifier: "own-test-connection", type: .button)
                let distance = frames.root.minY + frames.root.height * 0.9 - frames.button.midY
                if abs(distance) <= 8 { break }
                dragContent(by: distance, viewportHeight: frames.root.height)
            }
            let before = try settledOwnModelFrames(in: app, identifier: "own-test-connection", type: .button)
            XCTAssertEqual(before.button.midY, before.root.minY + before.root.height * 0.9, accuracy: 8)
            XCTAssertGreaterThan(before.button.maxY, before.root.maxY - 40)
            // A gesture can overshoot. Re-observe both rows together before correcting it.
            if attempt > 0 {
                for _ in 0..<6 {
                    let snapshot = try app.snapshot()
                    let root = try XCTUnwrap(snapshotElement(in: snapshot, identifier: "own-model-configuration-screen"))
                    let action = try XCTUnwrap(snapshotElement(in: snapshot, identifier: "own-test-connection", type: .button))
                    let message = snapshotElement(in: snapshot, identifier: "own-setup-error", type: .staticText)
                    let distance = errorClearanceDistance(buttonCenter: action.frame.midY,
                        errorTop: message?.frame.minY, screenBottom: snapshot.frame.maxY)
                    if distance == 0 { break }
                    dragContent(by: distance, viewportHeight: root.frame.height)
                }
                let positioned = try settledOwnModelFrames(in: app, identifier: "own-test-connection", type: .button)
                XCTAssertGreaterThan(positioned.button.maxY, positioned.root.maxY - 40)
                XCTAssertLessThan(positioned.button.midY, app.frame.maxY)
            }
            XCTAssertTrue(test.isHittable)
            XCTAssertFalse(error.isHittable, "Attempt \(attempt) must begin with the error out of view.")
            test.tap()
            XCTAssertTrue(error.waitForExistence(timeout: 3))
            let after = try settledOwnModelFrames(in: app, identifier: "own-setup-error", type: .staticText)
            XCTAssertTrue(error.isHittable)
            XCTAssertGreaterThanOrEqual(after.button.minY, app.navigationBars.firstMatch.frame.maxY)
            XCTAssertLessThanOrEqual(after.button.maxY, after.root.maxY - 40)
            XCTAssertFalse(app.alerts["Test this provider?"].exists)
            if let firstMessage {
                XCTAssertEqual(error.label, firstMessage)
            } else {
                firstMessage = error.label
                XCTAssertFalse(error.label.isEmpty)
            }
        }
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "own-model-repeated-validation-visible-dark-accessibility"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let save = app.buttons["own-save-configuration"]
        XCTAssertTrue(revealFully(save, in: app))
        XCTAssertFalse(save.isEnabled)
    }

    private func errorClearanceDistance(buttonCenter: CGFloat, errorTop: CGFloat?, screenBottom: CGFloat) -> CGFloat {
        guard let errorTop else {
            // Form can omit an off-screen error row, but an overshot action still needs correction.
            return buttonCenter < screenBottom ? 0 : screenBottom - 8 - buttonCenter
        }
        if buttonCenter < screenBottom && errorTop >= screenBottom + 8 { return 0 }
        // Center the screen edge between the action and error, allowing correction in either direction.
        return screenBottom - (buttonCenter + errorTop) / 2
    }

    func testRepeatedValidationClearsPartiallyVisibleMessage() {
        let bottom: CGFloat = 874
        let buttonCenter = bottom * 0.9
        let errorTop: CGFloat = 850
        let distance = errorClearanceDistance(buttonCenter: buttonCenter, errorTop: errorTop, screenBottom: bottom)
        let displacement = ownModelPositioningTravel(distance: distance, viewportHeight: bottom) - 10
        XCTAssertGreaterThanOrEqual(errorTop + displacement, bottom)
        XCTAssertLessThan(buttonCenter + displacement, bottom)
        XCTAssertEqual(errorClearanceDistance(buttonCenter: buttonCenter, errorTop: bottom + 12, screenBottom: bottom), 0)
    }

    func testRepeatedValidationCorrectsOffscreenActionAfterOvershoot() {
        let bottom: CGFloat = 874
        let buttonCenter: CGFloat = 919.6666666666667
        let errorTop: CGFloat = 1006
        let distance = errorClearanceDistance(buttonCenter: buttonCenter, errorTop: errorTop, screenBottom: bottom)
        XCTAssertLessThan(distance, 0, "Setup must correct an overshot action even when the error is already hidden.")
        let travel = ownModelPositioningTravel(distance: distance, viewportHeight: bottom)
        let displacement = max(0, abs(travel) - 10) * (travel < 0 ? -1 : 1)
        XCTAssertLessThan(buttonCenter + displacement, bottom)
        XCTAssertGreaterThanOrEqual(errorTop + displacement, bottom + 8)
    }

    func testRepeatedValidationCorrectsOffscreenActionWithoutErrorSnapshot() {
        let bottom: CGFloat = 874
        let buttonCenter: CGFloat = 919.6666666666667
        let distance = errorClearanceDistance(buttonCenter: buttonCenter, errorTop: nil, screenBottom: bottom)
        XCTAssertLessThan(distance, 0)
        let travel = ownModelPositioningTravel(distance: distance, viewportHeight: bottom)
        let displacement = max(0, abs(travel) - 10) * (travel < 0 ? -1 : 1)
        XCTAssertLessThan(buttonCenter + displacement, bottom)
        XCTAssertEqual(errorClearanceDistance(buttonCenter: bottom * 0.9, errorTop: nil, screenBottom: bottom), 0)
    }

    func testOwnModelPositioningDragMakesProgressPastTouchSlop() {
        let viewportHeight: CGFloat = 874
        let startingDistances: [CGFloat] = [9.933, -9.933, 550, -550]
        for distance in startingDistances {
            var remaining = distance
            for _ in 0..<6 where abs(remaining) > 8 {
                let travel = ownModelPositioningTravel(distance: remaining, viewportHeight: viewportHeight)
                XCTAssertLessThanOrEqual(abs(travel), viewportHeight * 0.2)
                // The hosted failure retained a 10-point gap between drag and scroll displacement.
                let displacement = max(0, abs(travel) - 10)
                remaining -= travel < 0 ? -displacement : displacement
            }
            XCTAssertLessThanOrEqual(abs(remaining), 8, "Positioning must settle from \(distance) points.")
        }
    }

    func testProductionRootBlocksImportForCorruptOwnModelSelection() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "startupStorageFailure"
        app.launchArguments += ["-health-data-importer.settings.v1.requireFaceID", "NO",
            "-health-data-importer.own-model.selection.v1", "malformed-selection"]
        app.launch()
        defer { app.terminate() }
        let upload = app.buttons["upload-health-document"]
        XCTAssertTrue(upload.waitForExistence(timeout: 10))
        XCTAssertEqual(upload.label, "Upload Health Document")
        XCTAssertTrue((upload.value as? String ?? "").isEmpty)
        let unavailable = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Model unavailable")).firstMatch
        XCTAssertFalse(unavailable.exists, "The home action must remain label-only, including invalid selections.")
        upload.tap()
        XCTAssertTrue(unavailable.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Configure and test your model in Settings before importing."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Browse"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["processing-screen"].exists)
        XCTAssertFalse(app.buttons["retry-analysis"].exists)
    }

    func testMobileVitalsSurviveRepeatedLaunches() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "startupStorageFailure"
        app.launchEnvironment["UI_TEST_MOBILE_VITALS"] = "1"
        app.launchArguments += ["-health-data-importer.settings.v1.requireFaceID", "NO"]
        // Profiling configuration is persisted for the next process launch.
        // The first launch may inherit configuration from an older installation.
        app.launch()
        XCTAssertTrue(app.buttons["upload-health-document"].waitForExistence(timeout: 10))
        app.terminate()
        for _ in 0..<2 {
            app.launch()
            let timings = app.staticTexts["mobile-vitals-measurements"]
            let measured = NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
                "time_to_initial_display", "time_to_full_display")
            expectation(for: measured, evaluatedWith: timings)
            waitForExpectations(timeout: 20)
            XCTAssertTrue(app.buttons["upload-health-document"].isHittable)
            app.terminate()
        }
    }

    func testProductionRootRemainsVisibleAfterStartup() throws {
        let app = XCUIApplication()
        app.launchArguments += [
            "-health-data-importer.settings.v1.requireFaceID", "NO"
        ]
        app.launch()

        let root = app.descendants(matching: .any)["upload-screen"]
        let uploadButton = app.buttons["upload-health-document"]
        XCTAssertTrue(root.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(uploadButton.isHittable, app.debugDescription)

        Thread.sleep(forTimeInterval: 3)

        XCTAssertTrue(root.exists, "The production root disappeared after startup work completed.")
        XCTAssertTrue(uploadButton.isHittable, "The production root became non-interactive after startup.")

        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "production-root-after-startup"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testStartupStorageFailureKeepsProductionRootUsable() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "startupStorageFailure"
        app.launchArguments += [
            "-health-data-importer.settings.v1.requireFaceID", "NO"
        ]
        app.launch()

        let root = app.descendants(matching: .any)["upload-screen"]
        XCTAssertTrue(root.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["upload-health-document"].isHittable)
        XCTAssertTrue(app.staticTexts["Archive notice"].exists)
        XCTAssertTrue(app.staticTexts["Stored documents are temporarily unavailable."].exists)
    }

    func testPartialDocumentPrimaryActionUsesReadablePercentage() throws {
        for (scenario, analyzeFirst) in [("partialBefore", true), ("partialBeforeLow", false), ("partialBeforeQuarter", false)] {
            let app = XCUIApplication()
            app.launchEnvironment["UI_TEST_SCENARIO"] = scenario
            app.launch()
            let analyze = app.buttons["analyze-document"]
            let choose = app.buttons["choose-readable-copy"]
            XCTAssertTrue(analyze.waitForExistence(timeout: 10))
            XCTAssertEqual(analyze.label, analyzeFirst ? "Analyze 2 Readable Pages" : "Analyze 1 Readable Page")
            XCTAssertTrue(choose.exists)
            XCTAssertTrue(reveal(analyzeFirst ? choose : analyze, in: app))
            let first = analyzeFirst ? analyze : choose
            let second = analyzeFirst ? choose : analyze
            XCTAssertLessThan(first.frame.minY, second.frame.minY)
            XCTAssertGreaterThanOrEqual(second.frame.minY, first.frame.maxY)
            XCTAssertFalse(app.alerts.firstMatch.exists)
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "partial-actions-\(scenario)"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            XCTAssertTrue(reveal(first, in: app))
            first.tap()
            XCTAssertTrue(app.alerts[analyzeFirst ? "Analysis requested" : "Another document requested"].waitForExistence(timeout: 3))
            app.terminate()
        }
    }

    func testCompletenessRecoveryAndPartialReviewStayVisible() throws {
        let cases: [(String, String)] = [
            ("partialBefore", "analyze-document"), ("partialReview", "accept-ready-metrics"),
            ("tooLong", "choose-replacement-document"), ("noReadableText", "choose-replacement-document")
        ]
        for profile in ["light", "dark", "accessibility5"] {
            for (scenario, action) in cases {
                let app = XCUIApplication()
                app.launchEnvironment["UI_TEST_SCENARIO"] = scenario
                app.launchEnvironment["UI_TEST_COLOR_SCHEME"] = profile
                if profile == "accessibility5" { app.launchEnvironment["UI_TEST_DYNAMIC_TYPE_SIZE"] = profile }
                app.launch()
                let button = app.buttons[action]
                XCTAssertTrue(button.waitForExistence(timeout: 10))
                if scenario == "partialBefore" || scenario == "partialReview" {
                    XCTAssertTrue(app.descendants(matching: .any)["document-completeness-warning"].exists)
                    XCTAssertTrue(button.label.contains(scenario == "partialBefore" ? "Readable Pages" : "Import"))
                } else {
                    XCTAssertFalse(app.buttons["analyze-document"].exists)
                    XCTAssertFalse(app.buttons["Try Again"].exists)
                }
                if profile == "accessibility5" && scenario == "partialReview" {
                    let ready = app.buttons["review-filter-ready"]
                    let rejected = app.buttons["review-filter-rejected"]
                    XCTAssertGreaterThan(rejected.frame.minY, ready.frame.maxY)
                }
                XCTAssertTrue(reveal(button, in: app))
                XCTAssertGreaterThan(button.frame.width, app.frame.width * 0.7)
                let screenshot = XCTAttachment(screenshot: app.screenshot())
                screenshot.name = "completeness-\(scenario)-\(profile)"
                screenshot.lifetime = .keepAlways
                add(screenshot)
                app.terminate()
            }
        }
    }

    func testPrincipalVisualStates() throws {
        try assertVisualState("upload", rootIdentifier: "upload-screen") { app in
            XCTAssertFalse(app.buttons["cancel-upload"].exists)
            XCTAssertTrue(app.buttons["home-settings"].exists)
            XCTAssertTrue(app.buttons["upload-health-document"].exists)
            XCTAssertTrue(app.buttons["view-uploaded-documents"].exists)
        }
        try assertVisualState("uploadEmpty", rootIdentifier: "upload-screen") { app in
            XCTAssertTrue(app.buttons["home-settings"].exists)
            XCTAssertTrue(app.buttons["upload-health-document"].isHittable)
            XCTAssertFalse(app.buttons["view-uploaded-documents"].exists)
            XCTAssertFalse(app.staticTexts["home-record-summary"].exists)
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
            XCTAssertTrue(app.buttons["remove-imported-health-data"].exists)
        }
    }

    func testMeasurementDatesAppearInSummaryAtLargeTextSize() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "summary"
        app.launchEnvironment["UI_TEST_DYNAMIC_TYPE_SIZE"] = "accessibility5"
        app.launchEnvironment["UI_TEST_COLOR_SCHEME"] = "dark"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_GB"]
        app.launch()
        defer { app.terminate() }
        let metric = app.descendants(matching: .any)["summary-measurement-0"]
        XCTAssertTrue(reveal(metric, in: app))
        XCTAssertTrue(metric.label.contains("16 Jun 2025"))
        XCTAssertFalse(metric.label.contains("Measured:"))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "summary-measurement-date-large-text"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testSummaryDestructiveActionsStateTheirScope() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "summary"
        app.launch()

        XCTAssertTrue(app.descendants(matching: .any)["summary-screen"].waitForExistence(timeout: 10))
        let removeOriginal = app.buttons["remove-original"]
        let removeImportedHealthData = app.buttons["remove-imported-health-data"]
        XCTAssertEqual(removeOriginal.label, "Delete Original Document")
        XCTAssertEqual(removeImportedHealthData.label, "Delete Document and Values")
        XCTAssertEqual(app.buttons["remove-analyzed-values"].label, "Delete Analyzed Values")
        XCTAssertTrue(app.buttons["View original document"].exists)

        XCTAssertTrue(reveal(removeOriginal, in: app))
        removeOriginal.tap()
        XCTAssertTrue(app.alerts.buttons["Delete Original Document"].waitForExistence(timeout: 3))
        XCTAssertTrue(
            app.staticTexts[
                "This removes the archived original file. Imported health data is kept, and the validated summary remains available."
            ].exists
        )
        app.buttons["Cancel"].tap()
        let analysisAction = app.buttons["remove-analyzed-values"]
        XCTAssertTrue(reveal(analysisAction, in: app))
        analysisAction.tap()
        XCTAssertTrue(app.alerts.buttons["Delete Analyzed Values"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Analyzed values and Apple Health samples will be deleted. The original document will remain available."].exists)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["remove-original"].isEnabled)
        app.terminate()

        let healthDataApp = XCUIApplication()
        healthDataApp.launchEnvironment["UI_TEST_SCENARIO"] = "summary"
        healthDataApp.launch()
        XCTAssertTrue(
            healthDataApp.descendants(matching: .any)["summary-screen"].waitForExistence(timeout: 10)
        )
        let healthDataAction = healthDataApp.buttons["remove-imported-health-data"]
        XCTAssertTrue(reveal(healthDataAction, in: healthDataApp))
        healthDataAction.tap()
        XCTAssertTrue(healthDataApp.alerts.buttons["Delete Document and Values"].waitForExistence(timeout: 3))
        let removalMessage = "This permanently removes the archived original file, extracted data, and health samples this import added to Apple Health. The document stays available if any part cannot be removed."
        XCTAssertTrue(
            healthDataApp.staticTexts
                .matching(NSPredicate(format: "label == %@", removalMessage))
                .element
                .exists
        )
    }

    func testSummaryOrdersHealthCheckImportDetailsValuesAndManagement() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "summary"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_GB"]
        app.launch()
        defer { app.terminate() }
        let health = app.staticTexts["summary-health-check"]
        let details = app.staticTexts["summary-import-details"]
        XCTAssertTrue(health.waitForExistence(timeout: 10))
        XCTAssertLessThan(health.frame.minY, details.frame.minY)
        XCTAssertEqual(app.staticTexts["summary-import-model"].label, "Analysis details not recorded")
        XCTAssertFalse(app.staticTexts["summary-document-date"].label.contains("2025-06-16"))
        XCTAssertTrue(app.buttons["View original document"].exists)
        let reanalyse = app.buttons["reanalyse-document"]
        XCTAssertTrue(reveal(reanalyse, in: app))
        XCTAssertTrue(reanalyse.isEnabled)
        let values = app.staticTexts["summary-health-values"]
        XCTAssertTrue(reveal(values, in: app))
        XCTAssertLessThan(reanalyse.frame.minY, values.frame.minY)
        let management = app.staticTexts["summary-manage-data"]
        XCTAssertTrue(reveal(management, in: app))
        let original = app.buttons["remove-original"]
        XCTAssertTrue(reveal(original, in: app))
        XCTAssertLessThan(management.frame.minY, original.frame.minY)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "summary-compact-management"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testSummaryPartialProvenanceAndUnavailableOriginal() throws {
        for scenario in ["summaryPartial", "summaryWithoutOriginal"] {
            let app = XCUIApplication()
            app.launchEnvironment["UI_TEST_SCENARIO"] = scenario
            app.launch()
            XCTAssertTrue(app.staticTexts["summary-import-details"].waitForExistence(timeout: 10))
            let reanalyse = app.buttons["reanalyse-document"]
            XCTAssertTrue(reanalyse.exists)
            if scenario == "summaryPartial" {
                XCTAssertEqual(app.staticTexts["summary-import-model"].label, "vendor/test-model-v1")
                XCTAssertTrue(app.staticTexts["Partial document"].exists)
                XCTAssertTrue(reanalyse.isEnabled)
                XCTAssertTrue(app.buttons["View original document"].exists)
            } else {
                XCTAssertFalse(app.staticTexts["Partial document"].exists)
                XCTAssertFalse(reanalyse.isEnabled)
                XCTAssertFalse(app.buttons["View original document"].exists)
                XCTAssertFalse(app.buttons["remove-original"].isEnabled)
                XCTAssertTrue(app.buttons["remove-analyzed-values"].isEnabled)
            }
            app.terminate()
        }
    }

    func testDocumentsHasNoSettingsActionAndKeepsSorting() throws {
        for scenario in ["documents", "documentsEmpty", "documentsSingle"] {
            let app = XCUIApplication()
            app.launchEnvironment["UI_TEST_SCENARIO"] = scenario
            app.launch()
            XCTAssertTrue(app.descendants(matching: .any)["documents-screen"].waitForExistence(timeout: 10))
            XCTAssertFalse(app.buttons["open-settings"].exists)
            XCTAssertFalse(app.buttons["Settings"].exists)
            XCTAssertTrue(app.buttons["documents-sort-order"].exists)
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "\(scenario)-without-settings"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            app.terminate()
        }
    }

    func testSummaryDestructiveActionsAdaptToDarkModeAndAccessibilityText() throws {
        let profiles: [(name: String, arguments: [String], environment: [String: String])] = [
            (
                "dark",
                ["-AppleInterfaceStyle", "Dark"],
                ["UI_TEST_COLOR_SCHEME": "dark"]
            ),
            (
                "accessibility-text",
                [
                    "-UIPreferredContentSizeCategoryName",
                    "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge"
                ],
                ["UI_TEST_DYNAMIC_TYPE_SIZE": "accessibility5"]
            )
        ]

        for profile in profiles {
            let app = XCUIApplication()
            app.launchEnvironment["UI_TEST_SCENARIO"] = "summary"
            app.launchEnvironment.merge(profile.environment) { _, new in new }
            app.launchArguments += profile.arguments
            app.launch()

            let root = app.descendants(matching: .any)["summary-screen"]
            XCTAssertTrue(root.waitForExistence(timeout: 10))
            let overviewScreenshot = XCTAttachment(screenshot: app.screenshot())
            overviewScreenshot.name = "summary-\(profile.name)-overview"
            overviewScreenshot.lifetime = .keepAlways
            add(overviewScreenshot)

            let removeOriginal = app.buttons["remove-original"]
            XCTAssertTrue(removeOriginal.exists)
            XCTAssertEqual(removeOriginal.label, "Delete Original Document")
            let removeAnalysis = app.buttons["remove-analyzed-values"]
            XCTAssertTrue(reveal(removeAnalysis, in: app))
            XCTAssertEqual(removeAnalysis.label, "Delete Analyzed Values")
            let removeImportedHealthData = app.buttons["remove-imported-health-data"]
            XCTAssertTrue(reveal(removeImportedHealthData, in: app))
            XCTAssertEqual(removeImportedHealthData.label, "Delete Document and Values")
            XCTAssertGreaterThanOrEqual(removeImportedHealthData.frame.height, 44)
            // Management rows now sit inside the approved 16-point inset group.
            XCTAssertEqual(removeImportedHealthData.frame.width, root.frame.width - 64, accuracy: 4)

            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "summary-\(profile.name)-destructive-action"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            app.terminate()
        }
    }

    func testDiagnosticTerminologyMatchesAcrossWorkflowScreens() throws {
        let scenarios: [(name: String, prefix: String, unavailable: Set<String>)] = [
            ("beforeAnalysisDebug", "before-analysis-data", ["modelResponse", "untokenized"]),
            ("processingDebug", "processing-live-data", ["modelResponse", "untokenized"]),
            ("reviewDebug", "processing-data", [])
        ]
        let orderedRepresentations = ["originalOCR", "modelInput", "modelResponse", "untokenized"]

        for scenario in scenarios {
            let app = XCUIApplication()
            app.launchEnvironment["UI_TEST_SCENARIO"] = scenario.name
            app.launch()

            XCTAssertTrue(app.staticTexts["PROCESSING DATA · DEBUG ENABLED"].waitForExistence(timeout: 10))
            let rows = orderedRepresentations.map { app.buttons["\(scenario.prefix)-\($0)"] }
            for (representation, row) in zip(orderedRepresentations, rows) {
                XCTAssertTrue(row.exists, "Missing \(representation) in \(scenario.name)")
                XCTAssertEqual(row.isEnabled, !scenario.unavailable.contains(representation))
                XCTAssertGreaterThanOrEqual(row.frame.height, 44)
            }
            XCTAssertEqual(rows.map(\.frame.minY), rows.map(\.frame.minY).sorted())
            app.terminate()
        }
    }

    func testDocumentProcessingStagesUseApprovedTitlesContextsAndStatuses() throws {
        let stages = [
            (scenario: "beforeAnalysis", root: "before-analysis-screen", title: "Before Analysis", context: "before-analysis-document-context", status: "Ready"),
            (scenario: "processing", root: "processing-screen", title: "Analyzing", context: "processing-model-metadata", status: "Analyzing"),
            (scenario: "review", root: "import-review-screen", title: "Import Review", context: "review-document-context", status: "Health")
        ]

        for stage in stages {
            let app = XCUIApplication()
            app.launchEnvironment["UI_TEST_SCENARIO"] = stage.scenario
            app.launch()

            XCTAssertTrue(app.descendants(matching: .any)[stage.root].waitForExistence(timeout: 10))
            XCTAssertTrue(app.navigationBars[stage.title].exists, app.debugDescription)
            let context = app.descendants(matching: .any)[stage.context]
            XCTAssertTrue(context.exists)
            XCTAssertTrue(context.label.contains(stage.status), context.debugDescription)
            app.terminate()
        }
    }

    func testHomeSettingsActionOpensSettings() throws {
        let app = XCUIApplication()
        app.launchArguments += [
            "-health-data-importer.settings.v1.requireFaceID", "NO"
        ]
        app.launch()

        XCTAssertTrue(app.descendants(matching: .any)["upload-screen"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["home-settings"].isHittable)
        app.buttons["home-settings"].tap()
        XCTAssertTrue(
            app.descendants(matching: .any)["settings-screen"].waitForExistence(timeout: 5),
            app.debugDescription
        )
    }

    func testBeforeAnalysisProviderDisclosureAndDebugControls() throws {
        try assertVisualState("beforeAnalysisHosted", rootIdentifier: "before-analysis-screen") { app in
            XCTAssertTrue(app.staticTexts["Gemini 2.5 Flash-Lite"].exists)
            XCTAssertTrue(app.staticTexts["Remote · OpenRouter · Tokenized"].exists)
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

    func testBeforeAnalysisOmitsPauseSettingsReminder() throws {
        for scenario in ["beforeAnalysis", "beforeAnalysisHosted", "beforeAnalysisDebug"] {
            try assertVisualState(scenario, rootIdentifier: "before-analysis-screen") { app in
                let reminder = app.staticTexts.matching(NSPredicate(
                    format: "label CONTAINS %@", "This pause can be turned off in Settings."
                ))
                XCTAssertFalse(reminder.firstMatch.exists)
                XCTAssertFalse(app.staticTexts.matching(NSPredicate(
                    format: "label CONTAINS %@", "If disabled, complete documents proceed after preparation."
                )).firstMatch.exists)
                XCTAssertTrue(app.buttons["analyze-document"].exists)
                XCTAssertTrue(app.buttons["cancel-before-analysis"].exists)
            }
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

    func testActionFrameObservationUsesSettledRootAfterDelayedLayout() throws {
        let initial = actionFrames(rootWidth: 102, buttonWidth: 70)
        let settled = actionFrames(rootWidth: 402, buttonWidth: 370)
        let result = try observeFrameSequence([initial, settled])

        XCTAssertEqual(result.frames, settled)
        XCTAssertEqual(result.frames?.root.insetBy(dx: 16, dy: 0).width, 370)
        XCTAssertGreaterThanOrEqual(result.elapsed, 0.4)
    }

    func testActionFrameObservationRestartsSettlingWhenOnlyButtonMoves() throws {
        let initial = actionFrames(rootWidth: 402, buttonWidth: 70)
        let settled = actionFrames(rootWidth: 402, buttonWidth: 370)
        let result = try observeFrameSequence([initial, initial, settled])

        XCTAssertEqual(result.frames, settled)
        XCTAssertGreaterThanOrEqual(result.elapsed, 0.5)
    }

    func testActionFrameObservationDiscardsMissingAndInvalidFrames() throws {
        let settled = actionFrames(rootWidth: 402, buttonWidth: 370)
        for invalid in [
            nil,
            actionFrames(rootWidth: 0, buttonWidth: 370),
            actionFrames(rootWidth: 402, buttonWidth: .infinity)
        ] as [ActionFrames?] {
            let result = try observeFrameSequence([settled, settled, invalid, settled])
            XCTAssertEqual(result.frames, settled)
            XCTAssertGreaterThanOrEqual(result.elapsed, 0.6)
        }
    }

    func testActionFrameObservationReturnsStableIncorrectGeometryForAssertion() throws {
        let incorrect = actionFrames(rootWidth: 402, buttonWidth: 70)
        let result = try observeFrameSequence([incorrect])

        // Settling must not wait for a layout defect to turn into a passing layout.
        XCTAssertEqual(result.frames, incorrect)
        XCTAssertGreaterThan(
            abs(try XCTUnwrap(result.frames).button.width - 370),
            2
        )
    }

    func testActionFrameObservationTimesOutWithoutAcceptingMovingOrMissingFrames() throws {
        let moving = (0..<20).map { actionFrames(rootWidth: CGFloat(400 + $0), buttonWidth: 370) }
        for samples in [moving.map(Optional.some), [nil]] {
            let result = try observeFrameSequence(samples, timeout: 1)
            XCTAssertNil(result.frames)
            XCTAssertGreaterThanOrEqual(result.elapsed, 1)
            XCTAssertLessThan(result.elapsed, 1.2)
        }
    }

    func testActionFrameObservationPropagatesSnapshotFailures() {
        enum SnapshotFailure: Error { case unavailable }
        XCTAssertThrowsError(try waitForSettledActionFrames(observe: {
            throw SnapshotFailure.unavailable
        })) { error in
            XCTAssertTrue(error is SnapshotFailure)
        }
    }

    func testAuditedContentActionsFillTheirResponsiveColumns() throws {
        try assertFullWidthActions(
            scenario: "upload",
            rootIdentifier: "upload-screen",
            buttonIdentifiers: ["upload-health-document", "view-uploaded-documents"],
            horizontalInset: 36,
            contentOffsetX: 12
        )
        try assertFullWidthActions(
            scenario: "beforeAnalysis",
            rootIdentifier: "before-analysis-screen",
            buttonIdentifiers: ["analyze-document", "cancel-before-analysis"],
            horizontalInset: 16
        )
        try assertFullWidthActions(
            scenario: "processing",
            rootIdentifier: "processing-screen",
            buttonIdentifiers: ["cancel-analysis"],
            horizontalInset: 16
        )
        try assertFullWidthActions(
            scenario: "processingComplete",
            rootIdentifier: "processing-screen",
            buttonIdentifiers: ["continue-to-import-review"],
            horizontalInset: 16
        )
        try assertFullWidthActions(
            scenario: "review",
            rootIdentifier: "import-review-screen",
            buttonIdentifiers: ["accept-ready-metrics", "reject-import"],
            horizontalInset: 16
        )
    }

    func testUploadButtonOmitsModelDetailsAndRemainsPrimaryAction() throws {
        for (scenario, modelDetails) in [
            ("upload", "Apple Foundation Models · On-device extraction"),
            ("uploadHosted", "Gemini 2.5 Flash-Lite · Remote extraction through OpenRouter")
        ] {
            let app = XCUIApplication()
            app.launchEnvironment["UI_TEST_SCENARIO"] = scenario
            app.launch()
            XCTAssertTrue(app.descendants(matching: .any)["upload-screen"].waitForExistence(timeout: 10))
            let upload = app.buttons["upload-health-document"]
            XCTAssertTrue(reveal(upload, in: app))
            XCTAssertEqual(upload.label, "Upload Health Document")
            XCTAssertTrue((upload.value as? String ?? "").isEmpty)
            XCTAssertFalse(app.staticTexts[modelDetails].exists)
            XCTAssertEqual(upload.frame.height, 58, accuracy: 1)
            let documents = app.buttons["view-uploaded-documents"]
            XCTAssertEqual(documents.label, "View Uploaded Documents")
            XCTAssertEqual(documents.frame.height, 46, accuracy: 1)
            XCTAssertGreaterThan(upload.frame.height, documents.frame.height)
            XCTAssertFalse(app.staticTexts["On-device extraction"].exists)
            XCTAssertFalse(app.staticTexts["Remote extraction through OpenRouter"].exists)
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "\(scenario)-label-only-upload-action"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            upload.tap()
            XCTAssertTrue(app.alerts["Document selection requested"].waitForExistence(timeout: 3))
            app.terminate()
        }
    }

    func testHomeTimelineShowsStoredReportSummaryAndPreservesHeadlineOnReturn() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "homeTimeline"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_GB"]
        app.launch()
        defer { app.terminate() }

        let record = app.staticTexts["home-record-summary"]
        XCTAssertTrue(record.waitForExistence(timeout: 10))
        XCTAssertTrue(record.label.hasPrefix("2 reports"), record.label)
        XCTAssertTrue(record.label.contains("Last imported 16 Jun 2025"), record.label)
        let headline = app.staticTexts["home-headline"]
        let initialHeadline = headline.label
        XCTAssertFalse(initialHeadline.isEmpty)
        let documents = app.buttons["view-uploaded-documents"]
        XCTAssertTrue(reveal(documents, in: app))
        documents.tap()
        XCTAssertTrue(app.descendants(matching: .any)["documents-screen"].waitForExistence(timeout: 10))
        app.navigationBars.firstMatch.buttons.firstMatch.tap()
        XCTAssertTrue(headline.waitForExistence(timeout: 10))
        XCTAssertEqual(headline.label, initialHeadline)

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5) || app.state == .runningBackgroundSuspended)
        app.activate()
        XCTAssertTrue(headline.waitForExistence(timeout: 10))
        XCTAssertEqual(headline.label, initialHeadline)
    }

    func testAllHomeHeadlinesFitNarrowColumnsAndKeepUploadReachable() throws {
        let phrases = [
            "LESS PAPER. MORE YOU.",
            "YOUR HEALTH. MADE CLEARER.",
            "YOUR REPORTS. ONE CLEAR PICTURE.",
            "FROM DOCUMENTS. TO UNDERSTANDING.",
            "MORE CLARITY. LESS SEARCHING.",
            "YOUR HEALTH STORY. COMING TOGETHER.",
            "REPORTS INTO RECORDS.",
            "BRING YOUR HEALTH INTO FOCUS."
        ]
        for (index, phrase) in phrases.enumerated() {
            let app = XCUIApplication()
            app.launchEnvironment["UI_TEST_SCENARIO"] = "uploadEmpty"
            app.launchEnvironment["UI_TEST_NARROW_LAYOUT"] = "1"
            app.launchEnvironment["UI_TEST_HOME_HEADLINE_INDEX"] = String(index)
            if index == 3 || index == 5 {
                app.launchEnvironment["UI_TEST_DYNAMIC_TYPE_SIZE"] = "accessibility5"
                app.launchEnvironment["UI_TEST_COLOR_SCHEME"] = "dark"
            }
            app.launch()
            let headline = app.staticTexts["home-headline"]
            let upload = app.buttons["upload-health-document"]
            XCTAssertTrue(headline.waitForExistence(timeout: 10))
            XCTAssertEqual(headline.label, phrase)
            XCTAssertLessThanOrEqual(headline.frame.width, 272, phrase)
            XCTAssertGreaterThan(headline.frame.height, 44, phrase)
            XCTAssertFalse(app.buttons["view-uploaded-documents"].exists)
            if index == 3 || index == 5 {
                XCTAssertLessThan(headline.frame.height, 420, "The long headline should wrap without splitting words.")
                let screenshot = XCTAttachment(screenshot: app.screenshot())
                screenshot.name = "home-long-headline-\(index)"
                screenshot.lifetime = .keepAlways
                add(screenshot)
            }
            XCTAssertTrue(reveal(upload, in: app), phrase)
            XCTAssertGreaterThanOrEqual(upload.frame.height, 44)
            app.terminate()
        }
    }

    func testHomeTimelineKeepsActionsReachableInLandscape() {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "upload"
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        XCTAssertTrue(app.staticTexts["home-headline"].waitForExistence(timeout: 10))
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        XCTAssertTrue(app.buttons["home-settings"].isHittable)
        for id in ["upload-health-document", "view-uploaded-documents"] {
            let button = app.buttons[id]
            XCTAssertTrue(reveal(button, in: app))
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
        }
    }

    func testFailedAnalysisActionsAndDebugDisclosure() throws {
        for showDebug in [false, true] {
            let app = XCUIApplication()
            app.launchEnvironment["UI_TEST_SCENARIO"] = showDebug ? "processingFailedDebug" : "processingFailed"
            app.launch()
            let retry = app.buttons["retry-analysis"]
            XCTAssertTrue(retry.waitForExistence(timeout: 10))
            XCTAssertEqual(retry.label, "Try Again")
            XCTAssertTrue(app.staticTexts["No data was imported into Apple Health."].exists)
            XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "private-provider-detail")).firstMatch.exists)
            let metadata = app.descendants(matching: .any)["processing-model-metadata"]
            XCTAssertTrue(metadata.label.contains("Long health document filename"))
            XCTAssertTrue((metadata.value as? String)?.contains("Gemini") == true)
            let disclosure = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Technical details")).firstMatch
            if showDebug {
                XCTAssertTrue(reveal(disclosure, in: app))
                XCTAssertGreaterThanOrEqual(disclosure.frame.height, 44)
                disclosure.tap()
                let details = app.staticTexts["analysis-error-details"]
                XCTAssertTrue(reveal(details, in: app), app.debugDescription)
                XCTAssertEqual(details.label, "Hosted service authentication failed.")
                for sheet in ["originalOCR", "modelInput", "modelResponse", "untokenized"] {
                    let dataButton = app.buttons["processing-live-data-\(sheet)"]
                    for _ in 0..<4 where !dataButton.exists { app.swipeUp() }
                    XCTAssertTrue(dataButton.exists)
                    XCTAssertFalse(dataButton.isEnabled)
                }
                let disclosureLabel = app.staticTexts["Technical details"]
                XCTAssertTrue(reveal(disclosureLabel, in: app))
                disclosureLabel.tap()
            } else {
                XCTAssertFalse(disclosure.exists)
            }
            XCTAssertTrue(reveal(retry, in: app))
            retry.tap()
            XCTAssertTrue(app.buttons["cancel-analysis"].waitForExistence(timeout: 3))
            XCTAssertFalse(retry.exists)
            XCTAssertTrue(retry.waitForExistence(timeout: 10))
            let cancel = app.buttons["cancel-failed-analysis"]
            XCTAssertTrue(reveal(cancel, in: app))
            XCTAssertEqual(cancel.label, "Cancel")
            cancel.tap()
            XCTAssertTrue(app.staticTexts["failure-cancelled"].waitForExistence(timeout: 3))
            app.terminate()
        }
    }

    func testFailedAnalysisFullWidthAcrossAppearanceAndTextSizes() throws {
        for profile in [
            (name: "light", environment: ["UI_TEST_COLOR_SCHEME": "light"]),
            (name: "dark", environment: ["UI_TEST_COLOR_SCHEME": "dark"]),
            (name: "narrow", environment: ["UI_TEST_COLOR_SCHEME": "light", "UI_TEST_NARROW_LAYOUT": "1"]),
            (name: "accessibility", environment: ["UI_TEST_COLOR_SCHEME": "dark", "UI_TEST_DYNAMIC_TYPE_SIZE": "accessibility5"])
        ] {
            try assertFullWidthActions(
                scenario: "processingFailed",
                rootIdentifier: "processing-screen",
                buttonIdentifiers: ["retry-analysis", "cancel-failed-analysis"],
                horizontalInset: 16,
                launchEnvironment: profile.environment,
                screenshotName: "analysis-failed-\(profile.name)"
            )
        }
    }

    func testFullWidthActionsSurviveDarkModeAndAccessibilityText() throws {
        for profile in [
            (
                name: "dark",
                arguments: ["-AppleInterfaceStyle", "Dark"],
                environment: ["UI_TEST_COLOR_SCHEME": "dark"]
            ),
            (
                name: "accessibility-text",
                arguments: [
                    "-UIPreferredContentSizeCategoryName",
                    "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge"
                ],
                environment: ["UI_TEST_DYNAMIC_TYPE_SIZE": "accessibility5"]
            )
        ] {
            try assertFullWidthActions(
                scenario: "beforeAnalysis",
                rootIdentifier: "before-analysis-screen",
                buttonIdentifiers: ["analyze-document", "cancel-before-analysis"],
                horizontalInset: 16,
                launchArguments: profile.arguments,
                launchEnvironment: profile.environment,
                screenshotName: "full-width-actions-\(profile.name)"
            )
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
            XCTAssertTrue(app.descendants(matching: .any)["model-appleVision"].exists)
            XCTAssertTrue(app.descendants(matching: .any)["model-appleFoundation"].exists)
            XCTAssertTrue(app.descendants(matching: .any)["model-hosted"].exists)
            XCTAssertFalse(app.switches["enable-intermediate-screen"].exists)
            XCTAssertFalse(app.switches["require-import-review"].exists)
            XCTAssertTrue(reveal(app.switches["require-face-id"], in: app))
            XCTAssertTrue(reveal(app.switches["enable-developer-tools"], in: app))
            XCTAssertTrue(reveal(app.switches["show-processing-debug-buttons"], in: app))
            XCTAssertTrue(reveal(app.buttons["export-apple-health-data"], in: app))
        }
    }

    func testDeveloperToolsMasterSwitchHidesEveryAdvancedAction() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "settings"
        app.launch()
        defer { app.terminate() }

        let masterSwitch = app.switches["enable-developer-tools"]
        XCTAssertTrue(reveal(masterSwitch, in: app))
        XCTAssertEqual(masterSwitch.value as? String, "1")
        XCTAssertTrue(reveal(app.switches["show-processing-debug-buttons"], in: app))
        XCTAssertTrue(reveal(app.buttons["install-sample-files"], in: app))
        XCTAssertTrue(reveal(app.buttons["export-apple-health-data"], in: app))

        masterSwitch.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(masterSwitch.value as? String, "0")
        XCTAssertFalse(app.switches["show-processing-debug-buttons"].exists)
        XCTAssertFalse(app.buttons["install-sample-files"].exists)
        XCTAssertFalse(app.buttons["export-apple-health-data"].exists)
    }

    func testTokenizationRequiresConfirmationAndSurvivesProviderSwitching() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "settings"
        app.launch()
        defer { app.terminate() }
        let toggle = app.switches["tokenize-model-data"]
        XCTAssertTrue(reveal(toggle, in: app))
        XCTAssertEqual(toggle.value as? String, "1")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        let off = app.buttons["Turn Off Tokenization"]
        XCTAssertTrue(off.waitForExistence(timeout: 3))
        app.buttons["Cancel"].tap()
        XCTAssertEqual(toggle.value as? String, "1")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertTrue(off.waitForExistence(timeout: 3))
        off.tap()
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssertTrue(app.staticTexts["tokenization-off-warning"].exists)
        let hosted = app.buttons["model-hosted"]
        XCTAssertTrue(reveal(hosted, in: app))
        hosted.tap()
        let confirmation = app.alerts["Use Hosted Model?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 3))
        XCTAssertTrue(confirmation.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "without tokenization")).firstMatch.exists)
        confirmation.buttons["Use Hosted Model"].tap()
        XCTAssertTrue(reveal(toggle, in: app))
        XCTAssertEqual(toggle.value as? String, "0")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "model-data-privacy-off"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(toggle.value as? String, "1")
        XCTAssertFalse(app.staticTexts["tokenization-off-warning"].exists)
    }

    func testHostedModelPickerShowsVersionedChoices() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "settings"
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["settings-screen"].waitForExistence(timeout: 10))
        app.buttons["model-hosted"].tap()
        let confirmation = app.alerts["Use Hosted Model?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 3))
        confirmation.buttons["Use Hosted Model"].tap()
        let picker = app.buttons["hosted-model-picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 3))
        picker.tap()
        for name in [
            "Gemini 2.5 Flash-Lite", "Gemini 3.8 Flash",
            "Claude Sonnet 5", "Claude Sonnet 5.5",
            "GPT-5.4", "GPT-6 Luna", "GPT-6.1 Sol", "o3 Mini",
            "ScaleDown Extract", "Cloudflare Clairic"
        ] {
            XCTAssertTrue(app.buttons[name].waitForExistence(timeout: 3), app.debugDescription)
        }
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "versioned-hosted-model-picker"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["GPT-5.4"].tap()
        XCTAssertTrue(picker.label.contains("GPT-5.4") || (picker.value as? String) == "GPT-5.4")
    }

    func testSettingsGroupsHostedControlsAndHidesThemForApple() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "settings"
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.descendants(matching: .any)["settings-screen"].waitForExistence(timeout: 10))
        let picker = app.buttons["hosted-model-picker"]
        let disclosure = app.descendants(matching: .any)["hosted-model-disclosure"]
        XCTAssertFalse(picker.exists)
        XCTAssertFalse(disclosure.exists)

        let hosted = app.buttons["model-hosted"]
        hosted.tap()
        let confirmation = app.alerts["Use Hosted Model?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 3))
        confirmation.buttons["Cancel"].tap()
        XCTAssertFalse(picker.exists)
        XCTAssertFalse(disclosure.exists)

        hosted.tap()
        XCTAssertTrue(confirmation.waitForExistence(timeout: 3))
        confirmation.buttons["Use Hosted Model"].tap()
        XCTAssertTrue(picker.waitForExistence(timeout: 3))
        XCTAssertTrue(disclosure.exists)
        XCTAssertGreaterThanOrEqual(picker.frame.minY, hosted.frame.maxY)
        XCTAssertLessThan(picker.frame.minY - app.buttons["model-configure"].frame.maxY, 24,
                          "The picker belongs directly beneath the three model choices in the same group.")
        XCTAssertGreaterThanOrEqual(disclosure.frame.minY, picker.frame.maxY)
        XCTAssertLessThan(disclosure.frame.minY - picker.frame.maxY, 24,
                          "The warning belongs directly beneath the picker in the same group.")
        picker.tap()
        app.buttons["GPT-5.4"].tap()
        XCTAssertTrue(disclosure.label.contains("GPT-5.4"))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "settings-integrated-hosted-model"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["model-appleFoundation"].tap()
        XCTAssertFalse(picker.exists)
        XCTAssertFalse(disclosure.exists)
        hosted.tap()
        XCTAssertTrue(confirmation.waitForExistence(timeout: 3))
        confirmation.buttons["Use Hosted Model"].tap()
        XCTAssertTrue(picker.waitForExistence(timeout: 3))
        XCTAssertTrue(picker.label.contains("GPT-5.4") || (picker.value as? String) == "GPT-5.4")
        XCTAssertTrue(disclosure.label.contains("GPT-5.4"))
    }

    func testFaceIDSettingMatchesApprovedEnabledAndUnavailableStates() throws {
        try assertVisualState("settingsFaceIDEnabled", rootIdentifier: "settings-screen") { app in
            let toggle = app.switches["require-face-id"]
            XCTAssertTrue(reveal(app.staticTexts["face-id-availability"], in: app))
            XCTAssertTrue(reveal(toggle, in: app))
            XCTAssertTrue(toggle.exists)
            XCTAssertEqual(toggle.value as? String, "1")
            XCTAssertTrue(
                app.staticTexts[
                    "When on, Health Importer locks whenever you leave the app and uses Face ID to unlock."
                ].exists
            )
        }

        try assertVisualState("settingsFaceIDUnavailable", rootIdentifier: "settings-screen") { app in
            let toggle = app.switches["require-face-id"]
            // A disabled switch is not a scroll target; reveal its explanatory footer.
            XCTAssertTrue(reveal(app.staticTexts["face-id-availability"], in: app))
            XCTAssertTrue(toggle.exists)
            XCTAssertFalse(toggle.isEnabled)
            XCTAssertTrue(app.staticTexts["Face ID isn't available on this device."].exists)
        }
    }

    func testFaceIDEnablementRequiresSuccessfulAuthentication() throws {
        let enabledApp = XCUIApplication()
        enabledApp.launchEnvironment["UI_TEST_SCENARIO"] = "settings"
        enabledApp.launch()
        XCTAssertTrue(
            enabledApp.descendants(matching: .any)["settings-screen"].waitForExistence(timeout: 10)
        )
        let enabledToggle = enabledApp.switches["require-face-id"]
        XCTAssertTrue(reveal(enabledApp.staticTexts["face-id-availability"], in: enabledApp))
        XCTAssertTrue(reveal(enabledToggle, in: enabledApp))
        tapSwitchControl(enabledToggle)
        XCTAssertTrue(
            waitForSwitch(enabledToggle, value: "1"),
            enabledApp.debugDescription
        )
        enabledApp.terminate()

        let failedApp = XCUIApplication()
        failedApp.launchEnvironment["UI_TEST_SCENARIO"] = "settingsFaceIDFailure"
        failedApp.launch()
        XCTAssertTrue(
            failedApp.descendants(matching: .any)["settings-screen"].waitForExistence(timeout: 10)
        )
        let failedToggle = failedApp.switches["require-face-id"]
        XCTAssertTrue(reveal(failedApp.staticTexts["face-id-availability"], in: failedApp))
        XCTAssertTrue(reveal(failedToggle, in: failedApp))
        tapSwitchControl(failedToggle)
        XCTAssertTrue(
            failedApp.descendants(matching: .any)["face-id-setting-failure"]
                .waitForExistence(timeout: 3)
        )
        XCTAssertEqual(failedToggle.value as? String, "0")
    }

    func testFaceIDLockScreenDoesNotExposeImportControls() throws {
        try assertVisualState("faceIDLocked", rootIdentifier: "face-id-lock-screen") { app in
            XCTAssertTrue(app.buttons["unlock-with-face-id"].exists)
            XCTAssertFalse(app.buttons["upload-health-document"].exists)
            XCTAssertFalse(app.buttons["view-uploaded-documents"].exists)
        }
    }

    func testHostedSelectionRequiresPrivacyConfirmation() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "settings"
        app.launch()

        XCTAssertTrue(app.descendants(matching: .any)["settings-screen"].waitForExistence(timeout: 10))
        app.buttons["model-hosted"].tap()

        let alert = app.alerts["Use Hosted Model?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 3))
        let confirmationMessage = "Tokenized document data is sent to Gemini 2.5 Flash-Lite through OpenRouter. Tokenization is limited and does not guarantee anonymity."
        XCTAssertTrue(
            alert.staticTexts
                .matching(NSPredicate(format: "label == %@", confirmationMessage))
                .firstMatch
                .exists
        )
        alert.buttons["Use Hosted Model"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["hosted-model-disclosure"].waitForExistence(timeout: 3))
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "label == %@", confirmationMessage)).firstMatch.exists
        )
    }

    func testLegacyReviewOptOutIsNotOfferedInSettings() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "settings"
        app.launchEnvironment["UI_TEST_LEGACY_REVIEW_OPT_OUT"] = "1"
        app.launch()

        XCTAssertTrue(app.descendants(matching: .any)["settings-screen"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.switches["enable-intermediate-screen"].exists)
        XCTAssertFalse(app.switches["require-import-review"].exists)
        XCTAssertFalse(app.staticTexts["After analysis"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["automatic-import-disclosure"].exists)
    }

    func testReadingAndSafetyCheckShowTheActualModelAndWaitToAnalyze() throws {
        for checkingSafety in [false, true] {
            let app = XCUIApplication()
            app.launchEnvironment["UI_TEST_SCENARIO"] = "processingReading"
            app.launchEnvironment["UI_TEST_VALIDATE_INPUT"] = checkingSafety ? "1" : "0"
            app.launch()
            let context = app.descendants(matching: .any)["processing-model-metadata"]
            XCTAssertTrue(context.waitForExistence(timeout: 10))
            XCTAssertEqual(context.label, "Fictional report.pdf, \(checkingSafety ? "Checking safety" : "Reading")")
            XCTAssertEqual(context.value as? String, "vendor/test-model-v1 · Remote · Your provider · Not tokenized")
            let ocrComplete = app.descendants(matching: .any).matching(
                NSPredicate(format: "label == %@", "OCR complete")
            ).firstMatch
            XCTAssertEqual(ocrComplete.exists, checkingSafety)
            let reading = app.descendants(matching: .any)["processing-reading-step"]
            let model = app.descendants(matching: .any)["processing-model-step"]
            XCTAssertEqual(reading.value as? String, checkingSafety ? "Complete" : "In progress")
            XCTAssertEqual(model.value as? String, "Pending")
            XCTAssertTrue(app.staticTexts[checkingSafety ? "Checking document safety" : "Reading document"].exists)
            let disclosure = app.descendants(matching: .any)["hosted-model-disclosure"]
            XCTAssertTrue(disclosure.label.contains("provider.example"))
            XCTAssertFalse(app.staticTexts["Model analysis in progress"].exists)
            XCTAssertTrue(app.buttons["cancel-analysis"].exists)
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = checkingSafety ? "processing-checking-safety" : "processing-reading-direct-provider"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            app.terminate()
        }
    }

    func testHostedModelShowsProcessingDisclosure() throws {
        for (scenario, modelName) in [
            ("processingHosted", "Gemini 2.5 Flash-Lite"),
            ("processingHostedAlternative", "GPT-5.4")
        ] {
            try assertVisualState(scenario, rootIdentifier: "processing-screen") { app in
                let modelMetadata = app.descendants(matching: .any)["processing-model-metadata"]
                XCTAssertTrue(modelMetadata.exists)
                XCTAssertTrue((modelMetadata.value as? String)?.contains(modelName) == true)
                XCTAssertTrue(app.descendants(matching: .any)["hosted-model-disclosure"].exists)
                XCTAssertTrue(
                    app.staticTexts.matching(NSPredicate(format: "label == %@",
                        "Tokenized document data is sent to \(modelName) through OpenRouter. Tokenization is limited and does not guarantee anonymity."
                    )).firstMatch.exists
                )
            }
        }
    }

    func testHostedDisclosureRemainsBeforeAnalysisButNotAfterParsing() throws {
        let message = "Tokenized document data is sent to Gemini 2.5 Flash-Lite through OpenRouter. Tokenization is limited and does not guarantee anonymity."
        for (scenario, root) in [("beforeAnalysisHosted", "before-analysis-screen"), ("reviewHosted", "import-review-screen")] {
            try assertVisualState(scenario, rootIdentifier: root) { app in
                XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == %@", message)).firstMatch.exists, scenario != "reviewHosted")
                XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "On-device")).firstMatch.exists)
                if scenario == "reviewHosted" {
                    let context = app.descendants(matching: .any)["review-document-context"]
                    XCTAssertFalse(context.label.contains("Gemini"))
                    XCTAssertFalse(app.staticTexts["Processed"].exists)
                }
            }
        }
    }

    func testProcessingShowsMandatoryReviewAsNextStep() throws {
        try assertVisualState("processing", rootIdentifier: "processing-screen") { app in
            XCTAssertTrue(reveal(app.staticTexts["Next: Import Review"], in: app))
            XCTAssertFalse(app.descendants(matching: .any)["automatic-import-disclosure"].exists)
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
            let copy = app.buttons["copy-processing-data-\(sheet)"]
            XCTAssertTrue(copy.waitForExistence(timeout: 2))
            XCTAssertTrue(copy.isEnabled)
            XCTAssertEqual(copy.label, "Copy")
            copy.tap()
            XCTAssertEqual(copy.label, "Copied")
            XCTAssertEqual(copy.value as? String, "Copied")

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
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_GB"]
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
        XCTAssertTrue(app.descendants(matching: .any)["review-observation-0"].label.contains("16 Jun 2025"))
        XCTAssertFalse(app.descendants(matching: .any)["review-observation-0"].label.contains("Measured:"))
        XCTAssertFalse(app.descendants(matching: .any)["review-observation-1"].exists)

        let checkbox = app.buttons["select-measurement-0"]
        XCTAssertEqual(checkbox.value as? String, "Selected")
        checkbox.tap()
        XCTAssertEqual(checkbox.value as? String, "Not selected")
        XCTAssertEqual(app.buttons["accept-ready-metrics"].label, "Import Document Only")
        XCTAssertTrue(app.buttons["accept-ready-metrics"].isEnabled)
        XCTAssertTrue(app.staticTexts["document-only-import-detail"].exists)
        XCTAssertTrue(ready.label.contains("1"))
        checkbox.tap()
        XCTAssertEqual(app.buttons["accept-ready-metrics"].label, "Import 1 Metric")

        rejected.tap()
        XCTAssertTrue(rejected.isSelected)
        XCTAssertFalse(app.buttons["select-measurement-1"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["review-observation-1"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.descendants(matching: .any)["review-observation-1"].label.contains("15 Jun 2025"))
        XCTAssertFalse(app.descendants(matching: .any)["review-observation-0"].exists)
        XCTAssertEqual(app.buttons["accept-ready-metrics"].label, "Import 1 Metric")
        XCTAssertTrue(app.buttons["accept-ready-metrics"].isEnabled)

        unsupported.tap()
        XCTAssertTrue(unsupported.isSelected)
        XCTAssertFalse(app.buttons["select-measurement-2"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["review-observation-2"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.descendants(matching: .any)["review-observation-2"].label.contains("Measurement date unavailable"))
        XCTAssertFalse(app.descendants(matching: .any)["review-observation-1"].exists)

        let accept = app.buttons["accept-ready-metrics"]
        let reject = app.buttons["reject-import"]
        XCTAssertGreaterThanOrEqual(accept.frame.height, 44)
        XCTAssertGreaterThanOrEqual(reject.frame.height, 44)
        XCTAssertGreaterThanOrEqual(accept.frame.width, root.frame.width - 40)
        XCTAssertEqual(accept.frame.width, reject.frame.width, accuracy: 1)
    }

    func testOriginalFileActionIsIndependentOfReviewCategoryAndDebugSettings() throws {
        for scenario in ["reviewDebugOff", "reviewHosted", "partialReview", "reviewReadyOnly"] {
            let app = XCUIApplication()
            app.launchEnvironment["UI_TEST_SCENARIO"] = scenario
            app.launchEnvironment["UI_TEST_EMPTY_REVIEW"] = scenario == "reviewReadyOnly" ? "1" : "0"
            app.launch()
            let original = app.buttons["review-view-original-file"]
            XCTAssertTrue(original.waitForExistence(timeout: 10))
            if scenario == "reviewReadyOnly" {
                XCTAssertTrue(app.staticTexts["review-no-measurements"].exists)
                XCTAssertEqual(app.buttons["accept-ready-metrics"].label, "Store Document")
                XCTAssertEqual(app.buttons["reject-import"].label, "Cancel")
                XCTAssertTrue(app.buttons["review-show-measurements"].exists)
            }
            XCTAssertEqual(original.label, "View Original File")
            XCTAssertTrue(original.isHittable)
            let selection = app.buttons["select-measurement-0"]
            if selection.exists { selection.tap() }
            let selectedValue = selection.exists ? selection.value as? String : nil
            original.tap()
            let alert = app.alerts["Original file requested"]
            XCTAssertTrue(alert.waitForExistence(timeout: 3))
            alert.buttons["OK"].tap()
            XCTAssertTrue(original.exists)
            if selection.exists { XCTAssertEqual(selection.value as? String, selectedValue) }
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "original-preview-action-\(scenario)"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            app.terminate()
        }
    }

    func testWorkbookReviewShowsDistinctTimesAndSelection() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "reviewPushed"
        app.launchEnvironment["UI_TEST_WORKBOOK_REVIEW"] = "1"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_GB"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["import-review-screen"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.descendants(matching: .any)["review-document-context"].label, "Dummy Health Measurements")
        XCTAssertEqual(app.buttons["accept-ready-metrics"].label, "Import 60 Metrics")
        XCTAssertTrue(app.buttons["accept-ready-metrics"].isHittable)
        XCTAssertTrue(app.buttons["reject-import"].isHittable)
        let actionY = app.buttons["accept-ready-metrics"].frame.minY
        let first = app.descendants(matching: .any)["review-observation-0"]
        let later = app.descendants(matching: .any)["review-observation-2"]
        XCTAssertTrue(first.label.contains("1 Jul 2026"))
        let firstTime = try XCTUnwrap(first.label.range(of: #"\b\d{1,2}:\d{2}\b"#, options: .regularExpression))
        let laterTime = try XCTUnwrap(later.label.range(of: #"\b\d{1,2}:\d{2}\b"#, options: .regularExpression))
        XCTAssertNotEqual(String(first.label[firstTime]), String(later.label[laterTime]))
        XCTAssertEqual(app.buttons["select-measurement-0"].value as? String, "Selected")
        app.buttons["select-measurement-0"].tap()
        XCTAssertEqual(app.buttons["select-measurement-0"].value as? String, "Not selected")
        XCTAssertEqual(app.buttons["accept-ready-metrics"].label, "Import 59 Metrics")
        XCTAssertTrue(app.buttons["review-filter-ready"].label.contains("60"))
        app.scrollViews.firstMatch.swipeUp()
        XCTAssertTrue(app.buttons["accept-ready-metrics"].isHittable)
        XCTAssertTrue(app.buttons["reject-import"].isHittable)
        XCTAssertEqual(app.buttons["accept-ready-metrics"].frame.minY, actionY, accuracy: 1)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "xlsx-review-selection"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.terminate()
    }

    func testWorkbookCanBeSelectedFromFilesAndReviewed() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_UNAVAILABLE_ORIGINAL"] = "1"
        app.launchEnvironment["UI_TEST_SCENARIO"] = "workbookPicker"
        app.launchEnvironment["UI_TEST_LEGACY_REVIEW_OPT_OUT"] = "1"
        app.launchArguments += [
            "-AppleLanguages", "(en)", "-AppleLocale", "en_GB",
            "-health-data-importer.settings.v1.requireFaceID", "NO",
            "-health-data-importer.settings.v1.enableIntermediateScreen", "YES"
        ]
        app.launch()
        defer { app.terminate() }
        let fixture = app.staticTexts["workbook-fixture-status"]
        expectation(for: NSPredicate(format: "label == 'ready'"), evaluatedWith: fixture)
        waitForExpectations(timeout: 15)
        app.buttons["upload-health-document"].tap()

        let browse = app.buttons["Browse"].firstMatch
        let location = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "On My iPhone")).firstMatch
        XCTAssertTrue(Self.waitForFilesLocation(
            locationReady: { location.exists && location.isHittable },
            browseReady: { browse.exists && browse.isHittable },
            openBrowse: { browse.tap() }
        ), "Files picker did not expose On My iPhone after Browse navigation.\n\(app.debugDescription)")
        location.tap()
        for name in ["Health Importer", "Health Importer Samples"] {
            let item = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 10), app.debugDescription)
            item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
        }
        let workbook = app.cells.matching(NSPredicate(format: "label CONTAINS %@", "dummy_health_measurements")).firstMatch
        XCTAssertTrue(workbook.waitForExistence(timeout: 10), app.debugDescription)
        workbook.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
        XCTAssertFalse(app.buttons["analyze-document"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["import-review-screen"].waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertEqual(app.buttons["accept-ready-metrics"].label, "Import 60 Metrics")
        let first = app.descendants(matching: .any)["review-observation-0"]
        let later = app.descendants(matching: .any)["review-observation-2"]
        let firstTime = try XCTUnwrap(first.label.range(of: #"\b\d{1,2}:\d{2}\b"#, options: .regularExpression))
        let laterTime = try XCTUnwrap(later.label.range(of: #"\b\d{1,2}:\d{2}\b"#, options: .regularExpression))
        XCTAssertNotEqual(String(first.label[firstTime]), String(later.label[laterTime]))
        app.buttons["select-measurement-0"].tap()
        XCTAssertEqual(app.buttons["accept-ready-metrics"].label, "Import 59 Metrics")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "xlsx-files-picker-to-review"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        let selection = app.buttons["select-measurement-0"]
        let original = app.buttons["review-view-original-file"]
        XCTAssertEqual(selection.value as? String, "Not selected")
        XCTAssertTrue(original.isHittable)
        original.tap()

        let preview = app.otherElements["QLPreviewControllerView"]
        let previewTitle = preview.navigationBars.matching(NSPredicate(
            format: "identifier IN %@", ["dummy_health_measurements", "dummy_health_measurements.xlsx"]
        )).firstMatch
        XCTAssertTrue(previewTitle.waitForExistence(timeout: 10), app.debugDescription)
        // Quick Look exposes its own dismissal button, independently of the localized label.
        let closePreview = preview.buttons["QLOverlayDoneButtonAccessibilityIdentifier"]
        XCTAssertTrue(closePreview.isHittable, app.debugDescription)
        XCTAssertFalse(app.alerts["Original file unavailable"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "No Preview Available")).firstMatch.exists)
        XCTAssertTrue(preview.staticTexts["Timestamp (UTC)"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(preview.staticTexts["Weight (kg)"].exists)
        XCTAssertTrue(preview.staticTexts["Blood glucose (mmol/L)"].exists)
        XCTAssertFalse(app.buttons["accept-ready-metrics"].isHittable)
        let previewScreenshot = XCTAttachment(screenshot: app.screenshot())
        previewScreenshot.name = "xlsx-production-quick-look"
        previewScreenshot.lifetime = .keepAlways
        add(previewScreenshot)

        closePreview.tap()
        XCTAssertTrue(preview.waitForNonExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(original.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(previewTitle.exists)
        XCTAssertTrue(original.isHittable)
        XCTAssertEqual(selection.value as? String, "Not selected")
        XCTAssertEqual(app.buttons["accept-ready-metrics"].label, "Import 59 Metrics")
        assertWorkbookPreviewScopes("1:1", in: app)
        assertWorkbookPreviewRecovery(in: app)
        assertWorkbookPreviewPrivacyTransition(in: app)
    }

    private func assertWorkbookPreviewRecovery(in app: XCUIApplication) {
        let selection = app.buttons["select-measurement-0"]
        let original = app.buttons["review-view-original-file"]
        let importButton = app.buttons["accept-ready-metrics"]
        original.tap()

        let unavailable = app.alerts["Original file unavailable"]
        let preview = app.otherElements["QLPreviewControllerView"]
        XCTAssertTrue(unavailable.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(unavailable.staticTexts[
            "The original file could not be opened. Your review is unchanged. Make the file available in Files and try again."
        ].exists)
        XCTAssertFalse(preview.exists)
        unavailable.buttons["OK"].tap()
        XCTAssertTrue(unavailable.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(original.isHittable)
        XCTAssertEqual(selection.value as? String, "Not selected")
        XCTAssertEqual(importButton.label, "Import 59 Metrics")
        assertWorkbookPreviewScopes("2:2", in: app)

        original.tap()
        XCTAssertTrue(preview.staticTexts["Timestamp (UTC)"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(preview.navigationBars.matching(NSPredicate(
            format: "identifier IN %@", ["dummy_health_measurements", "dummy_health_measurements.xlsx"]
        )).firstMatch.exists)
        XCTAssertTrue(preview.staticTexts["Weight (kg)"].exists)
        XCTAssertTrue(preview.staticTexts["Blood glucose (mmol/L)"].exists)
        XCTAssertFalse(unavailable.exists)
        let closePreview = preview.buttons["QLOverlayDoneButtonAccessibilityIdentifier"]
        XCTAssertTrue(closePreview.isHittable, app.debugDescription)
        closePreview.tap()
        XCTAssertTrue(preview.waitForNonExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(original.isHittable)
        XCTAssertEqual(selection.value as? String, "Not selected")
        XCTAssertEqual(importButton.label, "Import 59 Metrics")
        assertWorkbookPreviewScopes("3:3", in: app)
    }

    private func assertWorkbookPreviewPrivacyTransition(in app: XCUIApplication) {
        let original = app.buttons["review-view-original-file"]
        let preview = app.otherElements["QLPreviewControllerView"]
        let timestamp = preview.staticTexts["Timestamp (UTC)"]
        original.tap()
        guard timestamp.waitForExistence(timeout: 10) else {
            XCTFail("The native workbook preview did not open before backgrounding.")
            return
        }

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5) || app.state == .runningBackgroundSuspended)
        app.activate()
        guard preview.waitForNonExistence(timeout: 10) else {
            XCTFail("The native workbook preview remained open after backgrounding.")
            return
        }
        assertWorkbookPreviewScopes("4:4", in: app)
        XCTAssertTrue(original.isHittable)
        XCTAssertEqual(app.buttons["select-measurement-0"].value as? String, "Not selected")
        XCTAssertEqual(app.buttons["accept-ready-metrics"].label, "Import 59 Metrics")

        original.tap()
        XCTAssertTrue(timestamp.waitForExistence(timeout: 10), app.debugDescription)
        preview.buttons["QLOverlayDoneButtonAccessibilityIdentifier"].tap()
        XCTAssertTrue(preview.waitForNonExistence(timeout: 10), app.debugDescription)
        assertWorkbookPreviewScopes("5:5", in: app)
    }

    private func assertWorkbookPreviewScopes(
        _ counts: String,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let scopeCounts = app.staticTexts["workbook-preview-scope-counts"]
        let expected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == YES AND label == %@", counts),
            object: scopeCounts
        )
        XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 5), .completed,
                       "Expected workbook preview scope starts:stops to be \(counts).",
                       file: file, line: line)
    }

    private static func waitForFilesLocation(
        timeout: TimeInterval = 15,
        now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        pause: () -> Void = { Thread.sleep(forTimeInterval: 0.1) },
        locationReady: () -> Bool,
        browseReady: () -> Bool,
        openBrowse: () -> Void
    ) -> Bool {
        var deadline = now() + timeout
        var openedBrowse = false
        while now() < deadline {
            if locationReady() { return true }
            if !openedBrowse && browseReady() {
                openBrowse()
                openedBrowse = true
                // A cold Files extension can consume the initial wait during tap().
                // Give the destination its own bounded wait after navigation.
                deadline = now() + timeout
            }
            pause()
        }
        return false
    }

    func testFilesNavigationWaitsForDelayedBrowseTab() {
        var elapsed: TimeInterval = 0
        var taps = 0
        XCTAssertTrue(Self.waitForFilesLocation(
            now: { elapsed }, pause: { elapsed += 1 },
            locationReady: { taps == 1 && elapsed >= 9 },
            browseReady: { elapsed >= 7 }, openBrowse: { taps += 1 }
        ))
        XCTAssertEqual(taps, 1)
        XCTAssertEqual(elapsed, 9)
    }

    func testFilesNavigationChecksLocationAfterSlowBrowseTap() {
        var elapsed: TimeInterval = 0
        var taps = 0
        XCTAssertTrue(Self.waitForFilesLocation(
            now: { elapsed }, pause: { elapsed += 1 },
            locationReady: { taps == 1 && elapsed >= 19 },
            browseReady: { elapsed >= 13 },
            openBrowse: {
                taps += 1
                elapsed += 4
            }
        ))
        XCTAssertEqual(taps, 1)
        XCTAssertEqual(elapsed, 19)
    }

    func testFilesNavigationFailsWhenLocationNeverAppears() {
        var elapsed: TimeInterval = 0
        var taps = 0
        XCTAssertFalse(Self.waitForFilesLocation(
            now: { elapsed }, pause: { elapsed += 1 },
            locationReady: { false }, browseReady: { true }, openBrowse: { taps += 1 }
        ))
        XCTAssertEqual(taps, 1)
        XCTAssertEqual(elapsed, 15)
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
            app.launchEnvironment["UI_TEST_COLOR_SCHEME"] = profile.name == "dark" ? "dark" : "light"
            if profile.name == "accessibility-text" {
                app.launchEnvironment["UI_TEST_DYNAMIC_TYPE_SIZE"] = "accessibility5"
            }
            app.launchArguments += profile.arguments
            app.launch()

            XCTAssertTrue(app.descendants(matching: .any)["import-review-screen"].waitForExistence(timeout: 10))
            XCTAssertTrue(app.buttons["reject-import"].exists)
            if profile.name == "accessibility-text" {
                XCTAssertGreaterThan(app.buttons["review-filter-rejected"].frame.minY, app.buttons["review-filter-ready"].frame.maxY)
                XCTAssertGreaterThan(app.buttons["review-filter-unsupported"].frame.minY, app.buttons["review-filter-rejected"].frame.maxY)
            }

            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "review-\(profile.name)"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            app.terminate()
        }
    }

    func testPushedReviewKeepsDocumentContextBelowNavigationBar() throws {
        try assertCompactPushedReview(colorScheme: "light")
        try assertCompactPushedReview(colorScheme: "dark")
        try assertCompactPushedReview(colorScheme: "dark", dynamicType: "accessibility5")
    }

    func testRepeatedPushedReviewFiltersKeepTitleAboveDocument() throws {
        for readyOnly in [false, true] {
            let app = XCUIApplication()
            app.launchEnvironment["UI_TEST_SCENARIO"] = "reviewPushed"
            app.launchEnvironment["UI_TEST_REVIEW_READY_ONLY"] = readyOnly ? "1" : "0"
            app.launch()
            let context = app.descendants(matching: .any)["review-document-context"]
            XCTAssertTrue(context.waitForExistence(timeout: 10))

            for cycle in 0..<5 {
                for filter in ["rejected", "unsupported", "ready"] {
                    let button = app.buttons["review-filter-\(filter)"]
                    XCTAssertTrue(button.isHittable)
                    button.tap()
                    XCTAssertTrue(button.isSelected)
                    if readyOnly && filter != "ready" {
                        XCTAssertTrue(app.descendants(matching: .any)["empty-review-filter"].exists)
                    } else {
                        let index = filter == "ready" ? 0 : (filter == "rejected" ? 1 : 2)
                        XCTAssertTrue(app.descendants(matching: .any)["review-observation-\(index)"].exists)
                    }
                    let bar = app.navigationBars.element(boundBy: 0)
                    let titles = bar.staticTexts.matching(identifier: "Import Review")
                    XCTAssertEqual(titles.count, 1)
                    XCTAssertLessThanOrEqual(titles.firstMatch.frame.height, 30)
                    XCTAssertGreaterThanOrEqual(context.frame.minY, bar.frame.maxY,
                                               "Header overlaps after cycle \(cycle), filter \(filter)")
                }
            }
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "review-repeated-filters-\(readyOnly ? "empty" : "populated")"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            app.terminate()
        }
    }

    func testScrolledReviewSwitchingToEmptyFilterRestoresHeader() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "reviewPushed"
        app.launchEnvironment["UI_TEST_REVIEW_LONG"] = "1"
        app.launch()
        defer { app.terminate() }
        let context = app.descendants(matching: .any)["review-document-context"]
        XCTAssertTrue(context.waitForExistence(timeout: 10))
        let root = app.scrollViews["import-review-screen"]
        for _ in 0..<3 {
            // Leave the category controls visible, but scroll the document header under the bar.
            root.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.1,
                       thenDragTo: root.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.46)),
                       withVelocity: .slow, thenHoldForDuration: 0.2)
            let rejected = app.buttons["review-filter-rejected"]
            XCTAssertTrue(rejected.isHittable)
            rejected.tap()
            XCTAssertTrue(app.descendants(matching: .any)["empty-review-filter"].exists)
            let bar = app.navigationBars.element(boundBy: 0)
            XCTAssertGreaterThanOrEqual(context.frame.minY, bar.frame.maxY,
                                       "Changing to an empty filter must restore the header below navigation.")
            app.buttons["review-filter-unsupported"].tap()
            XCTAssertTrue(app.descendants(matching: .any)["review-observation-8"].exists)
            app.buttons["review-filter-ready"].tap()
        }
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "review-scrolled-empty-transition"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    private func assertCompactPushedReview(colorScheme: String, dynamicType: String? = nil) throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "reviewPushed"
        app.launchEnvironment["UI_TEST_COLOR_SCHEME"] = colorScheme
        app.launchEnvironment["UI_TEST_DYNAMIC_TYPE_SIZE"] = dynamicType
        app.launch()
        defer { app.terminate() }

        let root = app.descendants(matching: .any)["import-review-screen"]
        XCTAssertTrue(root.waitForExistence(timeout: 10))

        let navigationBar = app.navigationBars.element(boundBy: 0)
        let navigationTitle = navigationBar.staticTexts["Import Review"]
        let documentContext = app.descendants(matching: .any)["review-document-context"]
        XCTAssertTrue(navigationBar.exists)
        XCTAssertTrue(navigationBar.buttons.element(boundBy: 0).exists)
        XCTAssertTrue(navigationTitle.exists)
        XCTAssertTrue(documentContext.exists)
        if dynamicType == nil {
            XCTAssertLessThanOrEqual(
                navigationTitle.frame.height,
                30,
                "The pushed review must use a compact title beside its back button."
            )
        }
        XCTAssertFalse(
            navigationBar.frame.intersects(documentContext.frame),
            "The document card must start below the navigation bar."
        )
        XCTAssertLessThanOrEqual(
            documentContext.frame.minY - navigationBar.frame.maxY,
            40,
            "Review content must not retain a large empty header after being pushed."
        )
        if dynamicType != nil {
            let ready = app.buttons["review-filter-ready"]
            let rejected = app.buttons["review-filter-rejected"]
            XCTAssertTrue(ready.exists)
            XCTAssertTrue(rejected.exists)
            XCTAssertGreaterThan(rejected.frame.minY, ready.frame.minY,
                                 "The pushed scenario must apply accessibility text sizing.")
        }

        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "review-pushed-navigation-\(colorScheme)-\(dynamicType ?? "default")"
        screenshot.lifetime = .keepAlways
        add(screenshot)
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
            app.launchEnvironment["UI_TEST_COLOR_SCHEME"] = profile.name == "dark" ? "dark" : "light"
            if profile.name == "accessibility-text" {
                app.launchEnvironment["UI_TEST_DYNAMIC_TYPE_SIZE"] = "accessibility5"
            }
            app.launchArguments += profile.arguments
            app.launch()

            XCTAssertTrue(app.descendants(matching: .any)["upload-screen"].waitForExistence(timeout: 10))
            XCTAssertFalse(app.buttons["cancel-upload"].exists)
            XCTAssertTrue(app.buttons["upload-health-document"].exists)
            XCTAssertTrue(reveal(app.buttons["upload-health-document"], in: app))
            app.swipeUp()
            if profile.name == "accessibility-text" {
                XCTAssertGreaterThan(app.buttons["upload-health-document"].frame.height, 110,
                                     "The profile must apply accessibility text sizing to the upload action.")
            }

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

    func testDocumentListShowsMeasurementDateRangeWithoutPartialBadge() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_GB"]
        app.launchEnvironment["UI_TEST_SCENARIO"] = "documentsPartialDates"
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["documents-screen"].waitForExistence(timeout: 10))
        let row = app.descendants(matching: .any).matching(identifier: "Multi-date report.pdf").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue((row.value as? String ?? "").contains("16 Jun 2025 - 18 Jun 2025"))
        XCTAssertFalse(app.staticTexts["Partial document"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "documents-measurement-date-range"
        screenshot.lifetime = .keepAlways
        add(screenshot)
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

    func testReanalysisKeepsSavedMeasurementsVisibleWithoutSelectionControls() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "reanalysisReview"
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["import-review-screen"].waitForExistence(timeout: 10))
        let savedMeasurement = app.descendants(matching: .any)["review-observation-0"]
        XCTAssertTrue(savedMeasurement.label.contains("Already saved"))
        XCTAssertFalse(app.buttons["select-measurement-0"].exists)
        let newMeasurement = app.buttons["select-measurement-1"]
        XCTAssertTrue(reveal(newMeasurement, in: app))
        XCTAssertEqual(newMeasurement.value as? String, "Selected")
        newMeasurement.tap()
        XCTAssertEqual(newMeasurement.value as? String, "Not selected")
        newMeasurement.tap()
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "reanalysis-saved-and-new"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let save = app.buttons["accept-ready-metrics"]
        XCTAssertTrue(reveal(save, in: app))
        save.tap()
        XCTAssertTrue(app.alerts["Selected: 1"].waitForExistence(timeout: 5))
        app.terminate()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "summary"
        app.launch()
        let reanalyse = app.buttons["reanalyse-document"]
        XCTAssertTrue(reveal(reanalyse, in: app))
        reanalyse.tap()
        XCTAssertTrue(app.alerts["Re-analysis requested"].waitForExistence(timeout: 5))
    }

    func testSettingsInstallsBundledSampleFilesAndShowsAccessibleFeedback() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "settings"
        app.launch()

        XCTAssertTrue(app.descendants(matching: .any)["settings-screen"].waitForExistence(timeout: 10))
        let debug = app.switches["show-processing-debug-buttons"]
        XCTAssertTrue(reveal(debug, in: app))
        app.swipeUp()
        tapSwitchControl(debug)
        XCTAssertTrue(waitForSwitch(debug, value: "1"))
        let install = app.buttons["install-sample-files"]
        XCTAssertTrue(reveal(install, in: app))
        app.swipeUp()
        XCTAssertTrue(app.staticTexts["Copies bundled fictional reports to this device for testing."].exists)
        install.tap()
        XCTAssertTrue(app.descendants(matching: .any)["sample-files-installed"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["3 sample files installed on this device."].exists)
        XCTAssertTrue(revealFully(debug, in: app))
        tapSwitchControl(debug)
        XCTAssertTrue(waitForSwitch(debug, value: "0"))
        // Diagnostic buttons do not own sample installation or its feedback.
        XCTAssertTrue(install.exists)
        XCTAssertTrue(app.descendants(matching: .any)["sample-files-installed"].exists)
        let developerTools = app.switches["enable-developer-tools"]
        XCTAssertTrue(reveal(developerTools, in: app))
        tapSwitchControl(developerTools)
        XCTAssertTrue(waitForSwitch(developerTools, value: "0"))
        XCTAssertFalse(debug.exists)
        XCTAssertFalse(install.exists)
        XCTAssertFalse(app.descendants(matching: .any)["sample-files-installed"].exists)
    }

    func testSettingsSampleInstallationFailureUsesExplicitErrorText() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "settingsError"
        app.launch()

        XCTAssertTrue(app.descendants(matching: .any)["settings-screen"].waitForExistence(timeout: 10))
        let debug = app.switches["show-processing-debug-buttons"]
        XCTAssertTrue(reveal(debug, in: app))
        app.swipeUp()
        tapSwitchControl(debug)
        XCTAssertTrue(waitForSwitch(debug, value: "1"))
        let install = app.buttons["install-sample-files"]
        XCTAssertTrue(reveal(install, in: app))
        app.swipeUp()
        install.tap()
        XCTAssertTrue(app.descendants(matching: .any)["sample-files-install-error"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Try again."].exists)
    }

    func testSettingsGroupsWorkflowAndHidesSamplesWithoutDeveloperTools() throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = "settings"
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["settings-screen"].waitForExistence(timeout: 10))
        let before = app.switches["enable-intermediate-screen"]
        XCTAssertFalse(before.exists)
        XCTAssertFalse(app.staticTexts["IMPORT WORKFLOW"].exists)
        XCTAssertFalse(app.staticTexts["Before analysis"].exists)
        XCTAssertFalse(app.staticTexts["After analysis"].exists)
        XCTAssertFalse(app.switches["require-import-review"].exists)
        let workflowScreenshot = XCTAttachment(screenshot: app.screenshot())
        workflowScreenshot.name = "settings-grouped-workflow"
        workflowScreenshot.lifetime = .keepAlways
        add(workflowScreenshot)
        let debug = app.switches["show-processing-debug-buttons"]
        XCTAssertTrue(reveal(debug, in: app))
        app.swipeUp()
        XCTAssertEqual(debug.value as? String, "0")
        XCTAssertTrue(app.buttons["install-sample-files"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Originals are stored automatically")).firstMatch.exists)
        tapSwitchControl(debug)
        XCTAssertTrue(waitForSwitch(debug, value: "1"))
        XCTAssertTrue(reveal(app.buttons["install-sample-files"], in: app))
        let debugScreenshot = XCTAttachment(screenshot: app.screenshot())
        debugScreenshot.name = "settings-debug-samples"
        debugScreenshot.lifetime = .keepAlways
        add(debugScreenshot)
        tapSwitchControl(debug)
        XCTAssertTrue(waitForSwitch(debug, value: "0"))
        XCTAssertTrue(app.buttons["install-sample-files"].exists)
        let developerTools = app.switches["enable-developer-tools"]
        XCTAssertTrue(reveal(developerTools, in: app))
        tapSwitchControl(developerTools)
        XCTAssertTrue(waitForSwitch(developerTools, value: "0"))
        XCTAssertFalse(debug.exists)
        XCTAssertFalse(app.buttons["install-sample-files"].exists)
        XCTAssertFalse(app.buttons["export-apple-health-data"].exists)
        tapSwitchControl(developerTools)
        XCTAssertTrue(waitForSwitch(developerTools, value: "1"))
        XCTAssertTrue(reveal(debug, in: app))
        XCTAssertEqual(debug.value as? String, "0")
        XCTAssertTrue(reveal(app.buttons["install-sample-files"], in: app))
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        for _ in 0..<4 where !element.isHittable {
            app.swipeUp()
        }
        return element.isHittable
    }

    private func tapSwitchControl(_ element: XCUIElement) {
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
    }

    private func revealFully(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        let top = app.navigationBars.firstMatch.frame.maxY
        let bottom = app.frame.maxY - 40
        for _ in 0..<6 {
            if element.exists && element.isHittable && element.frame.minY >= top && element.frame.maxY <= bottom {
                return true
            }
            if element.exists && element.frame.minY < top {
                app.swipeDown()
            } else {
                app.swipeUp()
            }
        }
        return element.exists && element.isHittable && element.frame.minY >= top && element.frame.maxY <= bottom
    }

    private func waitForSwitch(_ element: XCUIElement, value: String) -> Bool {
        let predicate = NSPredicate(format: "value == %@", value)
        return XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: predicate, object: element)],
            timeout: 3
        ) == .completed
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

    private func assertFullWidthActions(
        scenario: String,
        rootIdentifier: String,
        buttonIdentifiers: [String],
        horizontalInset: CGFloat,
        contentOffsetX: CGFloat = 0,
        launchArguments: [String] = [],
        launchEnvironment: [String: String] = [:],
        screenshotName: String? = nil
    ) throws {
        let app = XCUIApplication()
        app.launchEnvironment["UI_TEST_SCENARIO"] = scenario
        app.launchEnvironment.merge(launchEnvironment) { _, new in new }
        app.launchArguments += launchArguments
        app.launch()
        defer { app.terminate() }

        let root = app.descendants(matching: .any)[rootIdentifier]
        XCTAssertTrue(root.waitForExistence(timeout: 10), app.debugDescription)

        for identifier in buttonIdentifiers {
            let button = app.buttons[identifier]
            XCTAssertTrue(button.waitForExistence(timeout: 10))
            XCTAssertTrue(reveal(button, in: app), "\(identifier) is not visible or hittable.")
            let frames = try XCTUnwrap(waitForSettledActionFrames {
                // Both frames belong to one accessibility snapshot, taken after scrolling.
                let snapshot = try app.snapshot()
                guard let root = self.snapshotElement(in: snapshot, identifier: rootIdentifier),
                      let button = self.snapshotElement(in: snapshot, identifier: identifier, type: .button) else {
                    return nil
                }
                return ActionFrames(root: root.frame, button: button.frame)
            }, "\(identifier) and its content column did not settle within five seconds.")
            let expectedFrame = frames.root.insetBy(dx: horizontalInset, dy: 0).offsetBy(dx: contentOffsetX, dy: 0)
            XCTAssertEqual(
                frames.button.width,
                expectedFrame.width,
                accuracy: 2,
                "\(identifier) must fill the responsive content column."
            )
            XCTAssertEqual(
                frames.button.midX,
                expectedFrame.midX,
                accuracy: 1,
                "\(identifier) must align with the content column on both edges."
            )
            XCTAssertGreaterThanOrEqual(frames.button.height, 44)
            if scenario == "processingFailed", launchEnvironment["UI_TEST_DYNAMIC_TYPE_SIZE"] == nil {
                XCTAssertEqual(frames.button.height, 50, accuracy: 2)
            }
        }

        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = screenshotName ?? "full-width-actions-\(scenario)"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    private func snapshotElement(
        in snapshot: any XCUIElementSnapshot,
        identifier: String,
        type: XCUIElement.ElementType? = nil
    ) -> (any XCUIElementSnapshot)? {
        if snapshot.identifier == identifier, type == nil || snapshot.elementType == type {
            return snapshot
        }
        for child in snapshot.children {
            if let match = snapshotElement(in: child, identifier: identifier, type: type) {
                return match
            }
        }
        return nil
    }

    private func settledOwnModelFrames(
        in app: XCUIApplication,
        identifier: String,
        type: XCUIElement.ElementType
    ) throws -> ActionFrames {
        try XCTUnwrap(waitForSettledActionFrames {
            let snapshot = try app.snapshot()
            guard let root = self.snapshotElement(in: snapshot, identifier: "own-model-configuration-screen"),
                  let element = self.snapshotElement(in: snapshot, identifier: identifier, type: type) else {
                return nil
            }
            return ActionFrames(root: root.frame, button: element.frame)
        }, "The Own Model viewport and \(identifier) did not settle within five seconds.")
    }

    private func ownModelPositioningTravel(distance: CGFloat, viewportHeight: CGFloat) -> CGFloat {
        // Short drags must cross the scroll view's pan activation distance before moving content.
        let requested = distance + (distance < 0 ? -12 : 12)
        let limit = viewportHeight * 0.2
        return max(-limit, min(requested, limit))
    }

    private func actionFrames(rootWidth: CGFloat, buttonWidth: CGFloat) -> ActionFrames {
        ActionFrames(
            root: CGRect(x: 0, y: 0, width: rootWidth, height: 800),
            button: CGRect(x: 16, y: 200, width: buttonWidth, height: 50)
        )
    }

    private func observeFrameSequence(
        _ samples: [ActionFrames?],
        timeout: TimeInterval = 2
    ) throws -> (frames: ActionFrames?, elapsed: TimeInterval) {
        var step = 0
        let frames = waitForSettledActionFrames(
            timeout: timeout,
            now: { Double(step) / 10 },
            pause: { step += 1 },
            observe: { samples[min(step, samples.count - 1)] }
        )
        return (frames, Double(step) / 10)
    }
}

private struct ActionFrames: Equatable {
    let root: CGRect
    let button: CGRect

    var isMeasurable: Bool {
        [root, button].allSatisfy { frame in
            frame.width > 0 && frame.height > 0
                && [frame.minX, frame.minY, frame.width, frame.height].allSatisfy(\.isFinite)
        }
    }
}

private func waitForSettledActionFrames(
    timeout: TimeInterval = 5,
    now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
    pause: () -> Void = { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1)) },
    observe: () throws -> ActionFrames?
) rethrows -> ActionFrames? {
    let deadline = now() + timeout
    var candidate: ActionFrames?
    var stableSince = now()
    while now() < deadline {
        let frames = try observe()
        let observedAt = now()
        guard observedAt < deadline else { return nil }
        if let frames, frames.isMeasurable {
            if frames != candidate {
                candidate = frames
                stableSince = observedAt
            } else if observedAt - stableSince >= 0.3 {
                return frames
            }
        } else {
            candidate = nil
        }
        pause()
    }
    return nil
}
