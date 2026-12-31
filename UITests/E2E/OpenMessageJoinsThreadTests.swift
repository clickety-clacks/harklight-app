import UIKit
import XCTest

/// IOS-10: the open message joins a thread. A Server that gives every message
/// a thread hides it while the thread holds one message, and sends the first
/// message's thread in a later change once a second message joins. If that
/// first message is the one open, the app shows its thread the way picking a
/// threaded message does, and the message stays open. Then a message picked
/// inside that thread opens, and shaking the device shows the diagnostics
/// report for that tap, which can be copied and closed.
@MainActor
final class OpenMessageJoinsThreadTests: XCTestCase {
    /// How long the thread may take to show once the second message is in
    /// the Inbox: the live feed's change, not a reselect or relaunch.
    private let threadShows: TimeInterval = 20

    override func setUp() {
        continueAfterFailure = false
    }

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private func start(_ name: String, arguments: [String] = []) throws -> (E2EDriver, E2EApp, E2EUIAgent) {
        let driver = try E2EDriver.connect()
        let device = E2EApp()
        device.launch(arguments: arguments)
        try device.join(driver: driver, invitation: try driver.invitation(), deviceName: "\(name) \(driver.run)")
        return (driver, device, try driver.enrollAgent(name))
    }

    /// Sends a lone message and returns the thread the Server gave it.
    private func sendFirst(_ agent: E2EUIAgent, _ title: String) throws -> (E2EUIAgent.Sent, String) {
        let sent = try agent.send("request", title: title, extra: ["--choice", "Proceed"])
        guard let thread = E2EUIAgent.find(sent.raw, "thread") else {
            throw XCTSkip("does not apply: this Server gives a message no thread of its own")
        }
        return (sent, thread)
    }

    private func sendSecond(_ agent: E2EUIAgent, _ title: String, thread: String) throws -> E2EUIAgent.Sent {
        try agent.send("request", title: title, extra: ["--choice", "Proceed", "--thread", thread])
    }

    private func threadList(_ app: XCUIApplication) -> XCUIElement {
        app.collectionViews["inbox-thread-list"].firstMatch
    }

    private func threadHolds(_ titles: [String], _ app: XCUIApplication) -> Bool {
        let list = threadList(app)
        return list.exists && titles.allSatisfy { title in
            list.descendants(matching: .any).matching(NSPredicate(
                format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "request-row-", title)).firstMatch.exists
        }
    }

    private func showsMessage(_ title: String, _ app: XCUIApplication) -> Bool {
        app.buttons.matching(NSPredicate(format: "identifier == 'request-heading' AND label CONTAINS %@", title))
            .firstMatch.exists
    }

