import UIKit
import XCTest

/// Choices plus Other, and a note on any choice (`features.choice_notes`),
/// against the offline fixtures. `--harklight-test-choice-notes` turns the
/// feature on, as for a Server that advertises it, and adds one request as an
/// older sender wrote it: two choices and a Reply.
@MainActor
final class ChoiceNotesUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        // Start upright: a failed landscape test must not leave the next one in landscape.
        XCUIDevice.shared.orientation = .portrait
    }

    private func launch(notes: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture"] + (notes ? ["--harklight-test-choice-notes"] : [])
        app.launch()
        return app
    }

    private func openChoicesRequest(in app: XCUIApplication) {
        // Landscape, regular width and iPad portrait may start with the native sidebar hidden.
        revealInboxIfHidden(in: app)
        let row = app.descendants(matching: .any)["request-row-choices-01"]
        // A short landscape sidebar can leave the row below the fold, where the list has not loaded it.
        let list = app.collectionViews.firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<4 where !row.exists { list.swipeUp() }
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

    func testChoicesEndWithOtherAndTheChosenChoiceTakesANote() {
        let app = launch()
        openChoicesRequest(in: app)
        let approve = app.buttons["Approve"]
        let decline = app.buttons["Decline"]
        let other = app.buttons["Other"].firstMatch
        XCTAssertTrue(approve.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(decline.exists)
        XCTAssertTrue(other.exists, "The sender's Reply is shown as Other.\n\(app.debugDescription)")
        XCTAssertFalse(app.buttons["Reply"].exists, "No separate Reply is offered beside the choices.")
        XCTAssertGreaterThan(other.frame.minY, decline.frame.minY, "Other is the last choice.")
        XCTAssertTrue(app.buttons["request-no-comment"].exists, "No comment stays its own action.")
        XCTAssertFalse(app.textFields["request-choice-note-approve"].exists, "No note field before a choice is picked.")
        capture("choices-and-other")

        approve.tap()
        let note = app.textFields["request-choice-note-approve"]
        XCTAssertTrue(note.waitForExistence(timeout: 5), "Picking a choice reveals its note field.\n\(app.debugDescription)")
        XCTAssertTrue(app.buttons["request-finish"].isEnabled, "A note is optional.")
        note.tap()
        note.typeText("Only if it ships Friday")
        capture("choice-with-note-field")

        decline.tap()
        XCTAssertFalse(app.textFields["request-choice-note-approve"].exists, "A note belongs to its own choice.")
        XCTAssertTrue(app.textFields["request-choice-note-decline"].waitForExistence(timeout: 5))

        other.tap()
        let editor = app.textViews["request-compatibility-reply-response"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5), "Other opens a text field.\n\(app.debugDescription)")
        XCTAssertFalse(app.textFields["request-choice-note-decline"].exists)
        capture("other-text-field")
    }

    func testAChoiceAnsweredWithANoteShowsTheNoteUnderTheChoice() {
        let app = launch()
        openChoicesRequest(in: app)
        app.buttons["Approve"].tap()
        let note = app.textFields["request-choice-note-approve"]
        XCTAssertTrue(note.waitForExistence(timeout: 5), app.debugDescription)
        note.tap()
        note.typeText("Only if it ships Friday")
        let finish = app.buttons["request-finish"]
        XCTAssertTrue(finish.isEnabled, app.debugDescription)
        finish.tap()

        // Return to the list when it is a separate screen, then open the answered request.
        let back = workspaceBackButton(in: app)
        if back.exists && back.isHittable { back.tap() }
        // Where the split shows the message alone, reopen its list.
        revealInboxIfHidden(in: app)
        let replied = workspaceTab("Replied", in: app)
        XCTAssertTrue(replied.waitForExistence(timeout: 5), app.debugDescription)
        if !replied.isSelected { replied.tap() }
        let row = app.descendants(matching: .any)["request-row-choices-01"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()
        // While it sends, the picked choice is the answer card, spinning (#751).
        let sending = app.descendants(matching: .any)["request-answer-sending"]
        XCTAssertTrue(sending.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(sending.value as? String, "Sending")
        XCTAssertEqual(sending.staticTexts["request-account-answer"].label, "Approve",
                       "The Sending card shows the picked choice.\n\(sending.debugDescription)")
        // The fixture's choices: Approve, Decline, and its Reply shown as Other.
        for choice in ["approve", "decline", "reply"] {
            XCTAssertFalse(app.buttons["request-choice-\(choice)"].exists,
                           "Every choice gives way to the card, not only the picked one (#751).\n\(app.debugDescription)")
        }
        XCTAssertFalse(app.staticTexts["Sending"].exists)
        capture("choice-with-note-sending")

        var menu = app.buttons["fixture-outcome-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5), app.debugDescription)
        menu.tap()
        let accepted = app.buttons.matching(identifier: "fixture-outcome-ownOperationAccepted").firstMatch
        XCTAssertTrue(accepted.waitForExistence(timeout: 5), app.debugDescription)
        accepted.tap()
        menu = app.buttons["fixture-outcome-menu"]

        let card = app.descendants(matching: .any)["request-answered"]
        XCTAssertTrue(card.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(app.staticTexts["request-account-answer"].label, "Approve")
        XCTAssertEqual(app.staticTexts["request-account-answer-note"].label, "Only if it ships Friday",
                       "The note shows under the chosen label.")
        capture("answered-choice-with-note")
    }

    /// The same open request in landscape, for the layout screenshots (iPhone landscape; iPad).
    func testChoicesAndNoteFitInLandscape() {
        XCUIDevice.shared.orientation = .landscapeLeft
        // A teardown block runs even when a failed assertion stops the test; a defer may not.
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        let app = launch()
        openChoicesRequest(in: app)
        let approve = app.buttons["Approve"]
        XCTAssertTrue(approve.waitForExistence(timeout: 5), app.debugDescription)
        approve.tap()
        let note = app.textFields["request-choice-note-approve"]
        XCTAssertTrue(note.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["Other"].firstMatch.exists)
        XCTAssertEqual(note.label, "Add a note")
        capture("choices-note-landscape")
    }
}
