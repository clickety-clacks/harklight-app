import UIKit
import XCTest

@MainActor
final class ProgressRenderedUITests: XCTestCase {
    func testConcurrentAndLegacyPlanRendering() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        for parallel in [true, false] {
            app.launchArguments = ["--progress-rendered", "--progress-chat-projection",
                                   "--harklight-test-inbox-list-light",
                                   parallel ? "--progress-parallel-plan" : "--progress-plan-variants"]
            app.launch()
            let row = app.descendants(matching: .any)["progress-row-progress-0"].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
            row.tap()
            let detail = app.scrollViews["progress.detail"]
            XCTAssertTrue(detail.waitForExistence(timeout: 5), app.debugDescription)
            let states = parallel ? ["Done", "Current step", "Current step", "Current step", ""]
                                  : ["Done", "Done", "Current step", "", ""]
            for (index, state) in states.enumerated() {
                let step = detail.descendants(matching: .any)["progress-plan-step-\(index)"].firstMatch
                for _ in 0..<4 where !step.isHittable { detail.swipeUp() }
                XCTAssertTrue(step.exists, app.debugDescription)
                XCTAssertEqual(step.value as? String, state)
            }
            capture(parallel ? "concurrent-active-plan" : "legacy-single-active-plan", app)
            app.terminate()
        }
    }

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
            app.buttons["progress-more-actions"].tap()
            XCTAssertTrue(app.buttons["progress-clear-completed"].exists)
            XCTAssertFalse(app.buttons["progress-mark-all-seen"].exists,
                           "A Server without synced Seen keeps the legacy Progress actions.")
            app.tap()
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

    func testEmptyInboxProgressExplainsBarsAndUpdatesWhenTheFirstBarArrives() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--progress-rendered", "--progress-page", "--progress-empty-inbox"]
        app.launch()

        let emptyEntry = app.buttons["inbox-progress-empty"].firstMatch
        let activeEntry = app.buttons["inbox-progress"].firstMatch
        XCTAssertTrue(emptyEntry.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(activeEntry.exists)
        emptyEntry.tap()

        let description = app.staticTexts["progress-empty-description"]
        XCTAssertTrue(description.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(description.label, "A Harklight progress bar shows how your agent’s work is going. Your agent updates it as work moves forward and can tell you if it gets blocked.")
        XCTAssertTrue(app.staticTexts["progress-empty-title"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["progress-empty-preview"].firstMatch.exists)
        let prompt = app.staticTexts["progress-empty-prompt"]
        XCTAssertEqual(prompt.label, "give me a Harklight progress bar for [subject]")
        capture("progress-empty-help", app)
        app.buttons["progress-empty-copy"].tap()
        XCTAssertTrue(app.staticTexts["progress-empty-copied"].waitForExistence(timeout: 5), app.debugDescription)
        capture("progress-empty-copied", app)
        XCUIDevice.shared.orientation = .landscapeLeft
        waitForWindowShape(app, landscape: true)
        XCTAssertTrue(prompt.waitForExistence(timeout: 5), app.debugDescription)
        let landscape = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        landscape.name = "progress-empty-help-landscape"
        landscape.lifetime = .keepAlways
        add(landscape)
        XCUIDevice.shared.orientation = .portrait
        waitForWindowShape(app, landscape: false)
        XCTAssertTrue(prompt.waitForExistence(timeout: 5), app.debugDescription)

        app.buttons["fixture-publish-progress"].tap()
        let bar = app.descendants(matching: .any)["progress-bar-progress-0"].firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(prompt.exists)
        if !activeEntry.isHittable {
            let back = workspaceBackButton(in: app)
            XCTAssertTrue(back.isHittable, app.debugDescription)
            back.tap()
        }
        XCTAssertTrue(activeEntry.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(emptyEntry.exists)
        capture("progress-first-bar", app)
    }

    func testProgressMoreMenuClearsOnlyCompletedBars() {
        let app = XCUIApplication()
        app.launchArguments = ["--progress-rendered", "--progress-page", "--progress-menu-controls"]
        app.launch()
        let completed = app.descendants(matching: .any)["progress-bar-progress-1"].firstMatch
        XCTAssertTrue(completed.waitForExistence(timeout: 5))
        app.buttons["progress-more-actions"].tap()
        app.buttons["progress-clear-completed"].tap()
        XCTAssertTrue(completed.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["progress-bar-progress-0"].exists)
        XCTAssertTrue(app.buttons["progress-more-actions"].waitForExistence(timeout: 5))
        app.buttons["progress-more-actions"].tap()
        XCTAssertFalse(app.buttons["progress-clear-completed"].isEnabled)
        capture("progress-cleared-completed", app)
    }

    func testClosedProgressKeepsChatButtonAndSavedHistory() {
        let app = XCUIApplication()
        app.launchArguments = ["--progress-rendered", "--progress-chat-projection", "--progress-chat-closed"]
        app.launch()
        let row = app.descendants(matching: .any)["progress-row-progress-0"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let chat = app.buttons["Chat"]
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
        capture("closed-progress-chat-button", app)
        chat.tap()
        XCTAssertTrue(app.staticTexts["conversation-turn-reply-0"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.textViews["sample-chat-composer"].exists)
        capture("closed-progress-chat-history", app)
    }

    func testProgressMoreMenuMarksAllSeen() {
        let app = XCUIApplication()
        app.launchArguments = ["--progress-rendered", "--progress-page", "--progress-menu-controls"]
        app.launch()
        let menu = app.buttons["progress-more-actions"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.tap()
        let seen = app.buttons["progress-mark-all-seen"]
        XCTAssertTrue(seen.waitForExistence(timeout: 5))
        XCTAssertTrue(seen.isEnabled)
        XCTAssertTrue(app.buttons["progress-clear-completed"].exists)
        capture("progress-more-menu", app)
        seen.tap()
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.tap()
        XCTAssertFalse(seen.isEnabled)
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
        XCTAssertFalse(history.descendants(matching: .any)["progress-update-note-0"].exists)
        capture("progress-page-bar-chat", app)
    }

    func testProgressDetailMatchesListAfterBackwardUpdateInFreshAndStaleColors() throws {
        XCUIDevice.shared.orientation = .portrait
        for (index, appearance) in [(0, "fresh"), (2, "stale")] {
            let app = XCUIApplication()
            app.launchArguments = ["--progress-rendered", "--progress-chat-projection", "--progress-page",
                                   "--harklight-test-inbox-list-light"]
            app.launch()
            let entry = app.buttons["inbox-progress"].firstMatch
            XCTAssertTrue(entry.waitForExistence(timeout: 10))
            entry.tap()
            let card = app.descendants(matching: .any)["progress-bar-progress-\(index)"].firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 5))
            // The fixture goes 10 → 60 → 45. The retained segments occupy
            // 7.5% and 37.5%, followed by the unfilled track.
            let fractions: [CGFloat] = [0.04, 0.09, 0.42, 0.49]
            let listPixels = try barPixels(in: card, fractions: fractions, app: app)
            XCTAssertNotEqual(listPixels[0], listPixels[1])
            XCTAssertEqual(listPixels[1], listPixels[2])
            XCTAssertNotEqual(listPixels[2], listPixels[3])
            for color in listPixels.prefix(2) {
                XCTAssertEqual(color.isGrey, appearance == "stale")
            }
            capture("progress-list-\(appearance)-backwards", app)
            card.tap()
            let detail = app.scrollViews["progress.detail"]
            XCTAssertTrue(detail.waitForExistence(timeout: 5))
            // The detail's one bar fills to the corrected percent and marks the fall.
            let detailPixels = try barPixels(in: detail, fractions: [0.2, 0.38, 0.9], app: app,
                                             identifier: "progress-widget-bar")
            XCTAssertEqual(detailPixels[0], detailPixels[1], "The fill runs unbroken toward the current percent.")
            XCTAssertNotEqual(detailPixels[1], detailPixels[2], "The fill ends at the corrected percent.")
            let regression = detail.buttons["progress-widget-regression"]
            XCTAssertTrue(regression.exists)
            regression.tap()
            XCTAssertEqual(detail.staticTexts["progress-widget-note-headline"].label, "packaging")
            let when = detail.staticTexts["progress-widget-note-when"].label
            XCTAssertTrue(when.contains("45%") && when.contains("↓15"), when)
            capture("progress-detail-\(appearance)-backwards", app)
            app.terminate()
        }
    }

    func testBlockedProgressShowsAReasonAndRedOutlineAfterTheTimeout() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--progress-rendered", "--progress-chat-projection", "--progress-page",
                               "--progress-blocked", "--harklight-test-inbox-list-light"]
        app.launch()
        let entry = app.buttons["inbox-progress"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
        entry.tap()

        let ordinary = app.descendants(matching: .any)["progress-bar-progress-0"].firstMatch
        let blocked = app.descendants(matching: .any)["progress-bar-progress-2"].firstMatch
        XCTAssertTrue(blocked.waitForExistence(timeout: 5))
        XCTAssertTrue(ordinary.descendants(matching: .any)["progress-update-bar"].firstMatch.exists)
        XCTAssertFalse(ordinary.staticTexts["progress-blocked-reason"].exists)
        try verifyBlockedBar(in: blocked, app: app)
        capture("progress-blocked-list-with-timeout", app)

        blocked.tap()
        let detail = app.scrollViews["progress.detail"]
        XCTAssertTrue(detail.waitForExistence(timeout: 5))
        let reason = detail.staticTexts["progress-blocked-reason"]
        XCTAssertTrue(reason.waitForExistence(timeout: 5))
        XCTAssertTrue(reason.label.hasPrefix("Blocked"), reason.label)
        XCTAssertTrue(reason.label.contains("Waiting for the corrected artwork."), reason.label)
        XCTAssertEqual(detail.staticTexts["progress-widget-note-headline"].label, "packaging")
        capture("progress-blocked-detail-with-timeout", app)
    }

    private func verifyBlockedBar(in container: XCUIElement, app: XCUIApplication) throws {
        let reason = container.staticTexts["progress-blocked-reason"]
        XCTAssertTrue(reason.waitForExistence(timeout: 5))
        XCTAssertTrue(reason.label.contains("Waiting for the corrected artwork."))
        let bar = container.descendants(matching: .any)["progress-update-bar"].firstMatch
        let frame = bar.frame
        let screenshot = XCUIScreen.main.screenshot().image
        let edge = try XCTUnwrap(pixel(at: CGPoint(x: frame.midX, y: frame.minY + 0.5),
                                       screenshot: screenshot, app: app))
        XCTAssertGreaterThan(Int(edge.red) - Int(edge.green), 25, "The outline stays red after the timeout.")
        XCTAssertGreaterThan(Int(edge.red) - Int(edge.blue), 25)
        let fill = try XCTUnwrap(pixel(at: CGPoint(x: frame.minX + frame.width * 0.2, y: frame.midY),
                                       screenshot: screenshot, app: app))
        XCTAssertTrue(fill.isGrey, "The independent timeout still fades the filled segment.")
        XCTAssertNotEqual(fill, edge)
    }

    func testProgressPlanEditsRefreshTheOpenDetailAndPreserveBlockedProgress() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--progress-rendered", "--progress-chat-projection", "--progress-page",
                               "--progress-plan", "--harklight-test-inbox-list-light"]

        func openProgress(_ index: Int) -> XCUIElement {
            app.launch()
            let entry = app.buttons["inbox-progress"].firstMatch
            XCTAssertTrue(entry.waitForExistence(timeout: 10))
            entry.tap()
            let card = app.descendants(matching: .any)["progress-bar-progress-\(index)"].firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 5))
            card.tap()
            let detail = app.scrollViews["progress.detail"]
            XCTAssertTrue(detail.waitForExistence(timeout: 5))
            return detail
        }

        let ordinary = openProgress(0)
        XCTAssertTrue(ordinary.descendants(matching: .any)["progress-widget-bar"].firstMatch.exists)
        XCTAssertFalse(ordinary.descendants(matching: .any)["progress-plan"].exists)
        XCTAssertTrue(app.buttons["Chat"].exists)
        capture("progress-no-plan", app)
        app.terminate()

        let detail = openProgress(2)
        let current = detail.descendants(matching: .any)["progress-plan-step-0"].firstMatch
        XCTAssertEqual(current.label, "Collect artwork")
        XCTAssertEqual(current.value as? String, "Current step, blocked")
        XCTAssertTrue(detail.descendants(matching: .any)["progress-plan-step-1"].label.contains("Package the handoff"))
        let percent = detail.staticTexts["progress-widget-percent"]
        XCTAssertEqual(percent.label, "45%")
        let before = try barPixels(in: detail, fractions: [0.04, 0.2, 0.9], app: app, identifier: "progress-widget-bar")
        XCTAssertTrue(detail.staticTexts["progress-blocked-reason"].exists)
        capture("progress-plan-blocked-before", app)

        app.buttons["fixture-apply-plan-revision"].tap()
        let edited = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Review corrected artwork"),
                                                object: current)
        XCTAssertEqual(XCTWaiter.wait(for: [edited], timeout: 10), .completed)
        XCTAssertTrue(detail.descendants(matching: .any)["progress-plan-step-0"].label.contains("Review corrected artwork"))
        XCTAssertTrue(detail.descendants(matching: .any)["progress-plan-step-2"].label.contains("Package the handoff"))
        XCTAssertEqual(current.value as? String, "Done")
        XCTAssertEqual(detail.descendants(matching: .any)["progress-plan-step-1"].value as? String,
                       "Current step, blocked")
        XCTAssertEqual(percent.label, "45%")
        XCTAssertEqual(try barPixels(in: detail, fractions: [0.04, 0.2, 0.9], app: app,
                                     identifier: "progress-widget-bar"), before)
        XCTAssertTrue(detail.staticTexts["progress-blocked-reason"].label.contains("Waiting for the corrected artwork."))
        XCTAssertTrue(detail.staticTexts["progress-widget-note-headline"].exists)
        capture("progress-plan-blocked-after", app)
    }

    /// Plan steps read as plain text lines: a quiet checkmark on done steps, bold for the
    /// current step, nothing on upcoming steps, in light and dark.
    func testProgressPlanStepsShowDoneAndCurrentMarks() throws {
        XCUIDevice.shared.orientation = .portrait
        for mode in ["light", "dark"] {
            let app = XCUIApplication()
            func openDetail(_ index: Int, extra: [String] = []) -> XCUIElement {
                app.launchArguments = ["--progress-rendered", "--progress-chat-projection", "--progress-page",
                                       "--progress-plan-variants", "--harklight-test-inbox-list-\(mode)"] + extra
                app.launch()
                let entry = app.buttons["inbox-progress"].firstMatch
                XCTAssertTrue(entry.waitForExistence(timeout: 10))
                entry.tap()
                let card = app.descendants(matching: .any)["progress-bar-progress-\(index)"].firstMatch
                XCTAssertTrue(card.waitForExistence(timeout: 5))
                card.tap()
                let detail = app.scrollViews["progress.detail"]
                XCTAssertTrue(detail.waitForExistence(timeout: 5))
                return detail
            }
            func step(_ detail: XCUIElement, _ index: Int) -> XCUIElement {
                detail.descendants(matching: .any)["progress-plan-step-\(index)"].firstMatch
            }

            // Mid-progress: two done, one current, two upcoming; no "Plan" heading or numbers.
            var detail = openDetail(0)
            XCTAssertFalse(detail.staticTexts["Current step"].exists, "The plan is the single treatment.")
            XCTAssertEqual(step(detail, 0).value as? String, "Done")
            XCTAssertEqual(step(detail, 1).value as? String, "Done")
            XCTAssertEqual(step(detail, 2).label, "Export final files")
            XCTAssertEqual(step(detail, 2).value as? String, "Current step")
            XCTAssertEqual(step(detail, 3).value as? String, "")
            XCTAssertEqual(step(detail, 4).value as? String, "")
            XCTAssertFalse(detail.staticTexts["progress-blocked-reason"].exists)
            // The current step's mark spins; done checkmarks and upcoming rings stay still.
            let marks = try markFrames([step(detail, 0), step(detail, 2), step(detail, 3)], app: app)
            XCTAssertTrue(marks.contains { $0[1] != marks[0][1] }, "The current step shows a spinning indicator.")
            XCTAssertTrue(marks.allSatisfy { $0[0] == marks[0][0] }, "A done step shows a still checkmark.")
            XCTAssertTrue(marks.allSatisfy { $0[2] == marks[0][2] }, "An upcoming step shows a still ring.")
            capture("progress-plan-steps-mid-\(mode)", app)
            app.terminate()

            // Ten steps stay plain lines. The reported list decides what is done: out of
            // order, including the current (fourth) step, ignoring a label that is no step.
            detail = openDetail(1)
            XCTAssertEqual((0..<10).filter { step(detail, $0).value as? String == "Done" }, [1, 3, 6])
            XCTAssertEqual((0..<10).filter { step(detail, $0).value as? String == "" }, [0, 2, 4, 5, 7, 8, 9])
            XCTAssertTrue(step(detail, 9).exists)
            XCTAssertFalse(step(detail, 10).exists, "An unknown label adds no line.")
            capture("progress-plan-steps-ten-\(mode)", app)
            app.terminate()

            // Finished, with no list: every step is done.
            detail = openDetail(2)
            XCTAssertEqual((0..<4).filter { step(detail, $0).value as? String == "Done" }.count, 4)
            capture("progress-plan-steps-done-\(mode)", app)
            app.terminate()

            // An empty list means nothing is done, even before the current step.
            detail = openDetail(0, extra: ["--progress-plan-nothing-done"])
            XCTAssertEqual(step(detail, 0).value as? String, "")
            XCTAssertEqual(step(detail, 1).value as? String, "")
            XCTAssertEqual(step(detail, 2).value as? String, "Current step")
            app.terminate()
        }
    }

    /// The v3 Progress widget: one bar with the selected report's note beneath it and
    /// the plan on the same scale, for each design case, in light and dark.
    func testProgressWidgetCasesInBothAppearances() throws {
        XCUIDevice.shared.orientation = .portrait
        for mode in ["light", "dark"] {
            let app = XCUIApplication()
            func open(_ index: Int) -> XCUIElement {
                app.launchArguments = ["--progress-rendered", "--progress-widget-cases", "--progress-page",
                                       "--harklight-test-inbox-list-\(mode)"]
                app.launch()
                let entry = app.buttons["inbox-progress"].firstMatch
                XCTAssertTrue(entry.waitForExistence(timeout: 10), app.debugDescription)
                entry.tap()
                let card = app.descendants(matching: .any)["progress-bar-widget-\(index)"].firstMatch
                XCTAssertTrue(card.waitForExistence(timeout: 5), app.debugDescription)
                for _ in 0..<4 where !card.isHittable { app.swipeUp() }
                card.tap()
                let detail = app.scrollViews["progress.detail"]
                XCTAssertTrue(detail.waitForExistence(timeout: 5), app.debugDescription)
                return detail
            }
            func element(_ detail: XCUIElement, _ id: String) -> XCUIElement {
                detail.descendants(matching: .any)[id].firstMatch
            }
            func headline(_ detail: XCUIElement) -> String { detail.staticTexts["progress-widget-note-headline"].label }
            func drag(_ bar: XCUIElement, from: CGFloat, to: CGFloat) {
                bar.coordinate(withNormalizedOffset: CGVector(dx: from, dy: 0.5))
                    .press(forDuration: 0.05, thenDragTo: bar.coordinate(withNormalizedOffset: CGVector(dx: to, dy: 0.5)))
            }

            // Blocked, with the Server's step snapshots: the latest note shows; the history stays hidden.
            var detail = open(0)
            let bar = element(detail, "progress-widget-bar")
            XCTAssertEqual(detail.staticTexts["progress-widget-percent"].label, "96%")
            XCTAssertEqual(detail.staticTexts["progress-blocked-reason"].label, "Blocked. Waiting on the live-check go-ahead")
            XCTAssertEqual(headline(detail), "Black screen: awaiting live check")
            XCTAssertTrue((bar.value as? String ?? "").hasPrefix("Update 13 of 13, 96 percent"), "\(bar.value ?? "")")
            XCTAssertTrue(detail.buttons["progress-widget-history"].label.hasSuffix("Show all 13 updates"))
            XCTAssertFalse(detail.buttons["progress-widget-latest"].exists, "The stepper waits until the reader leaves the latest update.")
            XCTAssertFalse(element(detail, "progress-widget-log").exists, "Earlier reports stay hidden until asked for.")
            XCTAssertEqual(element(detail, "progress-plan-step-3").value as? String, "Current step, blocked")
            XCTAssertEqual(element(detail, "progress-plan-step-0").value as? String, "Done")
            capture("progress-widget-blocked-\(mode)", app)

            // Scrubbing the bar reads an earlier report and highlights its step.
            drag(bar, from: 0.3, to: 0.705)
            XCTAssertEqual(headline(detail), "Browser controls connected")
            XCTAssertTrue((bar.value as? String ?? "").hasPrefix("Update 3 of 13, 71 percent"), "\(bar.value ?? "")")
            XCTAssertTrue(element(detail, "progress-plan-step-2").isSelected, "The scrubbed report's step is highlighted.")
            capture("progress-widget-scrubbed-\(mode)", app)

            // Tapping a step opens its latest report.
            element(detail, "progress-plan-step-1").tap()
            XCTAssertEqual(headline(detail), "Core build complete")
            XCTAssertTrue(element(detail, "progress-plan-step-1").isSelected)
            XCTAssertTrue((bar.value as? String ?? "").hasPrefix("Update 2 of 13, 68 percent"))
            capture("progress-widget-step-tapped-\(mode)", app)

            // Back at the latest update, the fall from 98% to 96% opens directly,
            // and the index lists every report.
            detail.buttons["progress-widget-latest"].tap()
            detail.buttons["progress-widget-regression"].tap()
            XCTAssertEqual(headline(detail), "Soak found one fault")
            let when = detail.staticTexts["progress-widget-note-when"].label
            XCTAssertTrue(when.contains("96%") && when.contains("↓2"), when)
            detail.buttons["progress-widget-history"].tap()
            XCTAssertTrue(element(detail, "progress-widget-log").waitForExistence(timeout: 2))
            XCTAssertTrue(element(detail, "progress-widget-entry-0").exists)
            XCTAssertTrue(element(detail, "progress-widget-entry-12").exists)
            detail.buttons["progress-widget-latest"].tap()
            XCTAssertEqual(headline(detail), "Black screen: awaiting live check")
            app.terminate()

            // Active and complete cases.
            detail = open(1)
            XCTAssertEqual(element(detail, "progress-plan-step-2").value as? String, "Current step")
            XCTAssertTrue(element(detail, "progress-widget-due").exists)
            capture("progress-widget-active-\(mode)", app)
            app.terminate()
            detail = open(2)
            XCTAssertEqual((0..<4).filter { element(detail, "progress-plan-step-\($0)").value as? String == "Done" }.count, 4)
            capture("progress-widget-complete-\(mode)", app)
            app.terminate()

            // No plan: the bar alone.
            detail = open(3)
            XCTAssertFalse(element(detail, "progress-plan").exists)
            XCTAssertTrue(element(detail, "progress-widget-due").exists)
            capture("progress-widget-no-plan-\(mode)", app)
            app.terminate()

            // One report: no history controls and no note panel.
            detail = open(4)
            XCTAssertFalse(element(detail, "progress-widget-note").exists)
            XCTAssertFalse(detail.buttons["progress-widget-history"].exists)
            XCTAssertTrue(detail.staticTexts["progress-widget-single-time"].exists)
            XCTAssertEqual(element(detail, "progress-widget-bar").label, "Progress")
            capture("progress-widget-one-report-\(mode)", app)
            app.terminate()

            // Eight reports at one percentage: the update list reaches each one; a report
            // without a note offers the last one.
            detail = open(5)
            detail.buttons["progress-widget-history"].tap()
            element(detail, "progress-widget-entry-0").tap()
            XCTAssertEqual(headline(detail), "Submitted for signing")
            detail.buttons["progress-widget-history"].tap()
            element(detail, "progress-widget-entry-2").tap()
            XCTAssertEqual(headline(detail), "In the queue")
            XCTAssertTrue(detail.buttons["progress-widget-prior-note"].exists)
            capture("progress-widget-stuck-\(mode)", app)
            app.terminate()

            // A plan with no current step: a plain numbered list.
            detail = open(6)
            XCTAssertTrue(element(detail, "progress-widget-static-plan").exists)
            XCTAssertFalse(element(detail, "progress-plan").exists)
            capture("progress-widget-list-only-\(mode)", app)
            app.terminate()

            // An older item without step snapshots: only the current step has a position.
            detail = open(7)
            XCTAssertEqual(headline(detail), "Black screen: awaiting live check")
            element(detail, "progress-plan-step-1").tap()
            XCTAssertEqual(headline(detail), "Core build")
            XCTAssertTrue(detail.staticTexts["progress-widget-note-copy"].label.contains("weren’t linked to the plan"))
            capture("progress-widget-older-step-\(mode)", app)
            element(detail, "progress-plan-step-3").tap()
            XCTAssertEqual(headline(detail), "Black screen: awaiting live check")
            // Its first reports kept only their width: no percent or time is invented.
            let olderBar = element(detail, "progress-widget-bar")
            olderBar.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5)).tap()
            XCTAssertEqual(headline(detail), "Spec & contract agreed")
            XCTAssertFalse(detail.staticTexts["progress-widget-note-when"].exists)
            capture("progress-widget-older-\(mode)", app)
            app.terminate()

            // Snapshots whose labels the plan no longer has: every report stays unassigned,
            // and the current step takes no position from the latest one.
            detail = open(8)
            XCTAssertEqual(headline(detail), "Black screen: awaiting live check")
            XCTAssertFalse(detail.staticTexts["progress-widget-note-step"].exists)
            XCTAssertFalse(element(detail, "progress-plan-step-3").isSelected)
            element(detail, "progress-plan-step-3").tap()
            XCTAssertEqual(headline(detail), "Release & packaging")
            XCTAssertEqual(detail.staticTexts["progress-widget-note-copy"].label, "No report has named this step yet.")
            capture("progress-widget-renamed-\(mode)", app)
            app.terminate()
        }
    }

    /// The calmer hierarchy at rest, browsing and with the update list open, for the
    /// blocked, active and complete cases in Light and Dusk. On iPad it also runs in
    /// the unfolded Duo viewport. The page's last line stays clear of the Chat button.
    func testProgressWidgetHierarchyScreens() throws {
        XCUIDevice.shared.orientation = .portrait
        let layouts = UIDevice.current.userInterfaceIdiom == .pad ? ["ipad", "duo"] : ["iphone"]
        for layout in layouts {
            for mode in ["light", "dark"] {
                for index in [0, 1, 2] {
                    let app = XCUIApplication()
                    app.launchArguments = ["--progress-rendered", "--progress-widget-cases", "--progress-page",
                                           "--harklight-test-inbox-list-\(mode)"]
                    if layout == "duo" { configureUnfoldedDuoViewport(in: app) }
                    app.launch()
                    let entry = app.buttons["inbox-progress"].firstMatch
                    XCTAssertTrue(entry.waitForExistence(timeout: 10), app.debugDescription)
                    entry.tap()
                    let card = app.descendants(matching: .any)["progress-bar-widget-\(index)"].firstMatch
                    XCTAssertTrue(card.waitForExistence(timeout: 5), app.debugDescription)
                    for _ in 0..<4 where !card.isHittable { app.swipeUp() }
                    card.tap()
                    let detail = app.scrollViews["progress.detail"]
                    XCTAssertTrue(detail.waitForExistence(timeout: 5), app.debugDescription)
                    func element(_ id: String) -> XCUIElement { detail.descendants(matching: .any)[id].firstMatch }
                    let name = "progress-hierarchy-\(layout)-\(mode)-\(index)"
                    XCTAssertFalse(detail.buttons["progress-widget-latest"].exists, "At rest the stepper stays hidden.")
                    capture("\(name)-rest", app)

                    let bar = element("progress-widget-bar")
                    bar.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
                        .press(forDuration: 0.05, thenDragTo: bar.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)))
                    XCTAssertTrue(detail.buttons["progress-widget-latest"].waitForExistence(timeout: 2),
                                  "Leaving the latest update shows the stepper and Latest.")
                    capture("\(name)-browsing", app)
                    detail.buttons["progress-widget-history"].tap()
                    XCTAssertTrue(element("progress-widget-log").waitForExistence(timeout: 2))
                    capture("\(name)-updates", app)
                    detail.buttons["progress-widget-history"].tap()

                    for _ in 0..<6 { detail.swipeUp() }
                    let chat = app.buttons["Chat"].firstMatch
                    for id in ["progress-widget-due", "copy-message-id"] where element(id).exists && chat.exists {
                        XCTAssertFalse(element(id).frame.intersects(chat.frame),
                                       "\(id) \(element(id).frame) overlaps Chat \(chat.frame)")
                    }
                    capture("\(name)-end", app)
                    app.terminate()
                }
            }
        }
    }

    private struct RGB: Equatable {
        let red: UInt8
        let green: UInt8
        let blue: UInt8

        func matches(_ other: RGB) -> Bool {
            abs(Int(red) - Int(other.red)) <= 3 &&
            abs(Int(green) - Int(other.green)) <= 3 &&
            abs(Int(blue) - Int(other.blue)) <= 3
        }

        var isGrey: Bool {
            let components = [red, green, blue].map(Int.init)
            return (components.max() ?? 0) - (components.min() ?? 0) <= 3
        }
    }

    private func barPixels(in container: XCUIElement, fractions: [CGFloat], app: XCUIApplication,
                           identifier: String = "progress-update-bar") throws -> [RGB] {
        let bar = container.descendants(matching: .any)[identifier].firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        let frame = bar.frame
        let screenshot = XCUIScreen.main.screenshot().image
        return try fractions.map { fraction in
            try XCTUnwrap(pixel(at: CGPoint(x: frame.minX + frame.width * fraction, y: frame.midY),
                                screenshot: screenshot, app: app))
        }
    }

    /// Each step's leading mark, read from four screenshots a quarter second apart.
    private func markFrames(_ steps: [XCUIElement], app: XCUIApplication) throws -> [[Data]] {
        try (0..<4).map { index in
            if index > 0 { RunLoop.current.run(until: Date().addingTimeInterval(0.25)) }
            let image = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
            let scale = CGFloat(image.width) / app.frame.width
            return try steps.map { step in
                let frame = step.frame
                let mark = CGRect(x: frame.minX * scale, y: frame.minY * scale,
                                  width: 24 * scale, height: min(frame.height, 36) * scale).integral
                let crop = try XCTUnwrap(image.cropping(to: mark))
                var bytes = [UInt8](repeating: 0, count: crop.width * crop.height * 4)
                bytes.withUnsafeMutableBytes { buffer in
                    let context = CGContext(data: buffer.baseAddress, width: crop.width, height: crop.height,
                                            bitsPerComponent: 8, bytesPerRow: crop.width * 4,
                                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
                    context?.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
                }
                return Data(bytes)
            }
        }
    }

    private func pixel(at point: CGPoint, screenshot: UIImage, app: XCUIApplication) -> RGB? {
        guard let image = screenshot.cgImage else { return nil }
        let scale = CGFloat(image.width) / app.frame.width
        let sample = CGRect(x: floor(point.x * scale), y: floor(point.y * scale), width: 1, height: 1)
        guard let crop = image.cropping(to: sample) else { return nil }
        var rgba = [UInt8](repeating: 0, count: 4)
        return rgba.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: 1, height: 1,
                    bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return RGB(red: buffer[0], green: buffer[1], blue: buffer[2])
        }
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

    private func waitForWindowShape(_ app: XCUIApplication, landscape: Bool) {
        let window = app.windows.firstMatch
        let predicate = NSPredicate { _, _ in (window.frame.width > window.frame.height) == landscape }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: 10), .completed, "the window rotates")
    }

    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
