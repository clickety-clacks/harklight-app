import XCTest

/// IOS-06: a second device of the same person stays in step with this one,
/// both ways, and Seen works from either row swipe and from the toolbar
/// (area: feed). The second device is a real enrolled device the stack drives
/// through `stack person`.
@MainActor
final class IOS06SecondDeviceTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testSecondDeviceStaysInStep() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("ios06-bot")
        let other = try SecondDevice(driver: driver, name: "ios06-other")
        let elsewhere = try agent.send("request", title: "IOS-06 answered elsewhere", extra: ["--choice", "Proceed"])
        let seenElsewhere = try agent.send("fyi", title: "IOS-06 seen elsewhere")
        let chatted = try agent.send("request", title: "IOS-06 chatted elsewhere", extra: ["--reply"])
        let mine = try agent.send("request", title: "IOS-06 answered here", extra: ["--choice", "Proceed"])
        let written = try agent.send("request", title: "IOS-06 written here", extra: ["--reply"])

        let phone = E2EApp()
        phone.launch()
        try phone.join(driver: driver, invitation: try driver.invitation(), deviceName: "IOS-06 \(driver.run)")
        let app = phone.app
        for sent in [elsewhere, seenElsewhere, chatted, mine, written] {
            XCTAssertNotNil(phone.row(titled: sent.title), "\(sent.title) arrives")
        }

        // The other device answers, marks Seen and chats; this one follows without a pull.
        // An FYI that offers Seen is marked Seen by answering with that action, as the app does.
        try other.run(["answer", "--item-id", elsewhere.itemID, "--request-revision", "1", "--choice", "choice-1"])
        try other.run(["answer", "--item-id", seenElsewhere.itemID, "--request-revision", "1", "--choice", "seen"])
        let fromOther = "From the other device \(driver.run)"
        try other.run(["person-reply", "--item-id", chatted.itemID, "--text", fromOther])
        XCTAssertNotNil(phone.row(titled: elsewhere.title, tab: "Replied", pull: false),
                        "an answer from the other device moves the message to Replied")
        try phone.open(titled: elsewhere.title, tab: "Replied")
        XCTAssertTrue(app.descendants(matching: .any)["request-answered"].firstMatch.waitForExistence(timeout: E2EApp.timeout),
                      "it shows as answered")
        XCTAssertNotNil(phone.row(titled: seenElsewhere.title, tab: "Replied", pull: false),
                        "Seen from the other device moves the FYI to Replied")
        try phone.open(titled: chatted.title)
        phone.tapScrolling(app.buttons["Chat"].firstMatch)
        let history = app.scrollViews["conversation-history-scroll"].firstMatch
        XCTAssertTrue(chatText(fromOther, in: app).waitForExistence(timeout: E2EApp.timeout),
                      "Chat from the other device shows here")
        phone.attachScreen("chat-from-other-device")
        phone.closeChat()

        // This device answers with a choice and with written words; the other device reads both.
        try phone.open(titled: mine.title)
        phone.tapScrolling(app.buttons["Proceed"].firstMatch)
        try finish(phone)
        try eventually("the other device reads the answer given here") {
            try other.item(mine).contains("\"answered\"")
        }
        try phone.open(titled: written.title)
        phone.tapScrolling(app.buttons["Reply"].firstMatch)
        let editor = app.textViews.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@",
                                                        "request-compatibility-", "-response")).firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10), "Reply opens a text field")
        editor.tap()
        let words = "Written here \(driver.run)"
        editor.typeText(words)
        try finish(phone)
        try phone.open(titled: written.title, tab: "Replied")
        XCTAssertTrue(app.descendants(matching: .any)["request-answered"].firstMatch.waitForExistence(timeout: E2EApp.timeout),
                      "the written answer is confirmed")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch.exists,
                      "Replied shows the exact words")
        try eventually("the other device reads the words written here") { try other.item(written).contains(words) }
    }

    func testSeenFromEitherSwipeAndTheToolbar() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("ios06-seen-bot")
        let other = try SecondDevice(driver: driver, name: "ios06-seen-other")
        let bySwipe = try agent.send("fyi", title: "IOS-06 seen by swipe")
        let byToolbar = try agent.send("fyi", title: "IOS-06 seen by toolbar")

        let phone = E2EApp()
        phone.launch()
        try phone.join(driver: driver, invitation: try driver.invitation(), deviceName: "IOS-06 seen \(driver.run)")
        let app = phone.app

        // The trailing swipe sends the FYI answer (Acknowledge, or Seen on older Servers).
        let swiped = try fyiRow(bySwipe, phone)
        swiped.swipeLeft()
        let trailingAction = app.buttons.matching(NSPredicate(format: "label IN %@",
                                                              ["Acknowledge", "Seen"])).firstMatch
        XCTAssertTrue(trailingAction.waitForExistence(timeout: 10), "a left swipe offers the FYI answer")
        let usesAcknowledgement = trailingAction.label == "Acknowledge"
        let answer = usesAcknowledgement ? "acknowledged" : "seen"
        trailingAction.tap()
        try eventually("the other device reads the answer sent by a swipe") {
            try other.fyiAnswerRecorded(bySwipe, kind: answer)
        }

        let row = try fyiRow(byToolbar, phone)
        let start = row.coordinate(withNormalizedOffset: CGVector(dx: 0.34, dy: 0.5))
        let distance = min(0.31, 112 / row.frame.width)
        let end = row.coordinate(withNormalizedOffset: CGVector(dx: 0.34 + distance, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0)
        let seen = app.buttons.matching(NSPredicate(format: "label IN %@", ["Seen", "Mark Seen"])).firstMatch
        XCTAssertTrue(seen.waitForExistence(timeout: 10), "a right swipe offers Seen")
        if usesAcknowledgement {
            // On a current Server, marking Seen syncs without sending an answer.
            seen.tap()
            try eventually("the other device reads the synced Seen flag") { try other.viewed(byToolbar) }
        } else {
            row.tap()  // closes the swipe menu without sending
        }
        XCTAssertFalse(try other.fyiAnswerRecorded(byToolbar, kind: answer), "the right swipe does not send an answer")
        phone.tapScrolling(try fyiRow(byToolbar, phone))
        let toolbarAnswer = app.buttons["request-finish-seen"].firstMatch
        XCTAssertTrue(toolbarAnswer.waitForExistence(timeout: 10), "the toolbar offers the FYI answer")
        phone.tapScrolling(toolbarAnswer)
        try eventually("the other device reads the toolbar answer") {
            try other.fyiAnswerRecorded(byToolbar, kind: answer)
        }
        phone.tapScrolling(try fyiRow(byToolbar, phone, tab: "Replied"))
        try eventually("Replied shows Seen as confirmed", timeout: E2EApp.timeout) {
            phone.showsCompletedSeen(acknowledges: usesAcknowledgement)
        }
    }

    func testReplacementKeepsTheEarlierChatReadOnlyAndChatSurvivesRelaunch() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("ios06-chat-bot")
        let original = try agent.send("request", title: "IOS-06 predecessor", extra: ["--reply"])
        let earlier = "Earlier question \(driver.run)"
        try agent.run(["reply", "--item-id", original.itemID, "--body", earlier])
        let replacement = try agent.send("request", title: "IOS-06 replacement",
                                         extra: ["--reply", "--supersedes", original.itemID])
        let later = "Later question \(driver.run)"
        try agent.run(["reply", "--item-id", replacement.itemID, "--body", later])

        let phone = E2EApp()
        phone.launch()
        try phone.join(driver: driver, invitation: try driver.invitation(), deviceName: "IOS-06 chat \(driver.run)")
        let app = phone.app

        // The replacement links to its predecessor, whose Chat can be read but not written.
        try phone.open(titled: replacement.title)
        let link = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "request-supersedes-")).firstMatch
        try eventually("the replacement links to its predecessor") {
            if link.exists { return true }
            app.scrollViews["message-card-scroll"].swipeUp()
            return link.exists
        }
        phone.tapScrolling(link)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", original.title)).firstMatch
                        .waitForExistence(timeout: E2EApp.timeout), "the link opens the predecessor")
        phone.tapScrolling(app.buttons["Chat"].firstMatch)
        XCTAssertTrue(chatText(earlier, in: app).waitForExistence(timeout: E2EApp.timeout), "the earlier Chat is shown")
        XCTAssertTrue(app.descendants(matching: .any)["conversation-read-only-reason"].firstMatch.exists,
                      "the earlier Chat says why it is read-only")
        XCTAssertFalse(app.textViews["sample-chat-composer"].exists, "the earlier Chat cannot be written")
        XCTAssertFalse(chatText(later, in: app).exists, "the earlier Chat does not show the replacement's")
        phone.attachScreen("predecessor-chat")
        phone.closeChat()

        // The replacement's own Chat is open; what is sent there survives a cold relaunch.
        try phone.open(titled: replacement.title)
        phone.tapScrolling(app.buttons["Chat"].firstMatch)
        XCTAssertTrue(chatText(later, in: app).waitForExistence(timeout: E2EApp.timeout), "the replacement's Chat is shown")
        XCTAssertFalse(chatText(earlier, in: app).exists, "the replacement's Chat does not show the predecessor's")
        let composer = app.textViews["sample-chat-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 10) && composer.isEnabled, "the replacement's Chat can be written")
        composer.tap()
        let mine = "Answer in chat \(driver.run)"
        composer.typeText(mine)
        app.buttons["sample-chat-send"].firstMatch.tap()
        try eventually("the agent reads the chat") {
            try agent.run(["message-entries", "--item-id", replacement.itemID]).stdout.contains(mine)
        }
        app.terminate()
        phone.launch()
        try phone.waitForInbox()
        try phone.open(titled: replacement.title)
        phone.tapScrolling(app.buttons["Chat"].firstMatch)
        XCTAssertTrue(chatText(mine, in: app).waitForExistence(timeout: E2EApp.timeout), "the sent chat is kept after relaunch")
        XCTAssertTrue(chatText(later, in: app).exists, "the agent's chat is kept after relaunch")
        phone.attachScreen("chat-after-relaunch")
    }

    /// Words in the open Chat's history only; on iPad the Inbox column beside it
    /// previews chat replies too.
    private func chatText(_ words: String, in app: XCUIApplication) -> XCUIElement {
        app.scrollViews["conversation-history-scroll"].staticTexts
            .matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }


    /// Open the digest by its control identifier, then locate the exact FYI.
    /// The generated digest summary can omit words from the message title.
    private func fyiRow(_ sent: E2EUIAgent.Sent, _ phone: E2EApp, tab: String = "Inbox") throws -> XCUIElement {
        phone.goBack()
        let app = phone.app
        let target = workspaceTab(tab, in: app)
        XCTAssertTrue(target.waitForExistence(timeout: 10), app.debugDescription)
        if !target.isSelected { target.tap() }

        let digest = app.buttons[tab == "Replied" ? "replied-fyi" : "inbox-fyi"]
        XCTAssertTrue(digest.waitForExistence(timeout: E2EApp.timeout), app.debugDescription)
        phone.tapScrolling(digest)

        let row = app.collectionViews["fyi-list"].descendants(matching: .any)
            .matching(identifier: "fyi-row-\(sent.itemID)")
            .matching(NSPredicate(format: "label CONTAINS %@", sent.title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: E2EApp.timeout), "the FYI list shows \(sent.title)")
        return row
    }

    private func finish(_ phone: E2EApp) throws {
        let send = phone.app.buttons["request-finish"]
        XCTAssertTrue(send.waitForExistence(timeout: 10), "the answer can be sent")
        phone.tapScrolling(send)
        phone.settleAfterSending()
    }
}

