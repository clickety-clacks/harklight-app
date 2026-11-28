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
        let inbox = app.buttons["Inbox"].firstMatch
        let replied = app.buttons["Replied"].firstMatch
        XCTAssertTrue(inbox.waitForExistence(timeout: 5), "Icon tabs keep their accessibility labels.")
        XCTAssertTrue(replied.exists)
        let field = app.searchFields.firstMatch
        let search = app.buttons.matching(NSPredicate(format: "label == %@", "Search")).firstMatch
        let searchFrame = field.exists ? field.frame : search.frame
        print("DUO_LAYOUT window=\(window) list=\(list.frame) inbox=\(inbox.frame) replied=\(replied.frame) search=\(searchFrame) field=\(field.exists) placeholder=\(field.exists ? (field.placeholderValue ?? "nil") : "-")")
        attach(app, "wide-phone-duo-layout")
        if field.exists {
            XCTAssertTrue(field.placeholderValue?.isEmpty ?? true, "Search has no placeholder text.")
        }
        // Everything in the bottom bar stays inside the list column.
        XCTAssertLessThanOrEqual(searchFrame.maxX, list.frame.maxX + 1, "Search stays inside the panel.")
        XCTAssertGreaterThanOrEqual(inbox.frame.minX, list.frame.minX - 1)
        (field.exists ? field : search).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        attach(app, "wide-phone-duo-layout-search")
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name; a.lifetime = .keepAlways; add(a)
    }
}
