import UIKit
import XCTest

/// Opt-in checks against an enrolled synthetic account on the isolated Server.
/// The operator runs each phase separately, replaying/updating only between phases.
@MainActor
final class ProgressDismissalUITests: XCTestCase {
    func testDismissFromRowAndDetail() throws {
        let (app, items) = try fixture()
        for (arm, itemID) in items {
            returnToList(app)
            let row = progressRow(itemID, app)
            XCTAssertTrue(row.waitForExistence(timeout: 30))
            snapshot("\(arm)-before-dismiss", app)
            if arm == "DETAIL" {
                row.tap()
                XCTAssertTrue(app.scrollViews["progress.detail"].waitForExistence(timeout: 5))
                app.buttons["progress-detail-dismiss"].tap()
                returnToList(app)
            } else {
                let dismiss = app.buttons["progress-dismiss"].firstMatch
                row.swipeRight()
                XCTAssertTrue(dismiss.waitForExistence(timeout: 5))
                row.swipeLeft()
                if !dismiss.exists { row.swipeLeft() }
                XCTAssertTrue(dismiss.waitForExistence(timeout: 5))
                XCTAssertTrue(row.exists, "Revealing the action must not dismiss the item.")
                snapshot("row-deliberate-dismiss-control", app)
                dismiss.tap()
            }
            XCTAssertTrue(row.waitForNonExistence(timeout: 30))
            snapshot("\(arm)-dismissed", app)
            NSLog("PROGRESS_DISMISS_UI_HIDDEN %@ %@", arm, itemID)
        }
    }

    /// Run after the fixture verifies both original sends replayed at revision 1.
    func testOriginalSendReplayKeepsBothItemsHidden() throws {
        let (app, items) = try fixture()
        for (arm, itemID) in items {
            XCTAssertFalse(progressRow(itemID, app).waitForExistence(timeout: 5))
            NSLog("PROGRESS_DISMISS_UI_REPLAY_OBSERVED %@ %@", arm, itemID)
        }
        snapshot("original-send-replay-stays-dismissed", app)
    }

    /// Run only after the preceding phase passes and the fixture commits revision 2.
    func testNewProgressRestoresBothItemsOnce() throws {
        let (app, items) = try fixture()
        for (arm, itemID) in items {
            returnToList(app)
            let row = progressRow(itemID, app)
            XCTAssertTrue(row.waitForExistence(timeout: 30))
            let cells = app.collectionViews.cells.containing(.any, identifier: "progress-row-" + itemID)
            XCTAssertEqual(cells.count, 1, "New progress restores one row with the original ID.")
            snapshot("\(arm)-same-item-reappeared", app)
            row.tap()
            XCTAssertTrue(app.scrollViews["progress.detail"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["progress-detail-dismiss"].exists)
            snapshot("\(arm)-reappeared-detail", app)
            NSLog("PROGRESS_DISMISS_UI_REAPPEARED %@ %@", arm, itemID)
        }
    }

    private func fixture() throws -> (XCUIApplication, [(String, String)]) {
        let environment = ProcessInfo.processInfo.environment
        guard environment["HARKLIGHT_ISOLATED_UI_DIAGNOSTIC"] == "1" else {
            throw XCTSkip("Requires the admitted isolated Server and synthetic enrollment.")
        }
        let items = try ["ROW", "DETAIL"].map { arm -> (String, String) in
            guard let id = environment["HARKLIGHT_PROGRESS_DISMISS_\(arm)_ITEM_ID"], !id.isEmpty else {
                throw SetupFailure.missingItem
            }
            return (arm, id)
        }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launch()
        returnToList(app)
        guard app.buttons["inbox-settings"].waitForExistence(timeout: 30) else {
            // Do not capture an invitation or approval screen as public evidence.
            throw SetupFailure.notEnrolled
        }
        leaveWorkspaceSearch(in: app)
        return (app, items)
    }

    private func returnToList(_ app: XCUIApplication) {
        let back = workspaceBackButton(in: app)
        if back.waitForExistence(timeout: 3), back.isHittable { back.tap() }
        if !app.buttons["inbox-settings"].exists {
            let inbox = workspaceTab("Inbox", in: app)
            if inbox.exists && inbox.isHittable { inbox.tap() }
        }
    }

    private func progressRow(_ itemID: String, _ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["progress-row-" + itemID].firstMatch
    }

    private func snapshot(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private enum SetupFailure: Error { case missingItem, notEnrolled }
}