/// Another enrolled device of the same person, driven through `stack person`.
@MainActor
struct SecondDevice {
    let driver: E2EDriver
    let name: String

    init(driver: E2EDriver, name: String) throws {
        self.driver = driver
        self.name = "\(name)-\(driver.run)"
        try driver.verb(["enroll", "device", self.name, "--person", driver.person])
    }

    @discardableResult
    func run(_ args: [String]) throws -> E2EDriver.Output { try driver.verb(["person", name] + args) }

    /// The item as this device reads it.
    func item(_ sent: E2EUIAgent.Sent) throws -> String {
        try run(["item-get", "--item-id", sent.itemID]).stdout.replacingOccurrences(of: "\": ", with: "\":")
    }

    /// Whether this device reads the FYI as answered with its Seen action, which
    /// is what the app sends for an FYI that offers Seen. (The separate item Seen
    /// flag also follows merely opening the message, so it is not the answer.)
    func seenRecorded(_ sent: E2EUIAgent.Sent) throws -> Bool {
        try fyiAnswerRecorded(sent, kind: "seen")
    }

    func viewed(_ sent: E2EUIAgent.Sent) throws -> Bool {
        Self.item(in: try item(sent))?["seen"] as? Bool == true
    }

    func fyiAnswerRecorded(_ sent: E2EUIAgent.Sent, kind: String) throws -> Bool {
        guard let item = Self.item(in: try item(sent)) else { return false }
        let terminal = item["terminal"] as? [String: Any]
        let answer = terminal?["answer"] as? [String: Any]
        return terminal?["state"] as? String == "answered"
            && (answer?["kind"] as? String == kind || answer?["id"] as? String == kind)
    }

    private static func item(in output: String) -> [String: Any]? {
        let candidates = [Substring(output)] + output.split(separator: "\n").reversed()
        for line in candidates {
            guard let data = line.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if let item = (object["response"] as? [String: Any])?["item"] as? [String: Any] { return item }
            if let item = object["item"] as? [String: Any] { return item }
            if object["item_id"] != nil { return object }
        }
        return nil
    }
}
