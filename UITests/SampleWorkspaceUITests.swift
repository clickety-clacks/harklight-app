import UIKit
import XCTest

@MainActor
final class SampleWorkspaceUITests: XCTestCase {
    override func setUpWithError() throws {
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDownWithError() throws {
        XCUIDevice.shared.orientation = .portrait
    }

    func testRepliedListLowerContrastInLightAndDark() {
        continueAfterFailure = false
        let originalAppearance = XCUIDevice.shared.appearance
        defer { XCUIDevice.shared.appearance = originalAppearance }
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCUIDevice.shared.orientation = .landscapeLeft
        }
        for appearance in ["light", "dark"] {
            XCUIDevice.shared.appearance = appearance == "dark" ? .dark : .light
            let app = XCUIApplication()
            app.launchEnvironment["HARKLIGHT_MESSAGE_KIND_TEST_APPEARANCE"] = appearance
            app.launchArguments = ["--reset-attention-fixture", "--harklight-samples",
                                   "--harklight-message-kind-acceptance"]
            app.launch()
            let original = app.descendants(matching: .any)["request-row-review-01"].firstMatch
            XCTAssertTrue(original.waitForExistence(timeout: 10))
            XCTAssertTrue(workspaceTab("Inbox", in: app).isSelected)
            capture("contrast-\(appearance)-inbox", app)
            original.tap()
            let choice = app.buttons["Cover A"]
            XCTAssertTrue(choice.waitForExistence(timeout: 5))
            choice.tap()
            app.buttons["request-finish"].tap()
            showList(app)
            selectMessageTab("Replied", in: app)
            XCTAssertTrue(workspaceTab("Replied", in: app).isSelected)
            XCTAssertTrue(original.waitForExistence(timeout: 5))
            XCTAssertTrue(original.isHittable)
            capture("contrast-\(appearance)-replied", app)
            app.terminate()

            app.launchArguments = ["--harklight-test-fyi-list", "--harklight-test-fyi-garden-seen",
                                   "--harklight-test-fyi-tab-switch", "--harklight-message-kind-acceptance"]
            app.launch()
            // The FYI fixture can restore its list directly on compact screens.
            if UIDevice.current.userInterfaceIdiom == .phone,
               app.buttons["fyi-sort"].waitForExistence(timeout: 5) {
                workspaceBackButton(in: app).tap()
            }
            selectMessageTab("Replied", in: app)
            let card = app.buttons["replied-fyi"]
            XCTAssertTrue(card.waitForExistence(timeout: 5))
            capture("contrast-\(appearance)-replied-fyi-card", app)
            card.tap()
            let list = app.collectionViews["fyi-list"]
            XCTAssertTrue(fyiHeading("Community garden", in: list).waitForExistence(timeout: 5))
            capture("contrast-\(appearance)-replied-fyis", app)
            app.terminate()
        }
    }

    func testMessageTextSizeUpdatesListAndDetailAndPersists() {
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCUIDevice.shared.orientation = .landscapeLeft
        }

        let app = XCUIApplication()
        defer { app.terminate() }
        var largestBodyHeight: CGFloat = 0
        for appearance in ["light", "dark"] {
            app.launchEnvironment["HARKLIGHT_MESSAGE_KIND_TEST_APPEARANCE"] = appearance
            let categories: [(String, UIContentSizeCategory)] = [
                ("default", .large), ("accessibility", .accessibilityLarge)
            ]
            for (category, contentSize) in categories {
                app.launchArguments = ["--reset-attention-fixture", "--harklight-samples",
                                       "--harklight-test-markdown-history",
                                       "--harklight-message-kind-acceptance",
                                       "-UIPreferredContentSizeCategoryName", contentSize.rawValue]
                app.launch()

                var previousBodyHeight: CGFloat = 0
                for size in ["Standard", "Large", "Larger"] {
                    selectMessageTextSize(size, in: app)
                    let name = "message-size-\(appearance)-\(category)-\(size.lowercased())"
                    let body = openMessageTextSizeSample(in: app, captureName: name)
                    XCTAssertGreaterThan(body.frame.height, previousBodyHeight)
                    previousBodyHeight = body.frame.height
                    capture("\(name)-detail", app)

                    showList(app)
                    clearSearch(in: app)
                }
                largestBodyHeight = previousBodyHeight
                app.terminate()
            }
        }

        app.launch()
        let body = openMessageTextSizeSample(in: app)
        XCTAssertEqual(body.frame.height, largestBodyHeight, accuracy: 1,
                       "The selected size should be restored after relaunch.")
        app.terminate()
        app.launchArguments[app.launchArguments.count - 1] =
            UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue
        app.launch()
        _ = openMessageTextSizeSample(in: app)
        let detail = app.scrollViews["message-card-scroll"]
        let choice = detail.buttons.matching(
            NSPredicate(format: "label CONTAINS %@", "Remove the earlier sketches.")
        ).firstMatch
        for _ in 0..<8 {
            if choice.exists && detail.frame.intersection(choice.frame).height >= choice.frame.height * 0.8 {
                break
            }
            detail.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(choice.exists, app.debugDescription)
        XCTAssertGreaterThan(detail.frame.intersection(choice.frame).height, choice.frame.height * 0.75)
        capture("message-size-larger-ax5-choices", app)

        showList(app)
        clearSearch(in: app)
        selectMessageTextSize("Standard", in: app)
    }

    private func openMessageTextSizeSample(in app: XCUIApplication,
                                           captureName: String? = nil) -> XCUIElement {
        enterSearch("Archive", in: app)
        let row = app.descendants(matching: .any)["sample-approval-2"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        if let captureName { capture("\(captureName)-list", app) }
        row.tap()

        let body = app.textViews["request-message-body"]
        XCTAssertTrue(body.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue((body.value as? String ?? body.label).contains("review before archiving"))
        return body
    }

    private func selectMessageTextSize(_ size: String, in app: XCUIApplication) {
        // Replied has the same Settings action without the Inbox Sort menu.
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        if isPad { selectMessageTab("Replied", in: app) }
        // A scrolled list minimizes the top bar; scrolling up restores it.
        let settings = app.buttons["inbox-settings"].firstMatch
        let overflow = inboxTopBarOverflow(in: app)
        let list = app.collectionViews.firstMatch
        for _ in 0..<4 where !settings.isHittable && !overflow.isHittable && list.exists {
            list.swipeDown()
        }
        openInboxSettings(in: app)

        let picker = app.buttons["message-text-size"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5), app.debugDescription)
        picker.tap()
        app.buttons[size].tap()
        app.buttons["Done"].tap()
        if isPad { selectMessageTab("Inbox", in: app) }
    }

    func testInboxSortSwitchesBetweenServerPriorityAndOriginalPostingTime() {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list", "--harklight-test-inbox-sort"]
        app.launch()
        defer { app.terminate() }

        XCTAssertTrue(waitForInboxToolbar(in: app, timeout: 10))
        let sort = app.buttons["inbox-sort"]
        guard sort.waitForExistence(timeout: 5) else {
            XCTFail("The main Inbox toolbar needs a Priority / Posted control.")
            return
        }
        XCTAssertEqual(sort.label, "Sort: Priority")
        let higher = app.buttons["request-row-sort-higher"]
        let newer = app.buttons["request-row-sort-newer"]
        XCTAssertTrue(higher.waitForExistence(timeout: 5))
        XCTAssertTrue(newer.exists)
        XCTAssertLessThan(higher.frame.minY, newer.frame.minY)
        assertInboxDate(1_700_000_000_000, in: higher)
        assertInboxDate(1_700_172_800_000, in: newer)
        capture("Inbox Priority order", app)

        if isPad {
            higher.tap()
            XCTAssertTrue(app.buttons["request-heading"].waitForExistence(timeout: 5))
        }
        sort.tap()
        app.buttons["Posted"].tap()
        XCTAssertEqual(sort.label, "Sort: Posted")
        XCTAssertLessThan(newer.frame.minY, higher.frame.minY)
        assertInboxDate(1_700_172_800_000, in: newer)
        assertInboxDate(1_700_000_000_000, in: higher)
        if isPad {
            XCTAssertTrue(app.buttons["request-heading"].label.contains("Older priority message"))
            XCTAssertTrue(higher.isSelected)
        }
        capture("Inbox Posted order", app)
        if !isPad {
            newer.tap()
            let heading = app.buttons["request-heading"]
            XCTAssertTrue(heading.waitForExistence(timeout: 5))
            XCTAssertTrue(heading.label.contains("Newest posted message"))
            showList(app)
            XCTAssertTrue(sort.waitForExistence(timeout: 5))
            XCTAssertEqual(sort.label, "Sort: Posted")
        }

        sort.tap()
        app.buttons["Priority"].tap()
        XCTAssertEqual(sort.label, "Sort: Priority")
        XCTAssertLessThan(higher.frame.minY, newer.frame.minY)
        sort.tap()
        app.buttons["Posted"].tap()
        app.terminate()
        app.launch()
        XCTAssertTrue(sort.waitForExistence(timeout: 5))
        XCTAssertEqual(sort.label, "Sort: Priority")
    }

    // Settings in the Inbox toolbar must open Settings, never the Sort menu
    // beside it. The phone runs portrait (compact) and landscape (the
    // regular-width stand-in for an unfolded Duo); iPad runs the landscape
    // sidebar, whose 320 pt top bar folds Settings into the system More
    // overflow, so there Settings is reached through More. Each runs before
    // and after scrolling minimizes the toolbar.
    func testInboxSettingsOpensSettingsNotSort() throws {
        try assertInboxSettingsOpensSettings(landscape: UIDevice.current.userInterfaceIdiom == .pad,
                                         afterScrollMinimize: false)
    }

    func testInboxSettingsOpensSettingsNotSortAfterScrollMinimize() throws {
        try assertInboxSettingsOpensSettings(landscape: UIDevice.current.userInterfaceIdiom == .pad,
                                         afterScrollMinimize: true)
    }

    func testInboxSettingsOpensSettingsNotSortInPhoneLandscape() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else {
            throw XCTSkip("The iPad runs its landscape sidebar in the tests above.")
        }
        try assertInboxSettingsOpensSettings(landscape: true, afterScrollMinimize: false)
        try assertInboxSettingsOpensSettings(landscape: true, afterScrollMinimize: true)
    }

