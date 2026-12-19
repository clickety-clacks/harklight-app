import XCTest

/// Not pressing, Buried and Undo, through the real Server's ordering.
@MainActor
final class ImportanceFeedbackTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testAdministratorMarksAndUnmarksMessages() throws {
        let (driver, server, device) = try start(administrator: true)
        defer { device.app.terminate() }
        let app = device.app
        let messages = try sendMessages(driver, server: server)
        let pressing = try XCTUnwrap(device.row(titled: messages.pressing.title))

        // Only the High row offers Not pressing, and no row offers Buried.
        XCTAssertTrue(app.buttons["importance-not_pressing"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(app.buttons.matching(identifier: "importance-not_pressing").count, 1)
        XCTAssertFalse(app.buttons["importance-buried"].exists)
        try settle(messages, in: app)
        device.attachScreen("not-pressing-before")

        app.buttons["importance-not_pressing"].tap()
        try eventually("the row reads Marked not pressing") { pressing.label.contains("Marked not pressing") }
        XCTAssertFalse(pressing.label.contains("High priority"), "the High mark is gone")
        try eventually("the message moves below one that ranks higher") {
            order(of: messages, in: app).firstIndex(of: messages.pressing.title) == 1
        }
        XCTAssertFalse(app.buttons["importance-not_pressing"].exists, "a marked message offers neither control")
        device.attachScreen("not-pressing-after")

        pressing.buttons["importance-undo"].tap()
        try eventually("Undo restores the High mark and place") {
            pressing.label.contains("High priority") && app.buttons["importance-not_pressing"].exists
                && order(of: messages, in: app).first == messages.pressing.title
        }

        // Buried, in the view of the last message in the list.
        let last = try XCTUnwrap(order(of: messages, in: app).last)
        try open(last, in: device)
        let buried = app.buttons["importance-buried"]
        XCTAssertTrue(buried.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Needs an answer"].exists, app.debugDescription)
        device.attachScreen("buried-before")
        buried.tap()
        XCTAssertTrue(app.staticTexts["importance-marked-buried"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["request-priority"].waitForExistence(timeout: 10))
        XCTAssertFalse(buried.exists)
        device.attachScreen("buried-after")

        // The row carries the same mark, near the top, and can undo it.
        let row = try XCTUnwrap(device.row(titled: last))
        try eventually("the row carries the mark") { row.label.contains("Marked buried") }
        XCTAssertTrue(row.label.contains("High priority"))
        XCTAssertLessThan(try XCTUnwrap(order(of: messages, in: app).firstIndex(of: last)), 2)
        device.attachScreen("buried-after-list")
        row.buttons["importance-undo"].tap()
        try eventually("Undo returns the message to the end of the list") {
            !row.label.contains("Marked buried") && order(of: messages, in: app).last == last
        }

        // The Server recorded each step with the place it was taken from.
        try eventually("the Server records the open, the marks and both Undos") {
            try driver.importanceTrace().compactMap { $0["event"] as? String }
                == ["not_pressing", "undo", "opened", "buried", "undo"]
        }
        let trace = try driver.importanceTrace()
        XCTAssertEqual(context(trace[0]), ["list", "priority", "1", "0"], "Not pressing sends the row's place")
        XCTAssertEqual(context(trace[2]), ["list", "priority", "5", "4"])
        XCTAssertEqual(context(trace[3]), context(trace[2]), "Buried sends the place of the open that led to it")
    }

    func testBuriedFollowsHowTheMessageWasOpened() throws {
        let (driver, server, device) = try start(administrator: true)
        defer { device.app.terminate() }
        let app = device.app
        let messages = try sendMessages(driver, server: server)
        try settle(messages, in: app)
        let places = order(of: messages, in: app)
        let buried = app.buttons["importance-buried"]

        try open(places[0], in: device)
        XCTAssertFalse(buried.waitForExistence(timeout: 2), "a High message is not offered Buried")
        try open(places[2], in: device)
        XCTAssertFalse(buried.waitForExistence(timeout: 2), "two waiting messages above are too few")
        try open(places[3], in: device)
        XCTAssertTrue(buried.waitForExistence(timeout: 10), "three waiting messages above are enough")

        // Opened by the agent instead of from the list.
        device.goBack()
        let shown = try XCTUnwrap(messages.all.first { $0.title == places[3] })
        try messages.agent.run(["show", "--item-id", shown.itemID])
        XCTAssertTrue(app.scrollViews["message-card-scroll"].waitForExistence(timeout: E2EApp.timeout))
        XCTAssertFalse(buried.waitForExistence(timeout: 2), "an agent's Show is not finding it in the list")
        device.goBack()

        // Found in Posted order.
        app.buttons["inbox-sort"].firstMatch.tap()
        app.buttons["Posted"].firstMatch.tap()
        XCTAssertTrue(app.buttons["importance-not_pressing"].waitForExistence(timeout: 10),
                      "Not pressing is offered in either order")
        try open(try XCTUnwrap(order(of: messages, in: app).last { $0 != messages.pressing.title }), in: device)
        XCTAssertFalse(buried.waitForExistence(timeout: 2), "Buried needs Priority order")

        try eventually("every open is recorded") { try driver.importanceTrace().count == 5 }
        let opens = try driver.importanceTrace()
        XCTAssertEqual(opens.map { $0["event"] as? String }, Array(repeating: "opened", count: 5))
        XCTAssertEqual(opens.prefix(4).map(context), [["list", "priority", "1", "0"], ["list", "priority", "3", "2"],
                                                      ["list", "priority", "4", "3"], ["agent"]])
        XCTAssertEqual(context(opens[4]).prefix(2), ["list", "posted"])
    }

    func testOrdinaryAccountSeesAndSendsNothing() throws {
        let (driver, server, device) = try start(administrator: false)
        defer { device.app.terminate() }
        let app = device.app
        let messages = try sendMessages(driver, server: server)
        let pressing = try XCTUnwrap(device.row(titled: messages.pressing.title))
        XCTAssertTrue(pressing.label.contains("High priority"), pressing.label)
        XCTAssertFalse(app.buttons["importance-not_pressing"].exists, app.debugDescription)
        try open(try XCTUnwrap(order(of: messages, in: app).last), in: device)
        XCTAssertFalse(app.buttons["importance-buried"].waitForExistence(timeout: 2), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Needs an answer"].exists)
        XCTAssertEqual(try driver.importanceTrace().count, 0, "opening messages leaves no trace")
    }

    // MARK: Fixture

    private struct Messages {
        let agent: E2EUIAgent
        let pressing: E2EUIAgent.Sent
        let ordinary: [E2EUIAgent.Sent]
        var all: [E2EUIAgent.Sent] { [pressing] + ordinary }
    }

    private func start(administrator: Bool) throws -> (E2EDriver, String?, E2EApp) {
        var driver = try E2EDriver.connect()
        var server: String?
        if administrator {
            let ranked = try driver.rankingServer(scores: ["Confirm the hall booking": 0.85, "Choose a date for the picnic": 0.6])
            try driver.turnOnImportanceFeedback(server: ranked)
            server = ranked
        }
        let device = E2EApp()
        device.launch()
        try device.join(driver: driver, invitation: try driver.invitation(person: driver.person, server: server),
                        deviceName: "Importance \(driver.run)", person: driver.person, server: server)
        XCTAssertEqual(try driver.importanceFeedbackOffered(), administrator)
        return (driver, server, device)
    }

    private func sendMessages(_ driver: E2EDriver, server: String?) throws -> Messages {
        let name = "garden-club-\(driver.run.suffix(6))"
        try driver.verb(["enroll", "agent", name, "--person", driver.person] + (server.map { ["--server", $0] } ?? []))
        let grant = try driver.findIdentity(name)["sender_grant"] as? String ?? "app:e2e/"
        let agent = E2EUIAgent(driver: driver, identity: name, senderID: grant + name)
        // Plain titles, so the rows are as tall as a person's and the pictures read as one.
        func send(_ title: String, _ body: String, _ extra: [String] = []) throws -> E2EUIAgent.Sent {
            let json = try XCTUnwrap(try agent.run(["send", "--session", "new", "--sender-id", agent.senderID,
                                                    "--type", "request", "--title", title, "--body", body,
                                                    "--choice", "Yes", "--choice", "Not yet"] + extra).json)
            return E2EUIAgent.Sent(title: title, itemID: try XCTUnwrap(E2EUIAgent.find(json, "item_id")), raw: json)
        }
        let ordinary = try [
            send("Pick a photo for the club page", "Two photos are ready. Which one should go at the top?"),
            send("Choose a date for the picnic", "The park is free on both Saturdays next month."),
            send("Order more seed trays", "Six trays are left. A new box holds twenty-four."),
            send("Rename the spring newsletter", "The committee suggested three names."),
        ]
        let pressing = try send("Confirm the hall booking", "The hall is holding Friday evening for the choir.",
                                ["--importance", "high"])
        return Messages(agent: agent, pressing: pressing, ordinary: ordinary)
    }

    /// Waits for the ranking: High first, the picnic next.
    private func settle(_ messages: Messages, in app: XCUIApplication) throws {
        try eventually("the list is in ranked order") {
            Array(order(of: messages, in: app).prefix(2)) == [messages.pressing.title, messages.ordinary[1].title]
        }
    }

    /// via, order, position and waiting_above, as recorded.
    private func context(_ row: [String: Any]) -> [String] {
        let context = row["context"] as? [String: Any] ?? [:]
        return ["via", "order", "position", "waiting_above"].compactMap { name in context[name].map { "\($0)" } }
    }

    private func row(_ title: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'request-row-' AND label CONTAINS %@", title)).firstMatch
    }

    private func scrollToTop(_ app: XCUIApplication) {
        for _ in 0..<2 { app.collectionViews.firstMatch.swipeDown() }
    }

    /// This journey's titles from the top of the list down, scrolling through it
    /// because a small screen shows only some of them. Ends at the top.
    private func order(of messages: Messages, in app: XCUIApplication) -> [String] {
        var found: [String] = []
        scrollToTop(app)
        for _ in 0..<5 {
            found += messages.all.map(\.title).filter { !found.contains($0) }.compactMap { title -> (String, CGFloat)? in
                let row = self.row(title, in: app)
                return row.exists ? (title, row.frame.minY) : nil
            }.sorted { $0.1 < $1.1 }.map(\.0)
            if found.count == messages.all.count { break }
            app.collectionViews.firstMatch.swipeUp(velocity: .slow)
        }
        scrollToTop(app)
        return found
    }

    /// Opens a message from its row in the list, scrolling down to it.
    private func open(_ title: String, in device: E2EApp) throws {
        let app = device.app
        device.goBack()
        scrollToTop(app)
        let row = self.row(title, in: app)
        for _ in 0..<5 where !(row.exists && row.frame.midY < app.frame.height * 0.75) {
            app.collectionViews.firstMatch.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(row.exists, "\(title) is in the list")
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        XCTAssertTrue(app.scrollViews["message-card-scroll"].waitForExistence(timeout: E2EApp.timeout), "\(title) opens")
    }
}
