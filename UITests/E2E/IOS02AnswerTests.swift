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
