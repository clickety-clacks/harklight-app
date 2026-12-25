import XCTest

/// IOS-10: the open message joins a thread. A Server that gives every message
/// a thread hides it while the thread holds one message, and sends the first
/// message's thread in a later change once a second message joins. If that
/// first message is the one open, the app shows its thread the way picking a
/// threaded message does, and the message stays open.
@MainActor
final class OpenMessageJoinsThreadTests: XCTestCase {
    /// How long the thread may take to show once the second message is in
    /// the Inbox: the live feed's change, not a reselect or relaunch.
    private let threadShows: TimeInterval = 20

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

    /// Sends a lone message and returns the thread the Server gave it.
    private func sendFirst(_ agent: E2EUIAgent, _ title: String) throws -> (E2EUIAgent.Sent, String) {
        let sent = try agent.send("request", title: title, extra: ["--choice", "Proceed"])
        guard let thread = E2EUIAgent.find(sent.raw, "thread") else {
            throw XCTSkip("does not apply: this Server gives a message no thread of its own")
        }
        return (sent, thread)
    }

    private func sendSecond(_ agent: E2EUIAgent, _ title: String, thread: String) throws -> E2EUIAgent.Sent {
        try agent.send("request", title: title, extra: ["--choice", "Proceed", "--thread", thread])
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

    private func showsMessage(_ title: String, _ app: XCUIApplication) -> Bool {
        app.buttons.matching(NSPredicate(format: "identifier == 'request-heading' AND label CONTAINS %@", title))
            .firstMatch.exists
    }

    /// A row in the Inbox list, not in the thread beside it.
    private func listRow(_ title: String, _ app: XCUIApplication) -> XCUIElement? {
        let rows = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "request-row-", title)).allElementsBoundByIndex
        let list = threadList(app)
        return rows.first { row in
            !list.exists || !list.frame.contains(CGPoint(x: row.frame.midX, y: row.frame.midY))
        }
    }

    /// Picks a message in a list that sits beside the open message.
    private func pick(_ title: String, _ device: E2EApp) throws {
        let app = device.app
        let deadline = Date().addingTimeInterval(E2EApp.timeout)
        while Date() < deadline {
            if let row = listRow(title, app), row.isHittable {
                row.tap()
                break
            }
            let show = app.buttons["Show Sidebar"].firstMatch
            if show.exists, show.isHittable { show.tap() }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        guard app.buttons.matching(NSPredicate(format: "identifier == 'request-heading' AND label CONTAINS %@", title))
            .firstMatch.waitForExistence(timeout: 10) else {
            device.attachScreen("pick-failed")
            throw E2EUIError("\(title) did not open")
        }
    }

    func testOpenMessageGainsItsThreadOnIPhone() throws {
        guard !isPad else { throw XCTSkip("Requires iPhone.") }
        let (_, device, agent) = try start("joins-phone")
        defer { device.app.terminate() }
        let app = device.app
        let (first, thread) = try sendFirst(agent, "Open on phone")
        try device.open(titled: first.title)
        device.attachScreen("phone-first-open-alone")

        let back = app.buttons.matching(identifier: "BackButton").firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 10), app.debugDescription)
        let backToInbox = back.label
        let second = try sendSecond(agent, "Joins on phone", thread: thread)
        // The thread arrives under the open message, which stays open; Back
        // then names the thread instead of the Inbox. Reopening the message
        // would show the thread anyway, so the test only waits and goes Back.
        try? eventually("Back leads to the thread", timeout: threadShows) {
            back.exists && back.label != backToInbox
        }
        XCTAssertTrue(showsMessage(first.title, app), "the open message stays open")
        device.attachScreen("phone-first-open-after-join")
        back.tap()
        XCTAssertTrue(threadList(app).waitForExistence(timeout: 5) && threadHolds([first.title, second.title], app),
                      "Back from the open message leads to its thread, as for a picked threaded message")
        device.attachScreen("phone-back-shows-thread")
    }

    func testOpenMessageGainsItsThreadColumnOnIPad() throws {
        guard isPad else { throw XCTSkip("Requires iPad.") }
        let (_, device, agent) = try start("joins-pad")
        defer {
            device.app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        let app = device.app
        XCUIDevice.shared.orientation = .landscapeLeft
        let (first, thread) = try sendFirst(agent, "Open on pad")
        try pick(first.title, device)
        XCTAssertFalse(threadList(app).waitForExistence(timeout: 3), "a lone message shows no thread column")
        device.attachScreen("pad-first-open-alone")

        let second = try sendSecond(agent, "Joins on pad", thread: thread)
        try eventually("the open message shows its thread column", timeout: threadShows) {
            threadHolds([first.title, second.title], app)
        }
        XCTAssertTrue(showsMessage(first.title, app), "the open message stays open")
        device.attachScreen("pad-thread-column-beside-open-message")
    }

    /// An unfolded Duo keeps the thread on the list's own column.
    func testOpenMessageGainsItsThreadOnUnfoldedDuo() throws {
        guard isPad else { throw XCTSkip("Requires iPad (the Duo window shape).") }
        let (_, device, agent) = try start("joins-duo", arguments: ["--harklight-test-viewport=duo-unfolded-portrait"])
        defer { device.app.terminate() }
        let app = device.app
        let (first, thread) = try sendFirst(agent, "Open on duo")
        try pick(first.title, device)
        XCTAssertFalse(threadList(app).waitForExistence(timeout: 3), "a lone message shows no thread")
        device.attachScreen("duo-first-open-alone")

        let second = try sendSecond(agent, "Joins on duo", thread: thread)
        // The list column is hidden beside the open message in this shape;
        // Show Sidebar reveals it without picking anything.
        try eventually("the open message's thread shows in the list column", timeout: threadShows) {
            if threadHolds([first.title, second.title], app) { return true }
            let show = app.buttons["Show Sidebar"].firstMatch
            if show.exists, show.isHittable { show.tap() }
            return false
        }
        XCTAssertTrue(showsMessage(first.title, app), "the open message stays open")
        device.attachScreen("duo-thread-beside-open-message")
    }
}
