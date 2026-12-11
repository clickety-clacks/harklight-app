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

        let agent = try driver.enrollAgent("seen-swipes")
        let message = try agent.send("request", title: "Seen swipe request", extra: ["--choice", "Proceed"])
        let fyi = try agent.send("fyi", title: "Seen swipe FYI")
        let app = device.app
        let messageRow = try XCTUnwrap(device.row(titled: message.title))
        revealAction("inbox-mark-viewed", label: "Mark Seen", on: messageRow, in: app).tap()
        waitForSeen(messageRow, true, in: app)
        // A full swipe uses the same action and takes the synced row back to Unseen.
        drag(messageRow, from: 0.12, to: 0.96)
        waitForSeen(messageRow, false, in: app)

        let digest = try XCTUnwrap(device.row(titled: fyi.title))
        XCTAssertTrue(digest.label.contains("1 unseen") || app.staticTexts["1 unseen"].exists, app.debugDescription)
        digest.tap()
        let fyiRow = app.collectionViews["fyi-list"].descendants(matching: .any)
            .matching(identifier: "fyi-row-\(fyi.itemID)").firstMatch
        XCTAssertTrue(fyiRow.waitForExistence(timeout: E2EApp.timeout), app.debugDescription)

        // Full Seen followed by tapped Unseen tests both activation paths in the Digest.
        drag(fyiRow, from: 0.12, to: 0.96)
        let markAll = app.buttons["fyi-mark-all-seen"]
        waitForEnabled(markAll, false, in: app)
        revealAction("inbox-mark-unviewed", label: "Mark Unseen", on: fyiRow, in: app).tap()
        waitForEnabled(markAll, true, in: app)

        drag(fyiRow, from: 0.68, to: 0.68 - revealDistance(in: fyiRow))
        XCTAssertTrue(app.buttons["Acknowledge"].waitForExistence(timeout: 5),
                      "Changing person Seen keeps the sender-facing Acknowledge action.\n\(app.debugDescription)")
        device.goBack()
        let returnedDigest = try XCTUnwrap(device.row(titled: fyi.title))
        XCTAssertTrue(returnedDigest.label.contains("1 unseen") || app.staticTexts["1 unseen"].exists,
                      app.debugDescription)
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
            row.exists && row.label.split(separator: ",").contains {
                $0.trimmingCharacters(in: .whitespaces) == "Seen"
            } == seen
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