    // The owner's report: on an unfolded Duo the list's top bar folded Sort and
    // Settings into one "…" menu whose Settings entry only held Priority and
    // Posted, so Settings never opened. The documented portrait window fixture
    // exercises the actual size/class policy on a display large enough to fit it.
    func testInboxSettingsOpensSettingsNotSortInUnfoldedDuoLayout() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("The documented unfolded portrait viewport needs an iPad host display.")
        }
        try assertInboxSettingsOpensSettings(landscape: false, afterScrollMinimize: false, duoLayout: true)
        try assertInboxSettingsOpensSettings(landscape: false, afterScrollMinimize: true, duoLayout: true)
    }

    private func assertInboxSettingsOpensSettings(landscape: Bool, afterScrollMinimize: Bool,
                                                  duoLayout: Bool = false,
                                                  file: StaticString = #filePath, line: UInt = #line) throws {
        XCUIDevice.shared.orientation = landscape ? .landscapeLeft : .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        // A list long enough to scroll, with the Inbox Sort menu showing.
        app.launchArguments = ["--harklight-test-fyi-list", "--harklight-test-inbox-sort-thread"]
        if duoLayout { configureUnfoldedDuoViewport(in: app) }
        app.launch()
        defer { app.terminate() }
        let state = "\(duoLayout ? "unfolded Duo " : "")\(landscape ? "landscape" : "portrait")"
            + (afterScrollMinimize ? " after scroll" : "")

        let sort = app.buttons["inbox-sort"]
        let settings = app.buttons["inbox-settings"].firstMatch
        let overflow = inboxTopBarOverflow(in: app)
        // The iPad sidebar's top bar holds the brand, Settings, Search and Hide
        // Sidebar in 320 pt, and UIKit folds Settings into its More overflow.
        // Compact iPhone, iPhone landscape and the unfolded-Duo overlay show
        // Settings directly.
        let settingsInOverflow = UIDevice.current.userInterfaceIdiom == .pad && !duoLayout
        // What the person taps first to reach Settings.
        let settingsControl = settingsInOverflow ? overflow : settings
        let probe = app.descendants(matching: .any)["inbox-split-presentation"].firstMatch
        let showSidebar = app.buttons["Show Sidebar"]
        if duoLayout {
            // Set window inputs, not the portrait decision. Open a message, then
            // reopen the real framework overlay panel as on the device.
            assertUnfoldedDuoViewport(in: app, file: file, line: line)
            XCTAssertTrue(probe.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            XCTAssertTrue(app.descendants(matching: .any)["inbox-mailbox-picker-icons"].firstMatch
                .waitForExistence(timeout: 5), "The unfolded-Duo layout is active. \(app.debugDescription)",
                file: file, line: line)
            let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "request-row-filler-")).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            row.tap()
            XCTAssertTrue(app.scrollViews["message-card-scroll"].waitForExistence(timeout: 5),
                          app.debugDescription, file: file, line: line)
            XCTAssertTrue(showSidebar.waitForExistence(timeout: 5), app.debugDescription, file: file, line: line)
            if showSidebar.isHittable { showSidebar.tap() }
        } else {
            // Phone landscape can start with the native sidebar hidden.
            revealInboxIfHidden(in: app, file: file, line: line)
        }
        XCTAssertTrue(sort.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
        XCTAssertTrue(settingsControl.waitForExistence(timeout: 5), app.debugDescription, file: file, line: line)
        XCTAssertEqual(sort.label, "Sort: Priority", file: file, line: line)
        XCTAssertEqual(settingsControl.label, settingsInOverflow ? "More" : "Settings", file: file, line: line)
        XCTAssertFalse(sort.frame.intersects(settingsControl.frame),
                       "Sort \(sort.frame) and \(settingsControl.label) \(settingsControl.frame) are separate controls.",
                       file: file, line: line)

        if afterScrollMinimize {
            let list = app.collectionViews.firstMatch
            XCTAssertTrue(list.waitForExistence(timeout: 5), file: file, line: line)
            list.swipeUp()
            list.swipeUp()
            capture("Inbox toolbar \(state) before Settings", app)
            // A minimized toolbar comes back when the person scrolls up, as
            // it does in the app; Settings is then tapped like any other time.
            for _ in 0..<3 where !isInboxTopBarControlInFront(settingsControl, in: app) { list.swipeDown() }
        } else {
            capture("Inbox toolbar \(state) before Settings", app)
        }

        // Where it shows directly, Settings is its own visible button, not folded into a
        // More menu; in the iPad sidebar it is reached through More. Checked before
        // Settings opens, while the toolbar is still in front.
        if duoLayout {
            // Required, not just "not compact": the list must be the reopened overlay panel.
            let overlay = NSPredicate(format: "value == %@", "presentation=overlay")
            _ = XCTWaiter.wait(for: [expectation(for: overlay, evaluatedWith: probe)], timeout: 5)
            XCTAssertEqual(probe.value as? String, "presentation=overlay",
                           "Settings is tapped from the reopened overlay panel. \(app.debugDescription)",
                           file: file, line: line)
        }
        XCTAssertTrue(isInboxTopBarControlInFront(settingsControl, in: app), app.debugDescription, file: file, line: line)
        if settingsInOverflow {
            // Sort stays out of More: the menu offers Settings, not Priority or Posted.
            settingsControl.tap()
            let menuSettings = app.buttons.matching(NSPredicate(
                format: "label == %@ OR identifier == %@", "Settings", "inbox-settings"))
            let hittableSettings = { menuSettings.allElementsBoundByIndex.first(where: \.isHittable) }
            let shown = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in hittableSettings() != nil }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 5), .completed,
                           "More offers Settings in the iPad sidebar (\(state)). \(app.debugDescription)",
                           file: file, line: line)
            XCTAssertFalse(app.buttons["Posted"].exists || app.buttons["Priority"].exists,
                           "Sort must not be folded into the More menu (\(state)). \(app.debugDescription)",
                           file: file, line: line)
            capture("Inbox More menu \(state)", app)
            hittableSettings()?.tap()
        } else {
            XCTAssertFalse(app.buttons["OverflowBarButtonItem"].exists,
                           "Settings and Sort must not be folded into a More menu (\(state)). \(app.debugDescription)",
                           file: file, line: line)
            settings.tap()
        }
        let textSize = app.buttons["message-text-size"].firstMatch
        XCTAssertTrue(textSize.waitForExistence(timeout: 5),
                      "Settings opens from the Inbox (\(state)). \(app.debugDescription)", file: file, line: line)
        XCTAssertFalse(app.buttons["Posted"].exists || app.buttons["Priority"].exists,
                       "Tapping Settings must not open the Sort menu (\(state)).", file: file, line: line)
        capture("Settings opened from Inbox \(state)", app)
        app.buttons["Done"].firstMatch.tap()

        // Sort is still its own control and still opens its own menu.
        XCTAssertTrue(sort.waitForExistence(timeout: 5), file: file, line: line)
        for _ in 0..<3 where !sort.isHittable { app.collectionViews.firstMatch.swipeDown() }
        sort.tap()
        XCTAssertTrue(app.buttons["Posted"].waitForExistence(timeout: 5),
                      "Sort opens its own menu (\(state)). \(app.debugDescription)", file: file, line: line)
        XCTAssertFalse(textSize.exists, file: file, line: line)
        capture("Sort menu from Inbox \(state)", app)
    }

    func testInboxSortUsesTheExistingReplyDateWhenTheQuoteHasNoTimestamp() {
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list", "--harklight-test-inbox-sort-reply"]
        app.launch()
        defer { app.terminate() }
        revealInboxIfHidden(in: app)

        let reply = app.buttons["normal-reply-item-reply-parent"]
        let message = app.buttons["request-row-dated-message"]
        guard reply.waitForExistence(timeout: 5), message.exists else {
            XCTFail("The cached reply and comparison message must be visible.")
            return
        }
        XCTAssertLessThan(message.frame.minY, reply.frame.minY)
        assertInboxDate(1_700_432_000_000, in: reply)
        let sort = app.buttons["inbox-sort"]
        sort.tap()
        app.buttons["Posted"].tap()
        XCTAssertLessThan(reply.frame.minY, message.frame.minY)
        assertInboxDate(1_700_432_000_000, in: reply)
    }

    func testMixedInboxKeepsRetractionsInACollapsedBottomDisclosureInBothSorts() {
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list", "--harklight-test-inbox-sort-retractions"]
        app.launch()
        defer { app.terminate() }

        let list = app.collectionViews.firstMatch
        let message = app.buttons["request-row-dated-message"]
        let reply = app.buttons["normal-reply-item-reply-parent"]
        let parent = app.buttons["request-row-reply-parent"]
        let earlier = app.buttons["request-row-withdrawn-old"]
        let later = app.buttons["request-row-withdrawn-new"]
        let disclosure = app.buttons["inbox-retracted-section"]
        guard message.waitForExistence(timeout: 10), parent.exists, reply.exists else {
            XCTFail("Mixed Inbox fixture did not load. \(app.debugDescription)")
            return
        }
        XCTAssertLessThan(message.frame.minY, reply.frame.minY)
        XCTAssertLessThan(reply.frame.minY, parent.frame.minY)
        XCTAssertFalse(earlier.exists)
        XCTAssertFalse(later.exists)

        func exerciseDisclosure(_ first: XCUIElement, _ second: XCUIElement, sortName: String) {
            for _ in 0..<5 where !disclosure.isHittable { list.swipeUp() }
            guard disclosure.isHittable else {
                XCTFail("Retracted disclosure is unavailable in \(sortName) order.\n\(app.debugDescription)")
                return
            }
            XCTAssertFalse(first.exists)
            XCTAssertFalse(second.exists)
            XCTAssertEqual(disclosure.value as? String, "2")
            XCTAssertGreaterThan(disclosure.frame.minY, parent.frame.minY)
            capture("Retracted collapsed · \(sortName)", app)
            disclosure.tap()
            for _ in 0..<5 where !second.isHittable { list.swipeUp() }
            XCTAssertTrue(first.isHittable, app.debugDescription)
            XCTAssertTrue(second.isHittable, app.debugDescription)
            XCTAssertEqual(disclosure.value as? String, "2")
            XCTAssertGreaterThan(first.frame.minY, parent.frame.minY)
            XCTAssertLessThan(first.frame.minY, second.frame.minY)
            capture("Retracted expanded · \(sortName)", app)
            for _ in 0..<5 where !disclosure.isHittable { list.swipeDown() }
            disclosure.tap()
            XCTAssertTrue(first.waitForNonExistence(timeout: 5))
            XCTAssertTrue(second.waitForNonExistence(timeout: 5))
        }

        exerciseDisclosure(earlier, later, sortName: "Priority")
        guard selectInboxSort("Posted", in: app, list: list) else { return }
        XCTAssertLessThan(reply.frame.minY, message.frame.minY)
        XCTAssertLessThan(message.frame.minY, parent.frame.minY)
        exerciseDisclosure(later, earlier, sortName: "Posted")

        for _ in 0..<5 where !reply.isHittable { list.swipeDown() }
        reply.tap()
        let chat = app.scrollViews["conversation-history-scroll"]
        let quote = chat.staticTexts["A cached reply"]
        XCTAssertTrue(quote.waitForExistence(timeout: 10), app.debugDescription)
        // Readable text need not be an actionable accessibility target.
        // Check the actual history viewport instead of text hit testing. The
        // turn's accessibility frame starts 4 pt left of the history ScrollView
        // while its drawn card sits on the edge, so the leading edge may
        // overhang by that measured 4 pt (plus 2 pt for frame rounding) and no
        // more.
        let leadingAccessibilityOverhang: CGFloat = 6
        let visibleHistory = chat.frame.intersection(app.windows.firstMatch.frame)
        let quoteFrame = quote.frame
        XCTAssertFalse(quoteFrame.isEmpty, "The reply must have rendered bounds.")
        XCTAssertTrue(quoteFrame.minY >= visibleHistory.minY && quoteFrame.maxY <= visibleHistory.maxY &&
                      quoteFrame.minX >= visibleHistory.minX - leadingAccessibilityOverhang &&
                      quoteFrame.maxX <= visibleHistory.maxX,
                      "The reply body must be fully visible inside Chat. history \(visibleHistory), "
                      + "reply \(quoteFrame)\n\(app.debugDescription)")
        capture("Mixed Inbox reply opens at its Chat turn", app)
    }

    private func selectInboxSort(_ order: String, in app: XCUIApplication, list: XCUIElement) -> Bool {
        let sort = app.buttons["inbox-sort"]
        let overflow = app.buttons["OverflowBarButtonItem"]
        let choice = app.buttons[order]
        // Reveal the real Sort before considering overflow: another toolbar
        // can expose an unrelated overflow while the bottom Sort is hidden.
        // In a side-by-side split the bottom bar's hit test misses a Sort a
        // tap reaches, so ask whether it is on screen in the list column.
        for _ in 0..<5 where !isInboxBottomBarControlInFront(sort, in: app) { list.swipeDown() }
        if isInboxBottomBarControlInFront(sort, in: app) {
            sort.tap()
        } else if overflow.isHittable {
            overflow.tap()
            if !choice.exists {
                let menu = app.buttons.matching(NSPredicate(
                    format: "identifier == %@ OR label == %@ OR label BEGINSWITH %@",
                    "inbox-sort", "Sort Inbox", "Sort: ")).firstMatch
                if menu.isHittable { menu.tap() }
            }
        }
        guard choice.waitForExistence(timeout: 5), choice.isHittable else {
            XCTFail("The Inbox Sort menu must offer \(order).\n\(app.debugDescription)")
            return false
        }
        choice.tap()
        return true
    }

    func testInboxDatesAgreeInPriorityPostedSearchAndReplied() {
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list", "--harklight-test-inbox-sort-dates"]
        app.launch()
        defer { app.terminate() }

        let sort = app.buttons["inbox-sort"]
        XCTAssertTrue(sort.waitForExistence(timeout: 5))
        let message = app.buttons["request-row-reply-parent"]
        let reply = app.buttons["normal-reply-item-reply-parent"]
        func assertDates() {
            XCTAssertTrue(message.waitForExistence(timeout: 5))
            XCTAssertTrue(reply.waitForExistence(timeout: 5))
            assertInboxDate(1_700_000_000_000, in: message)
            assertInboxDate(1_700_172_800_000, in: reply)
        }

        assertDates()
        sort.tap()
        app.buttons["Posted"].tap()
        assertDates()
        enterSearch("Shared date fixture", in: app)
        XCTAssertFalse(sort.exists)
        assertDates()
        clearSearch(in: app)
        workspaceTab("Replied", in: app).tap()
        XCTAssertFalse(sort.exists)
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        assertInboxDate(1_700_000_000_000, in: message)
        XCTAssertFalse(reply.exists)
    }

    func testInboxSortScrollsToTheSelectedMessage() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("A split Inbox is needed to sort while the detail stays visible.")
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list", "--harklight-test-inbox-sort-thread"]
        app.launch()
        defer { app.terminate() }

        let list = app.collectionViews.matching(NSPredicate(format: "identifier != %@", "inbox-thread-list"))
            .firstMatch
        let selected = list.buttons["request-row-thread-selected"]
        let previousMember = list.buttons["request-row-thread-12"]
        let sort = app.buttons["inbox-sort"]
        XCTAssertTrue(sort.waitForExistence(timeout: 5))
        XCTAssertFalse(selected.isHittable, "The selected row starts below the visible Priority rows.")
        sort.tap()
        app.buttons["Posted"].tap()
        XCTAssertEqual(sort.label, "Sort: Posted")
        // The list's bottom bar floats over its last rows; scroll the row clear of it.
        let barTop = workspaceTab("Inbox", in: app).frame.minY
        for _ in 0..<4 where !selected.isHittable || selected.frame.maxY > barTop {
            list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.84))
                .press(forDuration: 0.05, thenDragTo:
                    list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.36)))
        }
        XCTAssertTrue(selected.isHittable, "The thread member can be selected in Posted.")
        selected.tap()
        let heading = app.buttons["request-heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        XCTAssertTrue(heading.label.contains("Selected thread message"))

        let sidebar = app.buttons["Show Sidebar"].firstMatch
        if sidebar.isHittable { sidebar.tap() }
        if !sort.isHittable { list.swipeDown() } // Reveal the sidebar toolbar after scrolling.
        XCTAssertTrue(sort.waitForExistence(timeout: 5))
        sort.tap()
        app.buttons["Priority"].tap()
        XCTAssertEqual(sort.label, "Sort: Priority")
        assertInboxRowInView(selected, "Priority should scroll to the selected row.")
        XCTAssertTrue(previousMember.isHittable)
        XCTAssertLessThan(previousMember.frame.minY, selected.frame.minY)
        XCTAssertTrue(heading.label.contains("Selected thread message"))
        capture("Inbox Priority selected message", app)

        if !sort.isHittable { list.swipeDown() }
        XCTAssertTrue(sort.waitForExistence(timeout: 5))
        sort.tap()
        app.buttons["Posted"].tap()
        XCTAssertEqual(sort.label, "Sort: Posted")
        assertInboxRowInView(selected, "Posted should scroll back to the selected row.")
        XCTAssertTrue(previousMember.isHittable)
        XCTAssertLessThan(selected.frame.minY, previousMember.frame.minY)
        XCTAssertTrue(heading.label.contains("Selected thread message"))
        capture("Inbox Posted selected thread member", app)
    }

    private func assertInboxRowInView(_ row: XCUIElement, _ reason: String,
                                      file: StaticString = #filePath, line: UInt = #line) {
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            row.exists && row.isHittable && row.isSelected
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 10), .completed, reason, file: file, line: line)
    }

    private func assertInboxDate(_ milliseconds: Double, in row: XCUIElement,
                                 file: StaticString = #filePath, line: UInt = #line) {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        let date = formatter.string(from: Date(timeIntervalSince1970: milliseconds / 1_000))
        XCTAssertTrue(row.label.contains(date) || row.staticTexts[date].exists,
                      "Expected row date \(date), got \(row.label).", file: file, line: line)
    }

    func testInboxSortKeepsSearchAndRepliedBehavior() {
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list", "--harklight-test-inbox-sort"]
        app.launch()
        defer { app.terminate() }

        let sort = app.buttons["inbox-sort"]
        guard sort.waitForExistence(timeout: 5) else {
            XCTFail("The Inbox sort control is missing.")
            return
        }
        sort.tap()
        app.buttons["Posted"].tap()

        enterSearch("Older priority message", in: app)
        XCTAssertTrue(app.buttons["request-row-sort-higher"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["request-row-sort-newer"].exists)
        XCTAssertFalse(sort.exists)
        clearSearch(in: app)
        let inbox = workspaceTab("Inbox", in: app)
        if inbox.exists && !inbox.isSelected { inbox.tap() }

        let replied = workspaceTab("Replied", in: app)
        XCTAssertTrue(replied.waitForExistence(timeout: 5))
        replied.tap()
        XCTAssertFalse(sort.exists)
        XCTAssertTrue(app.buttons["request-row-sort-answered"].waitForExistence(timeout: 5))
        inbox.tap()
        XCTAssertTrue(sort.waitForExistence(timeout: 5))
        XCTAssertEqual(sort.label, "Sort: Posted")
    }

    func testMessageIDPillCopiesOrdinaryDetailInLightAndDark() {
        let originalAppearance = XCUIDevice.shared.appearance
        defer { XCUIDevice.shared.appearance = originalAppearance }
        for name in ["light", "dark", "larger text"] {
            XCUIDevice.shared.appearance = name == "dark" ? .dark : .light
            let app = XCUIApplication()
            app.launchArguments = ["--harklight-test-relay-failed-choice"]
            if name == "larger text" {
                app.launchArguments += ["-UIPreferredContentSizeCategoryName",
                                        "UICTContentSizeCategoryAccessibilityXL"]
            }
            app.launch()
            revealInboxIfHidden(in: app)
            let row = app.descendants(matching: .any)["request-row-review-01"]
            XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertFalse(app.buttons["copy-message-id"].exists)
            row.tap()
            let pill = app.buttons["copy-message-id"]
            guard pill.waitForExistence(timeout: 5) else {
                XCTFail("The ordinary message detail must offer Copy message ID.")
                app.terminate()
                continue
            }
            XCTAssertEqual(pill.label, "Copy message ID")
            XCTAssertEqual(pill.value as? String, "review-01")
            XCTAssertGreaterThan(pill.frame.minY, app.buttons["request-heading"].frame.minY)
            capture("Message ID ordinary detail \(name)", app)
            pill.tap()
            XCTAssertEqual(pill.value as? String, "Copied")
            XCTAssertFalse(app.navigationBars["Request details"].exists)
            if name == "light" {
                showList(app)
                let search = workspaceSearchField(in: app)
                XCTAssertTrue(search.waitForExistence(timeout: 5), app.debugDescription)
                search.tap()
                search.press(forDuration: 1)
                let paste = app.menuItems["Paste"]
                if paste.waitForExistence(timeout: 5) {
                    paste.tap()
                    XCTAssertEqual(search.value as? String, "review-01")
                } else {
                    XCTFail("The copy must be available to paste into Inbox search.")
                }
            }
            app.terminate()
        }
    }

    func testFYIDetailShowsTheServerItemIDAndCopiesIt() {
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list"]
        app.launch()
        defer { app.terminate() }
        openFYIListIfNeeded(app)
        let list = app.collectionViews["fyi-list"]
        XCTAssertFalse(list.buttons["copy-message-id"].exists)
        fyiHeading("Museum hours", in: list).tap()
        let pill = app.buttons["copy-message-id"]
        guard pill.waitForExistence(timeout: 5) else {
            return XCTFail("The FYI detail must offer Copy message ID.")
        }
        XCTAssertEqual(pill.label, "Copy message ID")
        XCTAssertEqual(pill.value as? String, "i-204")
        capture("FYI detail with Server item ID", app)
        pill.tap()
        XCTAssertEqual(pill.value as? String, "Copied")
        XCTAssertFalse(app.navigationBars["Request details"].exists)
    }

    func testFYIDigestOpensListInNavigationAndSortChangesOrder() {
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list", "--harklight-ui-diagnostics"]
        app.launch()
        defer { app.terminate() }

        openFYIListIfNeeded(app)
        let sort = app.buttons["fyi-sort"]
        XCTAssertTrue(sort.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["Done"].exists)
        let list = app.collectionViews["fyi-list"]
        let garden = fyiHeading("Community garden", in: list)
        let museum = fyiHeading("Museum hours", in: list)
        XCTAssertTrue(garden.exists)
        XCTAssertTrue(museum.exists)
        XCTAssertLessThan(garden.frame.minY, museum.frame.minY)
        capture("FYI list in its navigation pane", app)
        sort.tap()
        app.buttons["Posted"].tap()
        XCTAssertLessThan(museum.frame.minY, garden.frame.minY)
        XCTAssertTrue(sort.label.contains("Posted"))

        garden.tap()
        XCTAssertTrue(app.buttons["request-heading"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["1 of 2"].exists,
                       "FYI detail should not expose ordinary Inbox paging.")
        capture("FYI normal detail in its navigation pane", app)
        let back = app.navigationBars.buttons["FYIs"].firstMatch
        XCTAssertTrue(back.exists)
        back.tap()
        XCTAssertTrue(sort.waitForExistence(timeout: 5))
        XCTAssertTrue(sort.label.contains("Posted"))

        let firstBody = list.textViews.matching(NSPredicate(format: "label BEGINSWITH %@", "The museum is open")).firstMatch
        XCTAssertTrue(firstBody.waitForExistence(timeout: 5))
        firstBody.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.2)).tap()
        XCTAssertTrue(app.buttons["request-heading"].waitForExistence(timeout: 5))
        back.tap()
        XCTAssertTrue(sort.waitForExistence(timeout: 5))
        XCTAssertTrue(sort.label.contains("Posted"))

        let blank = list.cells.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.36))
        blank.tap()
        XCTAssertTrue(app.buttons["request-heading"].waitForExistence(timeout: 5))
        back.tap()
        XCTAssertTrue(sort.waitForExistence(timeout: 5))

        capture("FYI list with posted order", app)
        app.terminate()
        app.launch()
        XCTAssertTrue(sort.waitForExistence(timeout: 10), "The FYI list should reopen for the same account.")
    }

    func testFYIDensityToggleSitsAtTrailingBottomEdge() {
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list", "--harklight-test-digest-compression",
                               "--harklight-test-reset-digest-compression"]
        app.launch()
        defer { app.terminate() }
        openFYIListIfNeeded(app)
        let toggle = app.buttons["fyi-compress-messages"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        let toolbar = app.toolbars.containing(.button, identifier: "fyi-compress-messages").firstMatch
        XCTAssertTrue(toolbar.exists)
        XCTAssertGreaterThan(toggle.frame.midX, toolbar.frame.midX,
                             "The density toggle sits at the trailing edge of the bottom bar.")
        XCTAssertEqual(toggle.label, "Compress Messages, Off")
        capture("fyi-density-trailing-full", app)
        toggle.tap()
        XCTAssertEqual(toggle.label, "Compress Messages, On")
        capture("fyi-density-trailing-compressed", app)
        toggle.tap()
        XCTAssertEqual(toggle.label, "Compress Messages, Off")
    }

    func testFYIDigestCompressesWrappedMessageToFiveLinesAndRestoresIt() {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = isPad ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        let fixture = ["--harklight-test-fyi-list", "--harklight-test-digest-compression",
                       "--harklight-test-fyi-running-progress"]
        app.launchArguments = fixture + ["--harklight-test-reset-digest-compression"]
        app.launch()
        defer { app.terminate() }
        openFYIListIfNeeded(app)

        let toggle = app.buttons["fyi-compress-messages"]
        let body = fyiGardenBody(in: app)
        let list = app.collectionViews["fyi-list"]
        let reference = list.textViews.matching(NSPredicate(
            format: "label BEGINSWITH %@", "Five reference lines")).firstMatch
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")

        func assertCompression(_ compressed: Bool, height: CGFloat? = nil,
                               file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(toggle.waitForExistence(timeout: 10), file: file, line: line)
            XCTAssertEqual(toggle.label, compressed ? "Compress Messages, On" : "Compress Messages, Off",
                           file: file, line: line)
            XCTAssertTrue(body.waitForExistence(timeout: 5), file: file, line: line)
            if let height {
                XCTAssertEqual(body.frame.height, height, accuracy: 1, file: file, line: line)
            }
        }

        func reopenDigest() {
            if isPad {
                let progress = app.buttons["inbox-progress"]
                showInboxElement(progress, in: app)
                progress.tap()
            } else {
                workspaceBackButton(in: app).tap()
            }
            XCTAssertTrue(toggle.waitForNonExistence(timeout: 5), "Leaving the Digest closes its toolbar.")
            openFYIListIfNeeded(app)
        }

        func relaunchIntoDigest() {
            app.terminate()
            app.launchArguments = fixture
            app.launch()
            openFYIListIfNeeded(app)
        }

        func openGardenLink() {
            let link = list.links.matching(NSPredicate(format: "label CONTAINS %@", "Garden guide")).firstMatch
            XCTAssertTrue(link.waitForExistence(timeout: 5))
            link.tap()
            XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 10))
        }

        func captureIcon(_ name: String) -> Data {
            let screenshot = toggle.screenshot()
            let icon = XCTAttachment(screenshot: screenshot)
            icon.name = name
            icon.lifetime = .keepAlways
            add(icon)
            capture(name + " in the FYI Digest", app)
            return screenshot.pngRepresentation
        }

        assertCompression(false)
        let fullHeight = body.frame.height
        let fullIcon = captureIcon("Full text icon, five horizontal lines")

        toggle.tap()
        assertCompression(true)
        XCTAssertTrue(reference.waitForExistence(timeout: 5))
        let compressedHeight = reference.frame.height
        XCTAssertEqual(body.frame.height, compressedHeight, accuracy: 1)
        XCTAssertGreaterThan(fullHeight, compressedHeight)
        XCTAssertNotEqual(captureIcon("Five-line limit icon, three horizontal lines"), fullIcon)
        reopenDigest()
        assertCompression(true, height: compressedHeight)
        relaunchIntoDigest()
        assertCompression(true, height: compressedHeight)
        fyiHeading("Community garden", in: list).tap()
        XCTAssertTrue(app.buttons["request-heading"].waitForExistence(timeout: 5))
        let detailBody = app.textViews.matching(NSPredicate(
            format: "label BEGINSWITH %@", "The community garden reopened")).firstMatch
        XCTAssertTrue(detailBody.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(detailBody.frame.height, compressedHeight, "The regular detail displays the full body.")
        app.navigationBars.buttons["FYIs"].firstMatch.tap()
        openGardenLink()
        relaunchIntoDigest()
        assertCompression(true, height: compressedHeight)

        toggle.tap()
        assertCompression(false, height: fullHeight)
        reopenDigest()
        assertCompression(false, height: fullHeight)
        relaunchIntoDigest()
        assertCompression(false, height: fullHeight)
        openGardenLink()
    }

    func testFYISeenCanBeRevealedFromEitherEdgeOnTheBodyWithoutFullSwipe() {
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list"]
        app.launch()
        defer { app.terminate() }
        openFYIListIfNeeded(app)
        let list = app.collectionViews["fyi-list"]
        let seen = app.buttons["Seen"].firstMatch
        for text in ["The community garden reopened", "The museum is open"] {
            let body = list.textViews.matching(NSPredicate(format: "label BEGINSWITH %@", text)).firstMatch
            XCTAssertTrue(body.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(app.buttons["Mark All Seen"].isEnabled)
            body.swipeRight()
            XCTAssertTrue(seen.waitForExistence(timeout: 3), "Leading swipe on \(text)")
            list.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.77)).tap()
            body.swipeLeft()
            XCTAssertTrue(seen.waitForExistence(timeout: 3), "Trailing swipe on \(text)")
            list.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.77)).tap()
            XCTAssertTrue(app.buttons["Mark All Seen"].isEnabled, "A swipe alone cannot mark a FYI Seen.")
        }
    }


    func testBatchedMembershipAndPriorityAnimateInSeparatePhases() {
        assertBatchedListMotion(reduceMotion: false, expected: "ARB:;ARB:R;AIB:IR;AIB:;IBA:")
    }

    func testBatchedMembershipAndPrioritySnapWithReduceMotion() {
        assertBatchedListMotion(reduceMotion: true, expected: "ARB:;IBA:")
    }

    func testAcknowledgingAnFYIClosesTheDigestGap() {
        assertFYIAcknowledgementClosesGap(reduceMotion: false)
    }

    func testAcknowledgingAnFYIClosesTheDigestGapWithReduceMotion() {
        assertFYIAcknowledgementClosesGap(reduceMotion: true)
    }

    private func assertFYIAcknowledgementClosesGap(reduceMotion: Bool) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list", "--harklight-test-fyi-acknowledgement",
                               reduceMotion ? "--harklight-test-reduce-motion-on"
                                            : "--harklight-test-reduce-motion-off"]
        app.launch()
        defer { app.terminate() }
        openFYIListIfNeeded(app)

        let list = app.collectionViews["fyi-list"]
        let garden = fyiHeading("Community garden", in: list)
        let museum = fyiHeading("Museum hours", in: list)
        let library = fyiHeading("Library schedule", in: list)
        XCTAssertTrue(garden.waitForExistence(timeout: 5))
        XCTAssertTrue(museum.exists)
        XCTAssertTrue(library.exists)
        let firstPosition = garden.frame.minY
        XCTAssertGreaterThan(museum.frame.minY, firstPosition)
        let survivingRowHeight = library.frame.minY - museum.frame.minY
        XCTAssertGreaterThan(survivingRowHeight, 0)
        capture("FYI digest before Acknowledge", app)

        // An entry with its own Acknowledge answer.
        removeFYIKeepingOthersVisible(garden, swipeOn: fyiGardenBody(in: app), survivors: [museum, library],
                                      in: app, "Acknowledging Community garden")
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            museum.exists && abs(museum.frame.minY - firstPosition) <= 2
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 5), .completed, app.debugDescription)
        XCTAssertTrue(library.exists)
        XCTAssertEqual(library.frame.minY - museum.frame.minY, survivingRowHeight, accuracy: 2)
        capture("FYI digest after Acknowledge", app)

        // Title-only entries are marked through the seen flag. They leave the
        // digest the same way, including the last one.
        removeFYIKeepingOthersVisible(museum, swipeOn: museum, survivors: [library],
                                      in: app, "Acknowledging Museum hours (seen flag)")
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            library.exists && abs(library.frame.minY - firstPosition) <= 2
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 5), .completed, app.debugDescription)
        capture("FYI digest after a seen-flag entry leaves", app)

        removeFYIKeepingOthersVisible(library, swipeOn: library, survivors: [],
                                      in: app, "Acknowledging the last entry, Library schedule (seen flag)")
        XCTAssertTrue(app.staticTexts["All FYIs are seen"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(garden.exists || museum.exists || library.exists)
        capture("FYI digest after the last entry leaves", app)
    }

    /// Swipes an entry open, taps Acknowledge and samples the remaining
    /// entries while the removal runs: none of them may disappear at any
    /// sample, and the removed entry must leave.
    private func removeFYIKeepingOthersVisible(_ row: XCUIElement, swipeOn target: XCUIElement,
                                               survivors: [XCUIElement], in app: XCUIApplication,
                                               _ step: String) {
        XCTAssertTrue(row.exists, step)
        target.swipeLeft()
        let acknowledge = app.buttons["Acknowledge"].firstMatch
        XCTAssertTrue(acknowledge.waitForExistence(timeout: 5), "\(step)\n\(app.debugDescription)")
        acknowledge.tap()
        let deadline = Date().addingTimeInterval(1.2)
        var sample = 0
        repeat {
            for survivor in survivors {
                XCTAssertTrue(survivor.exists,
                              "\(step): another entry disappeared during the removal (sample \(sample)).")
            }
            sample += 1
        } while Date() < deadline || sample < 4
        XCTAssertTrue(row.waitForNonExistence(timeout: 5), "\(step): the entry stays in the digest.")
        for survivor in survivors {
            XCTAssertTrue(survivor.exists, "\(step): another entry is missing after the removal.")
        }
    }

    private func assertBatchedListMotion(reduceMotion: Bool, expected: String) {
        let app = XCUIApplication()
        app.launchArguments = ["--attention-fixture", "--harklight-test-list-motion",
                               reduceMotion ? "--harklight-test-reduce-motion-on"
                                            : "--harklight-test-reduce-motion-off"]
        app.launch()
        defer { app.terminate() }

        let trace = app.staticTexts["motion-observations"]
        XCTAssertTrue(trace.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(trace.label, "ARB:")
        app.buttons["motion-apply-snapshot"].tap()
        let final = XCTNSPredicateExpectation(predicate: NSPredicate(
            format: "label ENDSWITH %@", "IBA:"), object: trace)
        XCTAssertEqual(XCTWaiter.wait(for: [final], timeout: 5), .completed, app.debugDescription)
        XCTAssertEqual(trace.label, expected)
        XCTAssertFalse(app.staticTexts["motion-row-R"].exists)
        let inserted = app.staticTexts["motion-row-I"]
        let lower = app.staticTexts["motion-row-A"]
        let higher = app.staticTexts["motion-row-B"]
        XCTAssertTrue(inserted.exists && lower.exists && higher.exists, app.debugDescription)
        XCTAssertLessThan(inserted.frame.minY, higher.frame.minY)
        XCTAssertLessThan(higher.frame.minY, lower.frame.minY)
        capture(reduceMotion ? "Batched snapshot with Reduce Motion" : "Batched snapshot animation phases", app)
    }

    func testFYISeenFailureRestoresOriginalRow() {
        if UIDevice.current.userInterfaceIdiom == .pad || UIScreen.main.nativeBounds.height > 2_700 {
            XCUIDevice.shared.orientation = .landscapeLeft
        }
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list", "--harklight-test-fyi-seen-refusal"]
        app.launch()
        defer { app.terminate() }
        openFYIListIfNeeded(app)

        let list = app.collectionViews["fyi-list"]
        let garden = fyiHeading("Community garden", in: list)
        let museum = fyiHeading("Museum hours", in: list)
        XCTAssertTrue(garden.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(museum.exists)
        let originalY = garden.frame.minY
        capture("FYI before Seen", app)

        fyiGardenBody(in: app).swipeRight()
        let seen = app.buttons["Seen"].firstMatch
        XCTAssertTrue(seen.waitForExistence(timeout: 3), app.debugDescription)
        seen.tap()
        XCTAssertTrue(garden.waitForNonExistence(timeout: 3),
                      "Seen should remove the FYI before the outbox receives a result.")
        XCTAssertTrue(museum.exists)
        capture("FYI hidden while Seen is pending", app)

        let failure = list.buttons.matching(NSPredicate(
            format: "identifier == %@ AND label == %@",
            "fyi-row-legacy/fyi-garden", "Did not send")).firstMatch
        XCTAssertTrue(failure.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(garden.waitForExistence(timeout: 5))
        XCTAssertLessThan(garden.frame.minY, museum.frame.minY)
        XCTAssertEqual(garden.frame.minY, originalY, accuracy: 2)
        capture("FYI restored with the compact error", app)
    }

    func testOpeningFYIKeepsSeenAvailable() {
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list"]
        app.launch()
        defer { app.terminate() }

        openFYIListIfNeeded(app)
        let list = app.collectionViews["fyi-list"]
        let museum = fyiHeading("Museum hours", in: list)
        XCTAssertTrue(museum.waitForExistence(timeout: 5))
        museum.tap()
        XCTAssertTrue(app.buttons["request-heading"].waitForExistence(timeout: 5))
        app.navigationBars.buttons["FYIs"].firstMatch.tap()

        XCTAssertTrue(museum.waitForExistence(timeout: 5))
        let body = list.textViews.matching(NSPredicate(format: "label BEGINSWITH %@", "The museum is open")).firstMatch
        body.swipeLeft()
        XCTAssertTrue(app.buttons["Seen"].firstMatch.waitForExistence(timeout: 5))
        capture("Opened FYI still offers Seen", app)
    }

    func testOpeningRunningProgressKeepsSeenAvailable() {
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list", "--harklight-test-fyi-running-progress",
                               "--harklight-test-fyi-plain-seen"]
        app.launch()
        defer { app.terminate() }

        showInboxElement(app.buttons["inbox-progress"], in: app)
        XCTAssertFalse(app.buttons["inbox-fyi"].exists, "Progress alone does not create a FYI digest.")
        let progress = showProgressFYIBar(in: app)
        progress.tap()
        XCTAssertTrue(app.scrollViews["progress.detail"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["40%"].exists)
        XCTAssertTrue(app.buttons["request-seen-action"].exists)
        XCTAssertFalse(app.staticTexts["Seen pending confirmation"].exists)
        capture("Opened running Progress still offers Seen", app)
    }

    func testFinishedProgressSeenButtonShowsPendingWithoutOfferingAnotherSwipe() {
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list", "--harklight-test-fyi-finished-progress",
                               "--harklight-test-fyi-plain-seen"]
        app.launch()
        defer { app.terminate() }
        showProgressFYIBar(in: app).tap()
        let seen = app.buttons["request-seen-action"]
        XCTAssertTrue(seen.waitForExistence(timeout: 5))
        let pill = app.buttons["copy-message-id"]
        XCTAssertTrue(pill.waitForExistence(timeout: 5))
        XCTAssertEqual(pill.label, "Copy message ID")
        XCTAssertEqual(pill.value as? String, "progress-fyi")
        pill.tap()
        XCTAssertEqual(pill.value as? String, "Copied")
        XCTAssertTrue(seen.exists, "Copying the ID leaves Seen available.")
        seen.tap()
        XCTAssertTrue(seen.waitForExistence(timeout: 5))
        XCTAssertEqual(seen.value as? String, "Sending")
        XCTAssertFalse(seen.isEnabled)
        XCTAssertFalse(app.staticTexts["Seen pending confirmation"].exists)

        // The finished bar stays on the Progress page while Seen is pending,
        // and the page offers no second Seen.
        let pending = showProgressFYIBar(in: app)
        XCTAssertFalse(app.buttons["Seen"].exists)
        capture("Finished Progress stays on the Progress page while Seen is pending", app)

        // Reopened, its detail still shows the pending Seen and offers no other.
        pending.tap()
        XCTAssertTrue(app.scrollViews["progress.detail"].waitForExistence(timeout: 5))
        XCTAssertTrue(seen.waitForExistence(timeout: 5))
        XCTAssertEqual(seen.label, "Seen")
        XCTAssertEqual(seen.value as? String, "Sending")
        XCTAssertFalse(seen.isEnabled)
    }

    func testProgressItemIDFromInboxAndNotificationNavigation() {
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list", "--harklight-test-fyi-finished-progress",
                               "--harklight-test-notification-navigation",
                               "--harklight-test-notification-item=progress-fyi"]
        app.launch()
        defer { app.terminate() }

        let backFromRestoredFYIs = app.navigationBars["FYIs"].buttons["BackButton"]
        let row = showProgressFYIBar(in: app)
        XCTAssertFalse(app.buttons["copy-message-id"].exists)
        row.tap()
        let detail = app.scrollViews["progress.detail"]
        XCTAssertTrue(detail.waitForExistence(timeout: 5))
        let pill = detail.buttons["copy-message-id"]
        XCTAssertTrue(pill.waitForExistence(timeout: 5))
        XCTAssertEqual(pill.value as? String, "progress-fyi")

        app.terminate()
        app.launch()
        let notification = app.buttons["harklight-test-notification"]
        if !notification.exists && backFromRestoredFYIs.isHittable {
            backFromRestoredFYIs.tap()
        }
        XCTAssertTrue(notification.waitForExistence(timeout: 5), app.debugDescription)
        notification.tap()
        XCTAssertTrue(pill.waitForExistence(timeout: 5))
        XCTAssertEqual(pill.label, "Copy message ID")
        XCTAssertEqual(pill.value as? String, "progress-fyi")
    }

    func testConfirmedFYILeavesTheRestoredListAndLastSeenLeavesAnEmptyState() {
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list"]
        app.launch()
        defer { app.terminate() }

        openFYIListIfNeeded(app)
        let list = app.collectionViews["fyi-list"]
        XCTAssertTrue(fyiHeading("Community garden", in: list).waitForExistence(timeout: 5))
        capture("FYIs before confirmed Seen", app)

        app.terminate()
        app.launchArguments.append("--harklight-test-fyi-garden-seen")
        app.launch()
        XCTAssertTrue(app.buttons["fyi-sort"].waitForExistence(timeout: 5))
        XCTAssertFalse(fyiHeading("Community garden", in: list).exists)
        XCTAssertTrue(fyiHeading("Museum hours", in: list).exists)
        capture("FYIs after one confirmed Seen", app)

        app.terminate()
        app.launchArguments.append("--harklight-test-fyi-plain-seen")
        app.launch()
        XCTAssertTrue(app.staticTexts["All FYIs are seen"].waitForExistence(timeout: 5))
        XCTAssertFalse(fyiHeading("Museum hours", in: list).exists)
        XCTAssertFalse(app.buttons["Mark All Seen"].isEnabled)
        XCTAssertFalse(app.descendants(matching: .any)["inbox-fyi"].firstMatch.exists)
        capture("Empty FYIs and disabled Mark All Seen", app)
    }

    func testEndedFYIProgressOpensReadableDetailFromProgressPage() {
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list", "--harklight-test-fyi-ended-progress",
                               "--harklight-test-fyi-plain-seen"]
        app.launch()
        defer { app.terminate() }
        revealInboxIfHidden(in: app)

        XCTAssertFalse(app.descendants(matching: .any)["inbox-fyi"].firstMatch.exists)
        XCTAssertFalse(app.descendants(matching: .any)["progress-row-progress-fyi"].firstMatch.exists)
        // Ended Progress stays on the Progress page with the running bars.
        showProgressFYIBar(in: app).tap()
        let heading = app.buttons["request-heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        XCTAssertTrue(heading.label.contains("Progress with a Seen response"))
        XCTAssertFalse(app.staticTexts["Progress unavailable"].exists)
    }

    func testRepliedFYIsHaveTheirOwnListAndControls() {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list", "--harklight-test-fyi-garden-seen",
                               "--harklight-test-fyi-tab-switch"]
        app.launch()
        defer { app.terminate() }

        if isPad {
            openFYIListIfNeeded(app)
            XCTAssertTrue(fyiHeading("Museum hours", in: app.collectionViews["fyi-list"]).exists)
        }
        workspaceTab("Replied", in: app).tap()
        let card = app.buttons["replied-fyi"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(card.label.contains("Seen FYIs"))
        XCTAssertFalse(card.label.contains("unseen"))
        XCTAssertFalse(app.descendants(matching: .any)["request-row-legacy/fyi-garden"].firstMatch.exists)
        if !isPad { card.tap() }
        let list = app.collectionViews["fyi-list"]
        XCTAssertTrue(fyiHeading("Community garden", in: list).waitForExistence(timeout: 5))
        XCTAssertFalse(fyiHeading("Museum hours", in: list).exists)
        XCTAssertFalse(app.buttons["Mark All Seen"].exists)
        capture("Replied FYIs", app)
        fyiHeading("Community garden", in: list).swipeLeft()
        XCTAssertFalse(app.buttons["Seen"].waitForExistence(timeout: 2),
                       "A Seen FYI with no available action offers no swipe action.")
        if isPad {
            fyiHeading("Community garden", in: list).tap()
            XCTAssertTrue(app.buttons["request-heading"].waitForExistence(timeout: 5))
            workspaceTab("Inbox", in: app).tap()
            XCTAssertTrue(fyiHeading("Museum hours", in: list).waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["request-heading"].exists)
            workspaceTab("Replied", in: app).tap()
            XCTAssertTrue(fyiHeading("Community garden", in: list).waitForExistence(timeout: 5))
            XCUIDevice.shared.orientation = .portrait
            XCTAssertTrue(fyiHeading("Community garden", in: list).waitForExistence(timeout: 5))
        }
        app.terminate()
        app.launch()
        XCTAssertTrue(fyiHeading("Community garden", in: list).waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Mark All Seen"].exists)
        if isPad {
            // The relaunch is in portrait, where the native split starts with its sidebar hidden.
            revealInboxIfHidden(in: app)
            workspaceTab("Inbox", in: app).tap()
            XCTAssertTrue(fyiHeading("Museum hours", in: list).waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["Mark All Seen"].exists)
            XCTAssertFalse(fyiHeading("Community garden", in: list).exists)
            capture("Inbox FYIs after switching back", app)
        }
    }

    func testSeenFYICanBeFoundInRepliedSearch() {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list", "--harklight-test-fyi-plain-seen"]
        app.launch()
        defer { app.terminate() }

        if !isPad, app.buttons["fyi-sort"].exists {
            workspaceBackButton(in: app).tap()
        }
        revealInboxIfHidden(in: app)
        workspaceTab("Replied", in: app).tap()
        let field = workspaceSearchField(in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Community garden")
        let result = app.descendants(matching: .any)["request-row-legacy/fyi-garden"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        result.tap()
        let heading = app.buttons["request-heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        XCTAssertTrue(heading.label.contains("Community garden"))
    }

    func testLargeRepliedFYIListOpensAndScrolls() {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list", "--harklight-test-fyi-bulk-replied"]
        app.launch()
        defer { app.terminate() }

        let replied = workspaceTab("Replied", in: app)
        XCTAssertTrue(replied.waitForExistence(timeout: 10))
        replied.tap()
        let card = app.buttons["replied-fyi"]
        guard card.waitForExistence(timeout: 10) else {
            XCTFail("The bulk Replied card is missing.")
            return
        }
        let start = ProcessInfo.processInfo.systemUptime
        card.tap()
        let list = app.collectionViews["fyi-list"]
        let first = fyiHeading("Bulletin 1034", in: list)
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        let opened = ProcessInfo.processInfo.systemUptime
        list.swipeUp()
        XCTAssertFalse(first.isHittable)
        let scrolled = ProcessInfo.processInfo.systemUptime
        if isPad {
            for _ in 0..<2 {
                workspaceTab("Inbox", in: app).tap()
                XCTAssertTrue(fyiHeading("Community garden", in: list).waitForExistence(timeout: 5))
                replied.tap()
                XCTAssertTrue(list.waitForExistence(timeout: 5))
                XCTAssertFalse(app.buttons["Mark All Seen"].exists)
            }
        }
        let switched = ProcessInfo.processInfo.systemUptime
        print("900 Seen FYIs: open \((opened - start) * 1000) ms, swipe and inspect \((scrolled - opened) * 1000) ms, switch round trips \((switched - scrolled) * 1000) ms")
    }

    func testIPadTabSwitchClearsOtherSideDetailAndRemembersOrdinarySelection() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("Regular iPad split view") }
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples"]
        app.launch()
        defer { app.terminate() }

        let facilities = app.descendants(matching: .any)["request-row-facilities-01"]
        XCTAssertTrue(facilities.waitForExistence(timeout: 5))
        facilities.tap()
        let heading = app.buttons["request-heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        XCTAssertTrue(heading.label.contains("Facilities desk"))
        workspaceTab("Replied", in: app).tap()
        XCTAssertFalse(heading.exists)
        workspaceTab("Inbox", in: app).tap()
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        XCTAssertTrue(heading.label.contains("Facilities desk"))
    }

    func testLargeFYIListOpensAndScrolls() {
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list", "--harklight-test-fyi-bulk"]
        app.launch()
        defer { app.terminate() }

        let digest = app.descendants(matching: .any)["inbox-fyi"].firstMatch
        guard digest.waitForExistence(timeout: 10) else {
            XCTFail("The bulk fixture should start in Inbox. " + app.debugDescription)
            return
        }
        XCTAssertTrue(digest.label.contains("137 unseen") || app.staticTexts["137 unseen"].exists)
        let start = ProcessInfo.processInfo.systemUptime
        openFYIListIfNeeded(app)
        let list = app.collectionViews["fyi-list"]
        let garden = fyiHeading("Community garden", in: list)
        XCTAssertTrue(garden.isHittable)
        let opened = ProcessInfo.processInfo.systemUptime
        list.swipeUp()
        XCTAssertFalse(garden.isHittable)
        let scrolled = ProcessInfo.processInfo.systemUptime
        print("FYI 842-item fixture: open \((opened - start) * 1000) ms, swipe and inspect \((scrolled - opened) * 1000) ms")
    }

    func testFYIBodyDoubleTapSelectsWord() {
        assertFYINativeSelection("FYI word selected") { _, point in point.doubleTap() }
    }

    func testFYIBodyTripleTapKeepsTheListOpen() {
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list"]
        app.launch()
        defer { app.terminate() }
        openFYIListIfNeeded(app)

        let body = fyiGardenBody(in: app)
        XCTAssertTrue(body.waitForExistence(timeout: 5))
        body.tap(withNumberOfTaps: 3, numberOfTouches: 1)
        XCTAssertTrue(app.buttons["fyi-sort"].exists)
        XCTAssertFalse(app.buttons["request-heading"].exists)
    }

    func testFYIBodyLongPressShowsCopy() {
        assertFYINativeSelection("FYI long press Copy", copy: true) { _, point in
            point.press(forDuration: 1)
        }
    }

    private func assertFYINativeSelection(_ captureName: String, copy: Bool = false,
                                          gesture: (XCUIElement, XCUICoordinate) -> Void) {
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list"]
        app.launch()
        defer { app.terminate() }
        openFYIListIfNeeded(app)

        let body = fyiGardenBody(in: app)
        guard body.waitForExistence(timeout: 5) else {
            XCTFail("The garden FYI body is missing.")
            return
        }
        gesture(body, body.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.4)))
        let copyAction = app.menuItems["Copy"]
        XCTAssertTrue(copyAction.waitForExistence(timeout: 5), app.debugDescription)
        capture(captureName, app)
        if copy, copyAction.exists { copyAction.tap() }
        XCTAssertTrue(app.buttons["fyi-sort"].exists)
        XCTAssertFalse(app.buttons["request-heading"].exists)
    }

    func testFYISwipeWorksInUnfoldedDuoLayout() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("The documented unfolded portrait viewport needs an iPad host display.")
        }
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list"]
        configureUnfoldedDuoViewport(in: app)
        app.launch()
        defer { app.terminate() }

        assertUnfoldedDuoViewport(in: app)
        let split = app.descendants(matching: .any)["inbox-split-presentation"].firstMatch
        XCTAssertTrue(split.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["inbox-mailbox-picker-icons"].firstMatch
            .waitForExistence(timeout: 5))
        openFYIListIfNeeded(app)
        hideWorkspaceSidebarIfShown(in: app)

        let body = fyiGardenBody(in: app)
        XCTAssertTrue(body.waitForExistence(timeout: 5))
        body.swipeLeft()
        XCTAssertTrue(app.buttons["Seen"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["Mark All Seen"].isEnabled, "The gesture alone leaves the FYI unseen.")
    }

    func testPendingRunningProgressSeenKeepsTheBarOnTheProgressPage() {
        let app = XCUIApplication()
        // Without the refusal fixture the explicit Seen stays pending.
        app.launchArguments = ["--harklight-test-fyi-list", "--harklight-test-fyi-running-progress",
                               "--harklight-test-fyi-plain-seen"]
        app.launch()
        defer { app.terminate() }
        let bar = showProgressFYIBar(in: app)
        bar.tap()
        XCTAssertTrue(app.scrollViews["progress.detail"].waitForExistence(timeout: 5))
        let seen = app.buttons["request-seen-action"]
        XCTAssertTrue(seen.waitForExistence(timeout: 5))
        XCTAssertEqual(seen.label, "Seen")
        seen.tap()
        let sending = XCTNSPredicateExpectation(predicate: NSPredicate(
            format: "label == %@ AND value == %@ AND enabled == false", "Seen", "Sending"), object: seen)
        XCTAssertEqual(XCTWaiter.wait(for: [sending], timeout: 5), .completed, app.debugDescription)

        // Back on the Progress page while the Seen is pending, the same running
        // bar is still there and the page offers no second Seen.
        XCTAssertEqual(showProgressFYIBar(in: app).identifier, "progress-bar-progress-fyi")
        XCTAssertFalse(app.buttons["Seen"].exists, app.debugDescription)
        capture("Running Progress stays on the Progress page while Seen is pending", app)

        // Reopened, its detail still shows the pending Seen and offers no Retry.
        bar.tap()
        XCTAssertTrue(app.scrollViews["progress.detail"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(seen.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(seen.label, "Seen")
        XCTAssertEqual(seen.value as? String, "Sending")
        XCTAssertFalse(seen.isEnabled)
    }

    func testRefusedRunningProgressSeenOffersRetryFromDetailWithoutAnotherSeen() {
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list", "--harklight-test-fyi-running-progress",
                               "--harklight-test-fyi-plain-seen", "--harklight-test-fyi-seen-refusal"]
        app.launch()
        defer { app.terminate() }
        showProgressFYIBar(in: app).tap()
        XCTAssertTrue(app.scrollViews["progress.detail"].waitForExistence(timeout: 5))
        let seen = app.buttons["request-seen-action"]
        XCTAssertTrue(seen.waitForExistence(timeout: 5))
        XCTAssertEqual(seen.label, "Seen")
        seen.tap()

        // While Seen is pending the detail offers neither another Seen nor Retry.
        let sending = XCTNSPredicateExpectation(predicate: NSPredicate(
            format: "label == %@ AND value == %@ AND enabled == false", "Seen", "Sending"), object: seen)
        XCTAssertEqual(XCTWaiter.wait(for: [sending], timeout: 5), .completed, app.debugDescription)

        // Once the Seen does not send, the detail offers Retry Seen in its place.
        let retry = XCTNSPredicateExpectation(predicate: NSPredicate(
            format: "label == %@ AND enabled == true", "Retry Seen"), object: seen)
        XCTAssertEqual(XCTWaiter.wait(for: [retry], timeout: 12), .completed, app.debugDescription)
        XCTAssertEqual(seen.value as? String, "Did not send")
        XCTAssertFalse(app.buttons["Seen"].exists)
    }

    func testFYIDigestAndMarkAllSeenExcludeProgress() throws {
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        try assertFYIDigestAndMarkAllSeenExcludeProgress()
    }

    func testFYIDigestAndMarkAllSeenExcludeProgressInUnfoldedDuoLayout() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("The documented unfolded portrait viewport needs an iPad host display.")
        }
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        try assertFYIDigestAndMarkAllSeenExcludeProgress(unfoldedDuo: true)
    }

    private func assertFYIDigestAndMarkAllSeenExcludeProgress(unfoldedDuo: Bool = false) throws {
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list", "--harklight-test-fyi-running-progress"]
        if unfoldedDuo {
            configureUnfoldedDuoViewport(in: app)
        }
        app.launch()
        defer { app.terminate() }

        if unfoldedDuo {
            assertUnfoldedDuoViewport(in: app)
            let split = app.descendants(matching: .any)["inbox-split-presentation"].firstMatch
            XCTAssertTrue(split.waitForExistence(timeout: 5), app.debugDescription)
        }
        let progress = app.buttons["inbox-progress"]
        // The FYI list can be restored on top of the Inbox at launch.
        showInboxElement(progress, in: app)
        XCTAssertTrue(progress.label.contains("1 unseen"))
        let digest = app.buttons["inbox-fyi"]
        XCTAssertTrue(digest.waitForExistence(timeout: 5))
        XCTAssertTrue(digest.label.contains("2 unseen") || app.staticTexts["2 unseen"].exists)
        XCTAssertFalse(digest.label.contains("Progress with a Seen response"))
        digest.swipeLeft()
        XCTAssertFalse(app.buttons["Seen"].exists, "The digest opens the list on tap and has no swipe actions.")
        openFYIListIfNeeded(app)
        if unfoldedDuo {
            hideWorkspaceSidebarIfShown(in: app)
        }

        let list = app.collectionViews["fyi-list"]
        let museum = fyiHeading("Museum hours", in: list)
        let garden = fyiHeading("Community garden", in: list)
        XCTAssertTrue(museum.waitForExistence(timeout: 5))
        XCTAssertTrue(garden.exists)
        XCTAssertFalse(fyiHeading("Progress with a Seen response", in: list).exists)
        let markAllSeen = app.navigationBars["FYIs"].buttons["Mark All Seen"]
        let confirmation = app.alerts["Mark all FYIs as seen?"]
        markAllSeen.tap()
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        capture("Mark All Seen confirmation", app)
        confirmation.buttons["Cancel"].tap()
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 5))
        XCTAssertTrue(museum.exists)
        XCTAssertTrue(garden.exists)
        XCTAssertTrue(markAllSeen.isEnabled)
        showInboxElement(progress, in: app)
        XCTAssertTrue(digest.label.contains("2 unseen") || app.staticTexts["2 unseen"].exists)
        openFYIListIfNeeded(app)
        if unfoldedDuo { hideWorkspaceSidebarIfShown(in: app) }

        markAllSeen.tap()
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.buttons["Mark All Seen"].tap()
        let disabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == false"),
                                                  object: markAllSeen)
        XCTAssertEqual(XCTWaiter.wait(for: [disabled], timeout: 5), .completed)
        XCTAssertTrue(museum.waitForNonExistence(timeout: 5))
        XCTAssertTrue(garden.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Waiting for confirmation"].exists)
        if unfoldedDuo { assertUnfoldedDuoViewport(in: app) }
        showInboxElement(progress, in: app)
        XCTAssertFalse(digest.exists)
        XCTAssertTrue(progress.label.contains("1 unseen"), "Mark All Seen leaves Progress unseen.")
    }

    private func progressFYIBar(in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["progress-bar-progress-fyi"].firstMatch
    }

    /// Progress bars sit on the Progress page, which the Inbox's single
    /// Progress entry opens; a bar's detail goes Back to that page.
    @discardableResult
    private func showProgressFYIBar(in app: XCUIApplication) -> XCUIElement {
        let bar = progressFYIBar(in: app)
        if app.scrollViews["progress.detail"].exists {
            workspaceBackButton(in: app).tap()
        } else if !bar.exists {
            let entry = app.buttons["inbox-progress"]
            showInboxElement(entry, in: app)
            entry.tap()
        }
        XCTAssertTrue(bar.waitForExistence(timeout: 5), app.debugDescription)
        return bar
    }

    private func showInboxElement(_ element: XCUIElement, in app: XCUIApplication) {
        if !element.isHittable {
            let sidebar = app.navigationBars.buttons.matching(identifier: "Show Sidebar").allElementsBoundByIndex
                .first { $0.isHittable }
            if sidebar != nil {
                revealInboxIfHidden(in: app)
            } else {
                let back = workspaceBackButton(in: app)
                if back.isHittable { back.tap() }
            }
        }
        XCTAssertTrue(element.waitForExistence(timeout: 5), app.debugDescription)
    }

    func testOtherFYIRowStillSwipesAfterSeenSubmission() {
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list"]
        app.launch()
        defer { app.terminate() }
        openFYIListIfNeeded(app)

        let list = app.collectionViews["fyi-list"]
        let garden = fyiHeading("Community garden", in: list)
        XCTAssertTrue(garden.waitForExistence(timeout: 5))
        garden.swipeLeft()
        let seen = app.buttons["Seen"].firstMatch
        XCTAssertTrue(seen.waitForExistence(timeout: 5))
        seen.tap()
        XCTAssertFalse(app.alerts["Mark all FYIs as seen?"].exists)

        let museum = fyiHeading("Museum hours", in: list)
        XCTAssertTrue(museum.waitForExistence(timeout: 5))
        museum.swipeLeft()
        XCTAssertTrue(seen.waitForExistence(timeout: 5))
    }

    // MARK: FYI thread groups

    func testFYIsFromOneThreadShareACardInPriorityAndPostedOrder() {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
        for appearance in ["light", "dark"] {
            let app = launchFYIThreads(appearance: appearance)
            let list = app.collectionViews["fyi-list"]
            // West trail leads on its unseen High FYI. Island ferry's seen
            // Urgent FYI doesn't count, so it ties the lone FYI at Normal and
            // leads it on its newer FYI.
            assertFYIGroups([["Detour map ready", "Footbridge closed"],
                             ["Ferry service restored", "Morning ferry canceled"],
                             ["Field guide printed"]], in: list, app: app)
            capture("\(isPad ? "ipad" : "iphone")-fyi-thread-groups-\(appearance == "dark" ? "dusk" : "light")", app)
            if appearance == "light" {
                app.buttons["fyi-sort"].tap()
                app.buttons["Posted"].tap()
                assertFYIGroups([["Ferry service restored", "Morning ferry canceled"],
                                 ["Detour map ready", "Footbridge closed"],
                                 ["Field guide printed"]], in: list, app: app)
                capture("\(isPad ? "ipad" : "iphone")-fyi-thread-groups-posted", app)
            }
            app.terminate()
        }
    }

    func testGroupedFYIsAcknowledgeAndOpenOneAtATime() {
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        let app = launchFYIThreads()
        defer { app.terminate() }
        let list = app.collectionViews["fyi-list"]
        XCTAssertTrue(fyiHeading("Footbridge closed", in: list).waitForExistence(timeout: 5), app.debugDescription)

        list.textViews.matching(NSPredicate(format: "label BEGINSWITH %@", "Use the west trail"))
            .firstMatch.swipeLeft()
        let acknowledge = app.buttons["Acknowledge"].firstMatch
        XCTAssertTrue(acknowledge.waitForExistence(timeout: 5), app.debugDescription)
        acknowledge.tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                             object: fyiHeading("Footbridge closed", in: list))
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 5), .completed, app.debugDescription)
        // Only that FYI leaves. Its thread's other FYI now stands alone at
        // Normal, behind Island ferry's newer FYI.
        assertFYIGroups([["Ferry service restored", "Morning ferry canceled"],
                         ["Detour map ready"],
                         ["Field guide printed"]], in: list, app: app)

        for title in ["Morning ferry canceled", "Ferry service restored"] {
            fyiHeading(title, in: list).tap()
            let heading = app.buttons["request-heading"]
            XCTAssertTrue(heading.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(heading.label.contains(title), "\(title) opens itself, not its group.")
            let back = app.navigationBars.buttons["FYIs"].firstMatch
            if back.exists { back.tap() }
            XCTAssertTrue(app.buttons["fyi-sort"].waitForExistence(timeout: 5), app.debugDescription)
        }
        XCTAssertTrue(fyiHeading("Detour map ready", in: list).exists)
    }

    private func launchFYIThreads(appearance: String = "light") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list", "--harklight-test-fyi-threads",
                               "--harklight-message-kind-acceptance"]
        app.launchEnvironment["HARKLIGHT_MESSAGE_KIND_TEST_APPEARANCE"] = appearance
        app.launch()
        openFYIListIfNeeded(app)
        return app
    }

    /// Checks the rows' order, and that FYIs in one group meet with no gap
    /// while each group stands apart from the next.
    private func assertFYIGroups(_ groups: [[String]], in list: XCUIElement, app: XCUIApplication) {
        let cells = groups.flatMap { $0 }.map { title in
            list.cells.containing(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        }
        XCTAssertTrue(cells[0].waitForExistence(timeout: 5), app.debugDescription)
        var index = 0
        for (groupIndex, group) in groups.enumerated() {
            for position in group.indices {
                let cell = cells[index]
                XCTAssertTrue(cell.exists, "\(group[position]) is listed.\n\(app.debugDescription)")
                if index > 0 {
                    let gap = cell.frame.minY - cells[index - 1].frame.maxY
                    if position > 0 {
                        XCTAssertEqual(gap, 0, accuracy: 1.5, "\(group[position]) shares its thread's card.")
                    } else {
                        XCTAssertGreaterThan(gap, 8, "Group \(groupIndex + 1) stands apart from the one above.")
                    }
                }
                index += 1
            }
        }
        XCTAssertEqual(list.cells.count, cells.count, app.debugDescription)
    }

    private func fyiGardenBody(in app: XCUIApplication) -> XCUIElement {
        app.collectionViews["fyi-list"].textViews.matching(NSPredicate(
            format: "label BEGINSWITH %@", "The community garden reopened")).firstMatch
    }

    private func openFYIListIfNeeded(_ app: XCUIApplication) {
        let sort = app.buttons["fyi-sort"]
        if sort.exists { return }
        revealInboxIfHidden(in: app)
        let digest = app.descendants(matching: .any)["inbox-fyi"].firstMatch
        if digest.waitForExistence(timeout: 5) {
            digest.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.2)).tap()
        }
        XCTAssertTrue(sort.waitForExistence(timeout: 5), app.debugDescription)
    }

    private func fyiHeading(_ title: String, in list: XCUIElement) -> XCUIElement {
        list.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    func testInboxAndSeenFYIHeadingsAnnounceTheirKinds() {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list", "--harklight-test-fyi-message-kinds",
                               "--harklight-test-fyi-garden-seen", "--harklight-test-fyi-tab-switch"]
        app.launch()
        defer { app.terminate() }
        openFYIListIfNeeded(app)
        let list = app.collectionViews["fyi-list"]
        let blocker = fyiHeading("Museum hours", in: list)
        XCTAssertTrue(blocker.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(blocker.label, "Museum hours, FYI, Blocker")
        XCTAssertTrue(app.buttons["Mark All Seen"].exists)

        if !isPad { workspaceBackButton(in: app).tap() }
        workspaceTab("Replied", in: app).tap()
        let seenFYIs = app.buttons["replied-fyi"]
        XCTAssertTrue(seenFYIs.waitForExistence(timeout: 5), app.debugDescription)
        if !isPad { seenFYIs.tap() }
        let success = fyiHeading("Community garden", in: list)
        XCTAssertTrue(success.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(success.label, "Community garden, FYI, Success")
        XCTAssertFalse(app.buttons["Mark All Seen"].exists)
    }

    func testProgressKindsAnnounceMetadataOnlyInProgress() {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
        for kind in ["Blocker", "Success"] {
            let app = XCUIApplication()
            app.launchArguments = ["--harklight-test-fyi-list", "--harklight-test-fyi-message-kinds",
                                   "--harklight-test-fyi-finished-progress"]
            if kind == "Success" { app.launchArguments.append("--harklight-test-fyi-progress-success") }
            app.launch()
            // The bar opens the detail, whose heading announces the kind.
            showProgressFYIBar(in: app).tap()
            assertTypedProgressDetail(in: app, kind: kind)

            capture("Typed Progress detail \(kind)", app)
            if !isPad {
                // Back from the bar's detail to the Progress page, then to the Inbox.
                showProgressFYIBar(in: app)
                workspaceBackButton(in: app).tap()
            }
            openFYIListIfNeeded(app)
            let list = app.collectionViews["fyi-list"]
            XCTAssertTrue(fyiHeading("Museum hours", in: list).waitForExistence(timeout: 5))
            XCTAssertFalse(fyiHeading("Progress with a Seen response", in: list).exists)
            app.terminate()
        }
    }

    private func assertTypedProgressDetail(in app: XCUIApplication, kind: String,
                                           file: StaticString = #filePath, line: UInt = #line) {
        let detail = app.scrollViews["progress.detail"]
        guard detail.waitForExistence(timeout: 5) else {
            return XCTFail(app.debugDescription, file: file, line: line)
        }
        let heading = detail.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Progress with a Seen response")).firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 5), file: file, line: line)
        XCTAssertEqual(heading.label, "Progress with a Seen response, Progress, \(kind)", file: file, line: line)
        let bar = detail.descendants(matching: .any).matching(
            NSPredicate(format: "label == %@ AND value == %@", "Progress", "100 percent")).firstMatch
        XCTAssertTrue(bar.exists, file: file, line: line)
        let pill = detail.buttons["copy-message-id"]
        XCTAssertTrue(pill.waitForExistence(timeout: 5), file: file, line: line)
        XCTAssertEqual(pill.value as? String, "progress-fyi", file: file, line: line)
        pill.tap()
        XCTAssertEqual(pill.value as? String, "Copied", file: file, line: line)
        XCTAssertTrue(app.buttons["request-seen-action"].exists, file: file, line: line)
    }

    func testMessageKindsUseLeadingIconsAndStayInAccessibilityLabels() {
        for appearance in ["light", "dark"] {
            let app = XCUIApplication()
            app.launchArguments = ["--reset-attention-fixture", "--harklight-samples",
                                  "--harklight-message-kind-acceptance"]
            app.launchEnvironment["HARKLIGHT_MESSAGE_KIND_TEST_APPEARANCE"] = appearance
            app.launch()
            revealInboxIfHidden(in: app)
            XCTAssertTrue(waitForInboxToolbar(in: app, timeout: 10), app.debugDescription)

            enterSearch("Release package", in: app)
            let success = app.descendants(matching: .any)["sample-message-kind-success"]
            XCTAssertTrue(success.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(success.label.contains("FYI"), success.label)
            XCTAssertTrue(success.label.contains("Success"), success.label)
            capture("Success Inbox \(appearance)", app)

            success.tap()
            let heading = app.buttons["request-heading"]
            XCTAssertTrue(heading.wait(for: \.label, toEqual: "Release package is ready, FYI, Success", timeout: 5),
                          heading.exists ? heading.label : app.debugDescription)
            XCTAssertTrue(heading.label.contains("FYI"), heading.label)
            XCTAssertTrue(heading.label.contains("Success"), heading.label)
            XCTAssertFalse(app.descendants(matching: .any)["message-metadata-badges"].exists)
            XCTAssertFalse(app.staticTexts["FYI"].exists)
            XCTAssertFalse(app.staticTexts["Success"].exists)
            XCTAssertTrue(app.buttons["request-seen-action"].exists)
            capture("Success detail \(appearance)", app)

            showList(app)
            enterSearch("A note for the studio journal", in: app)
            let blocker = app.descendants(matching: .any)["sample-note-0"]
            XCTAssertTrue(blocker.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(blocker.label.contains("Request"), blocker.label)
            XCTAssertTrue(blocker.label.contains("Blocker"), blocker.label)
            capture("Blocker Inbox \(appearance)", app)

            blocker.tap()
            XCTAssertTrue(heading.wait(for: \.label, toEqual: "A note for the studio journal?, Request, Blocker", timeout: 5),
                          heading.exists ? heading.label : app.debugDescription)
            XCTAssertTrue(heading.label.contains("Request"), heading.label)
            XCTAssertTrue(heading.label.contains("Blocker"), heading.label)
            XCTAssertFalse(app.descendants(matching: .any)["message-metadata-badges"].exists)
            XCTAssertFalse(app.staticTexts["Request"].exists)
            XCTAssertFalse(app.staticTexts["Blocker"].exists)
            XCTAssertTrue(app.buttons["Reply"].exists)
            capture("Blocker detail \(appearance)", app)

            showList(app)
            enterSearch("review moved to Thursday", in: app)
            let legacySeen = app.descendants(matching: .any)["sample-information-0"]
            XCTAssertTrue(legacySeen.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertFalse(legacySeen.label.contains("FYI"), legacySeen.label)
            legacySeen.tap()
            XCTAssertTrue(app.buttons["request-seen-action"].waitForExistence(timeout: 5))
            XCTAssertFalse(heading.label.contains("FYI"), heading.label)
            app.terminate()
        }
    }

    func testMessageDetailCopiesSelectedWord() {
        exerciseMessageCopy(selectWholeMessage: false)
    }

    func testMessageDetailCopiesWholeBody() {
        exerciseMessageCopy(selectWholeMessage: true)
    }

    private func exerciseMessageCopy(selectWholeMessage: Bool) {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples",
                               "--harklight-data-detector-acceptance"]
        app.launch()
        defer { app.terminate() }
        revealInboxIfHidden(in: app)
        XCTAssertTrue(waitForInboxToolbar(in: app, timeout: 10))
        enterSearch("Detector acceptance", in: app)
        let row = app.descendants(matching: .any)["sample-data-detector-acceptance"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.staticTexts["Detector acceptance"].tap()
        let body = app.textViews["request-message-body"]
        XCTAssertTrue(body.waitForExistence(timeout: 5))
        // Message bodies detect links, phone numbers, addresses and dates
        // (dataDetectorTypes = .all); the system menus are Apple's, so only presence is checked.
        for value in ["example.invalid/detector-acceptance", "415", "Infinite Loop", "November 4"] {
            let link = app.links.matching(NSPredicate(format: "label CONTAINS %@", value)).firstMatch
            XCTAssertTrue(link.waitForExistence(timeout: 5), "Detected \(value) in the message body.\n\(app.debugDescription)")
        }
        let baseline = selectWholeMessage ? "whole-message-baseline" : "selected-word-baseline"
        UIPasteboard.general.string = baseline
        XCTAssertEqual(UIPasteboard.general.string, baseline)
        body.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.025)).press(forDuration: 1)
        if selectWholeMessage {
            let selectAll = app.menuItems["Select All"]
            for _ in 0..<3 where !selectAll.exists {
                let next = app.buttons["Next Page"]
                guard next.exists else { break }
                next.tap()
            }
            XCTAssertTrue(selectAll.waitForExistence(timeout: 5), app.debugDescription)
            selectAll.tap()
        }
        let copy = app.menuItems["Copy"]
        XCTAssertTrue(copy.waitForExistence(timeout: 5), app.debugDescription)
        copy.tap()

        // Paste is a user action inside the source app, so iOS pasteboard
        // privacy does not require the background UI runner to read app data.
        app.buttons["Chat"].tap()
        let composer = app.textViews["sample-chat-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
        composer.tap()
        composer.press(forDuration: 1)
        let paste = app.menuItems["Paste"]
        XCTAssertTrue(paste.waitForExistence(timeout: 5), app.debugDescription)
        paste.tap()
        let expected = selectWholeMessage ? detectorVisibleBody : "Select"
        let pasted = expectation(for: NSPredicate(format: "value == %@", expected), evaluatedWith: composer)
        wait(for: [pasted], timeout: 5)
        XCTAssertEqual(composer.value as? String, expected)
        capture(selectWholeMessage ? "whole-message-copied-and-pasted" : "selected-word-copied-and-pasted", app)
        // Keep this a local unsent draft; never activate Send.
    }

    private var detectorVisibleBody: String {
        "Select this sentence to verify that copying remains available.\nhttps://example.invalid/detector-acceptance\n+1 (415) 555-0136\n1 Infinite Loop, Cupertino, CA 95014\nNovember 4, 2027 at 2:00 PM."
    }

    func testOrdinaryInboxHasNoExampleMessagesOrAddControl() {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture"]
        app.launch()
        revealInboxIfHidden(in: app)
        XCTAssertTrue(app.buttons["request-row-review-01"].waitForExistence(timeout: 10),
                      app.debugDescription)
        XCTAssertFalse(app.descendants(matching: .any)["sample-approval-0"].exists)
        openInboxSettings(in: app)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["Add example messages"].exists)
        XCTAssertFalse(app.staticTexts["Local examples"].exists)
    }

    func testOrdinaryInboxKeepsRequestsAlongsideTestFixtures() {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture"]
        app.launch()
        revealInboxIfHidden(in: app)
        let realRows = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'request-row-'"))
        XCTAssertTrue(realRows.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        let original = app.descendants(matching: .any)["request-row-review-01"]
        XCTAssertTrue(original.waitForExistence(timeout: 5), app.debugDescription)
        let originalID = original.identifier
        capture("ordinary-inbox-before-examples", app)
        original.tap()
        XCTAssertTrue(app.scrollViews["message-card-scroll"].waitForExistence(timeout: 5))
        let originalChoice = app.buttons["Cover A"]
        XCTAssertTrue(originalChoice.waitForExistence(timeout: 5), app.debugDescription)
        originalChoice.tap()
        XCTAssertTrue(originalChoice.isSelected)
        capture("ordinary-request-card", app)
        showList(app)
        let inboxTab = workspaceTab("Inbox", in: app)
        let repliedTab = workspaceTab("Replied", in: app)
        XCTAssertTrue(inboxTab.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(original.exists,
                      "An unsent choice remains in Inbox.")
        repliedTab.tap()
        XCTAssertFalse(original.waitForExistence(timeout: 1),
                       "An unsent choice does not appear in Replied.")
        inboxTab.tap()
        original.tap()
        XCTAssertTrue(app.buttons["Cover A"].isSelected,
                      "The unsent choice survives leaving the detail.")
        let finish = app.buttons["request-finish"]
        XCTAssertTrue(finish.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(finish.isEnabled, app.debugDescription)
        let listVisibleAlongsideDetail = listVisibleBesideDetail(in: app)
        let detail = app.scrollViews["message-card-scroll"]
        finish.tap()
        if listVisibleAlongsideDetail {
            XCTAssertTrue(detail.waitForExistence(timeout: 5),
                          "Submitting in two-pane presentation keeps the detail visible.")
        } else {
            XCTAssertTrue(detail.waitForNonExistence(timeout: 5),
                          "Submitting returns the single-pane detail to the list before confirmation.")
            XCTAssertTrue(inboxTab.isSelected, app.debugDescription)
        }
        showList(app)
        XCTAssertTrue(inboxTab.isSelected,
                      "Submitting an Inbox response keeps the Inbox tab selected.")
        XCTAssertFalse(original.waitForExistence(timeout: 2),
                       "A submitted response leaves the Inbox list.")
        capture("choice-response-leaves-inbox-selected", app)
        repliedTab.tap()
        XCTAssertTrue(repliedTab.isSelected, app.debugDescription)
        XCTAssertTrue(original.waitForExistence(timeout: 5),
                      "A submitted answer appears in Replied after the user switches tabs.")
        XCTAssertTrue(original.label.contains("Waiting for a reply"),
                      "The submitted answer shows it is still sending until its outcome is confirmed. Row label: \(original.label)")
        capture("choice-response-in-replied", app)
        // The removed Settings action used to add examples only after the ordinary
        // request flow. Reopen the persisted fixture with test-only examples now.
        app.terminate()
        app.launchArguments = ["--attention-fixture", "--harklight-samples"]
        app.launch()
        XCTAssertTrue(workspaceTab("Inbox", in: app).waitForExistence(timeout: 10),
                      app.debugDescription)
        let row = app.descendants(matching: .any)["sample-approval-0"]
        // Test fixtures remain in Inbox, so leave the submitted request's Replied tab first.
        workspaceTab("Inbox", in: app).tap()
        enterSearch("Archive", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        capture("ordinary-inbox-with-examples", app)
        row.tap()
        let keep = app.buttons.containing(.staticText, identifier: "Keep here").firstMatch
        XCTAssertTrue(keep.waitForExistence(timeout: 5))
        keep.tap()
        app.descendants(matching: .any)["sample-finish"].tap()
        XCTAssertTrue(app.staticTexts["Answered locally · nothing sent"].waitForExistence(timeout: 5))
        capture("ordinary-example-card", app)
        showList(app)
        clearSearch(in: app)
        selectMessageTab("Replied", in: app)
        XCTAssertTrue(original.exists, app.debugDescription)
        XCTAssertTrue(original.label.contains("Waiting for a reply"),
                      "The submitted ordinary answer is still sending after relaunch and local example actions. Row label: \(original.label)")
        original.tap()
        XCTAssertTrue(app.scrollViews["message-card-scroll"].waitForExistence(timeout: 5))
        // The persisted submission still shows its send state in place: the
        // check spins and the answers step back, with no Pending card.
        let sending = app.buttons["request-finish"]
        XCTAssertTrue(sending.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(sending.label, "Sending",
                       "The persisted ordinary submission keeps sending after local example actions.")
        XCTAssertFalse(app.descendants(matching: .any)["request-pending-answer-status"].exists)
        // The sent choice carries the sending spinner, so its label ends with the choice.
        for answer in ["Cover A", "Cover B", "Send a note"] {
            let button = app.buttons.matching(NSPredicate(format: "label ENDSWITH %@", answer)).firstMatch
            guard button.exists else { continue }
            XCTAssertFalse(button.isEnabled,
                           "While sending, the answers step back.")
        }
        capture("ordinary-request-after-example", app)
    }

    func testSubmittedRequestHistoryRemainsWhileLocalExamplesAreUsed() {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples"]
        app.launch()
        revealInboxIfHidden(in: app)

        let original = app.descendants(matching: .any)["request-row-review-01"]
        XCTAssertTrue(original.waitForExistence(timeout: 10), app.debugDescription)
        original.tap()
        let choice = app.buttons["Cover A"]
        XCTAssertTrue(choice.waitForExistence(timeout: 5), app.debugDescription)
        choice.tap()
        XCTAssertTrue(choice.isSelected)
        let finish = app.buttons["request-finish"]
        XCTAssertTrue(finish.isEnabled, app.debugDescription)
        finish.tap()

        showList(app)
        selectMessageTab("Replied", in: app)
        XCTAssertTrue(original.waitForExistence(timeout: 5),
                      "The submitted ordinary request appears in Replied.")
        XCTAssertTrue(original.label.contains("Waiting for a reply"),
                      "Its answer shows it is still sending until an outcome arrives. Row label: \(original.label)")

        selectMessageTab("Inbox", in: app)
        enterSearch("Archive", in: app)
        let example = app.descendants(matching: .any)["sample-approval-0"]
        XCTAssertTrue(example.waitForExistence(timeout: 5), app.debugDescription)
        example.tap()
        let keep = app.buttons.containing(.staticText, identifier: "Keep here").firstMatch
        XCTAssertTrue(keep.waitForExistence(timeout: 5), app.debugDescription)
        keep.tap()
        app.descendants(matching: .any)["sample-finish"].tap()
        XCTAssertTrue(app.staticTexts["Answered locally · nothing sent"].waitForExistence(timeout: 5),
                      app.debugDescription)

        showList(app)
        clearSearch(in: app)
        selectMessageTab("Replied", in: app)
        XCTAssertTrue(original.waitForExistence(timeout: 5),
                      "Using a local example does not remove the ordinary answer history.")
        original.tap()
        XCTAssertTrue(app.scrollViews["message-card-scroll"].waitForExistence(timeout: 5),
                      app.debugDescription)
        // A sent choice is shown as its answer card while it sends.
        let sendingCard = app.descendants(matching: .any)["request-answer-sending"]
        let submitted = sendingCard.staticTexts["request-account-answer"]
        XCTAssertTrue(submitted.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(submitted.label, "Cover A",
                       "The submitted ordinary answer remains visible after the local example.")
    }

    func testNoCommentIsAnUnsentLastChoiceOnMultipleChoiceRequest() {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture"]
        app.launch()
        revealInboxIfHidden(in: app)
        XCTAssertTrue(waitForInboxToolbar(in: app, timeout: 10))

        let row = app.descendants(matching: .any)["request-row-review-01"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()
        let answerScroll = app.scrollViews["message-card-scroll"]
        XCTAssertTrue(answerScroll.waitForExistence(timeout: 5), app.debugDescription)
        let noComment = app.buttons["request-no-comment"]
        XCTAssertTrue(noComment.waitForExistence(timeout: 5), app.debugDescription)
        answerScroll.swipeUp()
        let lastOrdinaryChoice = app.buttons["Send a note"]
        XCTAssertTrue(lastOrdinaryChoice.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertGreaterThan(noComment.frame.minY, lastOrdinaryChoice.frame.maxY,
                             "No comment follows every ordinary multiple-choice answer.")
        capture("multiple-choice-no-comment-last", app)

        noComment.tap()
        XCTAssertTrue(noComment.isSelected, "No comment is selected as an ordinary answer.")
        XCTAssertFalse(app.staticTexts["request-receipt-evidence"].exists,
                       "Selecting No comment does not send it.")
        capture("multiple-choice-no-comment-selected-unsent", app)
        showList(app)
        XCTAssertTrue(workspaceTab("Inbox", in: app).isSelected)
        XCTAssertTrue(row.waitForExistence(timeout: 5),
                      "The unsent No comment selection remains in Inbox.")
        let repliedTab = workspaceTab("Replied", in: app)
        repliedTab.tap()
        XCTAssertFalse(row.waitForExistence(timeout: 1),
                       "The unsent No comment selection does not appear in Replied.")
        workspaceTab("Inbox", in: app).tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()
        XCTAssertTrue(app.buttons["request-no-comment"].isSelected,
                      "The No comment selection survives leaving the detail.")
        let submit = app.buttons["request-finish"]
        XCTAssertTrue(submit.isEnabled, app.debugDescription)
        let listVisibleAlongsideDetail = listVisibleBesideDetail(in: app)
        let detail = app.scrollViews["message-card-scroll"]
        submit.tap()
        if listVisibleAlongsideDetail {
            XCTAssertTrue(detail.waitForExistence(timeout: 5),
                          "Submitting No comment in two-pane presentation keeps the detail visible.")
        } else {
            XCTAssertTrue(detail.waitForNonExistence(timeout: 5),
                          "Submitting No comment returns a single-pane detail to the list immediately.")
        }
        showList(app)
        XCTAssertTrue(workspaceTab("Inbox", in: app).isSelected,
                      "Submitting No comment keeps the Inbox tab selected.")
        XCTAssertFalse(row.waitForExistence(timeout: 2),
                       "The submitted No comment leaves the Inbox list.")
        capture("no-comment-response-leaves-inbox-selected", app)
        XCTAssertTrue(repliedTab.waitForExistence(timeout: 5), app.debugDescription)
        selectMessageTab("Replied", in: app)
        XCTAssertTrue(repliedTab.isSelected,
                      "Only the user's tab change moves from Inbox to Replied.")
        XCTAssertTrue(row.waitForExistence(timeout: 5),
                      "The submitted No comment appears in Replied.")
        capture("no-comment-response-in-replied", app)
        row.swipeLeft()
        XCTAssertFalse(app.buttons["inbox-no-comment"].exists,
                       "Replied rows have no swipe action.")
    }

    private func selectMessageTab(_ title: String, in app: XCUIApplication,
                                  file: StaticString = #filePath, line: UInt = #line) {
        let closeSearch = app.buttons.matching(NSPredicate(format: "label ==[c] %@", "close")).firstMatch
        if closeSearch.exists { closeSearch.tap() }
        // Inbox and Replied switch in the list column's own toolbar.
        revealInboxIfHidden(in: app, file: file, line: line)

        let destination = workspaceTab(title, in: app)
        XCTAssertTrue(destination.waitForExistence(timeout: 5), app.debugDescription,
                      file: file, line: line)
        if !destination.isSelected { destination.tap() }
    }

    private func assertListSearchAvailable(_ app: XCUIApplication, file: StaticString = #filePath,
                                        line: UInt = #line) {
        let field = workspaceSearchField(in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 5),
                      app.debugDescription, file: file, line: line)
    }

    private func showList(_ app: XCUIApplication) {
        let card = app.scrollViews["message-card-scroll"]
        if card.exists {
            let back = workspaceBackButton(in: app)
            if back.exists && back.isHittable { back.tap() }
        }
        // A split whose selection closed (or that never had one) can hide
        // its sidebar again; open it natively where the list is not shown.
        revealInboxIfHidden(in: app)
        // Back returns to the list; search is a separate tab now.
        XCTAssertTrue(app.collectionViews.firstMatch.waitForExistence(timeout: 5),
                      app.debugDescription)
    }

    private func enterSearch(_ query: String, in app: XCUIApplication) {
        XCTAssertTrue(workspaceSearchField(in: app).waitForExistence(timeout: 5), app.debugDescription)
        // Clearing can fold a minimized search back into its Search button
        // (the iPad sidebar), so look the field up again afterwards.
        clearWorkspaceSearchText(in: app)
        let field = workspaceSearchField(in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 5), app.debugDescription)
        field.tap()
        field.typeText(query + "\n")
    }

    private func clearSearch(in app: XCUIApplication) {
        clearWorkspaceSearchText(in: app)
        // Search is its own tab; leaving it returns to the list it searched.
        leaveWorkspaceSearch(in: app)
    }

    private func seenSwipeAction(in app: XCUIApplication) -> XCUIElement? {
        let action = app.buttons["inbox-mark-seen"]
        return action.exists ? action : nil
    }

    func testAnswerRequestSwipeOffersNoComment() {
        let app = XCUIApplication()
        app.launchArguments = ["--attention-fixture", "--harklight-samples"]
        app.launch()
        revealInboxIfHidden(in: app)
        XCTAssertTrue(waitForInboxToolbar(in: app, timeout: 10))

        enterSearch("Archive", in: app)
        let ordinary = app.descendants(matching: .any)["sample-approval-0"]
        XCTAssertTrue(ordinary.waitForExistence(timeout: 5), app.debugDescription)
        ordinary.swipeLeft()
        let noComment = app.buttons["inbox-no-comment"]
        XCTAssertTrue(noComment.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(noComment.label, "No comment")
        capture("inbox-swipe-no-comment-revealed", app)
        noComment.tap()
        XCTAssertFalse(ordinary.waitForExistence(timeout: 5),
                       "The row action sends No comment and removes the request from Inbox.")

        clearSearch(in: app)
        enterSearch("Which approach", in: app)
        let replyOnly = app.descendants(matching: .any)["sample-textChoice-0"]
        XCTAssertTrue(replyOnly.waitForExistence(timeout: 5), app.debugDescription)
        replyOnly.swipeRight()
        XCTAssertTrue(noComment.waitForExistence(timeout: 5),
                      "The same No comment action is available from the opposite swipe edge.")
        XCTAssertEqual(noComment.label, "No comment")
        capture("inbox-swipe-no-comment-opposite-edge", app)
    }

    func testNoCommentIsAvailableForReplyOnlyRequests() {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples"]
        app.launch()
        revealInboxIfHidden(in: app)
        XCTAssertTrue(waitForInboxToolbar(in: app, timeout: 10))

        enterSearch("A note for", in: app)
        let row = app.descendants(matching: .any)["sample-note-0"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()
        let noComment = app.buttons["request-no-comment"]
        XCTAssertTrue(noComment.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(noComment.isEnabled, app.debugDescription)
        XCTAssertFalse(noComment.isSelected, app.debugDescription)
        let replyChoice = app.buttons["Reply"]
        XCTAssertTrue(replyChoice.exists, "A text-only request offers its Reply choice.")
        XCTAssertGreaterThan(noComment.frame.minY, replyChoice.frame.maxY,
                             "No comment is listed after the Reply choice.")
        replyChoice.tap()
        let replyEditor = app.descendants(matching: .any)["request-compatibility-reply-response"]
        XCTAssertTrue(replyEditor.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5),
                      "Selecting a text-only Reply focuses its embedded editor.")
        replyEditor.typeText("Draft stays saved.")
        XCTAssertEqual(replyEditor.value as? String, "Draft stays saved.")
        let messageCardScroll = app.scrollViews["message-card-scroll"]
        XCTAssertTrue(messageCardScroll.exists, app.debugDescription)
        messageCardScroll.swipeUp()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5),
                      "Scrolling to No comment keeps the Reply keyboard open.")
        XCTAssertTrue(noComment.isHittable,
                      "No comment remains reachable after scrolling its message card.")
        capture("reply-only-no-comment-available", app)

        noComment.tap()
        XCTAssertTrue(noComment.isSelected, "No comment is selected as an answer.")
        XCTAssertEqual(noComment.value as? String, "Selected")
        XCTAssertFalse(app.descendants(matching: .any)["request-local-no-comment-status"].exists,
                       "Selecting No comment does not submit it.")
        capture("reply-only-no-comment-selected", app)

        showList(app)
        clearSearch(in: app)
        let inboxTab = workspaceTab("Inbox", in: app)
        let repliedTab = workspaceTab("Replied", in: app)
        XCTAssertTrue(inboxTab.waitForExistence(timeout: 5), app.debugDescription)
        assertListSearchAvailable(app)
        enterSearch("A note for", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        clearSearch(in: app)
        selectMessageTab("Replied", in: app)
        enterSearch("A note for", in: app)
        XCTAssertFalse(row.waitForExistence(timeout: 1),
                       "An unsent No comment selection does not appear in Replied.")
        clearSearch(in: app)
    }

    /// Continues the reply-only No comment flow from a saved draft and an unsent
    /// No comment selection, so each test stays well inside the execution allowance.
    func testSelectedNoCommentSurvivesReopeningAndSubmitsToReplied() {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples"]
        app.launch()
        revealInboxIfHidden(in: app)
        XCTAssertTrue(waitForInboxToolbar(in: app, timeout: 10))

        enterSearch("A note for", in: app)
        let row = app.descendants(matching: .any)["sample-note-0"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()
        let noComment = app.buttons["request-no-comment"]
        XCTAssertTrue(noComment.waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["Reply"].tap()
        let replyEditor = app.descendants(matching: .any)["request-compatibility-reply-response"]
        XCTAssertTrue(replyEditor.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        replyEditor.typeText("Draft stays saved.")
        app.scrollViews["message-card-scroll"].swipeUp()
        noComment.tap()
        XCTAssertTrue(noComment.isSelected, app.debugDescription)
        showList(app)
        clearSearch(in: app)
        selectMessageTab("Replied", in: app)
        enterSearch("A note for", in: app)
        XCTAssertFalse(row.waitForExistence(timeout: 1),
                       "An unsent No comment selection does not appear in Replied.")
        clearSearch(in: app)
        selectMessageTab("Inbox", in: app)
        enterSearch("A note for", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()
        XCTAssertTrue(app.buttons["request-no-comment"].isSelected,
                      "The selected No comment answer survives leaving the detail.")
        let replySummary = app.buttons["request-compatibility-reply-reply"]
        XCTAssertTrue(replySummary.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(replySummary.label.contains("Draft stays saved."),
                      "The same unsent Reply draft remains saved after reopening the detail.")
        app.buttons["sample-finish"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["request-local-no-comment-status"]
            .waitForExistence(timeout: 5), app.debugDescription)
        showList(app)
        clearSearch(in: app)
        assertListSearchAvailable(app)
        enterSearch("A note for", in: app)
        XCTAssertFalse(row.waitForExistence(timeout: 1),
                       "A submitted No comment leaves the Inbox.")
        clearSearch(in: app)
        selectMessageTab("Replied", in: app)
        enterSearch("A note for", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 5),
                      "The submitted No comment appears in Replied.\n\(app.debugDescription)")
        row.swipeLeft()
        XCTAssertFalse(app.buttons["inbox-no-comment"].exists,
                       "Replied rows have no swipe action.")
    }

    func testRecoveryWarningStaysAvailableWithoutCoveringToolbarActions() {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples",
                               "--harklight-test-recovery-status"]
        app.launch()
        revealInboxIfHidden(in: app)
        let inbox = workspaceTab("Inbox", in: app)
        let replied = workspaceTab("Replied", in: app)
        let message = app.staticTexts.containing(
            NSPredicate(format: "identifier == %@ AND label CONTAINS %@",
                        "inbox-warning-message", "Could not verify notification")).firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["inbox-warning-button"].exists)
        XCTAssertTrue(inbox.isSelected)
        // The warning leaves Settings (or the iPad sidebar's More that holds it) uncovered.
        XCTAssertTrue(waitForInboxToolbar(in: app), app.debugDescription)
        XCTAssertTrue(inboxTopBarSettingsControl(in: app).isHittable, app.debugDescription)
        openInboxSettings(in: app)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()

        selectMessageTab("Replied", in: app)
        XCTAssertTrue(replied.isSelected)
        selectMessageTab("Inbox", in: app)
        XCTAssertTrue(inbox.isSelected)
        XCTAssertTrue(message.isHittable)
    }

    func testUnsupportedNoCommentControlStaysVisibleAndCanBeRetried() {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples",
                               "--test-no-comment-unsupported"]
        app.launch()
        revealInboxIfHidden(in: app)
        XCTAssertTrue(waitForInboxToolbar(in: app, timeout: 10))

        enterSearch("A note for", in: app)
        let row = app.descendants(matching: .any)["sample-note-0"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()

        let noComment = app.buttons["request-no-comment"]
        XCTAssertTrue(noComment.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(noComment.isHittable, app.debugDescription)
        XCTAssertTrue(noComment.isEnabled,
                      "An explicit No comment failure must leave the same choice available for retry.")
        capture("reply-only-no-comment-retry", app)
    }

    func testSeenActionFromEitherSwipeEdgeMovesTheMessageToReplied() {
        let app = XCUIApplication()
        app.launchArguments = ["--attention-fixture", "--harklight-samples"]
        app.launch()
        revealInboxIfHidden(in: app)
        XCTAssertTrue(waitForInboxToolbar(in: app, timeout: 10))

        enterSearch("Thursday", in: app)
        let informational = app.descendants(matching: .any)["sample-information-0"]
        XCTAssertTrue(informational.waitForExistence(timeout: 5), app.debugDescription)
        informational.swipeLeft()
        let seenActionAppeared = NSPredicate { _, _ in
            self.seenSwipeAction(in: app) != nil
        }
        let actionExpectation = XCTNSPredicateExpectation(predicate: seenActionAppeared, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [actionExpectation], timeout: 5), .completed, app.debugDescription)
        guard let markSeen = seenSwipeAction(in: app) else {
            XCTFail(app.debugDescription)
            return
        }
        XCTAssertEqual(markSeen.label, "Seen")
        capture("inbox-swipe-seen-revealed", app)
        // Revealing the action does not mark the message.
        XCTAssertTrue(informational.exists, "Swiping alone leaves the message in Inbox")
        markSeen.tap()
        let leftInbox = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: informational)
        wait(for: [leftInbox], timeout: 5)
        clearSearch(in: app)

        let repliedTab = workspaceTab("Replied", in: app)
        selectMessageTab("Replied", in: app)
        XCTAssertTrue(informational.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(informational.label.contains("Seen selected locally"), informational.label)
        informational.swipeLeft()
        XCTAssertFalse(app.buttons["inbox-mark-seen"].exists,
                       "Replied rows have no Seen swipe action.")
        XCTAssertFalse(app.descendants(matching: .any)["sample-approval-0"].exists, "An untouched request remains in Inbox")
        capture("seen-message-in-replied-tab", app)

        workspaceTab("Inbox", in: app).tap()
        enterSearch("nearly full", in: app)
        let warning = app.descendants(matching: .any)["sample-warning-0"]
        XCTAssertTrue(warning.waitForExistence(timeout: 5), app.debugDescription)
        warning.swipeRight()
        let rightEdgeSeen = NSPredicate { _, _ in self.seenSwipeAction(in: app) != nil }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: rightEdgeSeen, object: nil)],
                                        timeout: 5), .completed, app.debugDescription)
        XCTAssertEqual(seenSwipeAction(in: app)?.label, "Seen")
        seenSwipeAction(in: app)?.tap()
        XCTAssertFalse(warning.waitForExistence(timeout: 5),
                       "The same Seen action on the opposite edge moves the message out of Inbox.")
    }

    func testBodySeenActionKeepsSearchSelectedAndToolbarSeenAvailable() {
        let app = XCUIApplication()
        app.launchArguments = ["--attention-fixture", "--harklight-samples"]
        app.launch()
        revealInboxIfHidden(in: app)
        XCTAssertTrue(waitForInboxToolbar(in: app, timeout: 10))
        enterSearch("Thursday", in: app)
        let row = app.descendants(matching: .any)["sample-information-0"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()

        let bodySeen = app.buttons["request-seen-action"]
        let toolbarSeen = app.buttons["request-finish-seen"]
        XCTAssertTrue(bodySeen.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(toolbarSeen.exists, app.debugDescription)
        XCTAssertEqual(app.buttons.matching(identifier: "request-seen-action").count, 1)
        XCTAssertEqual(app.buttons.matching(identifier: "request-finish-seen").count, 1)
        capture("seen-detail-with-body-and-toolbar-actions", app)
        let listVisibleAlongsideDetail = listVisibleBesideDetail(in: app)
        let detail = app.scrollViews["message-card-scroll"]
        bodySeen.tap()
        if listVisibleAlongsideDetail {
            XCTAssertTrue(detail.waitForExistence(timeout: 5),
                          "When the list and detail are both visible, confirmed Seen keeps the detail selected.")
            XCTAssertTrue(app.buttons["request-seen-action"].waitForNonExistence(timeout: 5),
                          app.debugDescription)
            XCTAssertFalse(app.buttons["request-finish-seen"].exists,
                           "A seen item carries no mark: the toolbar Seen action goes away.")
            XCTAssertFalse(app.descendants(matching: .any)["request-seen-confirmation"].exists)
        } else {
            XCTAssertTrue(detail.waitForNonExistence(timeout: 5),
                          "In a single-pane presentation, confirmed Seen returns to the list.")
        }
        capture("seen-response-after-confirmation", app)

        showList(app)
        assertListSearchAvailable(app)
        XCTAssertFalse(row.waitForExistence(timeout: 2),
                       "The Seen response leaves the current Inbox Search results.")
        capture("seen-response-leaves-search-results", app)
        selectMessageTab("Replied", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 5),
                      "The Seen response appears in Replied after the user switches tabs.")
        capture("seen-response-in-replied", app)
    }

    func testReplyChoiceKeepsDraftAcrossChatNavigationAndSend() {
        let app = XCUIApplication()
        app.launchArguments = ["--attention-fixture", "--harklight-samples"]
        app.launch()
        revealInboxIfHidden(in: app)
        XCTAssertTrue(waitForInboxToolbar(in: app, timeout: 10))
        enterSearch("Which approach", in: app)
        let row = app.descendants(matching: .any)["sample-textChoice-0"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()

        let replyChoice = app.buttons.containing(.staticText, identifier: "Your own answer").firstMatch
        XCTAssertTrue(replyChoice.waitForExistence(timeout: 5), app.debugDescription)
        replyChoice.tap()
        let editor = app.textViews.matching(identifier: "request-input-answer-response").firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5), app.debugDescription)
        let editorCard = app.descendants(matching: .any)["request-input-answer-response-card"].firstMatch
        XCTAssertTrue(editorCard.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertGreaterThanOrEqual(editor.frame.minX, editorCard.frame.minX)
        XCTAssertGreaterThanOrEqual(editor.frame.minY, editorCard.frame.minY)
        XCTAssertLessThanOrEqual(editor.frame.maxX, editorCard.frame.maxX)
        XCTAssertLessThanOrEqual(editor.frame.maxY, editorCard.frame.maxY,
                                 "The reply field is inside its selected choice border.")
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "Selecting Reply focuses its editor.")
        capture("reply-editor-inline", app)
        capture("reply-choice-note-empty", app)
        editor.typeText("Keep the smaller first step.")
        capture("reply-choice-note-typed", app)
        let chat = app.buttons["Chat"]
        XCTAssertTrue(chat.exists,
                      "Replying does not remove Chat from the message screen.")
        capture("reply-draft-before-chat-navigation", app)

        showList(app)
        clearSearch(in: app)
        let inboxTab = workspaceTab("Inbox", in: app)
        let repliedTab = workspaceTab("Replied", in: app)
        assertListSearchAvailable(app)
        enterSearch("Which approach", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 5),
                      "A typed but unsent reply stays in Inbox.")
        clearSearch(in: app)
        selectMessageTab("Replied", in: app)
        enterSearch("Which approach", in: app)
        XCTAssertFalse(row.waitForExistence(timeout: 1),
                       "A typed but unsent reply does not appear in Replied.")
        clearSearch(in: app)
        selectMessageTab("Inbox", in: app)
        enterSearch("Which approach", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(editor.value as? String, "Keep the smaller first step.")
        let reopenedEditorCard = app.descendants(matching: .any)[
            "request-input-answer-response-card"].firstMatch
        XCTAssertTrue(reopenedEditorCard.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertGreaterThanOrEqual(editor.frame.minX, reopenedEditorCard.frame.minX)
        XCTAssertGreaterThanOrEqual(editor.frame.minY, reopenedEditorCard.frame.minY)
        XCTAssertLessThanOrEqual(editor.frame.maxX, reopenedEditorCard.frame.maxX)
        XCTAssertLessThanOrEqual(editor.frame.maxY, reopenedEditorCard.frame.maxY,
                                 "Returning to the request keeps the reply field in its selected choice.")
        editor.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5),
                      "The inline reply field can be focused again after navigation.")
        XCTAssertGreaterThan(editor.frame.height, 0)
        capture("reply-editor-reopened", app)
        let card = app.scrollViews["message-card-scroll"]
        card.swipeDown()
        XCTAssertFalse(keyboard.waitForExistence(timeout: 1.5),
                       "A downward swipe on the message content dismisses the reply keyboard.")
        XCTAssertTrue(editor.exists, "Interactive dismissal keeps the reply editor open.")
        XCTAssertEqual(editor.value as? String, "Keep the smaller first step.",
                       "Interactive dismissal preserves the unsent reply draft.")
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(chat.isHittable, "Chat is reachable after dismissing the keyboard.")
        chat.tap()
        let chatComposer = app.textViews["sample-chat-composer"]
        XCTAssertTrue(chatComposer.waitForExistence(timeout: 5), app.debugDescription)
        capture("reply-draft-chat-open", app)
        dismissReplyChatPresentation(app, chatComposer)
        XCTAssertTrue(chatComposer.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(editor.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(editor.value as? String, "Keep the smaller first step.",
                       "Opening and dismissing Chat preserves the unsent reply draft.")
        capture("reply-draft-after-chat-dismissal", app)
        editor.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5),
                      "The reply editor can be focused again after interactive dismissal.")
        app.descendants(matching: .any)["sample-finish"].tap()
        card.swipeDown()
        XCTAssertFalse(keyboard.waitForExistence(timeout: 1.5),
                       "Dismiss the reply keyboard before using the stock Chat control.")
        XCTAssertTrue(chat.isHittable,
                      "Chat remains available after the reply is accepted and the keyboard is dismissed.")
        capture("text-response-submitted", app)
        showList(app)
        assertListSearchAvailable(app)
        XCTAssertFalse(row.waitForExistence(timeout: 2),
                       "A submitted text reply leaves the current Inbox Search results.")
        capture("text-response-leaves-search-results", app)
        selectMessageTab("Replied", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 5),
                      "The text response appears in Replied after the user switches tabs.")
        capture("text-response-in-replied", app)
    }

    func testInlineReplyEditorKeepsLongDraftInsideSelectedChoice() {
        let app = XCUIApplication()
        app.launchArguments = ["--attention-fixture", "--harklight-samples"]
        app.launch()
        revealInboxIfHidden(in: app)
        XCTAssertTrue(waitForInboxToolbar(in: app, timeout: 10))
        enterSearch("Which approach", in: app)
        let row = app.descendants(matching: .any)["sample-textChoice-0"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()

        let replyChoice = app.buttons.containing(.staticText, identifier: "Your own answer").firstMatch
        XCTAssertTrue(replyChoice.waitForExistence(timeout: 5), app.debugDescription)
        replyChoice.tap()
        let editor = app.textViews["request-input-answer-response"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        let editorCard = app.descendants(matching: .any)["request-input-answer-response-card"].firstMatch
        XCTAssertTrue(editorCard.waitForExistence(timeout: 5), app.debugDescription)

        let longDraft = (1...48).map { "Reply line \($0) keeps growing across the field." }
            .joined(separator: " ")
        editor.typeText(longDraft)
        capture("reply-editor-inline-long-draft", app)

        let retainedText = editor.value as? String ?? ""
        XCTAssertTrue(retainedText.contains("Reply line 48"),
                      "The full reply remains available in the inline field.")
        XCTAssertGreaterThanOrEqual(editor.frame.minX, editorCard.frame.minX)
        XCTAssertGreaterThanOrEqual(editor.frame.minY, editorCard.frame.minY)
        XCTAssertLessThanOrEqual(editor.frame.maxX, editorCard.frame.maxX)
        XCTAssertLessThanOrEqual(editor.frame.maxY, editorCard.frame.maxY,
                                 "The expanded reply field stays inside its selected choice.")
    }

    // The designed-control screenshots are split by message kind so each test
    // stays well inside the execution allowance. Together they cover every kind
    // in the original order, then the sample chat composer and thread.
    func testDesignedControlsAndComponentScreenshotsTextPictureInstructions() {
        designedControlsAndComponentScreenshots(["textChoice", "pictureChoice", "instructions"])
    }

    func testDesignedControlsAndComponentScreenshotsReviewMultipleValue() {
        designedControlsAndComponentScreenshots(["review", "multipleChoice", "value"])
    }

    func testDesignedControlsAndComponentScreenshotsPointColorSound() {
        designedControlsAndComponentScreenshots(["point", "colorChoice", "soundChoice"])
    }

    func testDesignedControlsAndComponentScreenshotsNoticesAndChat() {
        designedControlsAndComponentScreenshots(["error", "warning", "information", "completed"], thenChat: true)
    }

    private func designedControlsAndComponentScreenshots(_ kinds: [String], thenChat: Bool = false) {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples", "--harklight-ui-diagnostics"]
        app.launch()
        revealInboxIfHidden(in: app)
        XCTAssertTrue(waitForInboxToolbar(in: app, timeout: 10))
        for kind in kinds {
            showList(app)
            clearSearch(in: app)
            let closeSearch = app.buttons.matching(NSPredicate(format: "label ==[c] %@", "close")).firstMatch
            if closeSearch.exists && closeSearch.isHittable { closeSearch.tap() }
            let inboxTab = workspaceTab("Inbox", in: app)
            let repliedTab = workspaceTab("Replied", in: app)
            XCTAssertTrue(inboxTab.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(repliedTab.exists, app.debugDescription)
            if !inboxTab.isSelected { inboxTab.tap() }
            // Search the fictional sender/title so the selected type is reachable
            // through normal navigation without a test-only destination.
            let query: String = switch kind {
            case "textChoice": "Which approach"
            case "pictureChoice": "Which cover"
            case "instructions": "Prepare the studio display"
            case "review": "welcome"
            case "multipleChoice": "update go"
            case "value": "how long"
            case "point": "title go"
            case "colorChoice": "Accent"
            case "soundChoice": "sound"
            case "error": "could not"
            case "warning": "nearly full"
            case "information": "Thursday"
            default: "journal is ready"
            }
            enterSearch(query, in: app)
            let row = app.descendants(matching: .any)["sample-\(kind)-0"]
            let found = row.waitForExistence(timeout: 5)
            if kind == "review" || !found { recordDiagnostics("search-\(kind)", app) }
            XCTAssertTrue(found, app.debugDescription)
            if kind == "value" {
                clearSearch(in: app)
                selectMessageTab("Inbox", in: app)
                XCTAssertTrue(inboxTab.isSelected)
                selectMessageTab("Replied", in: app)
                XCTAssertTrue(repliedTab.isSelected,
                              "The unsent reply is checked in the Replied tab.")
                enterSearch(query, in: app)
                XCTAssertFalse(row.waitForExistence(timeout: 1),
                               "A prefilled but unsent reply stays in Inbox.")
                clearSearch(in: app)
                selectMessageTab("Inbox", in: app)
                XCTAssertTrue(inboxTab.isSelected)
                enterSearch(query, in: app)
                XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
            }
            let listContainer = app.scrollViews.firstMatch.exists
                ? app.scrollViews.firstMatch : app.collectionViews.firstMatch
            XCTAssertTrue(listContainer.exists, app.debugDescription)
            reveal(row, in: listContainer, app: app)
            row.tap()
            if ["error", "warning", "information", "completed"].contains(kind) {
                XCTAssertTrue(app.buttons["request-seen-action"].waitForExistence(timeout: 5))
                XCTAssertTrue(app.buttons["request-finish-seen"].exists)
                XCTAssertEqual(app.buttons.matching(identifier: "request-seen-action").count, 1)
                XCTAssertEqual(app.buttons.matching(identifier: "request-finish-seen").count, 1)
            } else {
                XCTAssertTrue(app.descendants(matching: .any)["sample-finish"].waitForExistence(timeout: 5))
            }
            capture("component-\(kind)", app)
            if ["textChoice", "review", "multipleChoice", "colorChoice", "soundChoice"].contains(kind) {
                let ownAnswer = app.buttons.containing(.staticText, identifier: "Your own answer").firstMatch
                reveal(ownAnswer, in: app.scrollViews["message-card-scroll"], app: app)
                ownAnswer.tap()
                let answer = app.textViews["request-input-answer-response"]
                XCTAssertTrue(answer.waitForExistence(timeout: 5))
                answer.tap()
                answer.typeText("Leave room for a quiet corner.")
                capture("component-own-answer-editing", app)
                app.descendants(matching: .any)["sample-finish"].tap()
                capture("component-own-answer-submitted", app)
            }
            if kind == "pictureChoice" {
                let card = app.scrollViews["message-card-scroll"]
                let start = card.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.7))
                let end = card.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
                start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
                XCTAssertTrue(app.descendants(matching: .any)["sample-finish"].exists, "Ordinary scrolling retains this card")
                let picture = app.buttons.containing(.staticText, identifier: "Night sky").firstMatch
                picture.tap(); picture.tap()
                XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5))
                capture("component-picture-enlarged", app)
                app.buttons["Done"].tap()
            }
            if kind == "point" {
                let canvas = app.otherElements["sample-annotation-canvas"]
                XCTAssertTrue(canvas.waitForExistence(timeout: 5))
                canvas.tap()
                let note = app.textFields["Note for this spot"]
                XCTAssertTrue(note.waitForExistence(timeout: 5))
                note.tap(); note.typeText("Keep the title clear of the horizon.")
                capture("component-annotation", app)
            }
        }
        guard thenChat else { return }
        app.buttons["Chat"].tap()
        let composer = app.textViews["sample-chat-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["Add sample attachment"].tap()
        let photo = app.buttons["Photos"]
        XCTAssertTrue(photo.waitForExistence(timeout: 5))
        XCTAssertTrue(photo.isHittable, "The attachment choice must be usable above the keyboard")
        photo.tap()
        composer.tap(); composer.typeText("A local note with an example image.")
        capture("component-chat-composer", app)
        app.buttons["Send locally"].tap()
        XCTAssertTrue(app.staticTexts["A local note with an example image."].waitForExistence(timeout: 5))
        capture("component-chat-thread", app)
    }

    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func dismissReplyChatPresentation(_ app: XCUIApplication, _ composer: XCUIElement) {
        let history = app.scrollViews["conversation-history-scroll"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(history.waitForExistence(timeout: 5), app.debugDescription)
        let popover = app.popovers.firstMatch
        if popover.exists {
            tapOutside(popover, in: app)
        } else {
            let start = history.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.03))
            let end = history.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
            start.press(forDuration: 0.1, thenDragTo: end)
        }
        XCTAssertTrue(composer.waitForNonExistence(timeout: 5), app.debugDescription)
    }

    /// Reads the app's diagnostics probes (enabled by `--harklight-ui-diagnostics`)
    /// and keeps them with the result, so a failure carries its view and store state.
    private func recordDiagnostics(_ step: String, _ app: XCUIApplication) {
        let probes = ["inbox-ui-diagnostics", "inbox-list-diagnostics", "conversation-ui-diagnostics"]
        let text = probes.compactMap { id -> String? in
            let probe = app.descendants(matching: .any)[id].firstMatch
            return probe.exists ? "\(id): \(probe.label)" : nil
        }.joined(separator: "\n")
        print("E2_DIAG \(step)\n\(text.isEmpty ? "no probes" : text)")
        let attachment = XCTAttachment(string: text)
        attachment.name = "diagnostics-\(step)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func reveal(_ element: XCUIElement, in scrollView: XCUIElement, app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 5), app.debugDescription)
        for _ in 0..<8 {
            let chat = app.buttons["Chat"]
            let controlTop = chat.exists ? chat.frame.minY : scrollView.frame.maxY - 72
            if element.isHittable && element.frame.maxY < controlTop - 8 { return }
            let start = scrollView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.82))
            let end = scrollView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.28))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast,
                        thenHoldForDuration: 0)
        }
        XCTAssertTrue(element.isHittable, app.debugDescription)
    }

    func testComposerControlsFitSingleLineInput() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--attention-fixture", "--harklight-samples"]
        app.launch()
        revealInboxIfHidden(in: app)
        XCTAssertTrue(waitForInboxToolbar(in: app, timeout: 10))
        enterSearch("Thursday", in: app)
        app.descendants(matching: .any)["sample-information-0"].tap()
        app.buttons["Chat"].tap()
        let composer = app.textViews["sample-chat-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        let surface = app.otherElements["sample-chat-input-surface"]
        XCTAssertTrue(surface.exists, app.debugDescription)
        let add = app.buttons["Add sample attachment"]
        let send = app.buttons["Send locally"]
        for button in [add, send] {
            XCTAssertLessThanOrEqual(button.frame.height, surface.frame.height + 1,
                                     "The complete circular control must fit the one-line input height")
        }
        print("COMPOSER_FRAMES input=\(surface.frame) add=\(add.frame) send=\(send.frame)")
        capture("composer-glass-single-line", app)
        add.tap()
        let photo = app.buttons["Photos"]
        XCTAssertTrue(photo.waitForExistence(timeout: 5))
        XCTAssertTrue(photo.isHittable)
        photo.tap()
        composer.tap(); composer.typeText("A local note with a sample photo.")
        XCTAssertTrue(send.isHittable, "The keyboard must leave the send control usable")
        capture("composer-glass-attachment-keyboard", app)
        send.tap()
        XCTAssertTrue(app.staticTexts["A local note with a sample photo."].waitForExistence(timeout: 5))
        capture("composer-glass-local-result", app)
    }

    func testCorrectedInboxDuoOrientations() {
        let orientations: [(String, UIDeviceOrientation)] = [
            ("portrait", .portrait), ("landscape-left", .landscapeLeft),
            ("portrait-upside-down", .portraitUpsideDown), ("landscape-right", .landscapeRight)
        ]
        let app = XCUIApplication()
        app.launchArguments = ["--attention-fixture", "--harklight-samples"]
        defer { XCUIDevice.shared.orientation = .portrait }
        for (name, orientation) in orientations {
            XCUIDevice.shared.orientation = orientation
            app.launch()
            // Landscape can start with the native sidebar hidden.
            revealInboxIfHidden(in: app)
            XCTAssertTrue(waitForInboxToolbar(in: app, timeout: 10))
            let landscape = orientation == .landscapeLeft || orientation == .landscapeRight
            XCTAssertEqual(app.frame.width > app.frame.height, landscape, app.debugDescription)
            enterSearch("Archive the old studio sketches", in: app)
            XCTAssertTrue(app.descendants(matching: .any)["sample-approval-0"].waitForExistence(timeout: 5))
            capture("corrected-duo-" + name + "-list", app)
            app.descendants(matching: .any)["sample-approval-0"].tap()
            XCTAssertTrue(app.scrollViews["message-card-scroll"].waitForExistence(timeout: 5))
            capture("corrected-duo-" + name + "-card", app)
            app.buttons["Chat"].tap()
            let composers = app.textViews.matching(identifier: "sample-chat-composer")
            let visibleComposer = NSPredicate { _, _ in
                composers.allElementsBoundByIndex.filter(\.isHittable).count == 1
            }
            let composerIsReachable = XCTNSPredicateExpectation(predicate: visibleComposer, object: nil)
            guard XCTWaiter().wait(for: [composerIsReachable], timeout: 5) == .completed,
                  let composer = composers.allElementsBoundByIndex.first(where: \.isHittable) else {
                XCTFail("Exactly one Chat composer must be reachable at \(name). \(app.debugDescription)")
                return
            }
            composer.tap()
            composer.typeText("Local orientation " + name)
            let send = app.buttons.matching(identifier: "Send locally")
                .allElementsBoundByIndex.first(where: \.isHittable) ?? app.buttons["Send locally"].firstMatch
            XCTAssertTrue(send.isHittable)
            send.tap()
            XCTAssertTrue(app.staticTexts["Local orientation " + name].waitForExistence(timeout: 5))
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = "corrected-duo-" + name + "-hierarchy"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
            print("DUO_DISPLAY_CAPTURE " + name)
            Thread.sleep(forTimeInterval: 4)
            app.terminate()
        }
    }

    func testPreviewPageCapturesInboxAndDetail() throws {
        guard ProcessInfo.processInfo.environment["HARKLIGHT_CAPTURE_PREVIEW_PAGE"] == "1" else {
            throw XCTSkip("Opt-in capture driver: run Scripts/capture-preview-page.py.")
        }
        let orientations: [(String, Bool)] = [
            ("portrait", false),
            ("landscape", true),
        ]
        defer { XCUIDevice.shared.orientation = .portrait }

        for (name, expectsLandscape) in orientations {
            XCUIDevice.shared.orientation = .portrait
            let app = XCUIApplication()
            app.launchArguments = ["--reset-attention-fixture", "--harklight-samples"]
            app.launch()
            XCTAssertTrue(waitForInboxToolbar(in: app, timeout: 10), app.debugDescription)
            enterSearch("Archive", in: app)
            let row = app.descendants(matching: .any)["sample-approval-2"]
            XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)

            if expectsLandscape {
                XCUIDevice.shared.orientation = .landscapeLeft
                let wideFrame = XCTNSPredicateExpectation(
                    predicate: NSPredicate { _, _ in app.frame.width > app.frame.height },
                    object: app
                )
                XCTAssertEqual(XCTWaiter().wait(for: [wideFrame], timeout: 5),
                               .completed, app.debugDescription)
            }
            XCTAssertEqual(app.frame.width > app.frame.height, expectsLandscape, app.debugDescription)
            capture("preview-\(name)-inbox", app)
            row.tap()
            XCTAssertTrue(app.scrollViews["message-card-scroll"].waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertEqual(app.frame.width > app.frame.height, expectsLandscape, app.debugDescription)
            capture("preview-\(name)-detail", app)
            app.terminate()
        }
    }

    func testNativeInboxHeaderMinimizesAndRestoresOnIPad() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("The native sidebar-column capture matrix is specific to iPad.")
        }
        defer { XCUIDevice.shared.orientation = .portrait }

        let orientations: [(String, UIDeviceOrientation)] = [
            ("portrait", .portrait),
            ("landscape", .landscapeLeft)
        ]
        for (name, orientation) in orientations {
            XCUIDevice.shared.orientation = orientation
            let app = XCUIApplication()
            app.launchArguments = ["--attention-fixture", "--harklight-samples"]
            app.launch()
            revealInboxIfHidden(in: app)

            let brand = app.descendants(matching: .any)["inbox-brand"]
            let sidebarToggle = app.buttons.matching(
                NSPredicate(format: "label CONTAINS[c] %@", "sidebar")).firstMatch
            let list = app.scrollViews.firstMatch.exists
                ? app.scrollViews.firstMatch : app.collectionViews.firstMatch
            let firstRow = app.descendants(matching: .any)["request-row-unknown-01"]

            XCTAssertTrue(brand.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(waitForInboxToolbar(in: app, timeout: 5), app.debugDescription)
            // The sidebar's 320 pt top bar folds Settings into the system More
            // overflow; that control stands for Settings in the header row.
            let settings = inboxTopBarSettingsControl(in: app)
            XCTAssertTrue(sidebarToggle.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(list.exists, app.debugDescription)
            XCTAssertTrue(firstRow.waitForExistence(timeout: 5), app.debugDescription)
            // The header row is checked through Settings, its control: the brand image is
            // decorative and, without a window tab bar above it, sits in the top-leading
            // corner that the system reserves for window controls in landscape.
            for _ in 0..<8 {
                if settings.isHittable && firstRow.frame.minY >= settings.frame.maxY { break }
                list.swipeDown()
            }
            XCTAssertTrue(settings.isHittable, "The toolbar is visible at the list top.")
            XCTAssertGreaterThanOrEqual(firstRow.frame.minY, settings.frame.maxY,
                                        "The first row clears the restored toolbar at the top.")
            XCTAssertEqual(app.frame.width > app.frame.height, orientation == .landscapeLeft,
                           app.debugDescription)
            XCTAssertEqual(brand.frame.midY, settings.frame.midY, accuracy: 5,
                           "Brand and Settings share the navigation row.")
            XCTAssertEqual(settings.frame.midY, sidebarToggle.frame.midY, accuracy: 5,
                           "Settings and the sidebar toggle share the navigation row.")
            print("NATIVE_HEADER_\(name) brand=\(brand.frame) settings=\(settings.frame) toggle=\(sidebarToggle.frame) list=\(list.frame)")
            capture("native-header-\(name)-top", app)

            list.swipeUp()
            let hidden = expectation(for: NSPredicate(format: "isHittable == false"),
                                     evaluatedWith: settings)
            wait(for: [hidden], timeout: 5)
            capture("native-header-\(name)-scrolled", app)

            list.swipeDown()
            let restored = expectation(for: NSPredicate(format: "isHittable == true"),
                                       evaluatedWith: settings)
            wait(for: [restored], timeout: 5)
            for _ in 0..<8 {
                if firstRow.isHittable && settings.isHittable &&
                    settings.isHittable && sidebarToggle.isHittable &&
                    firstRow.frame.minY >= settings.frame.maxY { break }
                list.swipeDown()
            }
            XCTAssertTrue(firstRow.isHittable, "The list returns to its top row.")
            XCTAssertTrue(settings.isHittable, "The header is restored at the top.")
            XCTAssertTrue(settings.isHittable, "Settings returns with the header.")
            XCTAssertTrue(sidebarToggle.isHittable, "The sidebar toggle returns with the header.")
            XCTAssertGreaterThan(brand.frame.height, 20, "The restored brand has a visible frame.")
            XCTAssertGreaterThan(settings.frame.height, 20, "The restored Settings control has a visible frame.")
            XCTAssertEqual(brand.frame.midY, settings.frame.midY, accuracy: 5,
                           "The restored brand and Settings share the navigation row.")
            XCTAssertGreaterThanOrEqual(firstRow.frame.minY, settings.frame.maxY,
                                        "The restored first row clears the toolbar.")
            print("NATIVE_HEADER_\(name)_restored brand=\(brand.frame) settings=\(settings.frame) toggle=\(sidebarToggle.frame) row=\(firstRow.frame)")
            capture("native-header-\(name)-restored", app)
            app.terminate()
        }
    }

    func testNativeInboxHeaderUsesCompactNavigationBarOnIPhone() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else {
            throw XCTSkip("The compact navigation header layout is specific to iPhone.")
        }
        defer { XCUIDevice.shared.orientation = .portrait }

        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--attention-fixture", "--harklight-samples"]
        app.launch()

        let brand = app.descendants(matching: .any)["inbox-brand"]
        let settings = app.buttons["inbox-settings"]
        let list = app.scrollViews.firstMatch.exists
            ? app.scrollViews.firstMatch : app.collectionViews.firstMatch
        let firstRow = app.descendants(matching: .any)["request-row-unknown-01"]

        XCTAssertTrue(brand.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(settings.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(list.exists, app.debugDescription)
        XCTAssertTrue(firstRow.waitForExistence(timeout: 5), app.debugDescription)
        for _ in 0..<8 {
            if brand.isHittable && firstRow.frame.minY >= settings.frame.maxY { break }
            list.swipeDown()
        }
        XCTAssertTrue(brand.isHittable, "The native title is visible at the list top.")
        XCTAssertEqual(brand.frame.midY, settings.frame.midY, accuracy: 5,
                       "Brand and Settings share the compact navigation row.")
        XCTAssertGreaterThanOrEqual(firstRow.frame.minY, settings.frame.maxY,
                                    "The first row clears the restored toolbar at the top.")
        capture("native-header-iphone-top", app)

        list.swipeUp()
        let hidden = expectation(for: NSPredicate(format: "isHittable == false"),
                                 evaluatedWith: brand)
        wait(for: [hidden], timeout: 5)
        capture("native-header-iphone-scrolled", app)

        list.swipeDown()
        let restored = expectation(for: NSPredicate(format: "isHittable == true"),
                                   evaluatedWith: brand)
        wait(for: [restored], timeout: 5)
        for _ in 0..<8 {
            if firstRow.isHittable && brand.isHittable && settings.isHittable &&
                firstRow.frame.minY >= settings.frame.maxY { break }
            list.swipeDown()
        }
        XCTAssertTrue(firstRow.isHittable, "The list returns to its top row.")
        XCTAssertTrue(settings.isHittable, "Settings returns with the native title.")
        XCTAssertGreaterThanOrEqual(firstRow.frame.minY, settings.frame.maxY,
                                    "The restored first row clears the native toolbar.")
        capture("native-header-iphone-restored", app)
    }

    func testAdaptiveChatRemainsUsableInPortraitAndLandscape() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--attention-fixture", "--harklight-samples"]
        app.launch()
        // A regular-width portrait can start with the native sidebar hidden.
        revealInboxIfHidden(in: app)
        XCTAssertTrue(waitForInboxToolbar(in: app, timeout: 10))
        enterSearch("Thursday", in: app)
        app.descendants(matching: .any)["sample-information-2"].tap()
        let chat = app.buttons["Chat"]
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
        let screen = app.windows.firstMatch.frame
        XCTAssertGreaterThan(chat.frame.midY, screen.midY,
                             "Chat is an action in the message screen's bottom toolbar.")
        XCTAssertGreaterThan(chat.frame.midX, screen.midX,
                             "Chat is trailing in the bottom toolbar.")
        XCTAssertTrue(chat.isHittable, app.debugDescription)
        chat.tap()
        XCTAssertTrue(app.textViews["sample-chat-composer"].waitForExistence(timeout: 5))
        capture("adaptive-portrait-chat", app)
        let composer = app.textViews["sample-chat-composer"]
        composer.tap(); composer.typeText("Local keyboard check")
        XCTAssertTrue(app.buttons["Send locally"].isHittable, "Keyboard must leave the send control usable")
        capture("adaptive-portrait-keyboard", app)
        app.buttons["Send locally"].tap()
        XCTAssertTrue(app.staticTexts["Local keyboard check"].waitForExistence(timeout: 5))
        XCUIDevice.shared.orientation = .landscapeLeft
        app.activate()
        let composers = app.textViews.matching(identifier: "sample-chat-composer")
        let singleComposer = expectation(for: NSPredicate(format: "count == 1"), evaluatedWith: composers)
        wait(for: [singleComposer], timeout: 5)
        composers.firstMatch.tap(); composers.firstMatch.typeText("Local landscape check")
        XCTAssertTrue(app.buttons["Send locally"].isHittable, "Landscape keyboard must leave the composer usable")
        app.buttons["Send locally"].tap()
        XCTAssertTrue(app.staticTexts["Local landscape check"].waitForExistence(timeout: 5))
        capture("adaptive-landscape-chat", app)
        XCUIDevice.shared.orientation = .portrait
    }
}
