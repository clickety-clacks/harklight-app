import XCTest

/// IOS-02: answer a choice with a note, Other, acknowledge an FYI and send No comment;
/// each shows in Replied, and the agent reads exactly what was given (area: answer).
@MainActor
final class IOS02AnswerTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testEachAnswerShowsInRepliedAndReachesTheAgent() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("ios02-bot")
        let choice = try agent.send("request", title: "IOS-02 choice", extra: ["--choice", "Proceed", "--choice", "Defer"])
        let other = try agent.send("request", title: "IOS-02 other", extra: ["--choice", "Proceed", "--choice", "Defer"])
        let fyi = try agent.send("fyi", title: "IOS-02 seen")
        let noComment = try agent.send("request", title: "IOS-02 no comment", extra: ["--choice", "Proceed"])

        let phone = E2EApp()
        phone.launch()
        try phone.join(driver: driver, invitation: try driver.invitation(), deviceName: "IOS-02 \(driver.run)")
        let app = phone.app

        // A choice, with a note when the Server offers notes.
        try phone.open(titled: choice.title)
        phone.tapScrolling(app.buttons["Proceed"].firstMatch)
        let noteField = app.textFields.matching(NSPredicate(format: "identifier BEGINSWITH %@", "request-choice-note-"))
            .firstMatch
        let note = "Only on Friday \(driver.run)"
        let withNote = noteField.waitForExistence(timeout: 5)
        if withNote {
            noteField.tap()
            noteField.typeText(note)
        }
        try finish(phone)

        // Other: the sender's reply, written in the app.
        try phone.open(titled: other.title)
        phone.tapScrolling(app.buttons["Other"].firstMatch)
        let editor = app.textViews.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@",
                                                        "request-compatibility-", "-response")).firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10), "Other opens a text field")
        editor.tap()
        let otherText = "Neither, wait \(driver.run)"
        editor.typeText(otherText)
        try finish(phone)

        // The older Server calls the FYI answer Seen; the newer one calls it Acknowledge.
        try phone.open(titled: fyi.title)
        let fyiAction = app.buttons["request-seen-action"].firstMatch
        XCTAssertTrue(fyiAction.waitForExistence(timeout: E2EApp.timeout), "the FYI offers its answer action")
        let fyiOutcome = fyiAction.label.hasPrefix("Acknowledge") ? "acknowledged" : "seen"
        phone.tapScrolling(fyiAction)
        phone.settleAfterSending()

        // No comment.
        try phone.open(titled: noComment.title)
        let noCommentChoice = app.buttons["request-no-comment"].firstMatch
        phone.tapScrolling(noCommentChoice)
        try eventually("No comment is selected") {
            if (noCommentChoice.value as? String) != "Not selected" { return true }
            noCommentChoice.tap()
            return false
        }
        try finish(phone)

        // Each shows in Replied, confirmed by the Server.
        for (sent, mark) in [(choice, "request-answered"), (other, "request-answered"),
                             (fyi, nil), (noComment, "request-no-comment-status")] {
            try phone.open(titled: sent.title, tab: "Replied")
            if let mark {
                XCTAssertTrue(app.descendants(matching: .any)[mark].firstMatch.waitForExistence(timeout: E2EApp.timeout),
                              "\(sent.title) shows as answered in Replied")
            } else {
                try eventually("\(sent.title) shows as answered in Replied") {
                    phone.showsCompletedSeen(acknowledges: fyiOutcome == "acknowledged")
                }
            }
            if sent.title == other.title {
                XCTAssertTrue(app.descendants(matching: .any).matching(
                    NSPredicate(format: "label CONTAINS %@", otherText)).firstMatch.exists,
                              "Replied shows the words that were sent")
            }
            // The control the person used became this card: nothing it grew
            // from, and no in-flight card, is left behind.
            switch sent.title {
            case choice.title: assertSettledCard("request-answered", showing: "Proceed", in: app)
            case other.title: assertSettledCard("request-answered", showing: otherText, in: app)
            case fyi.title where fyiOutcome == "acknowledged":
                assertSettledCard("request-seen-confirmation", showing: "Acknowledged", in: app)
            default: break
            }
            phone.attachScreen("replied-\(sent.title)")
        }

        // The agent reads exactly what was given.
        var proceed = ["kind": "choice", "label": "Proceed"]
        if withNote { proceed["note"] = note }
        try agentSees(agent, choice, proceed)
        try agentSees(agent, other, ["kind": "reply", "text": otherText])
        try agentSees(agent, noComment, ["kind": "no_comment"])
        try agentSees(agent, fyi, ["kind": fyiOutcome])
    }

    /// Coordinated Hosted fixture checkpoints. The fixture owner creates two named
    /// requests with opposite answerers and verifies each actual person projection
    /// and committed write; see e2e/shared-answer-eligibility.md.
    func testSharedRequestEligibilityCheckpoint() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let phase = env["HARKLIGHT_SHARED_ANSWER_PHASE"] else {
            throw XCTSkip("Requires the isolated shared-answer Hosted fixture")
        }
        let role = try XCTUnwrap(env["HARKLIGHT_SHARED_ANSWER_ROLE"])
        let phone = E2EApp(namespace: "SharedAnswerEligibility." + role,
                           extraArguments: ["--harklight-test-no-apns"])
        let app = phone.app
        defer { app.terminate() }
        if phase == "sign-in" {
            try await phone.signInWithHostedEmail()
            phone.attachScreen("Shared answer signed-in Inbox")
            return
        }

        let title = try XCTUnwrap(env["HARKLIGHT_SHARED_ANSWER_TITLE"])
        phone.launch()
        if phone.isPad {
            let inbox = workspaceTab("Inbox", in: app)
            if inbox.waitForExistence(timeout: 15), !inbox.isSelected { inbox.tap() }
        }
        try phone.waitForInbox()
        try phone.open(titled: title, tab: phase == "peer-settled" ? "Replied" : "Inbox")

        func assertNoAnswerChoices() {
            for label in ["Proceed", "Defer", "Other"] {
                XCTAssertFalse(app.buttons[label].firstMatch.exists,
                               "An ineligible participant has no answer choice")
            }
            XCTAssertEqual(app.buttons.matching(NSPredicate(
                format: "identifier BEGINSWITH %@", "request-choice-")).count, 0,
                "An ineligible participant has no answer choice control")
            for id in ["request-no-comment", "request-form-edit", "request-form-retry"] {
                XCTAssertFalse(app.buttons[id].firstMatch.exists,
                               "An ineligible participant has no answer submission or recovery action")
            }
            XCTAssertEqual(app.textViews.matching(NSPredicate(
                format: "identifier BEGINSWITH %@", "request-compatibility-")).count, 0,
                "An ineligible participant has no Other answer editor")
        }
        func openChat() -> XCUIElement {
            phone.tapScrolling(app.buttons["Chat"].firstMatch)
            let history = app.scrollViews["conversation-history-scroll"].firstMatch
            XCTAssertTrue(history.waitForExistence(timeout: 15), "Peer Chat remains available")
            return history
        }
        switch phase {
        case "peer-open":
            // The plain choice content proves this is the loaded request, not
            // an empty loading screen passing negative button assertions.
            XCTAssertTrue(app.staticTexts["Proceed"].firstMatch.waitForExistence(timeout: 15))
            assertNoAnswerChoices()
            XCTAssertFalse(app.buttons["request-finish"].firstMatch.exists)
            XCTAssertFalse(app.descendants(matching: .any)["request-answered"].firstMatch.exists)
            phone.attachScreen("Ineligible open shared request has no answer actions")
            let words = try XCTUnwrap(env["HARKLIGHT_SHARED_ANSWER_CHAT"])
            let history = openChat()
            let composer = app.textViews["sample-chat-composer"].firstMatch
            XCTAssertTrue(composer.waitForExistence(timeout: 15))
            composer.tap()
            composer.typeText(words)
            phone.tapScrolling(app.buttons["sample-chat-send"].firstMatch)
            let reply = history.staticTexts.matching(NSPredicate(format: "label == %@", words))
            XCTAssertTrue(reply.firstMatch.waitForExistence(timeout: 20))
            XCTAssertEqual(reply.count, 1)
            phone.attachScreen("Ineligible participant sends open-request Chat")
        case "eligible-answer":
            let proceed = app.buttons["Proceed"].firstMatch
            XCTAssertTrue(proceed.waitForExistence(timeout: 15))
            XCTAssertTrue(proceed.isEnabled, "The named answerer can choose an answer")
            phone.tapScrolling(proceed)
            let send = app.buttons["request-finish"].firstMatch
            XCTAssertTrue(send.waitForExistence(timeout: 10))
            XCTAssertTrue(send.isEnabled, "The named answerer can send the selected answer")
            try finish(phone)
            try phone.open(titled: title, tab: "Replied")
            XCTAssertTrue(app.descendants(matching: .any)["request-answered"].firstMatch
                .waitForExistence(timeout: E2EApp.timeout))
            let settledSend = app.buttons["request-finish"].firstMatch
            XCTAssertTrue(settledSend.exists, "A settled request keeps its Send check")
            XCTAssertFalse(settledSend.isEnabled, "The settled Send check is disabled")
            phone.attachScreen("Eligible participant sees confirmed answer")
        case "peer-settled":
            let answerer = try XCTUnwrap(env["HARKLIGHT_SHARED_ANSWER_NAME"])
            let peer = try XCTUnwrap(env["HARKLIGHT_SHARED_PEER_NAME"])
            XCTAssertFalse(answerer.isEmpty)
            XCTAssertFalse(peer.isEmpty)
            XCTAssertNotEqual(answerer, peer, "The fixture gives the two people distinct visible names")
            let card = app.scrollViews["message-card-scroll"].firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 15))
            XCTAssertTrue(card.descendants(matching: .any).matching(NSPredicate(
                format: "label CONTAINS %@", "Answered by " + answerer)).firstMatch
                .waitForExistence(timeout: 15))
            assertNoAnswerChoices()
            let settledSend = app.buttons["request-finish"].firstMatch
            XCTAssertTrue(settledSend.exists, "The peer keeps the established settled Send check")
            XCTAssertFalse(settledSend.isEnabled)
            let words = try XCTUnwrap(env["HARKLIGHT_SHARED_ANSWER_CHAT"])
            let history = openChat()
            let reply = history.staticTexts.matching(NSPredicate(format: "label == %@", words))
            XCTAssertTrue(reply.firstMatch.waitForExistence(timeout: 20))
            XCTAssertEqual(reply.count, 1, "The peer Chat survives eligible settlement without duplication")
            phone.attachScreen("Peer sees settlement and retained Chat")
        default:
            XCTFail("Unknown isolated shared-answer checkpoint")
        }
    }

    /// The answer area after the morph settles: exactly one card showing the
    /// answer once, and none of the controls or in-flight card it replaced.
    private func assertSettledCard(_ identifier: String, showing answer: String, in app: XCUIApplication,
                                   file: StaticString = #filePath, line: UInt = #line) {
        let any = app.descendants(matching: .any)
        let card = any[identifier].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: E2EApp.timeout), "\(identifier) shows", file: file, line: line)
        XCTAssertEqual(any.matching(identifier: identifier).count, 1, "one \(identifier)", file: file, line: line)
        for ghost in ["request-answer-sending", "request-seen-sending"] {
            XCTAssertFalse(any[ghost].firstMatch.exists, "no \(ghost) is left behind", file: file, line: line)
        }
        let message = app.scrollViews["message-card-scroll"].firstMatch
        XCTAssertEqual(message.staticTexts.matching(NSPredicate(format: "label == %@", answer)).count, 1,
                       "the answer shows once", file: file, line: line)
        XCTAssertEqual(message.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "request-choice-")).count,
                       0, "no answer choice is left", file: file, line: line)
        XCTAssertEqual(message.textViews.matching(NSPredicate(format: "identifier BEGINSWITH %@", "request-compatibility-"))
                       .count, 0, "no reply field is left", file: file, line: line)
        XCTAssertFalse(app.buttons["request-seen-action"].exists, "no Seen control is left", file: file, line: line)
    }

    private func finish(_ phone: E2EApp) throws {
        let send = phone.app.buttons["request-finish"]
        XCTAssertTrue(send.waitForExistence(timeout: 10), "the answer can be sent")
        phone.tapScrolling(send)
        phone.settleAfterSending()
    }

    private func agentSees(_ agent: E2EUIAgent, _ sent: E2EUIAgent.Sent, _ outcome: [String: String]) throws {
        var actual: [String: String] = [:]
        try eventually("the agent reads the answer to \(sent.title)") {
            let stdout = try agent.run(["message-get", "--item-id", sent.itemID]).stdout
            guard let terminal = Self.terminal(in: stdout), terminal["state"] as? String == "answered",
                  let given = terminal["outcome"] as? [String: Any] else { return false }
            actual = given.compactMapValues { $0 as? String }.filter { ["kind", "label", "note", "text"].contains($0.key) }
            return true
        }
        XCTAssertEqual(actual, outcome, "the agent reads the outcome the person gave for \(sent.title)")
    }

    private static func terminal(in stdout: String) -> [String: Any]? {
        for line in stdout.split(separator: "\n").reversed() {
            if let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)), let found = terminal(object) {
                return found
            }
        }
        return nil
    }

    private static func terminal(_ object: Any) -> [String: Any]? {
        if let dict = object as? [String: Any] {
            if let terminal = dict["terminal"] as? [String: Any], terminal["outcome"] != nil { return terminal }
            for value in dict.values { if let found = terminal(value) { return found } }
        } else if let array = object as? [Any] {
            for value in array { if let found = terminal(value) { return found } }
        }
        return nil
    }
}
