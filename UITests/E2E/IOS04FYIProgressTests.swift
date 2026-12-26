import XCTest

/// IOS-04: progress from arrival to dismissal, a message replaced by a newer
/// one, and a message the agent withdraws (area: fyi-progress).
@MainActor
final class IOS04FYIProgressTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testMessageBylineUsesTheSendingAgentName() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("shared-byline")
        let names: [String?] = ["Garden Planner", "Budget Reviewer", nil]
        let messages = try names.enumerated().map { index, name in
            try agent.send("request", title: "Sender byline \(index + 1)",
                           extra: ["--choice", "Proceed"] + (name.map { ["--display-name", $0] } ?? []))
        }

        let phone = E2EApp()
        phone.launch()
        try phone.join(driver: driver, invitation: try driver.invitation(), deviceName: "Byline \(driver.run)")
        let card = phone.app.scrollViews["message-card-scroll"]
        for (message, name) in zip(messages, names) {
            try phone.open(titled: message.title)
            let byline = card.staticTexts["message-sender-byline"].firstMatch
            XCTAssertTrue(byline.waitForExistence(timeout: E2EApp.timeout))
            let parts = byline.label.components(separatedBy: " · ")
            XCTAssertEqual(parts.first, name ?? agent.senderID)
            XCTAssertEqual(parts.count, 2, "The byline shows the sender and timestamp")
            XCTAssertTrue(card.buttons["copy-message-id"].exists)
            phone.goBack()
        }

        // A grouped FYI card shows a sender once: a later FYI from the same
        // sender as the one above leaves the sender out, a different sender
        // shows again, and a lone FYI keeps its sender.
        let snippets = ["Newest grouped snippet", "Repeated sender snippet", "Changed sender snippet", "Returning sender snippet"]
        let earliest = try agent.send("fyi", title: "Grouped FYI earliest", body: snippets[3],
                                      extra: ["--display-name", "Garden Planner"])
        guard let thread = E2EUIAgent.find(earliest.raw, "thread") else {
            throw XCTSkip("does not apply: this Server gives a message no thread of its own")
        }
        let first = try agent.send("fyi", title: "Grouped FYI one", body: snippets[2],
                                   extra: ["--display-name", "Budget Reviewer", "--thread", thread])
        let second = try agent.send("fyi", title: "Grouped FYI two", body: snippets[1],
                                    extra: ["--display-name", "Garden Planner", "--thread", thread])
        let third = try agent.send("fyi", title: "Grouped FYI three", body: snippets[0],
                                   extra: ["--display-name", "Garden Planner", "--thread", thread])
        let lone = try agent.send("fyi", title: "Lone FYI", extra: ["--display-name", "Garden Planner"])
        // Newest first: the lone card, then Garden, Garden, Budget, Garden.
        let loneRow = phone.fyiRow(lone)
        let sentRows = [third, second, first, earliest]
        let list = phone.app.collectionViews["fyi-list"]
        let rows = sentRows.map { sent in
            phone.app.collectionViews["fyi-list"].descendants(matching: .any)
                .matching(identifier: "fyi-row-\(sent.itemID)")
                .matching(NSPredicate(format: "label CONTAINS %@", sent.title)).firstMatch
        }
        for row in rows.prefix(2) {
            XCTAssertTrue(row.waitForExistence(timeout: E2EApp.timeout), phone.app.debugDescription)
        }
        phone.attachScreen("fyi-group-sender-once")
        XCTAssertTrue(loneRow.label.contains("Garden Planner"), "A lone FYI shows its sender: \(loneRow.label)")
        XCTAssertTrue(rows[0].label.contains("Garden Planner"), "The card's first FYI shows its sender: \(rows[0].label)")
        XCTAssertFalse(rows[1].label.contains("Garden Planner"),
                       "The same sender as the FYI above isn't repeated: \(rows[1].label)")
        // On a phone the card's last FYI can sit below the fold.
        for _ in 0..<4 where !rows[2].exists { phone.app.collectionViews["fyi-list"].swipeUp() }
        XCTAssertTrue(rows[2].waitForExistence(timeout: E2EApp.timeout), phone.app.debugDescription)
        phone.attachScreen("fyi-group-sender-changes")
        XCTAssertTrue(rows[2].label.contains("Budget Reviewer"), "A different sender shows: \(rows[2].label)")

        // Each FYI retains its own time, unread dot and snippet, including
        // the row whose repeated sender header has been omitted.
        for (index, row) in rows.enumerated() {
            if index < 2 {
                for _ in 0..<4 where !row.exists { list.swipeDown() }
            } else {
                for _ in 0..<4 where !row.exists { list.swipeUp() }
            }
            XCTAssertTrue(row.waitForExistence(timeout: E2EApp.timeout), phone.app.debugDescription)
            XCTAssertNotNil(row.label.range(of: #"\d{1,2}:\d{2}"#, options: .regularExpression),
                            "Every FYI keeps its timestamp: \(row.label)")
            // SwiftUI exposes the dot beside the heading under the row's
            // identifier, as in the Seen swipe journey.
            let parts = list.descendants(matching: .any)
                .matching(identifier: "fyi-row-\(sentRows[index].itemID)")
            let unread = NSPredicate(format: "label == 'Unseen' OR label ENDSWITH ', Unseen' OR label CONTAINS ', Unseen,'")
            XCTAssertTrue(parts.matching(unread).firstMatch.exists,
                          "Every newly arrived FYI keeps its unread dot, including repeated-sender rows.")
            let snippet = list.textViews.matching(
                NSPredicate(format: "value CONTAINS %@", snippets[index])).firstMatch
            for _ in 0..<4 where !snippet.exists { list.swipeUp() }
            XCTAssertTrue(snippet.exists, "Every FYI keeps its own snippet. \(phone.app.debugDescription)")
        }
        XCTAssertTrue(rows[3].label.contains("Garden Planner"),
                      "A sender returning after a different sender shows its header again.")
        phone.attachScreen("fyi-group-retained-metadata-and-returning-sender")
    }

    func testProgressSupersedeAndRetract() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("ios04-bot")
        let progress = try agent.send("progress", title: "IOS-04 progress",
                                      extra: ["--progress", "30", "--progress-stage", "Build"])
        let original = try agent.send("request", title: "IOS-04 original", extra: ["--choice", "Proceed"])
        let withdrawn = try agent.send("request", title: "IOS-04 withdrawn", extra: ["--choice", "Proceed"])

        let phone = E2EApp()
        phone.launch()
        try phone.join(driver: driver, invitation: try driver.invitation(), deviceName: "IOS-04 \(driver.run)")
        let app = phone.app

        let entry = app.buttons["inbox-progress"].firstMatch
        let progressPage = entry.waitForExistence(timeout: 10)
        if progressPage { phone.tapScrolling(entry) }
        let bar = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "progress-bar-")).firstMatch
        if progressPage {
            XCTAssertTrue(bar.waitForExistence(timeout: E2EApp.timeout), "the Progress page shows the bar")
            XCTAssertTrue(bar.staticTexts[progress.title].exists, "the Progress page shows the sent message")
        } else {
            XCTAssertNotNil(phone.row(titled: progress.title), "the progress message arrives")
        }

        let session = try XCTUnwrap(E2EUIAgent.find(progress.raw, "session") ?? E2EUIAgent.find(progress.raw, "session_id"),
                                    "the progress send returned its session")
        try agent.run(["progress", "--session", session, "--request", progress.itemID, "--percent", "70", "--stage", "Verify"])

        if progressPage {
            XCTAssertTrue(bar.staticTexts["70% · Verify"].waitForExistence(timeout: E2EApp.timeout),
                          "the Progress page shows the new stage")
            let clear = bar.buttons["Clear \(progress.title)"]
            XCTAssertTrue(clear.waitForExistence(timeout: 10), "the Progress bar can be cleared")
            clear.tap()
            XCTAssertTrue(app.staticTexts["progress-empty-prompt"].waitForExistence(timeout: E2EApp.timeout),
                          "clearing the last bar shows the Progress help")
            XCTAssertFalse(bar.exists, "the cleared progress leaves the page")
            phone.goBack()
        } else {
            let updated = app.descendants(matching: .any).matching(NSPredicate(
                format: "identifier BEGINSWITH %@ AND label CONTAINS %@ AND label CONTAINS %@",
                "progress-row-", progress.title, "Verify")).firstMatch
            XCTAssertTrue(updated.waitForExistence(timeout: E2EApp.timeout), "the progress row shows the new stage")
            let row = try XCTUnwrap(phone.row(titled: progress.title))
            row.swipeLeft()
            let dismiss = app.buttons["progress-dismiss"].firstMatch
            XCTAssertTrue(dismiss.waitForExistence(timeout: 10), "a progress row offers Dismiss")
            dismiss.tap()
            let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: row)
            XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: E2EApp.timeout), .completed,
                           "the dismissed progress leaves the Inbox")
        }

        // A newer message replaces the original: the new one links back to it.
        XCTAssertNotNil(phone.row(titled: original.title), "the original arrives")
        let replacement = try agent.send("request", title: "IOS-04 replacement",
                                         extra: ["--choice", "Proceed", "--supersedes", original.itemID])
        try phone.open(titled: replacement.title)
        // The link is named by the original's message id; following it opens the original.
        let link = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "request-supersedes-")).firstMatch
        try eventually("the replacement links to what it replaces") {
            if link.exists { return true }
            app.scrollViews["message-card-scroll"].swipeUp()
            return link.exists
        }
        phone.attachScreen("supersedes-link")
        phone.tapScrolling(link)
        let originalTitle = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", original.title)).firstMatch
        XCTAssertTrue(originalTitle.waitForExistence(timeout: E2EApp.timeout), "the link opens the message it replaces")
        phone.goBack()

        // The agent withdraws a message: the app marks it retracted.
        XCTAssertNotNil(phone.row(titled: withdrawn.title), "the message to be withdrawn arrives")
        try agent.run(["retract", "--item-id", withdrawn.itemID])
        // Retracted messages are gathered under a Retracted heading; the row says Retracted.
        let section = app.buttons["inbox-retracted-section"]
        let anyRow = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "request-row-", withdrawn.title)).firstMatch
        let marked = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label CONTAINS %@ AND label CONTAINS %@",
            "request-row-", withdrawn.title, "Retracted")).firstMatch
        try eventually("the withdrawn message is shown as retracted", timeout: 90) {
            if marked.exists { return true }
            if section.exists, !anyRow.exists {
                if !section.isHittable { app.swipeUp() }
                if section.isHittable { section.tap() }  // expands the Retracted heading
            }
            return marked.waitForExistence(timeout: 3)
        }
        phone.attachScreen("retracted")
    }
}
