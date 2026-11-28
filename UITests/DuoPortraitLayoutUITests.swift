import XCTest

/// A regular-width phone in landscape stands in for an unfolded Duo in portrait.
/// The debug switch applies the same bottom-bar layout the app uses there.
@MainActor
final class DuoPortraitLayoutUITests: XCTestCase {
    func testWidePhoneLayoutFitsWithIconTabsAndPlainSearch() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples", "--harklight-ui-diagnostics",
                               "--harklight-test-duo-portrait-layout"]
        app.launch()
        sleep(2)
        let window = app.windows.firstMatch.frame
        guard window.width > window.height else { throw XCTSkip("Needs landscape on a regular-width phone.") }
        let list = app.collectionViews.firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 10))
        // The switch must actually be in effect: a regular-width split with
        // the icon-tab layout, not a compact fallback.
        let probe = app.descendants(matching: .any)["inbox-split-presentation"].firstMatch
        XCTAssertTrue(probe.waitForExistence(timeout: 5), "Diagnostics probe present.")
        XCTAssertNotEqual(probe.value as? String, "presentation=compact",
                          "The stand-in must be a regular-width split. \(app.debugDescription)")
        let picker = app.descendants(matching: .any)["inbox-mailbox-picker"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        XCTAssertEqual(picker.value as? String, "icons", "The Duo layout shows icon tabs.")
        let inbox = app.buttons["Inbox"].firstMatch
        let replied = app.buttons["Replied"].firstMatch
        XCTAssertTrue(inbox.waitForExistence(timeout: 5), "Icon tabs keep their accessibility labels.")
        XCTAssertTrue(replied.exists)
        // Search is the plain system field, never collapsed to a button, with no placeholder.
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "Search is a field in this layout. \(app.debugDescription)")
        XCTAssertTrue(field.isHittable)
        print("DUO_LAYOUT window=\(window) list=\(list.frame) inbox=\(inbox.frame) replied=\(replied.frame) field=\(field.frame) placeholder=\(field.placeholderValue ?? "nil") presentation=\(probe.value ?? "nil")")
        XCTAssertTrue((field.placeholderValue ?? "").isEmpty, "Search has no placeholder text.")
        attach(app, "wide-phone-duo-layout")
        XCTAssertLessThanOrEqual(field.frame.maxX, list.frame.maxX + 1, "Search stays inside the panel.")
        XCTAssertGreaterThanOrEqual(inbox.frame.minX, list.frame.minX - 1)
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        attach(app, "wide-phone-duo-layout-search")
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name; a.lifetime = .keepAlways; add(a)
    }
}
