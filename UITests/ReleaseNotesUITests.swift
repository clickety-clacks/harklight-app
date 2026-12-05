import XCTest

@MainActor
final class ReleaseNotesUITests: XCTestCase {
    func testCurrentReleaseOpensOnFirstInstallAndShowsItsBuildInSettings() {
        let simulatedCurrentBuild = "148" // The catalog's directly source-associated note build.
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture"]
        app.launchEnvironment["HARKLIGHT_RELEASE_NOTES_UI_TEST"] = "1"
        app.launchEnvironment["HARKLIGHT_RELEASE_NOTES_UI_TEST_FRESH_INSTALL"] = "1"
        app.launchEnvironment["HARKLIGHT_RELEASE_NOTES_UI_TEST_BUILD"] = simulatedCurrentBuild
        app.launch()

        XCTAssertTrue(app.navigationBars["What’s New"].waitForExistence(timeout: 10),
                      app.debugDescription)
        XCTAssertTrue(app.staticTexts["Version 0.1.0 · Build \(simulatedCurrentBuild)"].exists,
                      app.debugDescription)
        XCTAssertTrue(app.staticTexts["Prepare Inbox history in the background"].exists,
                      app.debugDescription)
        XCTAssertTrue(app.staticTexts[
            "Inbox prepares messages and conversation history in the background as it catches up."
        ].exists, app.debugDescription)
        XCTAssertTrue(app.staticTexts["Receive new messages during refresh"].exists,
                      app.debugDescription)
        XCTAssertFalse(app.staticTexts["Keep track of replies across conversations"].exists,
                       "A fresh install shows only the current release entry.")
        XCTAssertFalse(app.staticTexts["Know which release is installed"].exists,
                       "A fresh install does not show highlights from an earlier release.")

        app.buttons["Done"].tap()
        let settings = app.buttons["inbox-settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10), app.debugDescription)
        settings.tap()
        assertSettingsHistoryOpens(in: app)
    }

    func testPost79UpdateShowsEarliestConfirmedContainingBuildWithoutRelabeling() {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture"]
        app.launchEnvironment["HARKLIGHT_RELEASE_NOTES_UI_TEST"] = "1"
        app.launchEnvironment["HARKLIGHT_RELEASE_NOTES_UI_TEST_BUILD"] = "107"
        app.launch()

        XCTAssertTrue(app.navigationBars["What’s New"].waitForExistence(timeout: 10),
                      app.debugDescription)
        // The sheet lists the newest numbered release first, then earlier updates.
        let pendingHeader = app.staticTexts["Version 0.2.0 · Build 107"]
        XCTAssertTrue(pendingHeader.waitForExistence(timeout: 5),
                      "The pending 0.2 release uses the installed build number.")
        let unconfirmedUpdateHeader = app.staticTexts[
            "Version 0.1.0 · Response delivery improvements"
        ]
        revealHistoryElement(unconfirmedUpdateHeader, in: app)
        let retry = app.staticTexts["See why a response was not accepted"]
        revealHistoryElement(retry, in: app)
        let drafts = app.staticTexts["Keep an unfinished Reply"]
        revealHistoryElement(drafts, in: app)
        let updateHeader = app.staticTexts["Version 0.1.0 · First confirmed in Build 106"].firstMatch
        XCTAssertTrue(updateHeader.exists, app.debugDescription)
        let chatAttention = app.staticTexts["See when Chat needs attention"]
        revealHistoryElement(chatAttention, in: app)
        let examplesRemoved = app.staticTexts["Example messages are gone from the app"]
        revealHistoryElement(examplesRemoved, in: app)
        // A later installed build must not relabel the historical update.
        XCTAssertFalse(app.staticTexts["Version 0.1.0 · First confirmed in Build 107"].exists,
                       "A later installed build must not relabel the historical update.")

        app.buttons["Done"].tap()
        let settings = app.buttons["inbox-settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10), app.debugDescription)
        settings.tap()
        assertSettingsHistoryOpens(in: app)
    }

    func testUpdateSheetAndSettingsHistoryShowReleasedNotes() {
        let app = XCUIApplication()
        let simulatedCurrentBuild = "148" // The catalog's directly source-associated note build.
        app.launchArguments = ["--reset-attention-fixture"]
        app.launchEnvironment["HARKLIGHT_RELEASE_NOTES_UI_TEST"] = "1"
        app.launchEnvironment["HARKLIGHT_RELEASE_NOTES_UI_TEST_BUILD"] = simulatedCurrentBuild
        app.launch()

        let updateTitle = app.navigationBars["What’s New"]
        XCTAssertTrue(updateTitle.waitForExistence(timeout: 10), app.debugDescription)
        let inboxBuildHeader = app.staticTexts[
            "Version 0.1.0 · Build \(simulatedCurrentBuild)"
        ]
        revealHistoryElement(inboxBuildHeader, in: app)
        XCTAssertTrue(inboxBuildHeader.exists,
                      "The update sheet identifies the released build and version.")
        let inboxPreparationTitle = app.staticTexts["Prepare Inbox history in the background"]
        revealHistoryElement(inboxPreparationTitle, in: app)
        XCTAssertTrue(inboxPreparationTitle.exists,
                      app.debugDescription)
        let inboxPreparationDetail = app.staticTexts[
            "Inbox prepares messages and conversation history in the background as it catches up."
        ]
        revealHistoryElement(inboxPreparationDetail, in: app)
        XCTAssertTrue(inboxPreparationDetail.exists, app.debugDescription)
        let inboxDeliveryTitle = app.staticTexts["Receive new messages during refresh"]
        revealHistoryElement(inboxDeliveryTitle, in: app)
        XCTAssertTrue(inboxDeliveryTitle.exists,
                      app.debugDescription)
        XCTAssertFalse(app.staticTexts["Know which release is installed"].exists,
                       "Earlier release highlights do not appear in the current update sheet.")
        XCTAssertFalse(app.staticTexts["Scroll through your Inbox more smoothly"].exists,
                       "Earlier build notes do not appear in the current update sheet.")
        XCTAssertFalse(app.staticTexts["See clearer release notes"].exists,
                       "Earlier build notes do not appear in the current update sheet.")
        XCTAssertFalse(app.staticTexts["Earlier on October 25, 2026"].exists,
                       "Dated history-only notes do not appear in the update sheet.")
        attachScreenshot("release-notes-update-sheet", from: app)

        app.buttons["Done"].tap()
        let settings = app.buttons["inbox-settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10), app.debugDescription)
        settings.tap()

        assertSettingsHistoryOpens(in: app)
    }

    /// Settings history content, order and build labels are pinned against What's New by
    /// ReleaseNotesTests. This checks what the unit test cannot: the history opens, a
    /// version line is exposed as its own heading, and an older entry is exposed, using
    /// direct lookups near the top instead of scrolling the many-screen history.
    private func assertSettingsHistoryOpens(in app: XCUIApplication) {
        let historyLink = app.buttons["Release notes"]
        XCTAssertTrue(historyLink.waitForExistence(timeout: 5), app.debugDescription)
        historyLink.tap()
        XCTAssertTrue(app.navigationBars["Release notes"].waitForExistence(timeout: 5),
                      app.debugDescription)
        let firstHeading = app.staticTexts["Version 0.1.0 · Response delivery improvements"]
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"),
                                                object: firstHeading)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 5), .completed,
                       "The history opens with its version line as its own heading.\n\(app.debugDescription)")
        XCTAssertTrue(app.staticTexts["Version 0.1.0 · First confirmed in Build 106"].firstMatch.exists,
                      "An older entry keeps its confirmed build label as its own heading.")
        XCTAssertTrue(app.staticTexts["More context in the Inbox"].exists,
                      "The older entry's highlights are listed in Settings.")
    }

    private func revealHistoryElement(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<40 where !element.isHittable {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.70))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.56))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        XCTAssertTrue(element.isHittable,
                      "The requested release-note entry becomes visible with incremental history scrolling.")
    }

    private func attachScreenshot(_ name: String, from app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
