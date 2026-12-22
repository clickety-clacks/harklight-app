import XCTest

/// The message open on screen stays open when the person leaves the app and
/// comes back, and reopens after the app is closed, even on screen, and
/// relaunched, including cards opened from the FYI list and Progress page.
/// After going back to the list, a relaunch shows the Inbox. A notification,
/// at launch or later, still goes to its own message.
@MainActor
final class OpenMessagePersistenceUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    func testOpenMessageStaysOpenAfterSwitchingAwayAndBack() throws {
        let app = launch(["--reset-attention-fixture", "--harklight-ui-diagnostics"])
        defer { app.terminate() }
        openMessage("request-row-facilities-01", in: app)
        assertOpenMessage("Facilities desk", in: app)

        leaveApp(app)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))

        assertOpenMessage("Facilities desk", in: app,
                          "The message stays open after switching away and back.")
    }

    func testRelaunchReopensTheOpenMessage() throws {
        let app = launch(["--reset-attention-fixture", "--harklight-ui-diagnostics"])
        openMessage("request-row-facilities-01", in: app)
        assertOpenMessage("Facilities desk", in: app)
        closeInBackground(app)

        app.launchArguments = ["--attention-fixture", "--harklight-ui-diagnostics", "--harklight-test-restore-open-message"]
        app.launch()
        defer { app.terminate() }
        assertOpenMessage("Facilities desk", in: app, "Relaunch reopens the message that was open.")
    }

    func testRelaunchAfterTheAppIsClosedOnScreenReopensTheOpenMessage() throws {
        // Swiping the app away closes it without the window saving its state.
        let app = launch(["--reset-attention-fixture", "--harklight-ui-diagnostics"])
        openMessage("request-row-facilities-01", in: app)
        assertOpenMessage("Facilities desk", in: app)
        app.terminate()

        app.launchArguments = ["--attention-fixture", "--harklight-ui-diagnostics",
                               "--harklight-test-restore-open-message"]
        app.launch()
        defer { app.terminate() }
        assertOpenMessage("Facilities desk", in: app,
                          "Relaunch after the app is closed reopens the message that was open.")
    }

    func testRelaunchAfterReturningToTheListShowsTheInbox() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else {
            throw XCTSkip("Returning to the list with Back is the compact layout.")
        }
        let app = launch(["--reset-attention-fixture", "--harklight-ui-diagnostics"])
        openMessage("request-row-facilities-01", in: app)
        assertOpenMessage("Facilities desk", in: app)
        let back = workspaceBackButton(in: app)
        XCTAssertTrue(back.waitForExistence(timeout: 5), app.debugDescription)
        back.tap()
        let row = app.descendants(matching: .any)["request-row-facilities-01"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        app.terminate()

        app.launchArguments = ["--attention-fixture", "--harklight-ui-diagnostics",
                               "--harklight-test-restore-open-message"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(row.isHittable, "A message closed before relaunch stays closed. \(diagnostics(app))")
        XCTAssertFalse(app.buttons["request-heading"].exists, diagnostics(app))
    }

    func testRelaunchReopensACardOpenedFromTheFYIList() throws {
        let app = launch(["--harklight-test-fyi-list", "--harklight-ui-diagnostics"])
        openFYIList(in: app)
        let card = app.collectionViews["fyi-list"].staticTexts
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Museum hours")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5), app.debugDescription)
        card.tap()
        assertOpenMessage("Museum hours", in: app)
        app.terminate()

        app.launchArguments = ["--harklight-test-fyi-list", "--harklight-ui-diagnostics",
                               "--harklight-test-restore-open-message"]
        app.launch()
        defer { app.terminate() }
        assertOpenMessage("Museum hours", in: app, "Relaunch reopens the FYI card, not just the list.")
    }

    func testRelaunchReopensACardOpenedFromTheProgressPage() throws {
        let arguments = ["--harklight-test-fyi-list", "--harklight-test-fyi-running-progress",
                         "--harklight-ui-diagnostics"]
        let app = launch(arguments)
        // The FYI list reopens at launch if an earlier run left it open.
        let back = workspaceBackButton(in: app)
        if app.buttons["fyi-sort"].waitForExistence(timeout: 3), back.exists, back.isHittable { back.tap() }
        revealInboxIfHidden(in: app)
        let entry = app.buttons["inbox-progress"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 10), app.debugDescription)
        entry.tap()
        let bar = app.descendants(matching: .any)["progress-bar-progress-fyi"].firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 5), app.debugDescription)
        bar.tap()
        assertProgressCard(in: app)
        app.terminate()

        app.launchArguments = arguments + ["--harklight-test-restore-open-message"]
        app.launch()
        defer { app.terminate() }
        assertProgressCard(in: app, "Relaunch reopens the Progress card, not just the page.")
    }

    func testNotificationThatLaunchesTheAppWinsOverTheSavedMessage() throws {
        let app = launch(["--reset-attention-fixture", "--harklight-ui-diagnostics"])
        openMessage("request-row-facilities-01", in: app)
        assertOpenMessage("Facilities desk", in: app)
        app.terminate()

        app.launchArguments = ["--attention-fixture", "--harklight-ui-diagnostics",
                               "--harklight-test-restore-open-message",
                               "--harklight-test-notification-navigation",
                               "--harklight-test-notification-chat",
                               "--harklight-test-notification-item=review-01",
                               "--harklight-test-notification-at-launch"]
        app.launch()
        defer { app.terminate() }
        // The notification opens Chat over its message, so the heading may sit
        // under it; the message shown is what matters.
        let heading = app.buttons["request-heading"]
        let studio = NSPredicate(format: "label CONTAINS %@", "Studio review")
        let shown = XCTNSPredicateExpectation(predicate: studio, object: heading)
        XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 10), .completed,
                       "A notification that launches the app opens its message, not the saved one. " +
                       "Open: \(heading.exists ? heading.label : "none") \(diagnostics(app))")
    }

    func testNotificationOpenedAfterRelaunchWinsOverTheRestoredMessage() throws {
        let app = launch(["--reset-attention-fixture", "--harklight-ui-diagnostics"])
        openMessage("request-row-facilities-01", in: app)
        assertOpenMessage("Facilities desk", in: app)
        closeInBackground(app)

        app.launchArguments = ["--attention-fixture", "--harklight-ui-diagnostics",
                               "--harklight-test-restore-open-message",
                               "--harklight-test-notification-navigation",
                               "--harklight-test-notification-item=review-01"]
        app.launch()
        defer { app.terminate() }
        assertOpenMessage("Facilities desk", in: app)
        openTestNotification(in: app)
        assertOpenMessage("Studio review", in: app,
                          "A notification opened after relaunch goes to its message, not the restored one.")
    }

    func testNotificationOpenedAfterSwitchingBackWinsOverTheOpenMessage() throws {
        let app = launch(["--reset-attention-fixture", "--harklight-ui-diagnostics",
                          "--harklight-test-notification-navigation",
                          "--harklight-test-notification-item=review-01"])
        defer { app.terminate() }
        openMessage("request-row-facilities-01", in: app)
        assertOpenMessage("Facilities desk", in: app)
        leaveApp(app)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        assertOpenMessage("Facilities desk", in: app)
        openTestNotification(in: app)
        assertOpenMessage("Studio review", in: app, "The notification goes to its own message.")
    }

    /// The test notification control shows in an empty list, so filter the
    /// list to nothing first.
    private func openTestNotification(in app: XCUIApplication) {
        let back = workspaceBackButton(in: app)
        if back.exists, back.isHittable { back.tap() }
        let search = workspaceSearchField(in: app)
        XCTAssertTrue(search.waitForExistence(timeout: 5), app.debugDescription)
        search.tap()
        search.typeText("no-matching-request\n")
        let notification = app.buttons["harklight-test-notification"]
        XCTAssertTrue(notification.waitForExistence(timeout: 5), app.debugDescription)
        notification.tap()
    }

    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        return app
    }

    private func openFYIList(in app: XCUIApplication) {
        let sort = app.buttons["fyi-sort"]
        if sort.exists { return }
        revealInboxIfHidden(in: app)
        let digest = app.descendants(matching: .any)["inbox-fyi"].firstMatch
        XCTAssertTrue(digest.waitForExistence(timeout: 10), app.debugDescription)
        digest.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.2)).tap()
        XCTAssertTrue(sort.waitForExistence(timeout: 5), app.debugDescription)
    }

    private func openMessage(_ rowID: String, in app: XCUIApplication) {
        revealInboxIfHidden(in: app)
        let row = app.descendants(matching: .any)[rowID]
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        row.tap()
    }

    /// Goes to the Home Screen, which is where the scene saves what is open.
    private func leaveApp(_ app: XCUIApplication) {
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
    }

    /// Closes the app the way the system does some time after it leaves the
    /// screen, once the window has saved its state.
    private func closeInBackground(_ app: XCUIApplication) {
        leaveApp(app)
        sleep(3)
        app.terminate()
    }

    private func diagnostics(_ app: XCUIApplication) -> String {
        let probe = app.descendants(matching: .any)["inbox-ui-diagnostics"]
        return probe.exists ? "\(probe.label) \(probe.value as? String ?? "")" : "no diagnostics"
    }

    private func assertProgressCard(in app: XCUIApplication, _ message: String = "",
                                    file: StaticString = #filePath, line: UInt = #line) {
        let card = app.descendants(matching: .any)["progress.detail"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "\(message) \(diagnostics(app))",
                      file: file, line: line)
        let title = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@", "Progress with a Seen response")).firstMatch
        XCTAssertTrue(title.exists, "\(message) \(app.debugDescription)", file: file, line: line)
    }

    private func assertOpenMessage(_ title: String, in app: XCUIApplication, _ message: String = "",
                                   file: StaticString = #filePath, line: UInt = #line) {
        let heading = app.buttons["request-heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 10), "\(message) \(diagnostics(app))\n\(app.debugDescription)",
                      file: file, line: line)
        XCTAssertTrue(heading.isHittable, "\(message)\n\(app.debugDescription)", file: file, line: line)
        XCTAssertTrue(heading.label.contains(title), "\(message) Open: \(heading.label) \(diagnostics(app))",
                      file: file, line: line)
    }
}
