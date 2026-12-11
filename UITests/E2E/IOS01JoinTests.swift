import XCTest

/// IOS-01: join by invitation, the owner approves, the inbox appears, and it
/// is still there after a cold relaunch (area: enroll).
@MainActor
final class IOS01JoinTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testJoinByInvitationApproveInboxAndColdRelaunch() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("ios01-bot")
        let before = try agent.send("fyi", title: "IOS-01 waiting before join")

        let phone = E2EApp()
        phone.launch()
        try phone.join(driver: driver, invitation: try driver.invitation(), deviceName: "IOS-01 \(driver.run)")
        XCTAssertNotNil(phone.row(titled: before.title), "what was sent before joining is in the inbox")

        let after = try agent.send("request", title: "IOS-01 after join", extra: ["--choice", "Proceed"])
        XCTAssertNotNil(phone.row(titled: after.title), "a message sent after joining arrives")

        // Cold relaunch: the same account opens straight to its inbox.
        phone.app.terminate()
        phone.launch()
        XCTAssertTrue(phone.inboxReady.waitForExistence(timeout: 60), "the relaunched app opens its inbox")
        XCTAssertFalse(phone.app.secureTextFields["Full invitation"].exists, "a joined phone is not asked to join again")
        XCTAssertNotNil(phone.row(titled: after.title), "the inbox survives the relaunch")
    }
}
