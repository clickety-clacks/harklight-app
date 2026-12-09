import UIKit
import XCTest

/// A grouped request (`attention-client.choice-groups/1`) against the offline
/// fixtures: each question with its own choices and Other, a note on a picked
/// choice, the send checkmark only once every question is answered, and the
/// answered card showing each question's answer. Runs on iPhone and iPad.
@MainActor
final class GroupedChoicesUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-test-choice-groups"]
        app.launch()
        return app
    }

    private func openGroupedRequest(in app: XCUIApplication) {
        let row = app.descendants(matching: .any)["request-row-groups-01"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        row.tap()
        XCTAssertTrue(app.scrollViews["message-card-scroll"].waitForExistence(timeout: 5), app.debugDescription)
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication) {
        let scroll = app.scrollViews["message-card-scroll"]
        var attempts = 0
        while !element.isHittable && attempts < 6 {
            scroll.swipeUp()
            attempts += 1
        }
    }

    func testEveryQuestionMustBeAnsweredBeforeSending() {
        let app = launch()
        openGroupedRequest(in: app)

        let dayQuestion = element("request-group-day-question", in: app)
        let placeQuestion = element("request-group-place-question", in: app)
        XCTAssertTrue(dayQuestion.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(dayQuestion.label, "Which day?")
        XCTAssertTrue(placeQuestion.exists)
        XCTAssertEqual(placeQuestion.label, "Where?")

        let tuesday = app.buttons["request-group-day-choice-tue"]
        let dayOther = app.buttons["request-group-day-choice-harklight:other"]
        let placeOther = app.buttons["request-group-place-choice-elsewhere"]
        XCTAssertTrue(tuesday.exists, app.debugDescription)
        XCTAssertTrue(dayOther.exists, "A question without a written answer still offers Other.\n\(app.debugDescription)")
        XCTAssertEqual(dayOther.label, "Other")
        XCTAssertTrue(placeOther.exists, app.debugDescription)
        XCTAssertEqual(placeOther.label, "Other", "A question's written answer is its Other.")
        XCTAssertGreaterThan(placeQuestion.frame.minY, dayOther.frame.minY, "Questions are shown in order.")
        XCTAssertGreaterThan(dayOther.frame.minY, tuesday.frame.minY, "Other is the question's last choice.")
        capture("grouped-open")

        let finish = app.buttons["request-finish"]
        XCTAssertTrue(finish.exists, app.debugDescription)
        XCTAssertFalse(finish.isEnabled, "Nothing is answered yet.")

        tuesday.tap()
        let dayNote = app.textFields["request-choice-note-day-tue"]
        XCTAssertTrue(dayNote.waitForExistence(timeout: 5), "A picked choice takes a note.\n\(app.debugDescription)")
        XCTAssertFalse(finish.isEnabled, "One question is still unanswered.")
        dayNote.tap()
        dayNote.typeText("Morning if possible")

        scrollTo(placeOther, in: app)
        placeOther.tap()
        let editor = app.textViews["request-input-place-response"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5), "Other opens its text field.\n\(app.debugDescription)")
        XCTAssertFalse(finish.isEnabled, "Other needs text to answer its question.")
        editor.typeText("The library meeting room")
        capture("grouped-answered-draft")
        XCTAssertTrue(finish.waitForEnabled(timeout: 5), "Every question is answered.\n\(app.debugDescription)")
    }

    func testTheAnsweredCardShowsEachQuestionsAnswer() {
        let app = launch()
        openGroupedRequest(in: app)
        let tuesday = app.buttons["request-group-day-choice-tue"]
        XCTAssertTrue(tuesday.waitForExistence(timeout: 5), app.debugDescription)
        tuesday.tap()
        let dayNote = app.textFields["request-choice-note-day-tue"]
        XCTAssertTrue(dayNote.waitForExistence(timeout: 5), app.debugDescription)
        dayNote.tap()
        dayNote.typeText("Morning if possible")
        let park = app.buttons["request-group-place-choice-park"]
        scrollTo(park, in: app)
        park.tap()
        let finish = app.buttons["request-finish"]
        XCTAssertTrue(finish.waitForEnabled(timeout: 5), app.debugDescription)
        finish.tap()

        let menu = app.buttons["fixture-outcome-menu"]
        if !menu.waitForExistence(timeout: 5) {
            // Return to the list when it is a separate screen, then open the request again.
            let back = workspaceBackButton(in: app)
            if back.exists && back.isHittable { back.tap() }
            let replied = workspaceTab("Replied", in: app)
            XCTAssertTrue(replied.waitForExistence(timeout: 5), app.debugDescription)
            if !replied.isSelected { replied.tap() }
            let row = app.descendants(matching: .any)["request-row-groups-01"]
            XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
            row.tap()
        }
        XCTAssertTrue(menu.waitForExistence(timeout: 5), app.debugDescription)
        menu.tap()
        let accepted = app.buttons.matching(identifier: "fixture-outcome-ownOperationAccepted").firstMatch
        XCTAssertTrue(accepted.waitForExistence(timeout: 5), app.debugDescription)
        accepted.tap()

        let card = element("request-answered", in: app)
        XCTAssertTrue(card.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(element("request-account-answer-group-day", in: app).label, "Tuesday")
        XCTAssertEqual(element("request-account-answer-group-day-note", in: app).label, "Morning if possible")
        XCTAssertEqual(element("request-account-answer-group-place", in: app).label, "Park")
        XCTAssertEqual(element("request-account-answer-group-place-question", in: app).label, "Where?")
        capture("grouped-answered-card")
    }

    /// A grouped answer that did not send keeps each question's answer and
    /// can be retried as it was sent.
    func testAFailedGroupedAnswerCanBeRetried() {
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-relay-failed-groups"]
        app.launch()
        // The seeded request keeps the fixture's message id.
        var row = element("request-row-review-01", in: app)
        if !row.waitForExistence(timeout: 5) {
            workspaceTab("Replied", in: app).tap()
            row = element("request-row-review-01", in: app)
        }
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()
        let tuesday = app.buttons["request-group-day-choice-tue"]
        XCTAssertTrue(tuesday.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(tuesday.value as? String, "Did not send", "The sent pick is kept.")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "The library")).firstMatch.exists,
                      "The sent Other text is kept.\n\(app.debugDescription)")
        let retry = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Retry")).firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout: 5), "A failed grouped answer offers Retry.\n\(app.debugDescription)")
        XCTAssertTrue(retry.isEnabled)
        capture("grouped-failed-retry")
    }
}

private extension XCUIElement {
    func waitForEnabled(timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate(format: "isEnabled == true")
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: self)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }
}
