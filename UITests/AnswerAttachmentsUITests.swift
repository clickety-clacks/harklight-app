import UIKit
import XCTest

/// Images attached to an answer (offline fixtures, choice notes on): a pasted
/// image becomes a removable thumbnail under the note or written reply, goes
/// with the answer, and shows on the answered card. A grouped request has one
/// set of attachments for its whole answer.
@MainActor
final class AnswerAttachmentsUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    private func launch(_ form: String = "--harklight-test-choice-notes") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", form]
        app.launch()
        return app
    }

    private func openChoicesRequest(in app: XCUIApplication) {
        revealInboxIfHidden(in: app)
        let row = app.descendants(matching: .any)["request-row-choices-01"]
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

    /// Puts one picture on the pasteboard, as copying it from Photos would.
    private func copyImage(_ color: UIColor) {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 48)).image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        }
        UIPasteboard.general.image = image
    }

    /// Paste from the field's edit menu, the way a person pastes.
    private func paste(into field: XCUIElement, in app: XCUIApplication) {
        field.press(forDuration: 1.2)
        let paste = app.menuItems["Paste"].firstMatch
        let pasteButton = app.buttons["Paste"].firstMatch
        if paste.waitForExistence(timeout: 3) {
            paste.tap()
        } else {
            XCTAssertTrue(pasteButton.waitForExistence(timeout: 3), "The field offers Paste for an image.\n\(app.debugDescription)")
            pasteButton.tap()
        }
    }

    private func thumbnails(in app: XCUIApplication) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "request-attachment-"))
    }

    func testAPastedImageGoesWithTheNoteAndShowsOnTheAnsweredCard() {
        let app = launch()
        openChoicesRequest(in: app)
        app.buttons["Approve"].tap()
        let note = app.textFields["request-choice-note-approve"]
        XCTAssertTrue(note.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["request-attach"].exists,
                      "The note offers attachments.\n\(app.debugDescription)")
        XCTAssertFalse(app.descendants(matching: .any)["request-attachments"].exists,
                       "No attachments row until something is attached.\n\(app.debugDescription)")
        note.tap()
        note.typeText("See the marked-up screenshot")

        copyImage(.systemRed)
        paste(into: note, in: app)
        XCTAssertTrue(thumbnails(in: app).firstMatch.waitForExistence(timeout: 10),
                      "A pasted image becomes a thumbnail.\n\(app.debugDescription)")
        XCTAssertEqual(note.value as? String, "See the marked-up screenshot", "The image is not pasted as text.")
        copyImage(.systemBlue)
        paste(into: note, in: app)
        let two = NSPredicate(format: "count == 2")
        expectation(for: two, evaluatedWith: thumbnails(in: app))
        waitForExpectations(timeout: 10)
        capture("note-with-pasted-images")

        // Remove takes one thumbnail away before sending.
        let remove = app.descendants(matching: .any)["request-attachments"].buttons["Remove"].firstMatch
        XCTAssertTrue(remove.exists, app.debugDescription)
        remove.tap()
        expectation(for: NSPredicate(format: "count == 1"), evaluatedWith: thumbnails(in: app))
        waitForExpectations(timeout: 5)

        app.buttons["request-finish"].tap()
        let back = workspaceBackButton(in: app)
        if back.exists && back.isHittable { back.tap() }
        revealInboxIfHidden(in: app)
        let replied = workspaceTab("Replied", in: app)
        XCTAssertTrue(replied.waitForExistence(timeout: 5), app.debugDescription)
        if !replied.isSelected { replied.tap() }
        let row = app.descendants(matching: .any)["request-row-choices-01"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()
        let sending = app.descendants(matching: .any)["request-answer-sending"]
        XCTAssertTrue(sending.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["request-account-answer-files"].waitForExistence(timeout: 5),
                      "The sending answer shows its attached image.\n\(app.debugDescription)")

        let menu = app.buttons["fixture-outcome-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5), app.debugDescription)
        menu.tap()
        let accepted = app.buttons.matching(identifier: "fixture-outcome-ownOperationAccepted").firstMatch
        XCTAssertTrue(accepted.waitForExistence(timeout: 5), app.debugDescription)
        accepted.tap()
        let card = app.descendants(matching: .any)["request-answered"]
        XCTAssertTrue(card.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(app.staticTexts["request-account-answer-note"].label, "See the marked-up screenshot")
        let files = app.descendants(matching: .any)["request-account-answer-files"]
        XCTAssertTrue(files.waitForExistence(timeout: 5), "The answered card shows the attached image.\n\(app.debugDescription)")
        let chip = files.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@",
                                                      "request-account-answer-file-")).firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 5), files.debugDescription)
        expectation(for: NSPredicate(format: "value == %@", "Image preview available"), evaluatedWith: chip)
        waitForExpectations(timeout: 10)
        capture("answered-note-with-image")
    }

    func testAWrittenReplyTakesAPastedImage() {
        let app = launch()
        openChoicesRequest(in: app)
        app.buttons["Other"].firstMatch.tap()
        let editor = app.textViews["request-compatibility-reply-response"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5), app.debugDescription)
        editor.tap()
        editor.typeText("Here is what I mean")
        copyImage(.systemGreen)
        paste(into: editor, in: app)
        XCTAssertTrue(thumbnails(in: app).firstMatch.waitForExistence(timeout: 10),
                      "A pasted image becomes a thumbnail under the reply.\n\(app.debugDescription)")
        XCTAssertEqual(editor.value as? String, "Here is what I mean")
        capture("reply-with-pasted-image")

        // Copied words still paste as words.
        UIPasteboard.general.string = " exactly"
        paste(into: editor, in: app)
        let words = NSPredicate(format: "value CONTAINS %@", "exactly")
        expectation(for: words, evaluatedWith: editor)
        waitForExpectations(timeout: 5)
        XCTAssertEqual(thumbnails(in: app).count, 1, "Pasted text adds no attachment.")
    }

    func testAGroupedAnswerTakesOneSetOfAttachments() {
        let app = launch("--harklight-test-choice-groups")
        revealInboxIfHidden(in: app)
        let row = app.descendants(matching: .any)["request-row-groups-01"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        row.tap()
        let tuesday = app.buttons["request-group-day-choice-tue"]
        XCTAssertTrue(tuesday.waitForExistence(timeout: 5), app.debugDescription)
        let attach = app.descendants(matching: .any).matching(identifier: "request-attach")
        XCTAssertTrue(attach.firstMatch.waitForExistence(timeout: 5),
                      "A grouped request offers attachments.\n\(app.debugDescription)")
        tuesday.tap()
        let dayNote = app.textFields["request-choice-note-day-tue"]
        XCTAssertTrue(dayNote.waitForExistence(timeout: 5), app.debugDescription)
        dayNote.tap()
        dayNote.typeText("Morning if possible")
        copyImage(.systemGreen)
        paste(into: dayNote, in: app)
        XCTAssertTrue(thumbnails(in: app).firstMatch.waitForExistence(timeout: 10),
                      "A pasted image joins the whole answer.\n\(app.debugDescription)")
        XCTAssertEqual(thumbnails(in: app).count, 1)
        XCTAssertEqual(attach.count, 1, "One attach control for the whole answer, not one per question.")
        XCTAssertEqual(dayNote.value as? String, "Morning if possible")

        let park = app.buttons["request-group-place-choice-park"]
        let scroll = app.scrollViews["message-card-scroll"]
        for _ in 0..<6 where !park.isHittable { scroll.swipeUp() }
        park.tap()
        capture("grouped-answer-with-attachment")
        let finish = app.buttons["request-finish"]
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: finish)
        waitForExpectations(timeout: 5)
        finish.tap()

        let menu = app.buttons["fixture-outcome-menu"]
        if !menu.waitForExistence(timeout: 5) {
            let back = workspaceBackButton(in: app)
            if back.exists && back.isHittable { back.tap() }
            revealInboxIfHidden(in: app)
            let replied = workspaceTab("Replied", in: app)
            XCTAssertTrue(replied.waitForExistence(timeout: 5), app.debugDescription)
            if !replied.isSelected { replied.tap() }
            XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
            row.tap()
        }
        XCTAssertTrue(menu.waitForExistence(timeout: 5), app.debugDescription)
        menu.tap()
        let accepted = app.buttons.matching(identifier: "fixture-outcome-ownOperationAccepted").firstMatch
        XCTAssertTrue(accepted.waitForExistence(timeout: 5), app.debugDescription)
        accepted.tap()
        XCTAssertTrue(app.descendants(matching: .any)["request-answered"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(app.descendants(matching: .any)["request-account-answer-group-day-note"].firstMatch.label,
                       "Morning if possible")
        let files = app.descendants(matching: .any)["request-account-answer-files"]
        XCTAssertTrue(files.waitForExistence(timeout: 5), "The grouped answer shows its attachment.\n\(app.debugDescription)")
        let chip = files.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@",
                                                      "request-account-answer-file-")).firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 5), files.debugDescription)
        expectation(for: NSPredicate(format: "value == %@", "Image preview available"), evaluatedWith: chip)
        waitForExpectations(timeout: 10)
        capture("grouped-answered-with-image")
    }
}
