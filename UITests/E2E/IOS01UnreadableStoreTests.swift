import XCTest

/// IOS-01 (continued): a phone that cannot read its saved account at launch,
/// as when it is still locked, waits and reopens that account by itself. It
/// never offers sign-in on the way, and once reopened it follows the Server
/// again: a message sent afterwards appears without a pull to refresh
/// (area: enroll).
@MainActor
final class IOS01UnreadableStoreTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// (a) A phone signed in with a one-time code.
    func testSignedInPhoneReopensItsAccountAfterAnUnreadableStore() async throws {
        let driver = try E2EDriver.connect(enrollPerson: false)
        let agent = try driver.hostedAgent("ios01a-bot")
        let phone = E2EApp()
        try await phone.signInWithHostedEmail()
        try reopenAfterUnreadableStore(phone, agent: agent, driver: driver)
    }

    /// (b) A device that joined by invitation and was approved by the owner.
    func testInvitedDeviceReopensItsAccountAfterAnUnreadableStore() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("ios01b-bot")
        let phone = E2EApp()
        phone.launch()
        try phone.join(driver: driver, invitation: try driver.invitation(), deviceName: "IOS-01b \(driver.run)")
        try reopenAfterUnreadableStore(phone, agent: agent, driver: driver)
    }

    private func reopenAfterUnreadableStore(_ phone: E2EApp, agent: E2EUIAgent, driver: E2EDriver) throws {
        let app = phone.app
        let before = try agent.send("request", title: "IOS-01 before relaunch", extra: ["--choice", "Proceed"])
        XCTAssertNotNil(phone.row(titled: before.title), "the account is open")
        app.terminate()

        // This launch cannot read the saved account at first; nothing is tapped.
        app.launchArguments.append("--harklight-test-unreadable-store-at-launch")
        app.launch()
        XCTAssertTrue(app.buttons["Retry"].waitForExistence(timeout: 30), "the app says it is waiting to read the account")
        phone.attachScreen("unreadable-store")
        try eventually("the saved account reopens by itself", timeout: 90) {
            XCTAssertFalse(app.textFields["sign-in-email"].exists, "a signed-in phone is not offered sign-in")
            XCTAssertFalse(phone.welcome.exists, "a signed-in phone is not offered an invitation")
            return phone.inboxReady.exists
        }

        // Reconnected: a new message appears by itself.
        let after = try agent.send("request", title: "IOS-01 after relaunch", extra: ["--choice", "Proceed"])
        XCTAssertNotNil(phone.row(titled: after.title, timeout: 90, pull: false),
                        "a message sent after the reopen appears without a pull to refresh")
        try phone.open(titled: after.title)
        phone.attachScreen("reopened-and-following")
    }
}
