import XCTest
import UIKit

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
            let snippet = list.textViews.matching(
                NSPredicate(format: "label == %@", snippets[index])).firstMatch
            if index < 2 {
                for _ in 0..<4 where !row.exists || !snippet.exists { list.swipeDown() }
            } else {
                for _ in 0..<4 where !row.exists || !snippet.exists { list.swipeUp() }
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
            XCTAssertTrue(snippet.exists, "Every FYI keeps its own snippet. \(phone.app.debugDescription)")
        }
        XCTAssertTrue(rows[3].label.contains("Garden Planner"),
                      "A sender returning after a different sender shows its header again.")
        phone.attachScreen("fyi-group-retained-metadata-and-returning-sender")
    }

    /// A message's inline HTML shows in place of its body in detail, runs its
    /// script, stays off the network and opens a tapped link in the browser;
    /// the Inbox row keeps the title and body. A revision that changes the
    /// HTML updates the open message, and one that clears it brings the body back.
    func testInlineHTMLShowsInPlaceOfTheBodyAndFollowsRevisions() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("inline-html")
        let body = "Plain body fallback \(driver.run)"
        let page = """
        <!doctype html><html><body>
          <h2>Inline heading</h2>
          <p id="script">script: waiting</p>
          <p id="network">network: checking</p>
          <p><a href="https://example.com/inline-html-link">Open site</a></p>
          <button onclick="add()">Add row</button>
          <ul id="rows"></ul>
          <script>
            document.getElementById('script').textContent = 'script: ran';
            function add() {
              for (let i = 0; i < 6; i++) {
                const li = document.createElement('li'); li.textContent = 'Row added ' + i;
                document.getElementById('rows').appendChild(li);
              }
            }
            fetch('https://example.com/inline-html-probe').then(
              () => { document.getElementById('network').textContent = 'network: open'; },
              () => { document.getElementById('network').textContent = 'network: blocked'; });
          </script>
        </body></html>
        """

        // An Agent with --html-file sends the page with the message. An older
        // Agent sends the message, then adds the page through a revision.
        // The message also carries a file, shown as a card below the page.
        let notes = try file("inline-html-notes.txt", "Notes for the inline HTML journey \(driver.run)\n")
        let help = try agent.run(["send", "--help"]).stdout
        let sent: E2EUIAgent.Sent
        if help.contains("--html-file") {
            sent = try agent.send("request", title: "Inline HTML", body: body,
                                  extra: ["--choice", "Proceed", "--file", notes, "--html-file", try file("page.html", page)])
        } else {
            sent = try agent.send("request", title: "Inline HTML", body: body, extra: ["--choice", "Proceed", "--file", notes])
            try revise(agent, sent, html: page)
        }

        let phone = E2EApp()
        phone.launch()
        try phone.join(driver: driver, invitation: try driver.invitation(), deviceName: "Inline HTML \(driver.run)")
        let app = phone.app

        // The Inbox row keeps the title and body.
        let row = try XCTUnwrap(phone.row(titled: sent.title), "the message arrives")
        XCTAssertTrue(row.label.contains(body), "the Inbox row shows the body: \(row.label)")

        // Detail shows the page, not the body.
        try phone.open(titled: sent.title)
        let card = app.scrollViews["message-card-scroll"]
        let web = card.webViews.firstMatch
        XCTAssertTrue(web.staticTexts["Inline heading"].waitForExistence(timeout: E2EApp.timeout), app.debugDescription)
        let bodyShown = card.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", body, body)).firstMatch
        XCTAssertFalse(bodyShown.exists, "the body shows beside the HTML")
        XCTAssertTrue(web.staticTexts["script: ran"].waitForExistence(timeout: 10), "the page's script ran")
        XCTAssertTrue(web.staticTexts["network: blocked"].waitForExistence(timeout: 15), "the page reached the network")
        phone.attachScreen("inline-html-shown")

        // A tap runs the page's script, and the view grows with the page.
        let before = web.frame.height
        web.buttons["Add row"].tap()
        XCTAssertTrue(web.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Row added 5"))
            .firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        try eventually("the web view grows with the page", timeout: 10) { card.webViews.firstMatch.frame.height > before + 40 }
        phone.attachScreen("inline-html-script-ran")

        // A tapped link opens in the browser; the message is still there on return.
        let link = web.links["Open site"]
        for _ in 0..<4 where !link.isHittable { card.swipeUp(velocity: .slow) }
        link.tap()
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        XCTAssertTrue(safari.wait(for: .runningForeground, timeout: E2EApp.timeout), "the link opens in the browser")
        app.activate()
        XCTAssertTrue(card.webViews.firstMatch.staticTexts["Inline heading"].waitForExistence(timeout: E2EApp.timeout),
                      app.debugDescription)

        // A revision that changes the HTML updates the open message.
        try revise(agent, sent, html: "<!doctype html><html><body><h2>Revised heading</h2></body></html>")
        XCTAssertTrue(card.webViews.firstMatch.staticTexts["Revised heading"].waitForExistence(timeout: E2EApp.timeout),
                      app.debugDescription)
        XCTAssertFalse(card.webViews.firstMatch.staticTexts["Inline heading"].exists, "the earlier page still shows")
        phone.attachScreen("inline-html-revised")

        // A page without a doctype, revised to a much shorter one, shrinks the
        // view to the new page; the file card and the answer controls below it
        // move back up with it.
        let tallRows = (1...30).map { "<p>Tall row \($0)</p>" }.joined()
        try revise(agent, sent, html: "<html><body><h2>Tall page</h2>\(tallRows)</body></html>")
        XCTAssertTrue(card.webViews.firstMatch.staticTexts["Tall row 30"].waitForExistence(timeout: E2EApp.timeout),
                      app.debugDescription)
        try eventually("the view grows to the tall page", timeout: 10) { card.webViews.firstMatch.frame.height > 600 }
        let proceed = card.buttons["Proceed"].firstMatch
        XCTAssertTrue(proceed.waitForExistence(timeout: 10), "the answer controls show below the page")
        var below = [("the answer controls", proceed)]
        if try driver.messageFilesOffered() {
            let fileCard = card.descendants(matching: .any).matching(
                NSPredicate(format: "identifier BEGINSWITH %@", "inline-file-")).firstMatch
            XCTAssertTrue(fileCard.waitForExistence(timeout: E2EApp.timeout), "the file card shows below the page")
            below.insert(("the file card", fileCard), at: 0)
        } else {
            print("E2E assertions: does not apply: the file card below the page; the enrolled app's GET /v2/me did not advertise features.message_files. The answer controls are checked.")
        }
        let tall = card.webViews.firstMatch.frame
        let tallGaps = below.map { $0.1.frame.minY - tall.maxY }
        for ((name, _), gap) in zip(below, tallGaps) {
            XCTAssertGreaterThanOrEqual(gap, -1, "\(name) overlap the tall page")
        }
        phone.attachScreen("inline-html-tall-no-doctype")

        try revise(agent, sent, html: "<html><body><h2>Short page</h2></body></html>")
        let shortHeading = card.webViews.firstMatch.staticTexts["Short page"]
        XCTAssertTrue(shortHeading.waitForExistence(timeout: E2EApp.timeout), app.debugDescription)
        XCTAssertFalse(card.webViews.firstMatch.staticTexts["Tall row 30"].exists, "the tall page still shows")
        let fitsShort = { () -> Bool in
            let web = card.webViews.firstMatch.frame
            return web.height < 200 && web.height <= shortHeading.frame.height + 100
                && shortHeading.frame.maxY <= web.maxY + 1
        }
        try eventually("the view shrinks to the short page (the tall page was \(tall.height) high)", timeout: 10, fitsShort)
        let short = card.webViews.firstMatch.frame
        XCTAssertLessThan(short.maxY, tall.maxY - 300, "the page's bottom moves back up")
        for ((name, element), tallGap) in zip(below, tallGaps) {
            XCTAssertEqual(element.frame.minY - short.maxY, tallGap, accuracy: 2,
                           "\(name) stay below the page instead of where the tall page ended")
        }
        phone.attachScreen("inline-html-short-no-doctype")

        // A revision that clears the HTML brings back the body.
        try revise(agent, sent, html: nil)
        XCTAssertTrue(bodyShown.waitForExistence(timeout: E2EApp.timeout), app.debugDescription)
        XCTAssertFalse(card.webViews.firstMatch.exists, "the page still shows after html was cleared")
        phone.attachScreen("inline-html-cleared")
    }

    /// Revises the message with `html` set, or cleared with `nil`: through
    /// `--html-file` and `--clear-html` when the Agent has them, otherwise
    /// through the message's current content as message JSON.
    private func revise(_ agent: E2EUIAgent, _ sent: E2EUIAgent.Sent, html: String?) throws {
        let read = try XCTUnwrap(try agent.run(["message-get", "--item-id", sent.itemID]).json)
        let current = try XCTUnwrap(Self.currentMessage(read), "message-get returned no message: \(read)")
        let revision = try XCTUnwrap(current["revision"] as? NSNumber).stringValue
        if try agent.run(["revise", "--help"]).stdout.contains("--clear-html") {
            try agent.run(["revise", "--item-id", sent.itemID, "--base-revision", revision]
                          + (html.map { ["--html-file", try file("revision.html", $0)] } ?? ["--clear-html"]))
            return
        }
        var message = try XCTUnwrap(current["message"] as? [String: Any])
        message["html"] = html ?? NSNull()
        let data = try JSONSerialization.data(withJSONObject: message)
        try agent.run(["revise", "--item-id", sent.itemID, "--base-revision", revision,
                       "--message-json", try file("revision.json", String(decoding: data, as: UTF8.self))])
    }

    /// The object holding the message's current revision and content.
    private static func currentMessage(_ object: Any) -> [String: Any]? {
        if let dict = object as? [String: Any] {
            if dict["revision"] is NSNumber, let content = dict["message"] as? [String: Any], content["title"] != nil {
                return dict
            }
            for value in dict.values { if let found = currentMessage(value) { return found } }
        }
        return nil
    }

    /// A file the Agent on the Mac reads (the simulator shares the Mac's file system).
    private func file(_ name: String, _ contents: String) throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)-\(name)")
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url.path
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

        // Check the separate withdrawal from the Inbox before entering the
        // replacement thread, whose sidebar can stay on that thread on iPad.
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
    }

    /// The Progress detail widget against a real Server: the latest note under the bar,
    /// scrubbing to an earlier report, tapping plan steps, and the one-report fallback.
    /// Run against a Server with per-report step snapshots. The same journey also
    /// sends reports before adding a plan, proving the absent-snapshot fallback.
    func testProgressWidgetScrubsReportsAndPicksSteps() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("ios04-widget")
        let steps = ["Agree the scope, including every import format, the complete acceptance criteria, and the expected results for all supported source files", "Build the importer", "Review the results"]
        func plan(_ current: Int) -> String {
            let quoted = steps.map { "\"\($0)\"" }.joined(separator: ",")
            return "{\"steps\":[\(quoted)],\"current_step\":\"\(steps[current])\"}"
        }
        let progress = try agent.send("progress", title: "IOS-04 widget \(driver.run)", extra: [
            "--progress", "10", "--progress-stage", "Scope", "--progress-note", "The scope is agreed.",
            "--progress-plan-json", plan(0)])
        let session = try XCTUnwrap(E2EUIAgent.find(progress.raw, "session") ?? E2EUIAgent.find(progress.raw, "session_id"),
                                    "the progress send returned its session")
        try agent.run(["progress", "--session", session, "--request", progress.itemID, "--percent", "20",
                       "--stage", "Scope refined", "--note", "The scope is ready to build.", "--progress-plan-json", plan(0)])
        try agent.run(["progress", "--session", session, "--request", progress.itemID, "--percent", "40",
                       "--stage", "Build", "--note", "The importer reads every file.", "--progress-plan-json", plan(1)])
        try agent.run(["progress", "--session", session, "--request", progress.itemID, "--percent", "70",
                       "--stage", "Review", "--note", "Checking the imported results.", "--progress-plan-json", plan(2)])
        // A plan-only edit must not invent links for previously sent reports.
        let legacy = try agent.send("progress", title: "IOS-04 unlinked reports", extra: [
            "--progress", "10", "--progress-stage", "Earlier", "--progress-note", "Before a plan existed."])
        let legacySession = try XCTUnwrap(E2EUIAgent.find(legacy.raw, "session") ?? E2EUIAgent.find(legacy.raw, "session_id"))
        try agent.run(["progress", "--session", legacySession, "--request", legacy.itemID,
                       "--percent", "40", "--stage", "Later", "--note", "Still without a plan."])
        try agent.run(["progress", "--session", legacySession, "--request", legacy.itemID,
                       "--progress-plan-json", plan(2)])
        let renamed = try agent.send("progress", title: "IOS-04 renamed step", extra: [
            "--progress", "15", "--progress-stage", "Original scope",
            "--progress-plan-json", "{\"steps\":[\"Original label\"],\"current_step\":\"Original label\"}"])
        let renamedSession = try XCTUnwrap(E2EUIAgent.find(renamed.raw, "session") ?? E2EUIAgent.find(renamed.raw, "session_id"))
        try agent.run(["progress", "--session", renamedSession, "--request", renamed.itemID,
                       "--percent", "25", "--stage", "Original work"])
        try agent.run(["progress", "--session", renamedSession, "--request", renamed.itemID,
                       "--progress-plan-json", plan(2)])
        let single = try agent.send("progress", title: "IOS-04 one report \(driver.run)",
                                    extra: ["--progress", "35", "--progress-stage", "Reading"])
        // A plan whose single current step sits mid-plan, as older agents and Servers send it.
        let midSteps = ["Collect the files", "Import the files", "Check the totals", "Publish the report"]
        func midPlan(current: String) -> String {
            let quoted = midSteps.map { "\"\($0)\"" }.joined(separator: ",")
            return "{\"steps\":[\(quoted)],\"current_step\":\"\(current)\"}"
        }
        // Two steps worked on at once, listed out of plan order; the Server's current_step is the first.
        let parallelPlan: String = {
            let quoted = midSteps.map { "\"\($0)\"" }.joined(separator: ",")
            return "{\"steps\":[\(quoted)],\"current_step\":\"\(midSteps[2])\","
                + "\"current_steps\":[\"\(midSteps[2])\",\"\(midSteps[1])\"],\"done_steps\":[\"\(midSteps[0])\"]}"
        }()
        let midway = try agent.send("progress", title: "IOS-04 mid plan \(driver.run)", extra: [
            "--progress", "30", "--progress-stage", "Importing", "--progress-plan-json", midPlan(current: midSteps[1])])
        let midwaySession = try XCTUnwrap(E2EUIAgent.find(midway.raw, "session") ?? E2EUIAgent.find(midway.raw, "session_id"))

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
        func reveal(_ element: XCUIElement) {
            // Real message titles wrap more than the short rendered-host fixtures.
            // Bring the whole element above the bottom toolbar before reading pixels.
            for _ in 0..<8 {
                let viewport = detail.frame.intersection(app.frame).insetBy(dx: 0, dy: 80)
                if viewport.contains(element.frame) { return }
                if element.frame.midY > viewport.midY { detail.swipeUp() } else { detail.swipeDown() }
            }
            XCTAssertTrue(detail.frame.intersection(app.frame).contains(element.frame),
                          "The element is visible before capturing it")
        }
        let percent = detail.staticTexts["progress-widget-percent"]
        try eventually("the detail shows the latest report") { percent.label == "70%" }
        XCTAssertEqual(headline(detail), "Review", "the latest report's note sits under the bar")
        XCTAssertEqual(detail.staticTexts["progress-widget-note-copy"].label, "Checking the imported results.")
        for id in ["progress-widget-previous", "progress-widget-next", "progress-widget-latest"] {
            XCTAssertFalse(any(detail, id).exists, "History navigation stays hidden at the latest update")
        }
        XCTAssertFalse(detail.staticTexts["Done"].exists, "Checkmarks replace visible Done stamps")
        XCTAssertFalse(any(detail, "progress-widget-log").exists, "earlier reports stay hidden until asked for")
        XCTAssertEqual(any(detail, "progress-plan-step-2").value as? String, "Current step")
        XCTAssertEqual(any(detail, "progress-plan-step-0").value as? String, "Done")
        let stepsUI = (0..<3).map { any(detail, "progress-plan-step-\($0)") }
        XCTAssertTrue(stepsUI.allSatisfy(\.exists), "Every plan step remains visible")
        reveal(any(detail, "progress-plan"))
        let collapsedStepHeight = stepsUI[0].frame.height
        let marks = try markFrames(stepsUI, app: app)
        XCTAssertTrue(marks.contains { $0[2] != marks[0][2] }, "The active step spins")
        XCTAssertTrue(marks.allSatisfy { $0[0] == marks[0][0] }, "The done step stays still")
        phone.attachScreen("progress-widget-latest")

        // Keep a point in the current step's stretch, away from the handle, to verify the highlight.
        let bar = any(detail, "progress-widget-bar")
        reveal(bar)
        let unselectedPoint = try reportPoint(bar, fraction: 0.55, app: app)
        // Scrub the bar back to the 40% report.
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: bar.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)))
        XCTAssertEqual(headline(detail), "Build")
        XCTAssertEqual(detail.staticTexts["progress-widget-note-copy"].label, "The importer reads every file.")
        XCTAssertTrue(stepsUI[1].isSelected, "Scrubbing highlights the matching step")
        XCTAssertFalse(stepsUI[0].isSelected)
        XCTAssertFalse(stepsUI[2].isSelected)
        XCTAssertTrue((bar.value as? String ?? "").hasPrefix("Update 3 of 4"), "\(bar.value ?? "")")
        XCTAssertTrue(any(detail, "progress-widget-previous").exists)
        XCTAssertTrue(any(detail, "progress-widget-next").exists)
        XCTAssertTrue(any(detail, "progress-widget-latest").exists)
        phone.attachScreen("progress-widget-scrubbed")

        // A finished step selects its own linked report, never a fallback heading.
        phone.tapScrolling(any(detail, "progress-plan-step-0"))
        XCTAssertEqual(headline(detail), "Scope refined", "The Server must record step snapshots for this journey")
        XCTAssertEqual(detail.staticTexts["progress-widget-note-copy"].label, "The scope is ready to build.")
        XCTAssertTrue(stepsUI[0].isSelected)
        XCTAssertGreaterThan(stepsUI[0].frame.height, collapsedStepHeight,
                             "Tapping a finished step expands its long label")
        XCTAssertFalse(stepsUI[1].isSelected)
        XCTAssertTrue((bar.value as? String ?? "").hasPrefix("Update 2 of 4, 20 percent"))
        reveal(bar)
        XCTAssertNotEqual(try reportPoint(bar, fraction: 0.55, app: app), unselectedPoint,
                          "Tapping a step lights its own stretch and dims the rest of the bar")
        phone.attachScreen("progress-widget-step")
        phone.tapScrolling(any(detail, "progress-widget-latest"))
        XCTAssertEqual(headline(detail), "Review")
        XCTAssertFalse(any(detail, "progress-widget-latest").exists,
                       "Returning to latest hides history navigation again")
        // The current step opens the latest report.
        phone.tapScrolling(any(detail, "progress-plan-step-2"))
        XCTAssertEqual(headline(detail), "Review")
        detail.buttons["progress-widget-history"].tap()
        XCTAssertTrue(any(detail, "progress-widget-entry-0").waitForExistence(timeout: 5), "the index lists every report")
        detail.buttons["progress-widget-history"].tap()
        // A plan-only reorder while this report is selected must keep its step identity.
        try agent.run(["progress", "--session", session, "--request", progress.itemID,
                       "--progress-plan-json",
                       "{\"steps\":[\"\(steps[2])\",\"\(steps[0])\",\"\(steps[1])\"],\"current_step\":\"\(steps[2])\"}"])
        try eventually("the reordered plan reaches the open detail") {
            any(detail, "progress-plan-step-0").label == steps[2]
        }
        XCTAssertTrue(any(detail, "progress-plan-step-0").isSelected,
                      "The selected report follows its step label through a plan reorder")
        XCTAssertFalse(any(detail, "progress-plan-step-2").isSelected)
        XCTAssertEqual(headline(detail), "Review")
        try agent.run(["progress", "--session", session, "--request", progress.itemID,
                       "--percent", "70", "--stage", "Review", "--blocked", "Waiting for the source files"])
        let blocked = any(detail, "progress-blocked-reason")
        try eventually("the blocked sentence reaches the open detail") {
            blocked.label.hasPrefix("Blocked") && blocked.label.contains("Waiting for the source files")
        }
        let footer = any(detail, "copy-message-id")
        reveal(footer)
        let chat = app.buttons["Chat"].firstMatch
        XCTAssertTrue(footer.exists)
        if chat.exists {
            XCTAssertFalse(footer.frame.intersects(chat.frame), "The message ID stays clear of Chat")
            let due = any(detail, "progress-widget-due")
            XCTAssertTrue(due.exists)
            XCTAssertFalse(due.frame.intersects(chat.frame), "The next update time stays clear of Chat")
        }
        phone.attachScreen("progress-widget-blocked-hierarchy")
        phone.goBack()

        // Earlier reports stay unassigned even when a plan is added later.
        detail = try openProgress(legacy)
        XCTAssertTrue(any(detail, "progress-plan-step-2").isSelected,
                      "With absent snapshots, only the current step gets the latest position")
        phone.tapScrolling(any(detail, "progress-plan-step-0"))
        XCTAssertEqual(headline(detail), steps[0])
        XCTAssertTrue(detail.staticTexts["progress-widget-note-copy"].label.contains("weren’t linked to the plan"))
        let legacyBar = any(detail, "progress-widget-bar")
        reveal(legacyBar)
        legacyBar.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: legacyBar.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)))
        XCTAssertEqual(headline(detail), "Earlier")
        XCTAssertEqual(detail.staticTexts["progress-widget-note-copy"].label, "Before a plan existed.")
        XCTAssertTrue((legacyBar.value as? String ?? "").hasPrefix("Update 1 of 2"),
                      "Adding a plan alone creates no report")
        XCTAssertTrue((0..<3).allSatisfy { !any(detail, "progress-plan-step-\($0)").isSelected },
                      "A report without a snapshot is not assigned to a step")
        phone.attachScreen("progress-widget-unlinked")
        phone.goBack()

        // A renamed snapshot is distinct from an absent snapshot: no invented position.
        detail = try openProgress(renamed)
        XCTAssertTrue((0..<3).allSatisfy { !any(detail, "progress-plan-step-\($0)").isSelected })
        phone.tapScrolling(any(detail, "progress-plan-step-2"))
        XCTAssertEqual(headline(detail), steps[2], "The unmatched latest report is not assigned to the current step")
        XCTAssertEqual(detail.staticTexts["progress-widget-note-copy"].label, "No report has named this step yet.")
        phone.attachScreen("progress-widget-renamed")
        phone.goBack()

        // One current step mid-plan: the steps before it are done, it spins, later steps wait.
        detail = try openProgress(midway)
        let midRows = (0..<midSteps.count).map { any(detail, "progress-plan-step-\($0)") }
        try eventually("the mid-plan detail shows its current step") { midRows[1].value as? String == "Current step" }
        XCTAssertEqual(midRows.map(\.label), midSteps, "The plan keeps its order")
        XCTAssertEqual(midRows[0].value as? String, "Done")
        XCTAssertTrue(midRows[2...].allSatisfy { ($0.value as? String ?? "").isEmpty }, "Later steps are upcoming")
        reveal(any(detail, "progress-plan"))
        let midMarks = try markFrames(midRows, app: app)
        XCTAssertTrue(midMarks.contains { $0[1] != midMarks[0][1] }, "The current step spins")
        for index in [0, 2, 3] {
            XCTAssertTrue(midMarks.allSatisfy { $0[index] == midMarks[0][index] }, "Step \(index) stays still")
        }
        phone.attachScreen("progress-widget-mid-plan")

        // Several active steps (current_steps), on a Server that stores them.
        if try driver.progressPlanCurrentStepsOffered() {
            try agent.run(["progress", "--session", midwaySession, "--request", midway.itemID, "--percent", "50",
                           "--stage", "Importing and checking", "--progress-plan-json", parallelPlan])
            try eventually("the parallel plan reaches the open detail") { detail.staticTexts["progress-widget-percent"].label == "50%" && midRows[2].value as? String == "Current step" }
            XCTAssertEqual(midRows.map(\.label), midSteps, "Active steps keep their plan order")
            XCTAssertEqual(midRows[0].value as? String, "Done")
            XCTAssertEqual(midRows[1].value as? String, "Current step")
            XCTAssertTrue((midRows[3].value as? String ?? "").isEmpty, "The step nobody is working on is upcoming")
            XCTAssertTrue(midRows[2].isSelected, "The latest report belongs to the Server's current_step")
            XCTAssertFalse(midRows[1].isSelected)
            reveal(any(detail, "progress-plan"))
            let parallelMarks = try markFrames(midRows, app: app)
            for index in [1, 2] {
                XCTAssertTrue(parallelMarks.contains { $0[index] != parallelMarks[0][index] }, "Active step \(index) spins")
            }
            for index in [0, 3] {
                XCTAssertTrue(parallelMarks.allSatisfy { $0[index] == parallelMarks[0][index] }, "Step \(index) stays still")
            }
            phone.attachScreen("progress-widget-parallel-steps")
            phone.goBack()

            // Reports sent before a parallel plan: the latest one takes the Server's current_step, not the
            // first active row in plan order.
            let unlinked = try agent.send("progress", title: "IOS-04 parallel unlinked \(driver.run)", extra: [
                "--progress", "20", "--progress-stage", "Started", "--progress-note", "No plan yet."])
            let unlinkedSession = try XCTUnwrap(E2EUIAgent.find(unlinked.raw, "session") ?? E2EUIAgent.find(unlinked.raw, "session_id"))
            try agent.run(["progress", "--session", unlinkedSession, "--request", unlinked.itemID,
                           "--percent", "45", "--stage", "Underway"])
            try agent.run(["progress", "--session", unlinkedSession, "--request", unlinked.itemID,
                           "--progress-plan-json", parallelPlan])
            detail = try openProgress(unlinked)
            let unlinkedRows = (0..<midSteps.count).map { any(detail, "progress-plan-step-\($0)") }
            try eventually("the plan-only edit reaches the detail") { unlinkedRows[2].value as? String == "Current step" }
            XCTAssertEqual(unlinkedRows[1].value as? String, "Current step")
            XCTAssertEqual(unlinkedRows[0].value as? String, "Done")
            XCTAssertTrue(unlinkedRows[2].isSelected, "The bar's latest position is the Server's current_step")
            XCTAssertFalse(unlinkedRows[1].isSelected, "Not the first active step in plan order")
            phone.attachScreen("progress-widget-parallel-unlinked")
            phone.goBack()
        } else {
            print("E2E assertions: does not apply: several active plan steps; the enrolled app's GET /v2/me did not advertise features.progress_plan_current_steps.")
            phone.goBack()
        }

        // One report: no history controls and no note panel.
        detail = try openProgress(single)
        XCTAssertTrue(detail.staticTexts["progress-widget-single-time"].waitForExistence(timeout: E2EApp.timeout))
        XCTAssertFalse(any(detail, "progress-widget-note").exists)
        XCTAssertFalse(detail.buttons["progress-widget-history"].exists)
        phone.attachScreen("progress-widget-one-report")
    }

    /// A small crop around a report point, excluding the selection pin at other reports.
    private func reportPoint(_ bar: XCUIElement, fraction: CGFloat, app: XCUIApplication) throws -> Data {
        let image = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
        let scale = CGFloat(image.width) / app.frame.width
        let frame = bar.frame
        let region = CGRect(x: (frame.minX + frame.width * fraction - 4) * scale,
                            y: (frame.midY - 4) * scale, width: 8 * scale, height: 8 * scale).integral
        let crop = try XCTUnwrap(image.cropping(to: region))
        return try XCTUnwrap(UIImage(cgImage: crop).pngData())
    }

    /// Each step's leading mark, read from four screenshots a quarter second apart.
    private func markFrames(_ steps: [XCUIElement], app: XCUIApplication) throws -> [[Data]] {
        try (0..<4).map { index in
            if index > 0 { RunLoop.current.run(until: Date().addingTimeInterval(0.25)) }
            let image = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
            let scale = CGFloat(image.width) / app.frame.width
            return try steps.map { step in
                let frame = step.frame
                let mark = CGRect(x: frame.minX * scale, y: frame.minY * scale,
                                  width: 24 * scale, height: min(frame.height, 36) * scale).integral
                let crop = try XCTUnwrap(image.cropping(to: mark))
                var bytes = [UInt8](repeating: 0, count: crop.width * crop.height * 4)
                bytes.withUnsafeMutableBytes { buffer in
                    let context = CGContext(data: buffer.baseAddress, width: crop.width, height: crop.height,
                                            bitsPerComponent: 8, bytesPerRow: crop.width * 4,
                                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
                    context?.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
                }
                return Data(bytes)
            }
        }
    }

}