    /// A row in the Inbox list, not in the thread beside it.
    private func listRow(_ title: String, _ app: XCUIApplication) -> XCUIElement? {
        let rows = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "request-row-", title)).allElementsBoundByIndex
        let list = threadList(app)
        return rows.first { row in
            !list.exists || !list.frame.contains(CGPoint(x: row.frame.midX, y: row.frame.midY))
        }
    }

    /// Picks a message in a list that sits beside the open message.
    private func pick(_ title: String, _ device: E2EApp) throws {
        let app = device.app
        let deadline = Date().addingTimeInterval(E2EApp.timeout)
        while Date() < deadline {
            if let row = listRow(title, app), row.isHittable {
                row.tap()
                break
            }
            let show = app.buttons["Show Sidebar"].firstMatch
            if show.exists, show.isHittable { show.tap() }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        guard app.buttons.matching(NSPredicate(format: "identifier == 'request-heading' AND label CONTAINS %@", title))
            .firstMatch.waitForExistence(timeout: 10) else {
            device.attachScreen("pick-failed")
            throw E2EUIError("\(title) did not open")
        }
    }

    /// Opens a message from the thread's own list.
    private func pickInThread(_ title: String, _ device: E2EApp) throws {
        let app = device.app
        let member = threadList(app).descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "request-row-", title)).firstMatch
        XCTAssertTrue(member.wait(for: \.isHittable, toEqual: true, timeout: 10), app.debugDescription)
        member.tap()
        guard app.buttons.matching(NSPredicate(format: "identifier == 'request-heading' AND label CONTAINS %@", title))
            .firstMatch.waitForExistence(timeout: 10) else {
            device.attachScreen("thread-pick-failed")
            throw E2EUIError("\(title) did not open from its thread")
        }
    }

    /// Shakes the device over a message just picked inside its thread: the
    /// diagnostics sheet names that tap and what the message screen drew,
    /// without the message's title; Copy puts it on the clipboard and says so;
    /// Close returns to the message.
    private func shakeShowsReport(for picked: E2EUIAgent.Sent, _ device: E2EApp) {
        let app = device.app
        // The simulator's Device > Shake posts this; UIKit turns it into a shake motion event.
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName("com.apple.UIKit.SimulatorShake" as CFString), nil, nil, true)
        let report = app.descendants(matching: .any)["shake-diagnostics-report"].firstMatch
        XCTAssertTrue(report.waitForExistence(timeout: 10), app.debugDescription)
        let text = report.label
        device.attachScreen("shake-diagnostics-report")
        XCTContext.runActivity(named: "shake-diagnostics-report-text") {
            $0.add(XCTAttachment(string: text))
        }
        let id = picked.itemID
        for expected in ["Harklight diagnostics", "== screen ==", "== navigation ==", "== view controllers ==",
                         "tap thread member \(id)", "selection=request:\(id)",
                         "message: content \(id) inStore=true",
                         isPad ? "layout iPad" : "layout iPhone"] {
            XCTAssertTrue(text.contains(expected), "Missing \"\(expected)\" in report:\n\(text)")
        }
        XCTAssertFalse(text.contains(picked.title), "the report carries IDs, not message titles:\n\(text)")

        let pasteboardChanges = UIPasteboard.general.changeCount
        let copy = app.buttons["shake-diagnostics-copy"]
        XCTAssertTrue(copy.isHittable, app.debugDescription)
        copy.tap()
        let copied = app.staticTexts["shake-diagnostics-copied"]
        XCTAssertTrue(copied.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(copied.label, "Copied \(text.count.formatted()) characters to the clipboard")
        XCTAssertGreaterThan(UIPasteboard.general.changeCount, pasteboardChanges)
        XCTAssertTrue(UIPasteboard.general.hasStrings)
        device.attachScreen("shake-diagnostics-copied")

        app.buttons["shake-diagnostics-close"].tap()
        XCTAssertTrue(report.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(showsMessage(picked.title, app), "Close returns to the message")
    }

    func testOpenMessageGainsItsThreadOnIPhone() throws {
        guard !isPad else { throw XCTSkip("Requires iPhone.") }
        let (_, device, agent) = try start("joins-phone")
        defer { device.app.terminate() }
        let app = device.app
        let (first, thread) = try sendFirst(agent, "Open on phone")
        try device.open(titled: first.title)
        device.attachScreen("phone-first-open-alone")

        let back = app.buttons.matching(identifier: "BackButton").firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 10), app.debugDescription)
        let backToInbox = back.label
        // The open message stays mounted as its thread arrives: no second
        // appearance and no disappearance until the person goes Back.
        let log = MessageMountLog(app)
        log.mark()
        let second = try sendSecond(agent, "Joins on phone", thread: thread)
        // The thread arrives under the open message, which stays open; Back
        // then names the thread instead of the Inbox. Reopening the message
        // would show the thread anyway, so the test only waits and goes Back.
        try? eventually("Back leads to the thread", timeout: threadShows) {
            back.exists && back.label != backToInbox
        }
        XCTAssertTrue(showsMessage(first.title, app), "the open message stays open")
        XCTAssertEqual(log.mounts(of: first.itemID, fromMark: true), .unchanged,
                       "The open message stays mounted as it joins a thread")
        device.attachScreen("phone-first-open-after-join")
        back.tap()
        XCTAssertTrue(threadList(app).waitForExistence(timeout: 5) && threadHolds([first.title, second.title], app),
                      "Back from the open message leads to its thread, as for a picked threaded message")
        device.attachScreen("phone-back-shows-thread")

        try pickInThread(second.title, device)
        shakeShowsReport(for: second, device)
    }

    /// A message reached by paging from inside a thread joins a thread of its
    /// own while it is open. Picking a thread member and stepping back to a
    /// lone message keeps that message on the thread's stack; when its own
    /// thread arrives, the message stays mounted, and Back shows the new
    /// thread with that message highlighted.
    func testPagedMessageGainsItsThreadOnIPhone() throws {
        guard !isPad else { throw XCTSkip("Requires iPhone.") }
        let (_, device, agent) = try start("paged-joins-phone", arguments: ["--harklight-test-card-navigation"])
        defer { device.app.terminate() }
        let app = device.app
        let (member, memberThread) = try sendFirst(agent, "Thread start on phone")
        let sibling = try sendSecond(agent, "Thread reply on phone", thread: memberThread)
        let (lone, loneThread) = try sendFirst(agent, "Paged alone on phone")

        // Open a member from the thread's own list, then page with Previous
        // until the lone message shows, as a person stepping through the Inbox.
        try device.open(titled: member.title)
        let back = app.buttons.matching(identifier: "BackButton").firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 10), app.debugDescription)
        back.tap()
        XCTAssertTrue(threadList(app).waitForExistence(timeout: 5)
                      && threadHolds([member.title, sibling.title], app), app.debugDescription)
        try pickInThread(sibling.title, device)
        let previous = app.buttons["Previous message"]
        for _ in 0..<5 where !showsMessage(lone.title, app) {
            XCTAssertTrue(previous.wait(for: \.isEnabled, toEqual: true, timeout: 5),
                          "Previous steps toward the lone message\n\(app.debugDescription)")
            previous.tap()
            _ = app.buttons.matching(NSPredicate(format: "identifier == 'request-heading' AND label CONTAINS %@",
                                                 lone.title)).firstMatch.waitForExistence(timeout: 3)
        }
        XCTAssertTrue(showsMessage(lone.title, app), "Previous reaches the lone message")
        device.attachScreen("phone-paged-to-lone-message")

        // A second message in the lone message's thread makes it a thread
        // member while it is open. It stays mounted: no disappearance and no
        // new appearance once the change has had the time a thread takes to show.
        let log = MessageMountLog(app)
        log.mark()
        let joiner = try sendSecond(agent, "Joins paged on phone", thread: loneThread)
        XCTAssertEqual(log.mounts(of: lone.itemID, settle: threadShows, fromMark: true), .unchanged,
                       "The paged message stays mounted as it joins a thread")
        XCTAssertTrue(showsMessage(lone.title, app), "the paged message stays open")
        device.attachScreen("phone-paged-message-after-join")

        // Back shows the new thread, not the one the paging started in, with
        // the paged message highlighted.
        XCTAssertTrue(back.waitForExistence(timeout: 5), app.debugDescription)
        back.tap()
        try eventually("Back shows the paged message's new thread", timeout: 10) {
            threadHolds([lone.title, joiner.title], app)
        }
        XCTAssertFalse(threadHolds([member.title], app), "Back leaves the thread the paging started in")
        let highlighted = threadList(app).descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "request-row-", lone.title)).firstMatch
        XCTAssertTrue(highlighted.isSelected, "the paged message is highlighted in its new thread")
        device.attachScreen("phone-back-shows-new-thread")
    }

    func testOpenMessageGainsItsThreadColumnOnIPad() throws {
        guard isPad else { throw XCTSkip("Requires iPad.") }
        let (_, device, agent) = try start("joins-pad")
        defer {
            device.app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        let app = device.app
        XCUIDevice.shared.orientation = .landscapeLeft
        let (first, thread) = try sendFirst(agent, "Open on pad")
        try pick(first.title, device)
        XCTAssertFalse(threadList(app).waitForExistence(timeout: 3), "a lone message shows no thread column")
        device.attachScreen("pad-first-open-alone")

        // The split keeps its layout and widens the thread column in place, so
        // the open message is neither shown again nor taken away.
        let log = MessageMountLog(app)
        log.mark()
        let second = try sendSecond(agent, "Joins on pad", thread: thread)
        try eventually("the open message shows its thread column", timeout: threadShows) {
            threadHolds([first.title, second.title], app)
        }
        XCTAssertTrue(showsMessage(first.title, app), "the open message stays open")
        XCTAssertEqual(log.mounts(of: first.itemID, fromMark: true), .unchanged,
                       "The open message stays mounted as its thread column arrives")
        device.attachScreen("pad-thread-column-beside-open-message")

        try pickInThread(second.title, device)
        shakeShowsReport(for: second, device)
    }

    /// An unfolded Duo keeps the thread on the list's own column.
    func testOpenMessageGainsItsThreadOnUnfoldedDuo() throws {
        guard isPad else { throw XCTSkip("Requires iPad (the Duo window shape).") }
        let (_, device, agent) = try start("joins-duo", arguments: ["--harklight-test-viewport=duo-unfolded-portrait"])
        defer { device.app.terminate() }
        let app = device.app
        let (first, thread) = try sendFirst(agent, "Open on duo")
        try pick(first.title, device)
        XCTAssertFalse(threadList(app).waitForExistence(timeout: 3), "a lone message shows no thread")
        device.attachScreen("duo-first-open-alone")

        let second = try sendSecond(agent, "Joins on duo", thread: thread)
        // The list column is hidden beside the open message in this shape;
        // Show Sidebar reveals it without picking anything.
        try eventually("the open message's thread shows in the list column", timeout: threadShows) {
            if threadHolds([first.title, second.title], app) { return true }
            let show = app.buttons["Show Sidebar"].firstMatch
            if show.exists, show.isHittable { show.tap() }
            return false
        }
        XCTAssertTrue(showsMessage(first.title, app), "the open message stays open")
        device.attachScreen("duo-thread-beside-open-message")
    }
}
