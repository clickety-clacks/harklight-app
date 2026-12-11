import XCTest

@MainActor
final class ProgressRenderedUITests: XCTestCase {
    func testErrorAndBlockerIconsSideBySideInBothAppearances() {
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        for appearance in ["light", "dark"] {
            let app = XCUIApplication()
            app.launchArguments = ["--message-icon-comparison", "--harklight-test-inbox-list-\(appearance)"]
            app.launch()
            let error = app.descendants(matching: .any)["icon-comparison-error"].firstMatch
            let blocker = app.descendants(matching: .any)["icon-comparison-blocker"].firstMatch
            XCTAssertTrue(error.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(blocker.exists)
            XCTAssertTrue(error.label.contains("Error opening preview"), error.label)
            XCTAssertTrue(blocker.label.contains("Request, Blocker"), blocker.label)
            XCTAssertLessThan(error.frame.midX, blocker.frame.midX)
            capture("error-and-blocker-\(appearance)", app)
            app.terminate()
        }
    }

    func testProgressSectionAndDetailInBothAppearances() {
        XCUIDevice.shared.orientation = .portrait
        for mode in ["light", "dark"] {
            let app = XCUIApplication()
            app.launchArguments = ["--progress-rendered", "--harklight-test-inbox-list-\(mode)"]
            app.launch()
            let row = app.descendants(matching: .any)["progress-row-progress-0"].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
            capture("progress-section-\(mode)", app)
            row.tap()
            let detail = app.scrollViews["progress.detail"]
            XCTAssertTrue(detail.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(detail.staticTexts["Prepare the studio handoff, Progress"].exists)
            XCTAssertTrue(app.staticTexts["Packaging"].exists || app.staticTexts["packaging"].exists)
            XCTAssertFalse(app.buttons["Seen"].exists)
            XCTAssertFalse(app.buttons["Reply"].exists)
            capture("progress-detail-\(mode)", app)
            app.terminate()
        }
    }

    /// With the Progress page on, the list shows one Progress entry instead of
    /// its section; the entry opens the page in the detail pane, where bars sit
    /// side by side when the pane is wide.
    func testProgressEntryOpensTheProgressPage() {
        for mode in ["light", "dark"] {
            let app = XCUIApplication()
            app.launchArguments = ["--progress-rendered", "--progress-page", "--harklight-test-inbox-list-\(mode)"]
            app.launch()
            let entry = app.buttons["inbox-progress"].firstMatch
            XCTAssertTrue(entry.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertFalse(app.staticTexts["progress-header"].exists, "The page replaces the Progress section.")
            XCTAssertFalse(app.descendants(matching: .any)["progress-row-progress-0"].exists)
            XCTAssertTrue(entry.label.hasPrefix("Progress"), entry.label)
            capture("progress-entry-\(mode)", app)
            entry.tap()
            let page = app.descendants(matching: .any)["progress-page"].firstMatch
            XCTAssertTrue(page.waitForExistence(timeout: 5), app.debugDescription)
            let first = app.descendants(matching: .any)["progress-bar-progress-0"].firstMatch
            XCTAssertTrue(first.waitForExistence(timeout: 5), app.debugDescription)
            let latest = app.staticTexts["progress-latest-progress-0"]
            XCTAssertEqual(latest.label, "Preparing the generated studio handoff.")
            XCTAssertTrue(app.buttons["progress-clear-completed"].exists)
            XCTAssertFalse(app.buttons["progress-mark-all-seen"].exists,
                           "A Server without synced Seen keeps the legacy Progress actions.")
            let second = app.descendants(matching: .any)["progress-bar-progress-2"].firstMatch
            XCTAssertTrue(second.exists, app.debugDescription)
            let urgent = app.descendants(matching: .any)["progress-bar-progress-3"].firstMatch
            XCTAssertTrue(urgent.exists, app.debugDescription)
            XCTAssertTrue(urgent.frame.minY < first.frame.minY ||
                          (urgent.frame.minY == first.frame.minY && urgent.frame.minX < first.frame.minX),
                          "The high-urgency bar comes first. \(app.debugDescription)")
            if page.frame.width >= 2 * 300 + 46 {
                let bars = (0..<7).map { app.descendants(matching: .any)["progress-bar-progress-\($0)"].firstMatch }
                    .filter(\.exists)
                XCTAssertTrue(bars.contains { $0.frame.minY == bars[0].frame.minY && $0.frame.minX != bars[0].frame.minX },
                              "A wide page puts bars side by side. \(app.debugDescription)")
            }
            capture("progress-page-\(mode)", app)
            app.terminate()
        }
    }

    func testProgressPageBarOpensItsDetailAndChat() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--progress-rendered", "--progress-chat-projection", "--progress-page"]
        app.launch()
        let entry = app.buttons["inbox-progress"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 10), app.debugDescription)
        entry.tap()
        let bar = app.descendants(matching: .any)["progress-bar-progress-0"].firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 5), app.debugDescription)
        // Server due times: bar 0 fresh, bar 1 fading, bar 2 overdue and grey.
        capture("progress-page-due-times", app)
        bar.tap()
        XCTAssertTrue(app.scrollViews["progress.detail"].waitForExistence(timeout: 5), app.debugDescription)
        let chat = app.buttons["Chat"]
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
        chat.tap()
        let history = app.scrollViews["conversation-history-scroll"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(history.staticTexts["Studio agent conversation"].waitForExistence(timeout: 5))
        capture("progress-page-bar-chat", app)
    }

