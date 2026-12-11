import XCTest

/// IOS-05: the Inbox's order (Priority and Posted), the icon badge, Replied
/// history shown a page at a time, and Search (area: inbox).
@MainActor
final class IOS05InboxTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testOrderBadgeHistoryPagingAndSearch() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("ios05-bot")

        // More answered messages than Replied shows at once (a page is 100),
        // answered by the same person from another device of theirs.
        let helper = "ios05-helper-\(driver.run)"
        try driver.verb(["enroll", "device", helper, "--person", driver.person])
        var history: [E2EUIAgent.Sent] = []
        for index in 0...100 {
            let sent = try agent.send("request", title: String(format: "IOS-05 history %03d", index),
                                      extra: ["--choice", "Proceed"])
            try driver.verb(["person", helper, "answer", "--item-id", sent.itemID,
                             "--request-revision", "1", "--choice", "choice-1"])
            history.append(sent)
        }

        // Three that still need the person: an alarm sent first, then two ordinary ones.
        let alarm = try agent.send("request", title: "IOS-05 alarm",
                                   extra: ["--choice", "Proceed", "--importance", "alarm"])
        let first = try agent.send("request", title: "IOS-05 first", extra: ["--choice", "Proceed"])
        let latest = try agent.send("request", title: "IOS-05 latest", extra: ["--choice", "Proceed"])

        let phone = E2EApp()
        phone.launch()
        try phone.join(driver: driver, invitation: try driver.invitation(), deviceName: "IOS-05 \(driver.run)",
                       allowNotifications: true)
        let app = phone.app

        // Order: Priority puts the alarm above a newer ordinary message; Posted puts the newest first.
        let alarmRow = try XCTUnwrap(phone.row(titled: alarm.title), "the alarm arrives")
        let latestRow = try XCTUnwrap(phone.row(titled: latest.title), "the latest arrives")
        XCTAssertNotNil(phone.row(titled: first.title), "the first arrives")
        XCTAssertLessThan(alarmRow.frame.minY, latestRow.frame.minY, "Priority shows the alarm above newer messages")
        phone.attachScreen("order-priority")
        let sort = app.buttons["inbox-sort"].firstMatch
        XCTAssertTrue(sort.waitForExistence(timeout: 10), "the Inbox offers Sort")
        sort.tap()
        let posted = app.buttons["Posted"].firstMatch
        XCTAssertTrue(posted.waitForExistence(timeout: 10), "Sort offers Posted")
        posted.tap()
        try eventually("Posted shows the newest message first") {
            let alarmNow = app.descendants(matching: .any).matching(Self.rowNamed(alarm.title)).firstMatch
            let latestNow = app.descendants(matching: .any).matching(Self.rowNamed(latest.title)).firstMatch
            return alarmNow.exists && latestNow.exists && latestNow.frame.minY < alarmNow.frame.minY
        }
        phone.attachScreen("order-posted")

        // Badge: the icon counts the three that still need the person, not the answered ones.
        XCUIDevice.shared.press(.home)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        // The Home Screen and the Dock's suggestions can both show the icon; either carries the badge.
        let icon = springboard.icons.matching(identifier: "Harklight").firstMatch
        let switcher = springboard.otherElements["AppSwitcherContentView"]
        for _ in 0..<6 where !icon.waitForExistence(timeout: 3) {
            // Home can land in the app switcher, and pressing Home again can
            // leave it there; bringing the Home Screen forward leaves it. The
            // icon may also be on a later Home Screen page.
            if switcher.exists { springboard.activate() } else { springboard.swipeLeft() }
        }
        if !icon.exists {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "home-screen"
            shot.lifetime = .keepAlways
            add(shot)
        }
        XCTAssertTrue(icon.exists, "the Home Screen shows Harklight")
        try eventually("the icon badge counts 3") {
            // The badge's own number, not any text that happens to contain a 3.
            let text = ((icon.value as? String) ?? "") + " " + icon.label
            return text.split(whereSeparator: { !$0.isNumber }).contains("3")
        }
        let shot = XCTAttachment(screenshot: springboard.screenshot())
        shot.name = "badge"
        shot.lifetime = .keepAlways
        add(shot)
        app.activate()
        XCTAssertTrue(phone.inboxReady.waitForExistence(timeout: 20), "the Inbox is back")

        // History: Replied shows the newest page; scrolling to its end brings the oldest.
        phone.goBack()
        let replied = workspaceTab("Replied", in: app)
        XCTAssertTrue(replied.waitForExistence(timeout: 10), "Replied is offered")
        replied.tap()
        let newest = try XCTUnwrap(phone.row(titled: history[100].title, tab: "Replied"),
                                   "the newest answer is in Replied")
        // Scroll the list itself: on iPad the middle of the screen is the
        // message pane beside the list, which a whole-screen swipe would move.
        let column = newest.frame.midX / app.frame.width
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: column, dy: 0.2))
        let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: column, dy: 0.8))
        let oldest = app.descendants(matching: .any).matching(Self.rowNamed(history[0].title)).firstMatch
        try eventually("scrolling Replied to its end shows the oldest answer", timeout: 180) {
            if oldest.exists { return true }
            bottom.press(forDuration: 0.05, thenDragTo: top, withVelocity: .fast, thenHoldForDuration: 0)
            return oldest.exists
        }
        phone.attachScreen("history-oldest")

        // Search: a title finds its message and leaves out the rest.
        var field = workspaceSearchField(in: app)
        if !field.exists {
            // iPad keeps Search as a toolbar button above the list; after paging to the
            // oldest message the toolbar has scrolled away, so scroll the list back up.
            let search = app.buttons["Search"].firstMatch
            try eventually("the list's toolbar shows Search", timeout: 120) {
                if search.exists && search.isHittable { return true }
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3))
                    .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.9)),
                           withVelocity: .fast, thenHoldForDuration: 0.1)
                return false
            }
            search.tap()
            field = app.searchFields.firstMatch
        }
        XCTAssertTrue(field.waitForExistence(timeout: 10), "Search is offered")
        field.tap()
        field.typeText(history[42].title)
        let found = app.descendants(matching: .any).matching(Self.rowNamed(history[42].title)).firstMatch
        let other = app.descendants(matching: .any).matching(Self.rowNamed(history[43].title)).firstMatch
        XCTAssertTrue(found.waitForExistence(timeout: E2EApp.timeout), "Search finds the message by its title")
        try eventually("Search leaves out a message that does not match") { !other.exists }
        phone.attachScreen("search")
    }

    private static func rowNamed(_ title: String) -> NSPredicate {
        NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "request-row-", title)
    }
}
