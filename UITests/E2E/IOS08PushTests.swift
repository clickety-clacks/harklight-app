import XCTest

/// IOS-08: a notification arrives for a new message and opens that message
/// (area: push). The Server is real and sends its push to a local stand-in
/// for Apple; the captured push is then delivered to this simulator as Apple
/// would deliver it. An unsigned simulator app gets no push address from
/// Apple, so the app is handed a made-up one at launch (a debug-only test
/// argument) and registers it with its Server as a phone does.
@MainActor
final class IOS08PushTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testANotificationOpensTheRightMessage() throws {
        let driver = try E2EDriver.connect()
        let server = try driver.pushServer()
        let agent = try driver.enrollAgent("ios08-bot", server: server)
        let earlier = try agent.send("request", title: "IOS-08 earlier", extra: ["--choice", "Proceed"])

        let token = (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "").lowercased()
        let phone = E2EApp(ownSignInStore: false)
        phone.launch(arguments: ["--harklight-test-apns-token", token])
        try phone.join(driver: driver, invitation: try driver.invitation(server: server),
                       deviceName: "IOS-08 \(driver.run)", server: server, allowNotifications: true)
        let app = phone.app
        XCTAssertNotNil(phone.row(titled: earlier.title), "the earlier message arrives")


        // The app is in the background when the new message is sent.
        XCUIDevice.shared.press(.home)
        let pushed = try agent.send("request", title: "IOS-08 pushed", extra: ["--choice", "Proceed"])
        var payload: [String: Any]?
        var seen = 0
        do {
            try eventually("the Server sends a push for the new message", timeout: 420) {
                let captures = try driver.pushCaptures(server)
                seen = captures.count
                payload = captures.filter { ($0["path"] as? String ?? "").contains(token) }
                    .compactMap { $0["body"] as? [String: Any] }
                    .last { Self.json($0).contains(pushed.title) || Self.json($0).contains(pushed.itemID) }
                return payload != nil
            }
        } catch {
            // Which push events the Server logged tells where the push stopped.
            throw E2EUIError("\(error); \(seen) pushes sent; Server push events: \((try? driver.pushEvents(server)) ?? [:])")
        }
        let push = try XCTUnwrap(payload, "no push for the new message among \(seen) sent")
        add(XCTAttachment(string: Self.json(push)))

        // Delivered as Apple would; the person taps the notification.
        try driver.deliverToSimulator(push)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let banner = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", agent.senderID)).firstMatch
        // The Server's alert names the sender and carries the message body.
        XCTAssertTrue(banner.waitForExistence(timeout: 30), "the notification names the sender")
        let shot = XCTAttachment(screenshot: springboard.screenshot())
        shot.name = "notification"
        shot.lifetime = .keepAlways
        add(shot)
        banner.tap()

        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20), "tapping the notification opens Harklight")
        let opened = app.scrollViews["message-card-scroll"]
        XCTAssertTrue(opened.waitForExistence(timeout: E2EApp.timeout), "it opens a message")
        // Only the opened message counts: the iPad keeps the Inbox list, earlier message included, beside it.
        XCTAssertTrue(opened.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", pushed.title)).firstMatch
                        .waitForExistence(timeout: 10), "it opens the message the notification is about")
        XCTAssertFalse(opened.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", earlier.title)).firstMatch.exists,
                       "not another message")
        phone.attachScreen("opened-from-notification")
    }

    private static func json(_ object: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: object)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
}
