import XCTest

/// The host must fit the documented portrait viewport; the app's real layout
/// policy chooses its chrome from these window and capability inputs.
@MainActor
func configureUnfoldedDuoViewport(in app: XCUIApplication) {
    app.launchArguments += ["--harklight-test-viewport=duo-unfolded-portrait",
                            "--harklight-ui-diagnostics", "--harklight-test-overlay"]
}

@MainActor
func assertUnfoldedDuoViewport(in app: XCUIApplication,
                              showingSidebar: Bool = true,
                              file: StaticString = #filePath, line: UInt = #line) {
    if showingSidebar {
        let icons = app.descendants(matching: .any)["inbox-mailbox-picker-icons"].firstMatch
        let sidebar = app.buttons["Show Sidebar"]
        if !icons.exists, sidebar.waitForExistence(timeout: 3), sidebar.isHittable { sidebar.tap() }
        XCTAssertTrue(icons.waitForExistence(timeout: 5), app.debugDescription, file: file, line: line)
    }
    let viewport = app.descendants(matching: .any)["workspace-test-viewport"].firstMatch
    XCTAssertTrue(viewport.waitForExistence(timeout: 5), app.debugDescription, file: file, line: line)
    let size = viewport.frame.size
    XCTAssertTrue(app.windows.firstMatch.frame.contains(viewport.frame), app.debugDescription, file: file, line: line)
    XCTAssertEqual(size.width, 669, accuracy: 1, file: file, line: line)
    XCTAssertEqual(size.height, 951, accuracy: 1, file: file, line: line)
}

/// Both split columns expose this label. The Inbox navigation bar owns the
/// foreground sidebar control; the detail column's control is behind it.
@MainActor
func hideWorkspaceSidebarIfShown(in app: XCUIApplication) {
    let button = app.navigationBars["Harklight"].buttons["Hide Sidebar"].firstMatch
    guard button.exists else { return }
    XCTAssertTrue(button.isHittable, app.debugDescription)
    button.tap()
    let icons = app.descendants(matching: .any)["inbox-mailbox-picker-icons"].firstMatch
    XCTAssertTrue(icons.waitForNonExistence(timeout: 5), "Close the overlay before using its detail. \(app.debugDescription)")
}