    func testProgressMoreExpandsWithoutANewSection() {
        let app = XCUIApplication()
        app.launchArguments = ["--progress-rendered", "--harklight-test-inbox-list-light"]
        app.launch()
        let progressHeader = app.staticTexts["progress-header"]
        XCTAssertTrue(progressHeader.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(progressHeader.label, "Progress · 5 of 7")
        let more = app.buttons["progress-more"]
        reveal(more, in: app)
        more.tap()
        for _ in 0..<12 where !progressHeader.isHittable {
            app.collectionViews.firstMatch.swipeDown()
        }
        XCTAssertEqual(progressHeader.label, "Progress · 7 of 7")
        XCTAssertFalse(app.staticTexts["new-message-area-header"].exists)
        app.terminate()
    }

    func testRouteEnabledProgressOpensTheUsualChatPopover() {
        let app = openChatProjection(0)
        let detail = app.scrollViews["progress.detail"]
        XCTAssertTrue(detail.staticTexts["45%"].exists)
        XCTAssertFalse(app.buttons["Reply"].exists)

        let chat = app.buttons["Chat"]
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
        chat.tap()
        let history = app.scrollViews["conversation-history-scroll"].firstMatch
        XCTAssertTrue(history.staticTexts["Studio agent conversation"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textViews["sample-chat-composer"].exists)
        capture("progress-agent-chat", app)
    }

    /// Chat from a Progress detail follows the same size rule as other
    /// details: on a short compact screen (folded Duo, small iPhone) it fills
    /// the screen, caps the composer, and closes with a swipe down keeping the
    /// draft; elsewhere it stays a popover.
    func testProgressChatFillsShortScreensAndCapsTheComposer() {
        let app = openChatProjection(0, diagnostics: true)
        let window = app.windows.firstMatch
        let probe = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "layout=")).firstMatch
        XCTAssertTrue(probe.waitForExistence(timeout: 5), app.debugDescription)
        let fullScreen = probe.label.contains("layout=full-screen")
        let expected = probe.label.contains("sizeClass=compact") && window.frame.height < 740
        let note = XCTAttachment(string: "window \(Int(window.frame.width))x\(Int(window.frame.height)); \(probe.label)")
        note.name = "progress-chat-layout"
        note.lifetime = .keepAlways
        add(note)
        XCTAssertEqual(fullScreen, expected, "Progress Chat follows the size rule. \(probe.label)")

        let chat = app.buttons["Chat"]
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
        chat.tap()
        let composer = app.textViews["sample-chat-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(app.popovers.firstMatch.exists, !fullScreen,
                       "Popover only when the layout keeps it. \(app.debugDescription)")
        guard fullScreen else {
            capture("progress-chat-popover", app)
            return
        }
        let fullScreenHistory = app.scrollViews["conversation-history-scroll"].firstMatch
        XCTAssertEqual(fullScreenHistory.frame.width, window.frame.width, accuracy: 1,
                       "Full-screen Chat spans the window, including its attachment and Send controls.")

        composer.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), app.debugDescription)
        let draft = (1...8).map { "Line \($0) of a long Progress draft." }.joined(separator: " ")
        composer.typeText(draft)
        let capped = composer.frame.height
        composer.typeText(" More.")
        XCTAssertEqual(composer.frame.height, capped, accuracy: 1, "The composer stops growing at its cap.")
        XCTAssertLessThanOrEqual(composer.frame.maxY, keyboard.frame.minY + 1, app.debugDescription)
        let history = app.scrollViews["conversation-history-scroll"].firstMatch
        XCTAssertLessThan(composer.frame.height, history.frame.height, "History keeps more room. \(app.debugDescription)")
        capture("progress-chat-full-screen-keyboard-up", app)

        // The standard swipe down from the sheet's grabber closes it; reopening keeps the draft.
        swipeChatSheetDown(in: app)
        XCTAssertTrue(composer.waitForNonExistence(timeout: 5), "Swiping down closes Chat. \(app.debugDescription)")
        XCTAssertTrue(app.buttons["progress-detail-dismiss"].exists || app.scrollViews["progress.detail"].exists)
        chat.tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(composer.value as? String, draft + " More.", "Reopening Chat keeps the draft.")
    }

    func testEmptyProcessProgressShowsNoChatOrHistoryAction() {
        let app = openChatProjection(1)
        XCTAssertFalse(app.buttons["Chat"].exists)
        XCTAssertFalse(app.buttons["Saved conversation"].exists)
        XCTAssertFalse(app.textViews["sample-chat-composer"].exists)
        capture("progress-empty-process", app)
    }

    func testProcessProgressKeepsSavedHistoryReadOnly() {
        let app = openChatProjection(2)
        XCTAssertFalse(app.buttons["Chat"].exists)
        let saved = app.buttons["Saved conversation"].firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 5), app.debugDescription)
        saved.tap()
        XCTAssertTrue(app.staticTexts["conversation-turn-reply-2"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.textViews["sample-chat-composer"].exists)
        XCTAssertFalse(app.buttons["sample-chat-send"].exists)
        capture("progress-process-saved-history", app)
    }

    func testSavedProgressHistoryRemainsReadableAtLargestAccessibilitySize() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--progress-rendered", "--progress-chat-projection",
                               "-UIPreferredContentSizeCategoryName",
                               "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        defer { app.terminate() }
        let row = app.descendants(matching: .any)["progress-row-progress-2"].firstMatch
        let list = app.collectionViews.firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<12 where !row.isHittable { list.swipeUp() }
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()
        let saved = app.buttons["Saved conversation"].firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 5), app.debugDescription)
        for _ in 0..<12 where !saved.isHittable { app.swipeUp() }
        saved.tap()
        let text = app.staticTexts.matching(NSPredicate(
            format: "identifier == %@ AND label == %@",
            "conversation-turn-reply-2", "Saved monitor conversation")).firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 5), app.debugDescription)
        let detail = app.scrollViews["progress.detail"].firstMatch
        func bodyIsVisible() -> Bool {
            let frame = text.frame
            let window = app.windows.firstMatch.frame
            let navigationBottom = app.navigationBars.firstMatch.frame.maxY
            return frame.width > 0 && frame.height > 0 &&
                frame.minY >= navigationBottom && frame.maxY <= window.maxY &&
                frame.minX >= window.minX && frame.maxX <= window.maxX
        }
        for _ in 0..<16 where !bodyIsVisible() {
            let start = detail.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.6))
            let dy: CGFloat = text.frame.minY < app.navigationBars.firstMatch.frame.maxY ? 0.8 : 0.4
            let end = detail.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: dy))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        XCTAssertTrue(bodyIsVisible(),
                      "The entire retained body must be visible below navigation at the largest text size. \(app.debugDescription)")
        XCTAssertFalse(app.textViews["sample-chat-composer"].exists)
        XCTAssertFalse(app.buttons["sample-chat-send"].exists)
        capture("saved-progress-accessibility5", app)
    }

    /// Swipes a full-screen Chat sheet down from the system grabber's center,
    /// in screen coordinates. A drag that starts inside the history scrolls it
    /// (the history sits at the newest message), and the presenting window is
    /// scaled while the sheet is up, so window-relative points drift.
    private func swipeChatSheetDown(in app: XCUIApplication) {
        // The system grabber the sheet shows (drag indicator visible).
        let grabber = app.descendants(matching: .any).matching(NSPredicate(
            format: "label == %@ OR identifier == %@", "Sheet Grabber", "Sheet Grabber")).firstMatch
        XCTAssertTrue(grabber.waitForExistence(timeout: 5), "The full-screen sheet shows its grabber. \(app.debugDescription)")
        let start = grabber.frame
        let screen = app.frame.size
        let origin = app.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: start.midX, dy: start.midY))
            .press(forDuration: 0.05,
                   thenDragTo: origin.withOffset(CGVector(dx: start.midX, dy: screen.height * 0.92)),
                   withVelocity: .fast, thenHoldForDuration: 0)
    }

    private func openChatProjection(_ index: Int, diagnostics: Bool = false) -> XCUIApplication {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--progress-rendered", "--progress-chat-projection"]
            + (diagnostics ? ["--harklight-ui-diagnostics"] : [])
        app.launch()
        let row = app.descendants(matching: .any)["progress-row-progress-\(index)"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        row.tap()
        XCTAssertTrue(app.scrollViews["progress.detail"].waitForExistence(timeout: 5), app.debugDescription)
        return app
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication,
                        towardTop: Bool = false) {
        for _ in 0..<12 where !element.isHittable {
            let list = app.collectionViews.firstMatch
            if towardTop { list.swipeDown() } else { list.swipeUp() }
        }
        XCTAssertTrue(element.exists, app.debugDescription)
    }

    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
