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

    /// The Progress detail widget against a real Server: the latest note under the bar,
    /// scrubbing to an earlier report, tapping plan steps, and the one-report fallback.
    /// A Server that records each report's step links the earlier step to its report;
    /// one that doesn't (today's releases) leaves that step without a position.
    func testProgressWidgetScrubsReportsAndPicksSteps() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("ios04-widget")
        let steps = ["Agree the scope", "Build the importer", "Review the results"]
        func plan(_ current: Int) -> String {
            let quoted = steps.map { "\"\($0)\"" }.joined(separator: ",")
            return "{\"steps\":[\(quoted)],\"current_step\":\"\(steps[current])\"}"
        }
        let progress = try agent.send("progress", title: "IOS-04 widget \(driver.run)", extra: [
            "--progress", "10", "--progress-stage", "Scope", "--progress-note", "The scope is agreed.",
            "--progress-plan-json", plan(0)])
        let session = try XCTUnwrap(E2EUIAgent.find(progress.raw, "session") ?? E2EUIAgent.find(progress.raw, "session_id"),
                                    "the progress send returned its session")
        try agent.run(["progress", "--session", session, "--request", progress.itemID, "--percent", "40",
                       "--stage", "Build", "--note", "The importer reads every file.", "--progress-plan-json", plan(1)])
        try agent.run(["progress", "--session", session, "--request", progress.itemID, "--percent", "70",
                       "--stage", "Review", "--note", "Checking the imported results.", "--progress-plan-json", plan(2)])
        let single = try agent.send("progress", title: "IOS-04 one report \(driver.run)",
                                    extra: ["--progress", "35", "--progress-stage", "Reading"])

        let phone = E2EApp()
        phone.launch()
        try phone.join(driver: driver, invitation: try driver.invitation(), deviceName: "IOS-04 widget \(driver.run)")
        let app = phone.app
        func openProgress(_ sent: E2EUIAgent.Sent) throws -> XCUIElement {
            let entry = app.buttons["inbox-progress"].firstMatch
            if entry.waitForExistence(timeout: 10) {
                phone.tapScrolling(entry)
                let card = app.descendants(matching: .any)["progress-bar-\(sent.itemID)"].firstMatch
                XCTAssertTrue(card.waitForExistence(timeout: E2EApp.timeout), "the Progress page shows \(sent.title)")
                phone.tapScrolling(card)
            } else {
                try phone.open(titled: sent.title)
            }
            let detail = app.scrollViews["progress.detail"]
            XCTAssertTrue(detail.waitForExistence(timeout: E2EApp.timeout), "the Progress detail opens")
            return detail
        }
        func any(_ detail: XCUIElement, _ id: String) -> XCUIElement { detail.descendants(matching: .any)[id].firstMatch }
        func headline(_ detail: XCUIElement) -> String { detail.staticTexts["progress-widget-note-headline"].label }

        var detail = try openProgress(progress)
        let percent = detail.staticTexts["progress-widget-percent"]
        try eventually("the detail shows the latest report") { percent.label == "70%" }
        XCTAssertEqual(headline(detail), "Review", "the latest report's note sits under the bar")
        XCTAssertEqual(detail.staticTexts["progress-widget-note-copy"].label, "Checking the imported results.")
        XCTAssertFalse(any(detail, "progress-widget-log").exists, "earlier reports stay hidden until asked for")
        XCTAssertEqual(any(detail, "progress-plan-step-2").value as? String, "Current step")
        XCTAssertEqual(any(detail, "progress-plan-step-0").value as? String, "Done")
        phone.attachScreen("progress-widget-latest")

        // Scrub the bar back to the 40% report.
        let bar = any(detail, "progress-widget-bar")
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: bar.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)))
        XCTAssertEqual(headline(detail), "Build")
        XCTAssertTrue((bar.value as? String ?? "").hasPrefix("Update 2 of 3"), "\(bar.value ?? "")")
        phone.attachScreen("progress-widget-scrubbed")

        // A finished step: its own report when the Server recorded links, otherwise no position.
        any(detail, "progress-plan-step-0").tap()
        let firstStep = headline(detail)
        XCTAssertTrue(firstStep == "Scope" || firstStep == steps[0], firstStep)
        if firstStep == steps[0] {
            XCTAssertTrue(detail.staticTexts["progress-widget-note-copy"].label.contains("weren’t linked to the plan"))
        }
        phone.attachScreen("progress-widget-step")
        // The current step opens the latest report.
        any(detail, "progress-plan-step-2").tap()
        XCTAssertEqual(headline(detail), "Review")
        detail.buttons["progress-widget-history"].tap()
        XCTAssertTrue(any(detail, "progress-widget-entry-0").waitForExistence(timeout: 5), "the index lists every report")
        phone.goBack()

        // One report: no history controls and no note panel.
        detail = try openProgress(single)
        XCTAssertTrue(detail.staticTexts["progress-widget-single-time"].waitForExistence(timeout: E2EApp.timeout))
        XCTAssertFalse(any(detail, "progress-widget-note").exists)
        XCTAssertFalse(detail.buttons["progress-widget-history"].exists)
        phone.attachScreen("progress-widget-one-report")
    }
}
