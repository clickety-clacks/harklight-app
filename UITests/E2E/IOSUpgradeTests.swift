import XCTest

/// UP-03: version cell C on the simulator (area: upgrade). A Server upgrade
/// keeps what the person already had, and so does installing the candidate
/// app over the previous release. Each runs only in the cell that supplies
/// what it upgrades from; elsewhere it reports not run.
@MainActor
final class IOSUpgradeTests: XCTestCase {
    private let environment = ProcessInfo.processInfo.environment

    override func setUp() {
        continueAfterFailure = false
    }

    func testServerUpgradeKeepsMessagesAnswersAndChat() throws {
        guard let package = environment["HARKLIGHT_E2E_UPGRADE_SERVER_PACKAGE"], !package.isEmpty else {
            throw XCTSkip("needs HARKLIGHT_E2E_UPGRADE_SERVER_PACKAGE (version cell C for a Server release)")
        }
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("up-server-bot")
        let phone = E2EApp()
        phone.launch()
        try phone.join(driver: driver, invitation: try driver.invitation(), deviceName: "UP server \(driver.run)")
        let state = try makeState(phone, agent: agent, driver: driver)

        try driver.upgradeServer(to: package)
        try checkState(state, phone, agent: agent, driver: driver, after: "the Server upgrade")
        phone.app.terminate()
        phone.launch()
        try checkState(state, phone, agent: agent, driver: driver, after: "the Server upgrade and a relaunch")
    }

    func testAppUpgradeKeepsTheAccountAndMessages() throws {
        guard let commit = environment["HARKLIGHT_E2E_PREVIOUS_APP_COMMIT"], !commit.isEmpty else {
            throw XCTSkip("needs HARKLIGHT_E2E_PREVIOUS_APP_COMMIT (version cell C for an app release)")
        }
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("up-app-bot")

        // The previous release, as a person had it.
        try driver.installApp("previous")
        let phone = E2EApp()
        phone.launch()
        try phone.join(driver: driver, invitation: try driver.invitation(), deviceName: "UP app \(driver.run)",
                       previousBuild: true)
        let state = try makeState(phone, agent: agent, driver: driver)
        phone.app.terminate()

        // The candidate installed over it, as an update does.
        try driver.installApp("candidate")
        phone.launch()
        XCTAssertTrue(phone.inboxReady.waitForExistence(timeout: 90), "the updated app opens the account it had")
        try checkState(state, phone, agent: agent, driver: driver, after: "the app update from \(commit.prefix(12))")
    }

    private struct State {
        let open: E2EUIAgent.Sent
        let answered: E2EUIAgent.Sent
        let chatted: E2EUIAgent.Sent
        let chat: String
        let agentChat: String
    }

    /// A message still open, one answered, and one with Chat both ways.
    private func makeState(_ phone: E2EApp, agent: E2EUIAgent, driver: E2EDriver) throws -> State {
        let app = phone.app
        let open = try agent.send("request", title: "UP open", extra: ["--choice", "Proceed"])
        let answered = try agent.send("request", title: "UP answered", extra: ["--choice", "Proceed"])
        let chatted = try agent.send("request", title: "UP chatted", extra: ["--reply"])
        let agentChat = "Agent before upgrade \(driver.run)"
        try agent.run(["reply", "--item-id", chatted.itemID, "--body", agentChat])
        XCTAssertNotNil(phone.row(titled: open.title), "the open message arrives")

        try phone.open(titled: answered.title)
        phone.tapScrolling(app.buttons["Proceed"].firstMatch)
        let send = app.buttons["request-finish"]
        XCTAssertTrue(send.waitForExistence(timeout: 10), "the answer can be sent")
        phone.tapScrolling(send)
        phone.settleAfterSending()
        try eventually("the agent reads the answer") {
            try agent.run(["message-get", "--item-id", answered.itemID]).stdout.contains("\"answered\"")
        }

        try phone.open(titled: chatted.title)
        phone.tapScrolling(app.buttons["Chat"].firstMatch)
        let composer = app.textViews["sample-chat-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 10), "Chat can be written")
        composer.tap()
        let chat = "Person before upgrade \(driver.run)"
        composer.typeText(chat)
        app.buttons["sample-chat-send"].firstMatch.tap()
        try eventually("the agent reads the chat") {
            try agent.run(["message-entries", "--item-id", chatted.itemID]).stdout.contains(chat)
        }
        phone.goBack()
        return State(open: open, answered: answered, chatted: chatted, chat: chat, agentChat: agentChat)
    }


    private func checkState(_ state: State, _ phone: E2EApp, agent: E2EUIAgent, driver: E2EDriver,
                            after: String) throws {
        let app = phone.app
        XCTAssertNotNil(phone.row(titled: state.open.title, timeout: 90), "the open message is still in the Inbox after \(after)")
        try phone.open(titled: state.answered.title, tab: "Replied")
        XCTAssertTrue(app.descendants(matching: .any)["request-answered"].firstMatch.waitForExistence(timeout: E2EApp.timeout),
                      "the answer still shows after \(after)")
        try phone.open(titled: state.chatted.title)
        phone.tapScrolling(app.buttons["Chat"].firstMatch)
        for words in [state.chat, state.agentChat] {
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
                            .waitForExistence(timeout: E2EApp.timeout), "the Chat still shows \"\(words)\" after \(after)")
        }
        phone.attachScreen("after-\(after)")
        phone.goBack()
        let later = try agent.send("request", title: "UP later \(UUID().uuidString.prefix(6))", extra: ["--choice", "Proceed"])
        XCTAssertNotNil(phone.row(titled: later.title, timeout: 90), "a new message arrives after \(after)")
    }
}
