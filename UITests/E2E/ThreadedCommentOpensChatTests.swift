import XCTest

/// IOS-11: a comment in the Inbox list on a message that is in a thread. The
/// agent comments on the first of two messages in one thread, and the comment
/// shows in the Inbox list as its own row. Tapping it opens that message inside
/// its thread with its Chat open, as tapping a comment on a lone message does.
@MainActor
final class ThreadedCommentOpensChatTests: XCTestCase {
    /// How long Chat may take to open after the comment is tapped.
    private let chatOpens: TimeInterval = 20

    override func setUp() {
        continueAfterFailure = false
    }

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private func start(_ name: String, arguments: [String] = []) throws -> (E2EDriver, E2EApp, E2EUIAgent) {
        let driver = try E2EDriver.connect()
        let device = E2EApp()
        device.launch(arguments: arguments)
        try device.join(driver: driver, invitation: try driver.invitation(), deviceName: "\(name) \(driver.run)")
        return (driver, device, try driver.enrollAgent(name))
    }

    /// Two messages in one thread; the first is the one the agent comments on.
    private func sendThread(_ agent: E2EUIAgent, _ label: String) throws -> (E2EUIAgent.Sent, E2EUIAgent.Sent) {
        let first = try agent.send("request", title: "Commented \(label)", extra: ["--choice", "Proceed", "--reply"])
        guard let thread = E2EUIAgent.find(first.raw, "thread") else {
            throw XCTSkip("does not apply: this Server gives a message no thread of its own")
        }
        let second = try agent.send("request", title: "Beside \(label)",
                                    extra: ["--choice", "Proceed", "--reply", "--thread", thread])
        return (first, second)
    }

    private func comment(_ text: String, on message: E2EUIAgent.Sent, _ agent: E2EUIAgent,
                         _ driver: E2EDriver) throws -> String {
        let body = "\(text) \(driver.run)"
        try agent.run(["reply", "--item-id", message.itemID, "--body", body])
        return body
    }

