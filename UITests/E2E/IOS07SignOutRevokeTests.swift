import XCTest

/// IOS-07: disconnecting an invited phone keeps its saved Inbox read-only.
@MainActor
final class IOS07SignOutRevokeTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// A phone that joined by invitation disconnects: its saved messages stay,
    /// read-only, and it no longer follows the account, also after a relaunch.
    func testDisconnectKeepsMessagesReadOnlyAndStaysDisconnected() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("ios07-bot")
        let message = try agent.send("request", title: "IOS-07 before disconnect", extra: ["--choice", "Proceed"])

        let phone = E2EApp()
        phone.launch()
        try phone.join(driver: driver, invitation: try driver.invitation(), deviceName: "IOS-07 \(driver.run)")
        let app = phone.app
        XCTAssertNotNil(phone.row(titled: message.title), "the message arrives")

        openSettings(phone)
        let disconnect = app.buttons["Disconnect this phone…"]
        if !phone.reveal(disconnect) { phone.attachScreen("settings") }
        XCTAssertTrue(disconnect.exists, "Settings offers to disconnect this phone")
        disconnect.tap()
        let confirm = app.buttons["Disconnect this phone"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "disconnecting asks to confirm")
        confirm.tap()
        XCTAssertTrue(app.staticTexts["Disconnected · Read-only"].waitForExistence(timeout: E2EApp.timeout),
                      "Settings says the phone is disconnected and its messages are read-only")
        let reconnect = app.buttons["Connect with an invitation"]
        XCTAssertTrue(phone.reveal(reconnect), "Settings offers to connect again with an invitation")
        phone.attachScreen("disconnected")
        closeSettings(phone)

        // The saved message stays; a message sent afterwards never arrives.
        XCTAssertNotNil(phone.row(titled: message.title), "the saved message is still shown")
        let later = try agent.send("request", title: "IOS-07 after disconnect", extra: ["--choice", "Proceed"])
        XCTAssertNil(phone.row(titled: later.title, timeout: 30), "a message sent after disconnecting does not arrive")

        app.terminate()
        phone.launch()
        XCTAssertNotNil(phone.row(titled: message.title, pull: false), "after a relaunch the saved message is still shown")
        XCTAssertFalse(text(later.title, in: app).exists, "after a relaunch the later message is still not shown")
        openSettings(phone)
        XCTAssertTrue(app.staticTexts["Disconnected · Read-only"].waitForExistence(timeout: E2EApp.timeout),
                      "after a relaunch the phone is still disconnected")
    }

    func testDifferentServerInvitationCanKeepOrAddAccount() throws {
        let driver = try E2EDriver.connect()
        let stack = try driver.stack()
        let servers = try XCTUnwrap(stack["servers"] as? [String: [String: Any]])
        guard let currentServer = servers["main"]?["name"] as? String,
              let invitedServer = servers["invited"]?["name"] as? String,
              currentServer != invitedServer else {
            throw XCTSkip("Requires isolated main and invited Servers with distinct names.")
        }
        let currentAgent = try driver.enrollAgent("current")
        let invitedAgent = try driver.enrollAgent("invited", server: "invited")
        let currentMessage = try currentAgent.send("fyi", title: "Current account message")
        let invitedMessage = try invitedAgent.send("fyi", title: "Invited account message")

        let phone = E2EApp()
        let app = phone.app
        phone.launch()
        try phone.join(driver: driver, invitation: try driver.invitation(), deviceName: "Original phone")
        XCTAssertNotNil(phone.row(titled: currentMessage.title))

        let invitation = try driver.invitation(server: "invited")
        showSecondInvitation(invitation, in: phone)
        XCTAssertTrue(app.staticTexts["Add an account?"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Current account"].exists)
        XCTAssertTrue(app.staticTexts["Invited server"].exists)
        XCTAssertTrue(app.staticTexts[currentServer].exists)
        XCTAssertTrue(app.staticTexts[invitedServer].exists)
        XCTAssertTrue(app.staticTexts[
            "Add account keeps your current account and adds the account from this invitation."
        ].exists)
        phone.tapScrolling(app.buttons["Keep current account"])
        try phone.waitForInbox()
        XCTAssertNotNil(phone.row(titled: currentMessage.title))
        XCTAssertNil(phone.row(titled: invitedMessage.title, timeout: 4, pull: false))

        showSecondInvitation(invitation, in: phone)
        let add = app.buttons["Add account"]
        XCTAssertTrue(add.waitForExistence(timeout: 15))
        phone.tapScrolling(add)
        try phone.approveJoin(driver: driver, deviceName: "Second account phone", server: "invited")
        XCTAssertNotNil(phone.row(titled: invitedMessage.title))

        app.terminate()
        phone.launch()
        XCTAssertNotNil(phone.row(titled: invitedMessage.title))
        openSettings(phone)
        let original = app.buttons.matching(NSPredicate(
            format: "label == %@ OR label == %@", currentServer, driver.person)).firstMatch
        XCTAssertTrue(phone.reveal(original))
        original.tap()
        XCTAssertNotNil(phone.row(titled: currentMessage.title))
    }

    private func showSecondInvitation(_ invitation: String, in phone: E2EApp) {
        openSettings(phone)
        let add = phone.app.buttons["Add account"]
        XCTAssertTrue(phone.reveal(add))
        add.tap()
        phone.submitInvitation(invitation)
    }

    /// iPhone shows Settings in the Inbox toolbar; the iPad keeps it in the toolbar's More menu.
    private func openSettings(_ phone: E2EApp) {
        let app = phone.app
        let settings = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
                                                        "inbox-settings", "Settings")).firstMatch
        if !settings.waitForExistence(timeout: 10) {
            let more = app.buttons["TopOverflowBarButtonItem"]
            XCTAssertTrue(more.waitForExistence(timeout: 10), "the toolbar offers More")
            more.tap()
        }
        XCTAssertTrue(settings.waitForExistence(timeout: 10), "Settings is offered")
        phone.tapScrolling(settings)
    }

    private func closeSettings(_ phone: E2EApp) {
        let done = phone.app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
                                                          "checkmark", "Done")).firstMatch
        if done.waitForExistence(timeout: 10) { done.tap() }
    }

    private func text(_ words: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }
}
