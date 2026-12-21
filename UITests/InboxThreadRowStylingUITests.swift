import XCTest

@MainActor
final class InboxThreadRowStylingUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testPaddedThreadRowsInLightAndDusk() {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = isPad ? .landscapeLeft : .portrait
        for appearance in ["light", "dark"] {
            verifyRows(appearance: appearance, capturePrefix: isPad ? "ipad" : "iphone")
        }
    }

    func testPaddedThreadRowsInDuoViewportInLightAndDusk() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("Requires a simulator large enough to host the Duo viewport.")
        }
        XCUIDevice.shared.orientation = .portrait
        for appearance in ["light", "dark"] {
            verifyRows(appearance: appearance, capturePrefix: "duo-viewport", duoViewport: true)
        }
    }

    private func verifyRows(appearance: String, capturePrefix: String, duoViewport: Bool = false) {
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list", "--harklight-test-thread-row-styling",
                               "--harklight-message-kind-acceptance"]
        if duoViewport {
            app.launchArguments += ["--harklight-ui-diagnostics", "--harklight-test-viewport=duo-unfolded-portrait"]
        }
        app.launchEnvironment["HARKLIGHT_MESSAGE_KIND_TEST_APPEARANCE"] = appearance
        app.launch()
        defer { app.terminate() }

        if duoViewport {
            let viewport = app.descendants(matching: .any)["workspace-test-viewport"].firstMatch
            XCTAssertTrue(viewport.wait(for: \.frame.size.width, toEqual: 669, timeout: 5))
        }
        let initial = row("style-request", in: app)
        XCTAssertTrue(initial.waitForExistence(timeout: 5))
        if !initial.isHittable {
            let sidebar = app.buttons["Show Sidebar"].firstMatch
            XCTAssertTrue(sidebar.wait(for: \.isHittable, toEqual: true, timeout: 5))
            sidebar.tap()
        }
        initial.tap()
        assertDetail("Confirm the schedule", in: app)

        let thread = app.collectionViews["inbox-thread-list"]
        let request = row("style-request", in: thread)
        let note = row("style-note", in: thread)
        let confirmation = row("style-confirmation", in: thread)
        revealThread(ifNeeded: request, in: app)
        XCTAssertTrue(request.isSelected)
        XCTAssertFalse(note.isSelected)
        XCTAssertTrue(request.label.contains("Can we start at ten?"), request.label)
        XCTAssertTrue(note.label.contains("The handouts are printed"), note.label)
        XCTAssertTrue(confirmation.label.contains("The room is reserved"), confirmation.label)

        let firstAsk = thread.staticTexts["Prepare for the workshop."]
        let nextAsk = thread.staticTexts["Reserve the room."]
        XCTAssertTrue(firstAsk.exists)
        XCTAssertTrue(nextAsk.exists)
        XCTAssertLessThan(firstAsk.frame.maxY, request.frame.minY)
        XCTAssertEqual(note.frame.minY - request.frame.maxY, 6, accuracy: 1)
        XCTAssertEqual(nextAsk.frame.minY - note.frame.maxY, 18, accuracy: 1)
        XCTAssertLessThan(nextAsk.frame.maxY, confirmation.frame.minY)
        capture("\(capturePrefix)-\(appearance)-selected-request", in: app)

        note.tap()
        assertDetail("Workshop setup", in: app)
        revealThread(ifNeeded: note, in: app)
        XCTAssertTrue(note.isSelected)
        XCTAssertFalse(request.isSelected)
        capture("\(capturePrefix)-\(appearance)-selected-fyi", in: app)
    }

    private func revealThread(ifNeeded item: XCUIElement, in app: XCUIApplication) {
        if !item.isHittable {
            let back = workspaceBackButton(in: app)
            XCTAssertTrue(back.wait(for: \.isHittable, toEqual: true, timeout: 5))
            back.tap()
        }
        XCTAssertTrue(item.wait(for: \.isHittable, toEqual: true, timeout: 5))
    }

    private func row(_ id: String, in container: XCUIElement) -> XCUIElement {
        container.descendants(matching: .any)["request-row-" + id].firstMatch
    }

    private func assertDetail(_ title: String, in app: XCUIApplication) {
        let heading = app.buttons["request-heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        XCTAssertTrue(heading.label.contains(title), heading.label)
    }

    private func capture(_ title: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = title
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