    /// The comment's own row in the Inbox list.
    private func commentRow(_ body: String, _ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "normal-reply-item-"))
            .containing(NSPredicate(format: "label CONTAINS %@", body)).firstMatch
    }

    /// Taps the comment in the Inbox list, revealing the list beside an open
    /// message where the layout hides it, and pulling to refresh until it shows.
    private func tapComment(_ body: String, _ device: E2EApp) throws {
        let app = device.app
        let row = commentRow(body, app)
        let deadline = Date().addingTimeInterval(E2EApp.timeout)
        while Date() < deadline {
            if row.exists, row.isHittable {
                row.tap()
                return
            }
            let show = app.buttons["Show Sidebar"].firstMatch
            if show.exists, show.isHittable {
                show.tap()
            } else if !row.exists {
                let list = app.collectionViews.firstMatch
                if list.exists, list.isHittable { list.swipeDown() }
            }
            _ = row.waitForExistence(timeout: 2)
        }
        device.attachScreen("comment-row-missing")
        throw E2EUIError("the comment \(body) did not show in the Inbox list")
    }

    private func showsMessage(_ title: String, _ app: XCUIApplication) -> Bool {
        app.buttons.matching(NSPredicate(format: "identifier == 'request-heading' AND label CONTAINS %@", title))
            .firstMatch.exists
    }

    /// The message's Chat is open and shows the comment.
    private func chatShows(_ body: String, _ app: XCUIApplication) -> Bool {
        let history = app.scrollViews["conversation-history-scroll"].firstMatch
        return history.exists && history.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", body)).firstMatch.exists
    }

    private func threadList(_ app: XCUIApplication) -> XCUIElement {
        app.collectionViews["inbox-thread-list"].firstMatch
    }

    private func threadHolds(_ titles: [String], _ app: XCUIApplication) -> Bool {
        let list = threadList(app)
        return list.exists && titles.allSatisfy { title in
            list.descendants(matching: .any).matching(NSPredicate(
                format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "request-row-", title)).firstMatch.exists
        }
    }

    private func assertChatOpens(_ body: String, on message: E2EUIAgent.Sent, _ device: E2EApp,
                                 _ screen: String) throws {
        let app = device.app
        do {
            try eventually("the commented message opens with its Chat", timeout: chatOpens) {
                chatShows(body, app) && showsMessage(message.title, app)
            }
        } catch {
            device.attachScreen("\(screen)-failed")
            throw error
        }
        device.attachScreen(screen)
    }

    /// Answers a message's first choice in the app, as a person does before an
    /// agent comments; the message then belongs to Replied.
    private func answer(_ message: E2EUIAgent.Sent, _ device: E2EApp) throws {
        let app = device.app
        try device.open(titled: message.title)
        device.tapScrolling(app.buttons["Proceed"].firstMatch)
        let send = app.buttons["request-finish"]
        XCTAssertTrue(send.waitForExistence(timeout: 10), "the answer can be sent")
        device.tapScrolling(send)
        device.settleAfterSending()
        device.goBack()
    }

    /// In the thread list, the open message's row shows as selected; tapping it
    /// opens the message again.
    private func reopenFromThread(_ message: E2EUIAgent.Sent, _ device: E2EApp, _ screen: String) throws {
        let app = device.app
        let row = threadList(app).descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "request-row-", message.title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        device.attachScreen("\(screen)-thread-before-tap")
        row.tap()
        do {
            try eventually("tapping the selected row in the thread opens the message", timeout: 10) {
                app.scrollViews["message-card-scroll"].exists && showsMessage(message.title, app)
                    && !threadList(app).isHittable
            }
        } catch {
            device.attachScreen("\(screen)-failed")
            throw error
        }
        device.attachScreen(screen)
    }

    /// Closes Chat. A sheet with a smaller resting height can need a second
    /// drag of its grabber before it closes, so the drag is repeated.
    private func closeChat(_ device: E2EApp) {
        let app = device.app
        let history = app.scrollViews["conversation-history-scroll"]
        let grabber = app.buttons["Sheet Grabber"]
        for _ in 0..<3 where history.exists && grabber.exists {
            grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.2, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
            _ = history.waitForNonExistence(timeout: 3)
        }
        if history.exists { device.closeChat() }
    }

    /// The thread holds both messages, revealing its column where the layout
    /// hides it beside the open message.
    private func assertThreadShows(_ titles: [String], _ app: XCUIApplication, _ what: String) throws {
        try eventually(what, timeout: 10) {
            if threadHolds(titles, app) { return true }
            app.buttons.matching(identifier: "Show Sidebar").allElementsBoundByIndex
                .first(where: \.isHittable)?.tap()
            return false
        }
    }

    func testThreadedCommentOpensChatOnIPhone() throws {
        guard !isPad else { throw XCTSkip("Requires iPhone.") }
        let (driver, device, agent) = try start("comment-phone")
        defer { device.app.terminate() }
        let app = device.app
        let (first, second) = try sendThread(agent, "on phone")
        let body = try comment("Comment for the phone", on: first, agent, driver)

        try tapComment(body, device)
        try assertChatOpens(body, on: first, device, "phone-comment-opens-chat")

        // The message opened inside its thread: Back leads to the thread.
        closeChat(device)
        XCTAssertTrue(showsMessage(first.title, app), "closing Chat leaves the commented message open")
        let back = app.buttons.matching(identifier: "BackButton").firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 10), app.debugDescription)
        back.tap()
        XCTAssertTrue(threadList(app).waitForExistence(timeout: 5) && threadHolds([first.title, second.title], app),
                      "Back from the commented message leads to its thread")
        device.attachScreen("phone-back-shows-thread")
        try reopenFromThread(first, device, "phone-selected-row-reopens")
    }

    /// The usual case: the agent comments after the person has answered, so
    /// the commented message is in Replied while its comment is in Inbox.
    func testCommentOnAnsweredThreadedMessageOpensChatOnIPhone() throws {
        guard !isPad else { throw XCTSkip("Requires iPhone.") }
        let (driver, device, agent) = try start("answered-phone")
        defer { device.app.terminate() }
        let app = device.app
        let (first, second) = try sendThread(agent, "answered on phone")
        try answer(first, device)
        let body = try comment("Comment after the answer", on: first, agent, driver)

        try tapComment(body, device)
        try assertChatOpens(body, on: first, device, "phone-answered-comment-opens-chat")
        closeChat(device)
        let back = app.buttons.matching(identifier: "BackButton").firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 10), app.debugDescription)
        back.tap()
        XCTAssertTrue(threadList(app).waitForExistence(timeout: 5) && threadHolds([first.title, second.title], app),
                      "Back from the commented message leads to its thread")
        try reopenFromThread(first, device, "phone-answered-selected-row-reopens")
    }

    /// A comment on a message in no thread, answered first.
    func testCommentOnAnsweredLoneMessageOpensChatOnIPhone() throws {
        guard !isPad else { throw XCTSkip("Requires iPhone.") }
        let (driver, device, agent) = try start("lone-phone")
        defer { device.app.terminate() }
        let lone = try agent.send("request", title: "Lone on phone", extra: ["--choice", "Proceed", "--reply"])
        try answer(lone, device)
        let body = try comment("Comment on a lone message", on: lone, agent, driver)
        try tapComment(body, device)
        try assertChatOpens(body, on: lone, device, "phone-lone-comment-opens-chat")
    }

    func testThreadedCommentOpensChatOnIPad() throws {
        guard isPad else { throw XCTSkip("Requires iPad.") }
        // Portrait: a wide landscape iPad keeps Chat open in its own column
        // beside every message, so only portrait opens it as a popover.
        XCUIDevice.shared.orientation = .portrait
        let (driver, device, agent) = try start("comment-pad")
        defer { device.app.terminate() }
        let app = device.app
        let (first, second) = try sendThread(agent, "on pad")
        let body = try comment("Comment for the pad", on: first, agent, driver)

        // From the Inbox list with nothing open.
        try tapComment(body, device)
        try assertChatOpens(body, on: first, device, "pad-comment-opens-chat")
        closeChat(device)
        try assertThreadShows([first.title, second.title], app, "the thread shows beside the commented message")

        // A later comment while the message and its thread are already open.
        let later = try comment("Later comment for the pad", on: first, agent, driver)
        try tapComment(later, device)
        try assertChatOpens(later, on: first, device, "pad-open-message-comment-opens-chat")
        closeChat(device)
        try assertThreadShows([first.title, second.title], app, "the thread stays beside the commented message")
    }

    /// A wide landscape iPad: the thread opens as its own column and Chat in
    /// its column beside the message.
    func testThreadedCommentOpensChatOnIPadLandscape() throws {
        guard isPad else { throw XCTSkip("Requires iPad.") }
        XCUIDevice.shared.orientation = .landscapeLeft
        let (driver, device, agent) = try start("comment-pad-wide")
        defer {
            device.app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        let app = device.app
        let (first, second) = try sendThread(agent, "on wide pad")
        try answer(first, device)
        let body = try comment("Comment for the wide pad", on: first, agent, driver)
        try tapComment(body, device)
        try assertChatOpens(body, on: first, device, "wide-pad-comment-opens-chat")
        try eventually("the thread column shows beside the commented message", timeout: 10) {
            threadHolds([first.title, second.title], app)
        }
        try reopenFromThread(first, device, "wide-pad-selected-row-reopens")
    }

    /// An unfolded Duo keeps the thread on the list's own column.
    func testThreadedCommentOpensChatOnUnfoldedDuo() throws {
        guard isPad else { throw XCTSkip("Requires iPad (the Duo window shape).") }
        let (driver, device, agent) = try start("comment-duo", arguments: ["--harklight-test-viewport=duo-unfolded-portrait"])
        defer { device.app.terminate() }
        let app = device.app
        let (first, second) = try sendThread(agent, "on duo")
        let body = try comment("Comment for the duo", on: first, agent, driver)

        try tapComment(body, device)
        try assertChatOpens(body, on: first, device, "duo-comment-opens-chat")
        closeChat(device)
        XCTAssertTrue(showsMessage(first.title, app), "closing Chat leaves the commented message open")
        try eventually("the commented message's thread shows in the list column", timeout: 10) {
            if threadHolds([first.title, second.title], app) { return true }
            let show = app.buttons["Show Sidebar"].firstMatch
            if show.exists, show.isHittable { show.tap() }
            let back = app.buttons.matching(identifier: "BackButton").firstMatch
            if back.exists, back.isHittable, !threadList(app).exists { back.tap() }
            return false
        }
        device.attachScreen("duo-thread-beside-commented-message")
    }
}
