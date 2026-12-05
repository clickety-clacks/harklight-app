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
        let historyLink = app.buttons["Release notes"]
        XCTAssertTrue(historyLink.waitForExistence(timeout: 5), app.debugDescription)
        historyLink.tap()
        XCTAssertTrue(app.navigationBars["Release notes"].waitForExistence(timeout: 5),
                      app.debugDescription)
        let buildHeader = app.staticTexts["Version 0.1.0 · Build \(simulatedCurrentBuild)"]
        revealHistoryElement(buildHeader, in: app)
        XCTAssertTrue(buildHeader.exists,
                      "Settings keeps the current release's build label.")
        let build144Header = app.staticTexts["Version 0.1.0 · Build 144"]
        revealHistoryElement(build144Header, in: app)
        XCTAssertTrue(build144Header.exists,
                      "Settings preserves the earlier entry's observed TestFlight build.")
        let shippedBuildHeader = app.staticTexts["Version 0.1.0 · Build 139"]
        revealHistoryElement(shippedBuildHeader, in: app)
        XCTAssertTrue(shippedBuildHeader.exists,
                      "Settings preserves the stamped TestFlight build for the earlier entry.")
        let updateTitle = app.staticTexts["Know which release is installed"]
        revealHistoryElement(updateTitle, in: app)
        XCTAssertTrue(updateTitle.exists,
                      app.debugDescription)
        let repliesTitle = app.staticTexts["Keep track of replies across conversations"]
        revealHistoryElement(repliesTitle, in: app)
        XCTAssertTrue(repliesTitle.exists,
                      "Settings history keeps the cross-conversation reply note.")
        let repliesDetail = app.staticTexts[
            "Reading a reply in one conversation does not mark new replies in other conversations as read."
        ]
        revealHistoryElement(repliesDetail, in: app)
        XCTAssertTrue(repliesDetail.exists, app.debugDescription)
    }

    func testPost79UpdateShowsEarliestConfirmedContainingBuildWithoutRelabeling() {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture"]
        app.launchEnvironment["HARKLIGHT_RELEASE_NOTES_UI_TEST"] = "1"
        app.launchEnvironment["HARKLIGHT_RELEASE_NOTES_UI_TEST_BUILD"] = "107"
        app.launch()

        XCTAssertTrue(app.navigationBars["What’s New"].waitForExistence(timeout: 10),
                      app.debugDescription)
        XCTAssertTrue(app.staticTexts["Keep an unfinished Reply"].exists,
                      app.debugDescription)
        let unconfirmedUpdateHeader = app.staticTexts[
            "Version 0.1.0 · Response delivery improvements"
        ]
        XCTAssertTrue(unconfirmedUpdateHeader.exists, app.debugDescription)
        XCTAssertTrue(app.staticTexts["See why a response was not accepted"].exists,
                      app.debugDescription)
        let updateHeader = app.staticTexts["Version 0.1.0 · First confirmed in Build 106"]
        XCTAssertTrue(updateHeader.exists, app.debugDescription)
        XCTAssertTrue(app.staticTexts["See when Chat needs attention"].exists,
                      app.debugDescription)
        XCTAssertTrue(app.staticTexts["Example messages are gone from the app"].exists,
                      app.debugDescription)
        let pendingHeader = app.staticTexts["Version 0.2.0 · Build 107"]
        revealHistoryElement(pendingHeader, in: app)
        XCTAssertTrue(pendingHeader.exists,
                      "The pending 0.2 release uses the installed build number.")
        // The Build 106 heading was checked above; the list is lazy, so after
        // scrolling assert that no heading took the installed build's number.
        XCTAssertFalse(app.staticTexts["Version 0.1.0 · First confirmed in Build 107"].exists,
                       "A later installed build must not relabel the historical update.")

        app.buttons["Done"].tap()
        let settings = app.buttons["inbox-settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10), app.debugDescription)
        settings.tap()
        let historyLink = app.buttons["Release notes"]
        XCTAssertTrue(historyLink.waitForExistence(timeout: 5), app.debugDescription)
        historyLink.tap()
        XCTAssertTrue(app.navigationBars["Release notes"].waitForExistence(timeout: 5),
                      app.debugDescription)
        let history = app.scrollViews.firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 5), app.debugDescription)
        let historicalBuildHeader = app.staticTexts[
            "Version 0.1.0 · First confirmed in Build 106"
        ]
        revealSettingsHistoryElement(historicalBuildHeader, in: history)
        XCTAssertTrue(historicalBuildHeader.exists,
                      "Settings keeps the historical entry's confirmed build label.")
        let historicalRange = app.staticTexts["Changes since Build 79"]
        revealSettingsHistoryElement(historicalRange, in: history)
        XCTAssertTrue(historicalRange.exists,
                      "Settings keeps the historical entry's original range.")
        let earlierHighlight = app.staticTexts["More context in the Inbox"]
        revealSettingsHistoryElement(earlierHighlight, in: history)
        XCTAssertTrue(earlierHighlight.exists,
                      "The earlier historical entry remains available in Settings.")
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

        let historyLink = app.buttons["Release notes"]
        XCTAssertTrue(historyLink.waitForExistence(timeout: 5), app.debugDescription)
        historyLink.tap()
        XCTAssertTrue(app.navigationBars["Release notes"].waitForExistence(timeout: 5),
                      app.debugDescription)
        let currentBuildHeader = app.staticTexts[
            "Version 0.1.0 · Build \(simulatedCurrentBuild)"
        ]
        revealHistoryElement(currentBuildHeader, in: app)
        XCTAssertTrue(currentBuildHeader.exists,
                      "Settings history identifies the build attached to this release note.")
        let build62Header = app.staticTexts["Version 0.1.0 · Build 62"]
        revealHistoryElement(build62Header, in: app)
        XCTAssertTrue(build62Header.exists, app.debugDescription)
        let roundedReplyTitle = app.staticTexts["A single rounded Reply box"]
        revealHistoryElement(roundedReplyTitle, in: app)
        XCTAssertTrue(roundedReplyTitle.exists,
                      app.debugDescription)
        let roundedReplyDetail = app.staticTexts[
            "The Reply label and full-width editor now sit together in one rounded box."
        ]
        revealHistoryElement(roundedReplyDetail, in: app)
        XCTAssertTrue(roundedReplyDetail.exists,
                      app.debugDescription)

        let build61Header = app.staticTexts["Version 0.1.0 · Build 61"]
        let inboxScrollingTitle = app.staticTexts["Scroll through your Inbox more smoothly"]
        let inboxScrollingDetail = app.staticTexts[
            "Scrolling the inbox list does less work, so it should feel smoother."
        ]
        revealHistoryElement(build61Header, in: app)
        XCTAssertTrue(build61Header.isHittable,
                      "Settings history keeps the earlier numbered release available after scrolling.")
        revealHistoryElement(inboxScrollingTitle, in: app)
        XCTAssertTrue(inboxScrollingTitle.isHittable, app.debugDescription)
        revealHistoryElement(inboxScrollingDetail, in: app)
        XCTAssertTrue(inboxScrollingDetail.isHittable, app.debugDescription)
        let releaseNoteFormatTitle = app.staticTexts["See clearer release notes"]
        revealHistoryElement(releaseNoteFormatTitle, in: app)
        XCTAssertTrue(releaseNoteFormatTitle.isHittable, app.debugDescription)
        let releaseNoteFormatDetail = app.staticTexts[
            "Each update now has an icon, a short title and a clear description."
        ]
        revealHistoryElement(releaseNoteFormatDetail, in: app)
        XCTAssertTrue(releaseNoteFormatDetail.isHittable, app.debugDescription)
        attachScreenshot("release-notes-settings-history", from: app)

        let build59Header = app.staticTexts["Version 0.1.0 · Build 59"]
        revealHistoryElement(build59Header, in: app)
        XCTAssertTrue(build59Header.isHittable,
                      "Settings history keeps earlier numbered notes after the new release.")
        let settingsTitle = app.staticTexts["Settings in the toolbar"]
        revealHistoryElement(settingsTitle, in: app)
        XCTAssertTrue(settingsTitle.isHittable,
                      "Settings history retains the confirmed Build 59 entry.")
        let datedHistoryHeader = app.staticTexts["Version 0.1.0 · Earlier on October 25, 2026"]
        revealHistoryElement(datedHistoryHeader, in: app)
        XCTAssertTrue(datedHistoryHeader.isHittable,
                      "Settings history identifies the dated entry without a build number.")
        let replyTitle = app.staticTexts["Reply right from the message"]
        revealHistoryElement(replyTitle, in: app)
        XCTAssertTrue(replyTitle.isHittable,
                      "Settings history includes the shipped inline Reply field.")
        let listeningTitle = app.staticTexts["See when your agent is listening"]
        revealHistoryElement(listeningTitle, in: app)
        XCTAssertTrue(listeningTitle.isHittable,
                      app.debugDescription)
        let keyboardTitle = app.staticTexts["Keep your keyboard while reading"]
        revealHistoryElement(keyboardTitle, in: app)
        XCTAssertTrue(keyboardTitle.isHittable,
                      app.debugDescription)
        attachScreenshot("release-notes-settings-history-lower", from: app)
    }

    private func revealSettingsHistoryElement(_ element: XCUIElement, in history: XCUIElement) {
        for _ in 0..<16 where !element.isHittable {
            let start = history.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.78))
            let end = history.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.28))
            start.press(forDuration: 0.05, thenDragTo: end,
                        withVelocity: .slow, thenHoldForDuration: 0.15)
        }
        XCTAssertTrue(element.isHittable, history.debugDescription)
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
