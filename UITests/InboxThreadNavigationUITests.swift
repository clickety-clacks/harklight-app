import XCTest

@MainActor
final class InboxThreadNavigationUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testIPadThreadAndStandaloneMessage() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("Requires iPad.") }
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launch()
        defer { app.terminate() }

        let inbox = app.collectionViews.containing(.any, identifier: "request-row-standalone").firstMatch
        let first = row("thread-open", in: inbox)
        let second = row("thread-next", in: inbox)
        XCTAssertTrue(first.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(first.isHittable)
        XCTAssertTrue(second.isHittable)
        XCTAssertLessThan(first.frame.minY, second.frame.minY)
        capture("ipad-individual-inbox-rows")
        second.tap()
        assertMessage("Workshop agenda", in: app)
        showSidebar(in: app)

        XCTAssertTrue(first.isHittable, app.debugDescription)
        first.tap()
        assertMessage("Workshop update", in: app)
        let thread = threadList(in: app)
        XCTAssertTrue(thread.waitForExistence(timeout: 5), app.debugDescription)
        assertThreadOrder(in: thread)
        let standalone = row("standalone", in: app)
        XCTAssertFalse(standalone.isHittable, "Opening a thread should slide the inbox away.")
        capture("ipad-thread-and-message")

        row("thread-answered", in: thread).tap()
        assertMessage("Workshop confirmation", in: app)
        capture("ipad-answered-message")

        showSidebar(in: app)
        XCTAssertTrue(standalone.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(standalone.isHittable)
        capture("ipad-inbox-revealed")

        standalone.tap()
        assertMessage("Visitor hours", in: app)
        XCTAssertTrue(standalone.isHittable, "The inbox should remain beside a standalone message.")
        XCTAssertFalse(thread.isHittable)
        capture("ipad-inbox-and-standalone")
    }

    func testIPhoneBackThroughThreadAndInbox() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("Requires iPhone.") }
        XCUIDevice.shared.orientation = .portrait
        let app = launch()
        defer { app.terminate() }

        open("thread-open", in: app)
        assertMessage("Workshop update", in: app)
        capture("iphone-threaded-message")
        goBack(in: app)

        let thread = threadList(in: app)
        XCTAssertTrue(thread.waitForExistence(timeout: 5), app.debugDescription)
        assertThreadOrder(in: thread)
        assertCurrent("thread-open", in: thread)
        capture("iphone-thread-current-message")
        row("thread-answered", in: thread).tap()
        assertMessage("Workshop confirmation", in: app)
        goBack(in: app)
        XCTAssertTrue(thread.waitForExistence(timeout: 5), app.debugDescription)
        assertCurrent("thread-answered", in: thread)
        XCTAssertFalse(row("thread-open", in: thread).isSelected)
        capture("iphone-thread-current-answered-message")
        goBack(in: app)

        let standalone = row("standalone", in: app)
        XCTAssertTrue(standalone.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(standalone.isHittable)
        capture("iphone-inbox")
        standalone.tap()
        assertMessage("Visitor hours", in: app)
        capture("iphone-standalone-message")
        goBack(in: app)
        XCTAssertTrue(standalone.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(standalone.isHittable)
        XCTAssertFalse(thread.isHittable)
    }

    func testThreadInDarkAppearance() {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = isPad ? .landscapeLeft : .portrait
        let app = launch(appearance: "dark")
        defer { app.terminate() }

        open("thread-open", in: app)
        assertMessage("Workshop update", in: app)
        if !isPad { goBack(in: app) }
        let thread = threadList(in: app)
        XCTAssertTrue(thread.waitForExistence(timeout: 5), app.debugDescription)
        assertThreadOrder(in: thread)
        assertCurrent("thread-open", in: thread)
        capture(isPad ? "ipad-thread-dark" : "iphone-thread-dark")
    }

    func testCompletedThreadInReplied() {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = isPad ? .landscapeLeft : .portrait
        let app = launch(scenario: "--harklight-test-completed-thread")
        defer { app.terminate() }

        let groups = app.descendants(matching: .any).matching(identifier: "replied-thread-row")
        XCTAssertTrue(row("done-mixed-open", in: app).waitForExistence(timeout: 5))
        XCTAssertFalse(groups.firstMatch.exists)

        workspaceTab("Replied", in: app).tap()
        let group = groups.firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(groups.count, 1)
        XCTAssertTrue(group.label.contains("Thread view test"))
        XCTAssertTrue(group.label.contains("4 messages"))
        XCTAssertFalse(app.buttons["replied-fyi"].exists)
        XCTAssertFalse(row("done-color", in: app).exists)
        XCTAssertTrue(row("done-standalone", in: app).exists)
        XCTAssertTrue(row("done-mixed-answered", in: app).exists)
        capture(isPad ? "ipad-done-grouped" : "iphone-done-grouped")

        group.tap()
        assertMessage("Thread view test — follow-up", in: app)
        if !isPad { goBack(in: app) }
        let thread = threadList(in: app)
        XCTAssertTrue(thread.waitForExistence(timeout: 5), app.debugDescription)
        assertCompletedTimeline(in: thread)
        assertCurrent("done-followup", in: thread)
        capture(isPad ? "ipad-done-grouped-timeline" : "iphone-done-grouped-timeline")

        for (id, title) in [("done-color", "choose a color"), ("done-second", "second note"), ("done-first", "first note")] {
            row(id, in: thread).tap()
            assertMessage("Thread view test — " + title, in: app)
            if !isPad { goBack(in: app) }
            XCTAssertTrue(thread.waitForExistence(timeout: 5), app.debugDescription)
            assertCurrent(id, in: thread)
        }

        if isPad { showSidebar(in: app) } else { goBack(in: app) }
        XCTAssertTrue(group.waitForExistence(timeout: 5))
        XCTAssertTrue(group.isHittable)
        open("done-standalone", in: app)
        assertMessage("Standalone answer", in: app)
        if !isPad { goBack(in: app) }
        XCTAssertFalse(thread.isHittable)
        open("done-mixed-answered", in: app)
        assertMessage("Workshop answer", in: app)
        if !isPad { goBack(in: app) }
        XCTAssertTrue(row("done-mixed-open", in: thread).waitForExistence(timeout: 5))
    }

    func testRepliedThreadGathersAfterCachedAcknowledgmentRefreshes() {
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
        let app = launch(scenario: "--harklight-test-completed-thread",
                         extraArguments: ["--harklight-test-cached-thread-outcomes"])
        defer { app.terminate() }

        workspaceTab("Replied", in: app).tap()
        let group = app.descendants(matching: .any)["replied-thread-row"].firstMatch
        let individual = row("done-color", in: app)
        XCTAssertTrue(individual.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["replied-fyi"].exists)
        XCTAssertFalse(group.exists, "A cached acknowledgment must not replace individual Replied history.")

        let refresh = app.buttons["replied-thread-fixture-refresh"]
        XCTAssertTrue(refresh.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        refresh.tap()
        XCTAssertTrue(group.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(group.label.contains("4 messages"))
        XCTAssertFalse(individual.exists)
        XCTAssertFalse(app.buttons["replied-fyi"].exists)
    }

    private func assertCompletedTimeline(in thread: XCUIElement) {
        let asks = thread.staticTexts.matching(NSPredicate(
            format: "identifier == %@ AND label != %@", "inbox-thread-ask", ""
        )).allElementsBoundByIndex
        XCTAssertEqual(asks.map(\.label), ["Show me a choice and a follow-up.", "Show me a few related messages."])
        let positions = ["done-followup", "done-color", "done-second", "done-first"].map { id in
            let member = row(id, in: thread)
            XCTAssertTrue(member.exists, id)
            return member.frame.minY
        }
        for (newer, older) in zip(positions, positions.dropFirst()) {
            XCTAssertLessThan(newer, older)
        }
        guard asks.count == 2 else { return }
        XCTAssertLessThan(asks[0].frame.minY, positions[0])
        XCTAssertLessThan(positions[1], asks[1].frame.minY)
        XCTAssertLessThan(asks[1].frame.minY, positions[2])
    }

    private func launch(appearance: String = "light",
                        scenario: String = "--harklight-test-thread-navigation",
                        extraArguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list", scenario,
                               "--harklight-message-kind-acceptance"] + extraArguments
        app.launchEnvironment["HARKLIGHT_MESSAGE_KIND_TEST_APPEARANCE"] = appearance
        app.launch()
        return app
    }

    private func row(_ id: String, in container: XCUIElement) -> XCUIElement {
        container.descendants(matching: .any)["request-row-" + id].firstMatch
    }

    private func open(_ id: String, in app: XCUIApplication) {
        let item = row(id, in: app)
        XCTAssertTrue(item.waitForExistence(timeout: 5), app.debugDescription)
        item.tap()
    }

    private func threadList(in app: XCUIApplication) -> XCUIElement {
        app.collectionViews["inbox-thread-list"].firstMatch
    }

    private func assertThreadOrder(in thread: XCUIElement) {
        XCTAssertTrue(thread.staticTexts["Workshop plans"].exists)
        XCTAssertTrue(thread.descendants(matching: .any)["inbox-thread-summary"].firstMatch.exists)
        let answered = row("thread-answered", in: thread)
        let seen = row("thread-seen", in: thread)
        let active = row("thread-open", in: thread)
        let previous = row("thread-next", in: thread)
        XCTAssertTrue(answered.waitForExistence(timeout: 5), thread.debugDescription)
        XCTAssertTrue(seen.exists)
        XCTAssertTrue(active.exists)
        XCTAssertTrue(previous.exists)
        XCTAssertLessThan(active.frame.minY, previous.frame.minY)
        XCTAssertLessThan(previous.frame.minY, seen.frame.minY)
        XCTAssertLessThan(seen.frame.minY, answered.frame.minY)
        let asks = thread.staticTexts.matching(NSPredicate(
            format: "identifier == %@ AND label != %@", "inbox-thread-ask", ""
        )).allElementsBoundByIndex
        XCTAssertEqual(asks.map(\.label), ["Plan the workshop.", "Plan the workshop."])
        guard asks.count == 2 else { return }
        XCTAssertLessThan(asks[0].frame.minY, active.frame.minY)
        XCTAssertLessThan(seen.frame.minY, asks[1].frame.minY)
        XCTAssertLessThan(asks[1].frame.minY, answered.frame.minY)
    }

    private func assertMessage(_ title: String, in app: XCUIApplication) {
        let heading = app.buttons["request-heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(heading.label.contains(title), heading.label)
    }

    private func assertCurrent(_ id: String, in thread: XCUIElement) {
        let item = row(id, in: thread)
        XCTAssertTrue(item.exists)
        XCTAssertTrue(item.isSelected)
    }

    private func goBack(in app: XCUIApplication) {
        let back = workspaceBackButton(in: app)
        XCTAssertTrue(back.waitForExistence(timeout: 5), app.debugDescription)
        back.tap()
    }

    private func showSidebar(in app: XCUIApplication) {
        let sidebar = app.buttons["Show Sidebar"].firstMatch
        XCTAssertTrue(sidebar.waitForExistence(timeout: 5), app.debugDescription)
        sidebar.tap()
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
