import XCTest

final class AskMeCompanionUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        executionTimeAllowance = 60
    }

    @MainActor
    func testResidentCanReceiveAConfirmedAnswer() {
        let app = launchApp(mode: "resident")

        let prompt = app.buttons["What happens next?"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 8))
        prompt.tap()

        XCTAssertTrue(app.buttons["Read again"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Home"].exists)
    }

    @MainActor
    func testResidentCanAskByTypingWithoutUsingSpeech() {
        let app = launchApp(mode: "resident")

        let field = app.textFields["resident-question-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("When is breakfast?")
        app.buttons["Ask this question"].tap()

        XCTAssertTrue(app.buttons["Read again"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Home"].exists)
    }

    @MainActor
    func testResidentCanEditAMisunderstoodQuestion() {
        let app = launchApp(mode: "resident")
        let field = app.textFields["resident-question-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("When is launch?")
        app.buttons["Ask this question"].tap()

        let changeQuestion = app.buttons["Change my question"]
        XCTAssertTrue(changeQuestion.waitForExistence(timeout: 8))
        changeQuestion.tap()

        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "When is launch?")
    }

    @MainActor
    func testResidentCanOpenTodayTimeline() {
        let app = launchApp(mode: "resident")

        let todayButton = app.buttons["See today so far"]
        XCTAssertTrue(todayButton.waitForExistence(timeout: 8))
        todayButton.tap()

        XCTAssertTrue(app.buttons["Ask about any of these"].waitForExistence(timeout: 8))
        let timelineTitle = app.descendants(matching: .any)["resident-timeline-title"]
        XCTAssertTrue(timelineTitle.waitForExistence(timeout: 5))
        XCTAssertTrue(timelineTitle.label.localizedCaseInsensitiveContains("Today"))
    }

    @MainActor
    func testResidentCanEscalateAnUnansweredQuestionToErica() {
        let app = launchApp(mode: "resident")

        let field = app.textFields["resident-question-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("Can you diagnose why I feel dizzy?")
        app.buttons["Ask this question"].tap()

        let askErica = app.buttons["Ask Erica"]
        XCTAssertTrue(askErica.waitForExistence(timeout: 8))
        askErica.tap()
        XCTAssertTrue(app.buttons["Check for an update"].waitForExistence(timeout: 8))
    }

    @MainActor
    func testCaregiverCanPreviewAndConfirmADraft() {
        let app = launchApp(mode: "caregiver")

        XCTAssertTrue(app.staticTexts["Care Team Console"].waitForExistence(timeout: 8))
        openTab(named: "Facts", in: app)

        let preview = app.buttons["Preview and confirm"].firstMatch
        for _ in 0..<6 where !preview.exists {
            app.swipeUp()
        }
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
        preview.tap()
        XCTAssertTrue(app.navigationBars["Confirm information"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Resident preview"].exists)

        let confirm = app.buttons.matching(NSPredicate(format: "label == 'Confirm' OR label == 'Confirm anyway'")).firstMatch
        if confirm.isEnabled {
            confirm.tap()
            XCTAssertFalse(app.navigationBars["Confirm information"].waitForExistence(timeout: 5))
        }
    }

    @MainActor
    func testResidentTodayRemainsReachableAtLargestAccessibilityTextSize() {
        let app = launchApp(mode: "resident", accessibilityTextSize: true)

        let todayButton = app.buttons["See today so far"]
        XCTAssertTrue(todayButton.waitForExistence(timeout: 8))
        todayButton.tap()

        let homeButton = app.buttons["Home"]
        XCTAssertTrue(homeButton.waitForExistence(timeout: 8))
        for _ in 0..<5 where !homeButton.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(homeButton.isHittable)
    }

    @MainActor
    func testCaregiverCanOpenShiftCoverage() {
        let app = launchApp(mode: "caregiver")

        XCTAssertTrue(app.staticTexts["Care Team Console"].waitForExistence(timeout: 8))
        openTab(named: "Shifts", in: app)

        XCTAssertTrue(app.navigationBars["Shift coverage"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["No upcoming shift"].exists)
    }

    @MainActor
    func testCaregiverCanAcknowledgeAResidentRequest() {
        let app = launchApp(mode: "caregiver")

        XCTAssertTrue(app.staticTexts["Care Team Console"].waitForExistence(timeout: 8))
        openTab(named: "Requests", in: app)

        let request = app.staticTexts["When is Beth coming?"]
        XCTAssertTrue(request.waitForExistence(timeout: 8))
        request.tap()

        let acknowledge = app.buttons["Acknowledge request"]
        XCTAssertTrue(acknowledge.waitForExistence(timeout: 5))
        acknowledge.tap()

        XCTAssertTrue(app.textFields["Write a resident-safe response"].waitForExistence(timeout: 5))
        XCTAssertFalse(acknowledge.exists)
    }

    @MainActor
    func testCaregiverLoginRequiresAuthorizedCredentials() {
        let app = launchApp(
            mode: "caregiver",
            environment: [
                "ASKME_SERVICE_ENVIRONMENT": "development",
                "ASKME_UI_TESTING_RESET_SESSION": "1",
                "SUPABASE_URL": "https://login.fixture.invalid",
                "SUPABASE_ANON_KEY": "public-ui-test-key"
            ]
        )

        XCTAssertTrue(app.navigationBars["Care Team"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.textFields["Email"].exists)
        XCTAssertTrue(app.secureTextFields["Password"].exists)
        XCTAssertFalse(app.buttons["Sign in"].isEnabled)
    }

    @MainActor
    private func launchApp(
        mode: String,
        accessibilityTextSize: Bool = false,
        environment: [String: String] = ["ASKME_SERVICE_ENVIRONMENT": "local"]
    ) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-appMode", mode]
        if accessibilityTextSize {
            app.launchArguments += [
                "-UIPreferredContentSizeCategoryName",
                "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge"
            ]
        }
        for (key, value) in environment {
            app.launchEnvironment[key] = value
        }
        app.launchEnvironment["ASKME_UI_TESTING"] = "1"
        app.launch()
        addTeardownBlock { app.terminate() }
        return app
    }

    @MainActor
    private func openTab(named name: String, in app: XCUIApplication) {
        let tab = app.tabBars.buttons[name]
        if tab.waitForExistence(timeout: 2), tab.isHittable {
            tab.tap()
            return
        }

        let more = app.tabBars.buttons["More"]
        XCTAssertTrue(more.waitForExistence(timeout: 3))
        more.tap()

        let overflowItem = app.staticTexts[name]
        XCTAssertTrue(overflowItem.waitForExistence(timeout: 3))
        overflowItem.tap()
    }
}
