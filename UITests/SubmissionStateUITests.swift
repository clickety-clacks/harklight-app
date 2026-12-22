import XCTest

/// Each answer, No comment and Seen state shows in the control that sent it.
/// Sends use the offline fixture or real operations seeded in an in-memory
/// store. The changed-message copy test uses a projected phase override.
@MainActor
final class SubmissionStateUITests: XCTestCase {
    private let message = "review-01"
    private let hook = "--harklight-test-submission-phase="

    override func setUp() {
        continueAfterFailure = false
    }

    func testPickedChoiceSpinsWhileSendingThenShowsTheAnswer() {
        let app = launch(reset: true)
        openMessage(app)
        app.buttons["Cover A"].tap()
        send(app)
        capture("01-row-sending", app)
        openSentMessage(app)
        XCTAssertTrue(app.buttons["request-finish"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["request-finish"].label, "Sending")
        // From the tap, the picked choice is the answer card, spinning until
        // confirmed; the choices that were not picked have gone.
        assertSettledCard("request-answer-sending", showing: "Cover A", in: app)
        XCTAssertEqual(element("request-answer-sending", in: app).value as? String, "Sending")
        capture("02-choice-sending", app)

        simulate("ownOperationAccepted", app)
        XCTAssertTrue(element("request-answered", in: app).waitForExistence(timeout: 10))
        XCTAssertTrue(element("submission-status-mark", in: app).waitForExistence(timeout: 5))
        assertSettledCard("request-answered", showing: "Cover A", in: app)
        XCTAssertNoStatusText(app)
        app.scrollViews["message-card-scroll"].swipeDown()
        capture("03-choice-confirmed", app)
    }

    func testPickedChoiceReachesTheAnswerWithReducedMotion() {
        let app = launch(reset: true, reduceMotion: true)
        openMessage(app)
        app.buttons["Cover A"].tap()
        send(app)
        openSentMessage(app)
        assertSettledCard("request-answer-sending", showing: "Cover A", in: app)
        simulate("ownOperationAccepted", app)
        XCTAssertTrue(element("request-answered", in: app).waitForExistence(timeout: 10))
        assertSettledCard("request-answered", showing: "Cover A", in: app)
        capture("03-choice-confirmed-reduced-motion", app)
    }

    /// The answer returns an iPhone to the list once its card has morphed in,
    /// even for a message opened, closed with Back and opened again. A wide
    /// screen keeps the message and its card open.
    func testReopenedMessageReturnsToTheListOnceItsAnswerCardShows() {
        XCUIDevice.shared.orientation = isPad ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-ui-diagnostics"]
        app.launch()
        openMessage(app)
        let card = app.scrollViews["message-card-scroll"]
        let back = workspaceBackButton(in: app)
        let singlePane = back.exists && back.isHittable
        if singlePane {
            back.tap()
            XCTAssertTrue(card.waitForNonExistence(timeout: 5), app.debugDescription)
        } else {
            // Side by side, open another message so the first one opens again.
            element("request-row-facilities-01", in: app).tap()
            XCTAssertTrue(app.buttons["Cover A"].waitForNonExistence(timeout: 5), app.debugDescription)
        }
        openMessage(app)
        let choice = app.buttons["Cover A"]
        XCTAssertTrue(choice.waitForExistence(timeout: 5), app.debugDescription)
        choice.tap()
        let finish = app.buttons["request-finish"]
        XCTAssertTrue(finish.waitForExistence(timeout: 5))
        XCTAssertTrue(finish.isEnabled, app.debugDescription)
        finish.tap()

        let diagnostics = element("inbox-ui-diagnostics", in: app)
        let morphCompleted = NSPredicate(format: "label CONTAINS %@",
                                         "detail.answerMorphCompleted returnsToList=\(singlePane)")
        let completion = XCTNSPredicateExpectation(predicate: morphCompleted, object: diagnostics)
        XCTAssertEqual(XCTWaiter.wait(for: [completion], timeout: 5), .completed,
                       "The answer card morphs in. \(diagnostics.label)")
        if singlePane {
            XCTAssertTrue(card.waitForNonExistence(timeout: 5),
                          "Once the card has shown, the reopened message returns to the list.")
            XCTAssertTrue(workspaceTab("Inbox", in: app).waitForExistence(timeout: 5), app.debugDescription)
        } else {
            XCTAssertTrue(element("request-answer-sending", in: app).waitForExistence(timeout: 5),
                          app.debugDescription)
            XCTAssertTrue(card.exists, "A wide screen keeps the answered message open.")
        }
    }

    func testFailedChoiceShowsRetryInThePickedChoice() {
        // A real definitively failed answer (Cover A), seeded through the store.
        let app = launchSeeded("--harklight-test-relay-failed-choice")
        openSentMessage(app)
        XCTAssertTrue(element("request-choice-retry", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Cover B"].isEnabled, "Other choices can be picked again.")
        XCTAssertNoStatusText(app)
        // The failure shows once: one circled mark and one Retry, in the picked choice.
        let message = app.scrollViews["message-card-scroll"]
        // The Retry text sits inside the choice button, which carries the same
        // identifier; count the text element so one visible Retry counts once.
        XCTAssertEqual(app.staticTexts.matching(identifier: "request-choice-retry").count, 1, "Exactly one Retry.")
        XCTAssertEqual(failureMarks(in: message), 1, "Exactly one circled mark.")
        capture("04-choice-failed", app)
    }

    func testFailedReplyIsLockedWithEditAndRetry() {
        let app = launch(reset: true)
        openMessage(app)
        let note = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Send a note")).firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 5))
        note.tap()
        Thread.sleep(forTimeInterval: 1)
        app.typeText(SubmissionText.reply)
        send(app)
        capture("05-reply-row-sending", app)
        openSentMessage(app)
        XCTAssertEqual(app.buttons["request-finish"].label, "Sending")
        // The written reply is the answer card from the tap; its editor has gone.
        assertSettledCard("request-answer-sending", showing: SubmissionText.reply, in: app)
        capture("06-reply-sending", app)
        simulate("ownOperationAccepted", app)
        let confirmed = element("request-answered", in: app)
        XCTAssertTrue(confirmed.waitForExistence(timeout: 5))
        XCTAssertTrue(confirmed.descendants(matching: .any)["submission-status-mark"].exists)
        assertSettledCard("request-answered", showing: SubmissionText.reply, in: app)
        capture("06-reply-confirmed", app)

        // A real definitively failed written reply, seeded through the store.
        app.terminate()
        let failed = launchSeeded("--harklight-test-relay-failed-reply")
        openSentMessage(failed)
        XCTAssertTrue(failed.buttons["request-reply-retry"].waitForExistence(timeout: 5))
        XCTAssertTrue(failed.buttons["request-reply-edit"].exists)
        XCTAssertTrue(failed.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Avenida")).firstMatch
            .exists, "The failed text shows locked until Edit.")
        XCTAssertFalse(failed.textViews.matching(NSPredicate(format: "value CONTAINS %@", "Avenida")).firstMatch
            .exists, "The failed text is not in an editable field.")
        XCTAssertNoStatusText(failed)
        // Bring the failed reply card into view before capturing it.
        let replyCard = element("request-input-review-response-card", in: failed)
        XCTAssertTrue(replyCard.waitForExistence(timeout: 5), failed.debugDescription)
        let scroll = failed.scrollViews["message-card-scroll"]
        for _ in 0..<8 where !(replyCard.isHittable && failed.buttons["request-reply-retry"].isHittable) {
            scroll.swipeUp()
        }
        XCTAssertTrue(replyCard.isHittable, "The failed reply card is on screen.")
        XCTAssertTrue(failed.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Avenida")).firstMatch
            .isHittable, "The locked sent text is visible.")
        XCTAssertTrue(failed.buttons["request-reply-retry"].isHittable, "Retry is visible.")
        XCTAssertTrue(failed.buttons["request-reply-edit"].isHittable, "Edit is visible.")
        // The failure shows once, in the card's row with Edit: one circled mark and
        // one Retry, and no second Retry in the card's title row.
        XCTAssertEqual(count("request-reply-retry", in: failed), 1, "Exactly one Retry control.")
        XCTAssertEqual(count("request-choice-retry", in: failed), 0, "No Retry in the card's title row.")
        XCTAssertEqual(failureMarks(in: replyCard), 1, "Exactly one circled mark on the card.")
        capture("07-reply-failed", failed)
    }

    func testNoCommentSpinsWhileSendingAndOffersRetryWhenItFails() {
        let app = launch(reset: true)
        openMessage(app)
        let noComment = app.buttons["request-no-comment"]
        let card = app.scrollViews["message-card-scroll"]
        for _ in 0..<4 where !noComment.isHittable { card.swipeUp() }
        noComment.tap()
        send(app)
        openSentMessage(app)
        for _ in 0..<4 where !noComment.isHittable { card.swipeUp() }
        capture("08-no-comment-sending", app)

        simulate("ownOperationAccepted", app)
        XCTAssertTrue(element("request-no-comment-status", in: app).waitForExistence(timeout: 5))
        capture("09-no-comment-sent", app)

        app.terminate()
        let failed = launchSeeded("--harklight-test-relay-failed-no-comment")
        openSentMessage(failed)
        let failedControl = failed.buttons["request-no-comment"]
        let failedCard = failed.scrollViews["message-card-scroll"]
        for _ in 0..<4 where !failedControl.isHittable { failedCard.swipeUp() }
        XCTAssertEqual(failedControl.value as? String, "Did not send")
        XCTAssertTrue(element("request-choice-retry", in: failed).waitForExistence(timeout: 5))
        XCTAssertNoStatusText(failed)
        capture("09-no-comment-failed", failed)
    }

    func testClosedMessageReturnsTheControlsWithoutRetry() {
        let app = launch(reset: true)
        openMessage(app)
        app.buttons["Cover A"].tap()
        send(app)
        openSentMessage(app)
        simulate("cleared", app)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(element("request-choice-retry", in: app).exists)
        XCTAssertFalse(app.buttons["Retry"].exists)
        app.scrollViews["message-card-scroll"].swipeDown()
        capture("10-closed", app)
    }

    func testChangedMessageShowsOneLine() {
        let app = launch(reset: true, phase: "answer:refusedChanged")
        openMessage(app)
        XCTAssertTrue(app.staticTexts["This message changed. Answer again."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Retry"].exists)
        capture("11-changed", app)
    }

    func testSeenShowsPendingConfirmedAndFailedOperationsWithReducedMotion() {
        let pending = launchSeeded("--harklight-test-relay-seen-pending", reduceMotion: true)
        openInformation(pending)
        let control = pending.buttons["request-seen-action"]
        XCTAssertTrue(control.waitForExistence(timeout: 5))
        XCTAssertFalse(control.isEnabled)
        XCTAssertNoStatusText(pending)
        capture("12-seen-sending-reduced-motion", pending)
        pending.terminate()

        let confirmed = launchSeeded("--harklight-test-relay-seen-confirmed", reduceMotion: true)
        openInformation(confirmed)
        // A seen item carries no mark: the Seen control goes away.
        XCTAssertFalse(element("request-seen-confirmation", in: confirmed).exists)
        XCTAssertFalse(confirmed.buttons["request-seen-action"].exists)
        XCTAssertFalse(confirmed.buttons["request-finish-seen"].exists)
        XCTAssertNoStatusText(confirmed)
        capture("13-seen-sent-reduced-motion", confirmed)
        confirmed.terminate()

        let failed = launchSeeded("--harklight-test-relay-seen-failed", reduceMotion: true)
        openInformation(failed)
        let retry = failed.buttons["request-seen-action"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        XCTAssertEqual(retry.label, "Retry Seen")
        XCTAssertEqual(retry.value as? String, "Did not send")
        XCTAssertTrue(retry.isEnabled)
        XCTAssertNoStatusText(failed)
        capture("14-seen-failed-reduced-motion", failed)
    }

    // MARK: - Unconfirmed delivery mark

    /// A normal send never shows the unconfirmed-delivery question mark: not
    /// the moment it is tapped, not while it is in flight, not once accepted.
    /// Seen is tapped in a real store with no connection, so it stays in flight.
    func testSeenInFlightNeverShowsTheUnconfirmedQuestionMark() {
        let app = launchSeeded("--harklight-test-relay-seen-available")
        openInformation(app)
        let seen = app.buttons["request-finish-seen"]
        XCTAssertTrue(seen.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(seen.isEnabled, app.debugDescription)
        XCTAssertFalse(unconfirmedMark(in: app).exists)
        seen.tap()
        assertNoUnconfirmedMark(in: app, for: 4)
        // A single-pane layout returns to the list after Seen, and an in-flight
        // Seen is hidden from the lists, so the detail is checked where it stays.
        if app.scrollViews["message-card-scroll"].exists {
            XCTAssertEqual(app.buttons["request-finish-seen"].value as? String, "Sending",
                           "The Seen check itself shows the send.")
            assertNoUnconfirmedMark(in: app, for: 3)
        }
        capture("15-seen-in-flight-no-question-mark", app)
    }

    func testChoiceInFlightAndAcceptedNeverShowsTheUnconfirmedQuestionMark() {
        let app = launch(reset: true)
        openMessage(app)
        app.buttons["Cover A"].tap()
        let finish = app.buttons["request-finish"]
        XCTAssertTrue(finish.waitForExistence(timeout: 5))
        finish.tap()
        assertNoUnconfirmedMark(in: app, for: 3)
        openSentMessage(app)
        XCTAssertEqual(app.buttons["request-finish"].label, "Sending")
        assertNoUnconfirmedMark(in: app, for: 2)
        capture("16-choice-in-flight-no-question-mark", app)
        simulate("ownOperationAccepted", app)
        XCTAssertTrue(element("request-answered", in: app).waitForExistence(timeout: 10))
        XCTAssertTrue(element("submission-status-mark", in: app).waitForExistence(timeout: 5),
                      "The accepted answer shows its check, not a question mark.")
        assertNoUnconfirmedMark(in: app, for: 2)
    }

    func testReplyInFlightAndAcceptedNeverShowsTheUnconfirmedQuestionMark() {
        let app = launch(reset: true)
        openMessage(app)
        let note = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Send a note")).firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 5))
        note.tap()
        Thread.sleep(forTimeInterval: 1)
        app.typeText("Book the Avenida, and ask for a quiet room")
        let finish = app.buttons["request-finish"]
        XCTAssertTrue(finish.waitForExistence(timeout: 5))
        XCTAssertTrue(finish.isEnabled, app.debugDescription)
        finish.tap()
        assertNoUnconfirmedMark(in: app, for: 3)
        openSentMessage(app)
        XCTAssertEqual(app.buttons["request-finish"].label, "Sending")
        assertNoUnconfirmedMark(in: app, for: 2)
        simulate("ownOperationAccepted", app)
        XCTAssertTrue(element("request-answered", in: app).waitForExistence(timeout: 10))
        assertNoUnconfirmedMark(in: app, for: 2)
    }

    /// A send whose outcome the server never confirmed keeps its signal.
    func testUnconfirmedDeliveryStillShowsTheQuestionMark() {
        let app = launch(reset: true)
        openMessage(app)
        app.buttons["Cover A"].tap()
        send(app)
        openSentMessage(app)
        simulate("answerOutcomeUnconfirmed", app)
        let mark = unconfirmedMark(in: app)
        let card = app.scrollViews["message-card-scroll"]
        XCTAssertTrue(mark.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<4 where !mark.isHittable { card.swipeUp() }
        XCTAssertEqual(mark.value as? String, "Submission unconfirmed · saved draft retained")
        XCTAssertFalse(element("submission-status-mark", in: app).exists,
                       "An unconfirmed answer is not shown as sent.")
        capture("17-unconfirmed-delivery-question-mark", app)
    }

    private func unconfirmedMark(in app: XCUIApplication) -> XCUIElement {
        app.buttons["request-unconfirmed-answer"]
    }

    /// Checks repeatedly, from right now, that the mark never appears.
    private func assertNoUnconfirmedMark(in app: XCUIApplication, for seconds: TimeInterval,
                                         file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(seconds)
        var checks = 0
        repeat {
            checks += 1
            if unconfirmedMark(in: app).exists {
                capture("unexpected-question-mark", app)
                XCTFail("The unconfirmed-delivery question mark appeared on check \(checks).",
                        file: file, line: line)
                return
            }
        } while Date() < deadline
    }

    // MARK: - Steps

    private enum SubmissionText {
        static let reply = "Book the Avenida, and ask for a quiet room"
    }

    /// The answer area once the morph has settled: exactly one card, showing
    /// the answer once, with none of the controls it grew from left behind.
    private func assertSettledCard(_ identifier: String, showing answer: String, in app: XCUIApplication,
                                   file: StaticString = #filePath, line: UInt = #line) {
        let card = element(identifier, in: app)
        XCTAssertTrue(card.waitForExistence(timeout: 5), app.debugDescription, file: file, line: line)
        XCTAssertEqual(count(identifier, in: app), 1, "One answer card.", file: file, line: line)
        for other in ["request-answer-sending", "request-answered"] where other != identifier {
            XCTAssertEqual(count(other, in: app), 0, "No second card left behind.", file: file, line: line)
        }
        let message = app.scrollViews["message-card-scroll"]
        XCTAssertEqual(message.staticTexts.matching(NSPredicate(format: "label == %@", answer)).count, 1,
                       "The answer shows once.", file: file, line: line)
        XCTAssertTrue(card.staticTexts[answer].exists, "The card shows the answer.", file: file, line: line)
        for choice in ["Cover A", "Cover B"] {
            XCTAssertFalse(message.buttons[choice].exists, "The choices have gone.", file: file, line: line)
        }
        XCTAssertEqual(message.textViews.matching(NSPredicate(format: "identifier BEGINSWITH %@ OR identifier BEGINSWITH %@",
                                                              "request-input-", "request-compatibility-")).count,
                       0, "No reply field is left.", file: file, line: line)
    }

    private func launch(reset: Bool, phase: String? = nil, reduceMotion: Bool = false) -> XCUIApplication {
        XCUIDevice.shared.orientation = isPad ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launchArguments = [reset ? "--reset-attention-fixture" : "--attention-fixture"] +
            (phase.map { [hook + message + ":" + $0] } ?? []) +
            (reduceMotion ? ["--harklight-test-reduce-motion-on"] : [])
        app.launch()
        // The message row, not Settings: iPad landscape keeps Settings out of the Inbox toolbar.
        XCTAssertTrue(element("request-row-" + message, in: app).waitForExistence(timeout: 20), app.debugDescription)
        return app
    }

    /// Launches with a debug seed that records a real failed answer for this
    /// message in an in-memory store; nothing connects anywhere.
    private func launchSeeded(_ argument: String, reduceMotion: Bool = false) -> XCUIApplication {
        XCUIDevice.shared.orientation = isPad ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launchArguments = [argument] + (reduceMotion ? ["--harklight-test-reduce-motion-on"] : [])
        app.launch()
        let initialControl = argument.hasPrefix("--harklight-test-relay-seen-")
            ? app.buttons["request-heading"] : element("request-row-" + message, in: app)
        XCTAssertTrue(initialControl.waitForExistence(timeout: 20), app.debugDescription)
        return app
    }

    private func count(_ identifier: String, in app: XCUIApplication) -> Int {
        app.descendants(matching: .any).matching(identifier: identifier).count
    }

    /// Circled failure marks ("Did not send") inside one part of the screen.
    private func failureMarks(in scope: XCUIElement) -> Int {
        scope.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Did not send")).count
    }

    /// A failed send shows only its mark and Retry, with no status words.
    private func XCTAssertNoStatusText(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        for word in ["Sending", "Sent", "Not sent", "Pending", "Answered", "Answer accepted", "Answer not delivered"] {
            XCTAssertFalse(app.staticTexts[word].exists, "No \(word) label.", file: file, line: line)
        }
    }

    private func openMessage(_ app: XCUIApplication) {
        let row = element("request-row-" + message, in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        row.tap()
        XCTAssertTrue(app.scrollViews["message-card-scroll"].waitForExistence(timeout: 10))
    }

    /// A sent message may have moved to Replied; on iPhone sending returns
    /// to the list.
    private func openSentMessage(_ app: XCUIApplication) {
        if app.scrollViews["message-card-scroll"].exists && app.buttons["request-finish"].exists { return }
        var row = element("request-row-" + message, in: app)
        if !row.waitForExistence(timeout: 2) {
            workspaceTab("Replied", in: app).tap()
            row = element("request-row-" + message, in: app)
        }
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()
        XCTAssertTrue(app.scrollViews["message-card-scroll"].waitForExistence(timeout: 10))
    }

    private func openInformation(_ app: XCUIApplication) {
        // Pending Seen is hidden from Inbox; the seed opens its message detail.
        let heading = app.buttons["request-heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(heading.label, "Schedule reminder")
        XCTAssertTrue(app.scrollViews["message-card-scroll"].waitForExistence(timeout: 5))
    }

    private func send(_ app: XCUIApplication) {
        let finish = app.buttons["request-finish"]
        XCTAssertTrue(finish.waitForExistence(timeout: 5))
        XCTAssertTrue(finish.isEnabled, app.debugDescription)
        finish.tap()
        Thread.sleep(forTimeInterval: 1.5)
    }

    private func simulate(_ scenario: String, _ app: XCUIApplication) {
        let outcome = app.buttons["fixture-outcome-menu"]
        XCTAssertTrue(outcome.waitForExistence(timeout: 5), app.debugDescription)
        let card = app.scrollViews["message-card-scroll"]
        for _ in 0..<4 where !outcome.isHittable { card.swipeUp() }
        outcome.tap()
        let choice = app.buttons.matching(identifier: "fixture-outcome-" + scenario).firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 5))
        choice.tap()
    }

    private func element(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private func capture(_ name: String, _ app: XCUIApplication) {
        Thread.sleep(forTimeInterval: 1.2)
        let shot = app.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let directory = ProcessInfo.processInfo.environment["HL_CAPTURE_DIR"] else { return }
        let url = URL(fileURLWithPath: directory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: url.appendingPathComponent(name + ".png"))
    }
}
