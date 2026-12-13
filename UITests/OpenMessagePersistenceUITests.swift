import XCTest

/// The message open on screen stays open when the person leaves the app and
/// comes back, and reopens after the app is closed, even on screen, and
/// relaunched. After going back to the list, a relaunch shows the Inbox. A
/// notification opened after that still goes to its own message.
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

    private func openMessage(_ rowID: String, in app: XCUIApplication) {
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
