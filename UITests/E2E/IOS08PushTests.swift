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

    func testOneInstallationReceivesPushForBothAccountsAndOpensTheInactiveAccount() throws {
        let driver = try E2EDriver.connect(enrollPerson: false)
        let server = try driver.pushServer("multi-push-" + driver.run.suffix(6))
        let first = "first-" + driver.run
        let second = "second-" + driver.run
        try driver.verb(["enroll", "person", first, "--server", server])
        try driver.verb(["enroll", "person", second, "--server", server])
        let stack = try driver.stack()
        let servers = try XCTUnwrap(stack["servers"] as? [String: [String: Any]])
        let people = try XCTUnwrap(servers[server]?["people"] as? [String: [String: Any]])
        let firstPerson = try XCTUnwrap(people[first]?["person_id"] as? String)
        let secondPerson = try XCTUnwrap(people[second]?["person_id"] as? String)
        XCTAssertTrue(firstPerson != secondPerson, "the fixture has two distinct accounts")
        let firstAgent = try driver.enrollAgent("first-push", person: first, server: server)
        let secondAgent = try driver.enrollAgent("second-push", person: second, server: server)
        let token = (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "").lowercased()
        let phone = E2EApp(ownSignInStore: false)
        phone.launch(arguments: ["--harklight-test-apns-token", token])
        defer { phone.app.terminate() }
        try phone.join(driver: driver, invitation: driver.invitation(person: first, server: server),
                       deviceName: "First account phone", person: first, server: server, allowNotifications: true)

        XCUIDevice.shared.press(.home)
        let original = try firstAgent.send("request", title: "Before adding the second account", extra: ["--choice", "Proceed"])
        _ = try pushForItem(original.itemID, person: firstPerson, token: token, server: server, driver: driver)
        phone.app.activate()
        phone.tapScrolling(phone.app.buttons["inbox-settings"])
        phone.tapScrolling(phone.app.buttons["Sign in to another account"])
        phone.submitInvitation(try driver.invitation(person: second, server: server))
        phone.tapScrolling(phone.app.buttons["Add account"])
        try phone.approveJoin(driver: driver, deviceName: "Second account phone",
                              person: second, server: server, allowNotifications: true)
        let secondInboxMessage = try secondAgent.send("fyi", title: "Inbox of the second account")
        XCTAssertNotNil(phone.row(titled: secondInboxMessage.title), "the second account is open before the tap")

        XCUIDevice.shared.press(.home)
        let secondMessage = try secondAgent.send("request", title: "Second account notification", extra: ["--choice", "Proceed"])
        _ = try pushForItem(secondMessage.itemID, person: secondPerson, token: token, server: server, driver: driver)
        let firstMessage = try firstAgent.send("request", title: "Inactive first account notification", extra: ["--choice", "Proceed"])
        let firstPush = try pushForItem(firstMessage.itemID, person: firstPerson, token: token, server: server, driver: driver)
        try driver.deliverToSimulator(firstPush)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let banner = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", firstAgent.senderID)).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 30))
        banner.tap()
        let opened = phone.app.scrollViews["message-card-scroll"]
        XCTAssertTrue(opened.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", firstMessage.title))
            .firstMatch.waitForExistence(timeout: E2EApp.timeout))
    }

    private func pushForItem(_ itemID: String, person: String, token: String, server: String,
                             driver: E2EDriver) throws -> [String: Any] {
        var result: [String: Any]?
        try eventually("Server dispatches a push for the expected account's message", timeout: 420) {
            result = try driver.pushCaptures(server).filter { ($0["path"] as? String ?? "").contains(token) }
                .compactMap { $0["body"] as? [String: Any] }
                .last { body in
                    let attention = body["attention"] as? [String: Any]
                    let locator = attention?["locator"] as? [String: Any]
                    return locator?["item_id"] as? String == itemID && locator?["person_id"] as? String == person
                }
            return result != nil
        }
        return try XCTUnwrap(result)
    }

    private static func json(_ object: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: object)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
}
