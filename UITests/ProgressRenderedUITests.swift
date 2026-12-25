import UIKit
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
            let header = detail.descendants(matching: .any)["progress-update-bar"].firstMatch
            let detailPixels = try barPixels(in: detail, fractions: fractions, app: app)
            let markerLeadingEdge = header.frame.minX
            XCTAssertEqual(detailPixels.prefix(3), listPixels.prefix(3),
                           "The same compressed segments appear in the detail header.")
            XCTAssertNotEqual(detailPixels[2], detailPixels[3], "The detail bar ends at the corrected percent.")
            capture("progress-detail-\(appearance)-backwards", app)

            for update in [1, 0] {
                let note = detail.staticTexts["progress-update-note-\(update)"]
                XCTAssertTrue(note.exists)
                for _ in 0..<3 where !note.isHittable { detail.swipeUp() }
                XCTAssertTrue(note.isHittable)
                let screenshot = XCUIScreen.main.screenshot().image
                let centerY = note.frame.midY
                let markerPixels = (0...3).compactMap { offset in
                    pixel(at: CGPoint(x: markerLeadingEdge + CGFloat(offset), y: centerY),
                          screenshot: screenshot, app: app)
                }
                XCTAssertTrue(markerPixels.contains { $0.matches(detailPixels[update]) },
                              "Update \(update) has a left marker matching its retained segment.")
            }
            capture("progress-note-markers-\(appearance)", app)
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
        try verifyBlockedBar(in: detail, app: app)
        XCTAssertTrue(detail.staticTexts["progress-update-note-1"].exists)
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
        XCTAssertTrue(ordinary.descendants(matching: .any)["progress-update-bar"].firstMatch.exists)
        XCTAssertFalse(ordinary.descendants(matching: .any)["progress-plan"].exists)
        XCTAssertTrue(app.buttons["Chat"].exists)
        capture("progress-no-plan", app)
        app.terminate()

        let detail = openProgress(2)
        let current = detail.descendants(matching: .any)["progress-plan-step-0"].firstMatch
        XCTAssertEqual(current.label, "Collect artwork")
        XCTAssertEqual(current.value as? String, "Current step, blocked")
        XCTAssertTrue(detail.descendants(matching: .any)["progress-plan-step-1"].label.contains("Package the handoff"))
        let bar = detail.descendants(matching: .any)["progress-update-bar"].firstMatch
        XCTAssertEqual(bar.value as? String, "45 percent")
        let before = try barPixels(in: detail, fractions: [0.04, 0.2, 0.49], app: app)
        XCTAssertTrue(before[0].isGrey)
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
        XCTAssertEqual(bar.value as? String, "45 percent")
        XCTAssertEqual(try barPixels(in: detail, fractions: [0.04, 0.2, 0.49], app: app), before)
        XCTAssertTrue(detail.staticTexts["progress-blocked-reason"].label.contains("Waiting for the corrected artwork."))
        XCTAssertTrue(detail.staticTexts["progress-update-note-1"].exists)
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

    private func barPixels(in container: XCUIElement, fractions: [CGFloat], app: XCUIApplication) throws -> [RGB] {
        let bar = container.descendants(matching: .any)["progress-update-bar"].firstMatch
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
                                  width: 18 * scale, height: min(frame.height, 22) * scale).integral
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
