import XCTest

/// Exercises the same real Server flow in the iPhone and iPad simulator legs.
@MainActor
final class PersonSeenSwipeTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testRightSwipeChangesPersonSeenOnMessagesAndFYIs() throws {
        let driver = try E2EDriver.connect()
        let device = E2EApp()
        device.launch()
        try device.join(driver: driver, invitation: try driver.invitation(), deviceName: "Seen swipes \(driver.run)")
        defer { device.app.terminate() }

        let capabilities = try driver.seenCapabilities()
        XCTAssertTrue(capabilities.seen, "This journey requires advertised features.seen (API \(capabilities.api)).")
        if ProcessInfo.processInfo.environment["HARKLIGHT_E2E_REQUIRE_UNSEEN"] == "true" {
            XCTAssertTrue(capabilities.unseen, "The feature-enabled lane requires advertised features.unseen.")
        }

        let agent = try driver.enrollAgent("seen-swipes")
        let message = try agent.send("request", title: "Seen swipe request", extra: ["--choice", "Proceed"])
        let fyi = try agent.send("fyi", title: "Seen swipe FYI")
        let app = device.app
        let messageRow = try XCTUnwrap(device.row(titled: message.title))
        waitForSeen(messageRow, false, in: app)
        revealAction("inbox-mark-viewed", label: "Mark Seen", on: messageRow, in: app).tap()
        waitForSeen(messageRow, true, in: app)
        // A full swipe uses the same action when the Server supports reversal.
        drag(messageRow, from: 0.12, to: 0.96)
        waitForSeen(messageRow, !capabilities.unseen, in: app)
        if !capabilities.unseen {
            assertNoUnseenAction(on: messageRow, in: app)
        }

        // The digest's generated summary can omit the title. Identify the
        // digest by its control and the message inside it by exact item ID.
        let digest = app.buttons["inbox-fyi"]
        XCTAssertTrue(digest.waitForExistence(timeout: E2EApp.timeout), app.debugDescription)
        XCTAssertTrue(digest.label.contains("1 unseen") || app.staticTexts["1 unseen"].exists, app.debugDescription)
        device.tapScrolling(digest)
        let fyiList = app.collectionViews["fyi-list"]
        let fyiRow = fyiList.descendants(matching: .any)
            .matching(identifier: "fyi-row-\(fyi.itemID)").firstMatch
        XCTAssertTrue(fyiRow.waitForExistence(timeout: E2EApp.timeout), app.debugDescription)
        waitForFYISeen(fyiRow, false, in: app)

        // Full Seen followed by tapped Unseen tests both activation paths in the Digest.
        drag(fyiRow, from: 0.12, to: 0.96)
        let markAll = app.buttons["fyi-mark-all-seen"]
        waitForEnabled(markAll, false, in: app)
        waitForFYISeen(fyiRow, true, in: app)
        if capabilities.unseen {
            revealAction("inbox-mark-unviewed", label: "Mark Unseen", on: fyiRow, in: app).tap()
            waitForEnabled(markAll, true, in: app)
            waitForFYISeen(fyiRow, false, in: app)
        } else {
            assertNoUnseenAction(on: fyiRow, in: app)
            drag(fyiRow, from: 0.12, to: 0.96)
            // With no leading action, the native back gesture can close the Digest.
            if fyiList.exists {
                XCTAssertTrue(fyiRow.exists, "The same FYI must remain in the open Digest.\n\(app.debugDescription)")
            } else {
                XCTAssertTrue(digest.waitForExistence(timeout: 5), app.debugDescription)
                XCTAssertTrue(digest.label.contains("0 unseen") || app.staticTexts["0 unseen"].exists,
                              app.debugDescription)
                digest.tap()
                XCTAssertTrue(fyiRow.waitForExistence(timeout: E2EApp.timeout), app.debugDescription)
            }
            waitForEnabled(markAll, false, in: app)
        }

        drag(fyiRow, from: 0.68, to: 0.68 - revealDistance(in: fyiRow))
        XCTAssertTrue(app.buttons["Acknowledge"].waitForExistence(timeout: 5),
                      "Changing person Seen keeps the sender-facing Acknowledge action.\n\(app.debugDescription)")
        device.goBack()
        revealInboxIfHidden(in: app)
        XCTAssertTrue(digest.waitForExistence(timeout: E2EApp.timeout), app.debugDescription)
        let unread = capabilities.unseen ? "1 unseen" : "0 unseen"
        XCTAssertTrue(digest.label.contains(unread) || app.staticTexts[unread].exists,
                      app.debugDescription)
        if !capabilities.unseen {
            print("E2E assertions: does not apply: regular and FYI Mark Unseen reversal; the enrolled app’s GET /v2/me (API \(capabilities.api)) did not advertise features.unseen. Seen and Acknowledge coverage passed.")
        }
    }

    private func assertNoUnseenAction(on row: XCUIElement, in app: XCUIApplication) {
        drag(row, from: 0.34, to: 0.34 + revealDistance(in: row))
        XCTAssertFalse(app.buttons["inbox-mark-unviewed"].exists, app.debugDescription)
        XCTAssertFalse(app.buttons["inbox-mark-viewed"].exists, app.debugDescription)
    }

    @discardableResult
    private func revealAction(_ id: String, label: String, on row: XCUIElement,
                              in app: XCUIApplication) -> XCUIElement {
        drag(row, from: 0.34, to: 0.34 + revealDistance(in: row))
        let action = app.buttons[id]
        XCTAssertTrue(action.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(action.label, label)
        return action
    }

    private func drag(_ row: XCUIElement, from start: CGFloat, to end: CGFloat) {
        let origin = row.coordinate(withNormalizedOffset: CGVector(dx: start, dy: 0.5))
        let destination = row.coordinate(withNormalizedOffset: CGVector(dx: end, dy: 0.5))
        origin.press(forDuration: 0.05, thenDragTo: destination, withVelocity: .slow, thenHoldForDuration: 0)
    }

    private func revealDistance(in row: XCUIElement) -> CGFloat {
        min(0.31, 112 / row.frame.width)
    }

    private func waitForSeen(_ row: XCUIElement, _ seen: Bool, in app: XCUIApplication) {
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            // An unseen row carries the unseen dot, read as "Unseen"; a Seen row has no mark.
            row.exists && row.label.split(separator: ",").contains {
                $0.trimmingCharacters(in: .whitespaces) == "Unseen"
            } != seen
        }, object: row)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: E2EApp.timeout), .completed, app.debugDescription)
    }

    /// An FYI row's unseen dot reads as "Unseen" beside its heading; a Seen FYI has no mark.
    private func waitForFYISeen(_ row: XCUIElement, _ seen: Bool, in app: XCUIApplication) {
        let unseenLabel = NSPredicate(format: "label == 'Unseen' OR label ENDSWITH ', Unseen' OR label CONTAINS ', Unseen,'")
        // The dot is the heading's sibling and carries the row's identifier.
        let dot = app.collectionViews["fyi-list"].descendants(matching: .any)
            .matching(identifier: row.identifier).matching(unseenLabel).firstMatch
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            row.exists && dot.exists != seen
        }, object: row)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: E2EApp.timeout), .completed, app.debugDescription)
    }

    private func waitForEnabled(_ button: XCUIElement, _ enabled: Bool, in app: XCUIApplication) {
        let changed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND enabled == %@", NSNumber(value: enabled)),
            object: button)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: E2EApp.timeout), .completed, app.debugDescription)
    }
}
