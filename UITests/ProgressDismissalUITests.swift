import UIKit
import XCTest

/// Runs only against an explicitly enrolled synthetic account on the isolated Server candidate.
/// The fixture operator releases new Progress after the hidden-row checkpoint.
@MainActor
final class ProgressDismissalUITests: XCTestCase {
    func testRowDismissAndReappear() throws { try exerciseDismiss(fromDetail: false) }
    func testDetailDismissAndReappear() throws { try exerciseDismiss(fromDetail: true) }

    private func exerciseDismiss(fromDetail: Bool) throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["HARKLIGHT_ISOLATED_UI_DIAGNOSTIC"] == "1" else {
            throw XCTSkip("Requires an enrolled synthetic account and the admitted Progress fixture.")
        }
        let arm = fromDetail ? "DETAIL" : "ROW"
        guard let itemID = environment["HARKLIGHT_PROGRESS_DISMISS_\(arm)_ITEM_ID"], !itemID.isEmpty else {
            throw SetupFailure.missingItem
        }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launch()
        let back = workspaceBackButton(in: app)
        if back.waitForExistence(timeout: 5), back.isHittable { back.tap() }
        if !app.buttons["inbox-settings"].exists {
            let inbox = workspaceTab("Inbox", in: app)
            if inbox.exists && inbox.isHittable { inbox.tap() }
        }
        guard app.buttons["inbox-settings"].waitForExistence(timeout: 30) else {
            // Enrollment is a separate fixture step; do not capture its private invitation.
            throw SetupFailure.notEnrolled
        }
        leaveWorkspaceSearch(in: app)
        let rowID = "progress-row-" + itemID
        let row = app.descendants(matching: .any)[rowID].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30), "The exact seeded Progress must appear.")
        snapshot("\(arm)-before-dismiss", app)
        if fromDetail {
            row.tap()
            XCTAssertTrue(app.scrollViews["progress.detail"].waitForExistence(timeout: 5))
            app.buttons["progress-detail-dismiss"].tap()
            let back = workspaceBackButton(in: app)
            if back.exists && back.isHittable { back.tap() }
        } else {
            row.swipeLeft()
            let dismiss = app.buttons["progress-dismiss"].firstMatch
            XCTAssertTrue(dismiss.waitForExistence(timeout: 5))
            XCTAssertTrue(row.exists, "Revealing Dismiss must not dismiss the item.")
            snapshot("row-deliberate-dismiss-control", app)
            dismiss.tap()
        }
        XCTAssertTrue(row.waitForNonExistence(timeout: 30), "The accepted dismiss must remove the row.")
        snapshot("\(arm)-dismissed", app)
        // Non-secret checkpoint for the fixture operator; update only after this observation.
        NSLog("PROGRESS_DISMISS_UI_HIDDEN %@ %@", arm, itemID)
        XCTAssertTrue(row.waitForExistence(timeout: 60), "Release a genuinely new server Progress update after the hidden checkpoint.")
        let cells = app.collectionViews.cells.containing(.any, identifier: rowID)
        XCTAssertEqual(cells.count, 1, "New progress must restore one row with the original item ID.")
        snapshot("\(arm)-same-item-reappeared", app)
        row.tap()
        XCTAssertTrue(app.scrollViews["progress.detail"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["progress-detail-dismiss"].exists)
        snapshot("\(arm)-reappeared-detail", app)
    }

    private func snapshot(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private enum SetupFailure: Error { case missingItem, notEnrolled }
}
