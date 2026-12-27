import UIKit
import XCTest

/// Shaking the device over a message opened from a thread shows the
/// diagnostics report, which can be copied and closed.
@MainActor
final class ShakeDiagnosticsUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testShakeOverThreadMessageShowsReportToCopy() throws {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = isPad ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list", "--harklight-test-thread-navigation",
                               "--harklight-message-kind-acceptance"]
        app.launchEnvironment["HARKLIGHT_MESSAGE_KIND_TEST_APPEARANCE"] = "light"
        app.launch()
        defer { app.terminate() }

        // Open the thread, then a message inside it.
        let opening = app.descendants(matching: .any)["request-row-thread-open"].firstMatch
        XCTAssertTrue(opening.waitForExistence(timeout: 5), app.debugDescription)
        opening.tap()
        assertMessage("Workshop update", in: app)
        if !isPad {
            let back = workspaceBackButton(in: app)
            XCTAssertTrue(back.waitForExistence(timeout: 5), app.debugDescription)
            back.tap()
        }
        let thread = app.collectionViews["inbox-thread-list"].firstMatch
        XCTAssertTrue(thread.waitForExistence(timeout: 5), app.debugDescription)
        let member = thread.descendants(matching: .any)["request-row-thread-answered"].firstMatch
        XCTAssertTrue(member.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        member.tap()
        assertMessage("Workshop confirmation", in: app)

        shakeDevice()

        let report = app.descendants(matching: .any)["shake-diagnostics-report"].firstMatch
        XCTAssertTrue(report.waitForExistence(timeout: 5), app.debugDescription)
        let text = report.label
        capture("shake-diagnostics-report")
        // The report names the tap, the navigation it caused and what the message screen drew.
        for expected in ["Harklight diagnostics", "== screen ==", "== navigation ==", "== view controllers ==",
                         "tap thread member thread-answered", "inStore=true",
                         "->request:thread-answered", "detail: request thread-answered",
                         "selection=request:thread-answered",
                         "message: content thread-answered inStore=true",
                         "detail appear thread-answered",
                         isPad ? "layout iPad" : "layout iPhone"] {
            XCTAssertTrue(text.contains(expected), "Missing \"\(expected)\" in report:\n\(text)")
        }
        // IDs only: the message's title stays out of the report.
        XCTAssertFalse(text.contains("Workshop confirmation"), text)

        let pasteboardChanges = UIPasteboard.general.changeCount
        let copy = app.buttons["shake-diagnostics-copy"]
        XCTAssertTrue(copy.isHittable, app.debugDescription)
        copy.tap()
        let copied = app.staticTexts["shake-diagnostics-copied"]
        XCTAssertTrue(copied.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(copied.label, "Copied \(text.count.formatted()) characters to the clipboard")
        XCTAssertGreaterThan(UIPasteboard.general.changeCount, pasteboardChanges)
        XCTAssertTrue(UIPasteboard.general.hasStrings)
        capture("shake-diagnostics-copied")

        app.buttons["shake-diagnostics-close"].tap()
        XCTAssertTrue(report.waitForNonExistence(timeout: 5), app.debugDescription)
        assertMessage("Workshop confirmation", in: app)

        // Shaking again opens the report again.
        shakeDevice()
        XCTAssertTrue(report.waitForExistence(timeout: 5), app.debugDescription)
    }

    /// The simulator's Device > Shake posts this notification; UIKit turns it
    /// into a real shake motion event in the app.
    private func shakeDevice() {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName("com.apple.UIKit.SimulatorShake" as CFString), nil, nil, true)
    }

    private func assertMessage(_ title: String, in app: XCUIApplication) {
        let heading = app.buttons["request-heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(heading.label.contains(title), heading.label)
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
