import XCTest

@MainActor
final class InboxThreadNavigationUITests: XCTestCase {
    private var app: XCUIApplication?

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testIPadThreadAndStandaloneMessage() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("Requires iPad.") }
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launch()
        defer { app.terminate() }

        let inbox = app.collectionViews.containing(.any, identifier: "request-row-standalone").firstMatch
        let first = row("thread-open", in: inbox)
        let second = row("thread-next", in: inbox)
        XCTAssertTrue(first.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(first.isHittable)
        XCTAssertTrue(second.isHittable)
        XCTAssertLessThan(first.frame.minY, second.frame.minY)
        capture("ipad-individual-inbox-rows")
        second.tap()
        assertMessage("Workshop agenda", in: app)
        // A large landscape iPad keeps Inbox beside the thread and message.
        XCTAssertTrue(first.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        first.tap()
        assertMessage("Workshop update", in: app)
        let thread = threadList(in: app)
        XCTAssertTrue(thread.waitForExistence(timeout: 5), app.debugDescription)
        assertThreadOrder(in: thread)
        let standalone = row("standalone", in: app)
        XCTAssertTrue(standalone.isHittable, "A large landscape iPad shows Inbox, thread and message together.")
        capture("ipad-thread-and-message")

        row("thread-answered", in: thread).tap()
        assertMessage("Workshop confirmation", in: app)
        capture("ipad-answered-message")

        hideSidebar(in: app)
        XCTAssertTrue(standalone.wait(for: \.isHittable, toEqual: false, timeout: 5), app.debugDescription)
        // The thread column stays usable: check the message just opened in it. The
        // list container's own hit point is its centre, which lands on a different
        // row on each iPad size and reports not hittable on the 11-inch.
        XCTAssertTrue(row("thread-answered", in: thread).isHittable, app.debugDescription)
        capture("ipad-inbox-hidden")
        showSidebar(in: app)
        XCTAssertTrue(standalone.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        capture("ipad-inbox-revealed")

        standalone.tap()
        assertMessage("Visitor hours", in: app)
        XCTAssertTrue(standalone.isHittable, "The inbox should remain beside a standalone message.")
        XCTAssertFalse(thread.isHittable)
        capture("ipad-inbox-and-standalone")
    }

    func testIPhoneBackThroughThreadAndInbox() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("Requires iPhone.") }
        XCUIDevice.shared.orientation = .portrait
        let app = launch()
        defer { app.terminate() }

        open("thread-open", in: app)
        assertMessage("Workshop update", in: app)
        capture("iphone-threaded-message")
        goBack(in: app)

        let thread = threadList(in: app)
        XCTAssertTrue(thread.waitForExistence(timeout: 5), app.debugDescription)
        assertThreadOrder(in: thread)
        assertCurrent("thread-open", in: thread)
        capture("iphone-thread-current-message")
        row("thread-answered", in: thread).tap()
        assertMessage("Workshop confirmation", in: app)
        goBack(in: app)
        XCTAssertTrue(thread.waitForExistence(timeout: 5), app.debugDescription)
        assertCurrent("thread-answered", in: thread)
        XCTAssertFalse(row("thread-open", in: thread).isSelected)
        capture("iphone-thread-current-answered-message")
        goBack(in: app)

        let standalone = row("standalone", in: app)
        XCTAssertTrue(standalone.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(standalone.isHittable)
        capture("iphone-inbox")
        standalone.tap()
        assertMessage("Visitor hours", in: app)
        capture("iphone-standalone-message")
        goBack(in: app)
        XCTAssertTrue(standalone.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(standalone.isHittable)
        XCTAssertFalse(thread.isHittable)
    }

    func testThreadInDarkAppearance() {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = isPad ? .landscapeLeft : .portrait
        let app = launch(appearance: "dark")
        defer { app.terminate() }

        open("thread-open", in: app)
        assertMessage("Workshop update", in: app)
        if !isPad { goBack(in: app) }
        let thread = threadList(in: app)
        XCTAssertTrue(thread.waitForExistence(timeout: 5), app.debugDescription)
        assertThreadOrder(in: thread)
        assertCurrent("thread-open", in: thread)
        capture(isPad ? "ipad-thread-dark" : "iphone-thread-dark")
    }

    func testThreadHeadingFollowsTheOpaqueIDRule() {
        // Opaque values give way to the oldest message's title; anything else is shown as-is.
        let hidden = ["3f2b8c1e-9a4d-4e7b-8c15-0d6a7e2f9b34", "3F2B8C1E-9A4D-4E7B-8C15-0D6A7E2F9B34",
                      "a1b2-c3d4-e5f6-0718", "a1b2c3d4e5f60718ab"]
        let shown = ["abc-def-1234", "release-2026", "ＡＢＣＤＥＦ１２３４５６７８９０"]
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        for value in hidden + shown {
            let thread = openThread(extraArguments: ["--harklight-test-thread-name=" + value])
            let summary = thread.descendants(matching: .any)["inbox-thread-summary"].firstMatch
            XCTAssertTrue(summary.waitForExistence(timeout: 5), thread.debugDescription)
            let expected = hidden.contains(value) ? "Workshop confirmation" : value
            let heading = thread.staticTexts[expected].firstMatch
            XCTAssertTrue(heading.exists, "\(value): \(thread.debugDescription)")
            XCTAssertLessThanOrEqual(heading.frame.maxY, summary.frame.minY + 1, value)
            if hidden.contains(value) {
                XCTAssertFalse(thread.staticTexts[value].exists, "An ID thread name is never the heading.")
                XCTAssertFalse(thread.staticTexts["Workshop plans"].exists)
            }
            if value == hidden[0] { capture(isPad ? "ipad-thread-id-heading" : "iphone-thread-id-heading") }
            if value == shown[1] { capture(isPad ? "ipad-thread-readable-heading" : "iphone-thread-readable-heading") }
            app?.terminate()
        }
    }

    func testCompletedThreadRowShowsNewestTitleAndPaneShowsOldest() {
        let uuid = "3f2b8c1e-9a4d-4e7b-8c15-0d6a7e2f9b34"
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = isPad ? .landscapeLeft : .portrait
        let app = launch(scenario: "--harklight-test-completed-thread",
                         extraArguments: ["--harklight-test-thread-name=" + uuid])
        defer { app.terminate() }
        workspaceTab("Replied", in: app).tap()
        let group = app.descendants(matching: .any).matching(identifier: "replied-thread-row").firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(group.label.contains("Thread view test — follow-up"), group.label)
        XCTAssertFalse(group.label.contains(uuid), group.label)
        XCTAssertTrue(group.label.contains("4 messages"))
        capture(isPad ? "ipad-done-row-newest-title" : "iphone-done-row-newest-title")
        group.tap()
        if !isPad { goBack(in: app) }
        let thread = threadList(in: app)
        XCTAssertTrue(thread.waitForExistence(timeout: 5), app.debugDescription)
        let summary = thread.descendants(matching: .any)["inbox-thread-summary"].firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 5))
        let heading = thread.staticTexts["Thread view test — first note"].firstMatch
        XCTAssertTrue(heading.exists, thread.debugDescription)
        XCTAssertLessThanOrEqual(heading.frame.maxY, summary.frame.minY + 1, "The pane heading is the oldest title.")
        XCTAssertFalse(thread.staticTexts[uuid].exists)
    }

    private func openThread(extraArguments: [String]) -> XCUIElement {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = isPad ? .landscapeLeft : .portrait
        let app = launch(extraArguments: extraArguments)
        self.app = app
        open("thread-open", in: app)
        assertMessage("Workshop update", in: app)
        if !isPad { goBack(in: app) }
        let thread = threadList(in: app)
        XCTAssertTrue(thread.waitForExistence(timeout: 5), app.debugDescription)
        return thread
    }

    func testThreadTitleAndAskHeadingsOutrankRowTitlesAndScaleWithTextSize() {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let standard = threadTypeHeights(extraArguments: [])
        XCTAssertGreaterThan(standard.title, standard.ask, "The thread title is larger than the ask headings.")
        XCTAssertGreaterThan(standard.ask, standard.row, "Ask headings are larger than row titles.")
        capture(isPad ? "ipad-thread-typography-light" : "iphone-thread-typography-light")
        app?.terminate()
        let larger = threadTypeHeights(extraArguments: ["-UIPreferredContentSizeCategoryName",
                                                        "UICTContentSizeCategoryAccessibilityL"])
        XCTAssertGreaterThan(larger.title, standard.title, "The thread title grows with Dynamic Type.")
        XCTAssertGreaterThan(larger.ask, standard.ask, "Ask headings grow with Dynamic Type.")
        capture(isPad ? "ipad-thread-typography-larger" : "iphone-thread-typography-larger")
        app?.terminate()
        _ = threadTypeHeights(extraArguments: [], appearance: "dark")
        capture(isPad ? "ipad-thread-typography-dusk" : "iphone-thread-typography-dusk")
    }

    private func threadTypeHeights(extraArguments: [String], appearance: String = "light")
        -> (title: CGFloat, ask: CGFloat, row: CGFloat) {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = isPad ? .landscapeLeft : .portrait
        let app = launch(appearance: appearance, extraArguments: extraArguments)
        self.app = app
        open("thread-open", in: app)
        assertMessage("Workshop update", in: app)
        if !isPad { goBack(in: app) }
        let thread = threadList(in: app)
        XCTAssertTrue(thread.waitForExistence(timeout: 5), app.debugDescription)
        let title = thread.staticTexts["Workshop plans"].firstMatch
        let ask = thread.staticTexts.matching(identifier: "inbox-thread-ask").firstMatch
        let row = thread.staticTexts["Workshop update"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5), thread.debugDescription)
        XCTAssertTrue(ask.exists, thread.debugDescription)
        XCTAssertTrue(row.exists, thread.debugDescription)
        return (title.frame.height, ask.frame.height, row.frame.height)
    }

    func testIPhoneReopensInboxFromRepeatedThreadVisits() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("Requires iPhone.") }
        XCUIDevice.shared.orientation = .portrait
        let app = launch()
        defer { app.terminate() }
        let inbox = app.collectionViews.containing(.any, identifier: "request-row-standalone").firstMatch
        let thread = threadList(in: app)

        for (visit, member) in ["thread-open", "thread-next"].enumerated() {
            let item = row(member, in: inbox)
            XCTAssertTrue(item.waitForExistence(timeout: 5), app.debugDescription)
            item.tap()
            assertMessage(visit == 0 ? "Workshop update" : "Workshop agenda", in: app)
            capture("iphone-thread-reopen-\(visit)-detail")
            goBack(in: app)
            XCTAssertTrue(thread.waitForExistence(timeout: 5), app.debugDescription)
            capture("iphone-thread-reopen-\(visit)-thread")
            goBack(in: app)
            capture("iphone-thread-reopen-\(visit)-inbox")
            XCTAssertTrue(row("standalone", in: inbox).wait(for: \.isHittable, toEqual: true, timeout: 5),
                          app.debugDescription)
        }
    }

    func testIPadReopensInboxWithSidebarButtonAndEdgeSwipe() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("Requires iPad.") }
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launch()
        defer { app.terminate() }
        let inbox = app.collectionViews.containing(.any, identifier: "request-row-standalone").firstMatch
        let standalone = row("standalone", in: inbox)
        let thread = threadList(in: app)

        open("thread-open", in: app)
        assertMessage("Workshop update", in: app)
        XCTAssertTrue(thread.waitForExistence(timeout: 5), app.debugDescription)
        // A large landscape iPad shows Inbox, thread and message together.
        XCTAssertTrue(standalone.isHittable, app.debugDescription)
        hideSidebar(in: app)
        XCTAssertTrue(standalone.wait(for: \.isHittable, toEqual: false, timeout: 5), app.debugDescription)
        capture("ipad-thread-reopen-before-button")
        showSidebar(in: app)
        capture("ipad-thread-reopen-after-button")
        XCTAssertTrue(standalone.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        let second = row("thread-next", in: inbox)
        XCTAssertTrue(second.isHittable)
        second.tap()
        assertMessage("Workshop agenda", in: app)
        XCTAssertTrue(standalone.isHittable, app.debugDescription)
        hideSidebar(in: app)
        XCTAssertTrue(standalone.wait(for: \.isHittable, toEqual: false, timeout: 5), app.debugDescription)

        capture("ipad-thread-reopen-before-edge")
        let window = app.windows.firstMatch
        let leadingEdge = window.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.44))
        leadingEdge.withOffset(CGVector(dx: 2, dy: 0)).press(
            forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.36, dy: 0.44)),
            withVelocity: .slow, thenHoldForDuration: 0)
        capture("ipad-thread-reopen-after-edge")
        XCTAssertTrue(standalone.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)

        XCUIDevice.shared.orientation = .portrait
        if !standalone.isHittable { showSidebar(in: app) }
        XCTAssertTrue(standalone.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        capture("ipad-thread-reopen-portrait")
        standalone.tap()
        assertMessage("Visitor hours", in: app)
    }

    func testIPadKeepsLongInboxPositionAcrossColumnChanges() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("Requires iPad.") }
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launch(scenario: "--harklight-test-inbox-sort-thread")
        defer { app.terminate() }
        let list = app.collectionViews.matching(NSPredicate(format: "identifier != %@", "inbox-thread-list"))
            .firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 5), app.debugDescription)
        let fillers = (1...18).map { list.buttons["request-row-filler-\($0)"] }
        let member = list.buttons["request-row-thread-6"]
        XCTAssertTrue(fillers[0].waitForExistence(timeout: 5), app.debugDescription)
        guard let top = fillers.first(where: \.isHittable) else {
            return XCTFail("No Inbox message is visible. \(app.debugDescription)")
        }
        // Scroll the long Inbox until its first visible row is gone and a thread member is in view.
        for _ in 0..<8 where top.isHittable || !member.isHittable {
            list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
                .press(forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)))
        }
        XCTAssertFalse(top.isHittable, "The Inbox is scrolled away from its first rows.")
        XCTAssertTrue(member.isHittable, app.debugDescription)
        // The first visible row can sit under the status bar; use the last one, fully in view.
        guard let standalone = fillers.last(where: \.isHittable) else {
            return XCTFail("No standalone message is visible after scrolling. \(app.debugDescription)")
        }

        func record(_ step: String) -> CGFloat {
            let note = "step=\(step) member.minY=\(member.frame.minY) "
                + "standalone=\(standalone.identifier) standalone.minY=\(standalone.frame.minY) list=\(list.frame)"
            print("INBOX_POSITION " + note)
            let attachment = XCTAttachment(string: note)
            attachment.name = "inbox-position-" + step
            attachment.lifetime = .keepAlways
            add(attachment)
            capture("ipad-long-inbox-" + step)
            return standalone.frame.minY
        }

        standalone.tap()
        assertMessage("Inbox message", in: app)
        let start = record("standalone")
        member.tap()
        assertMessage("Thread message 6", in: app)
        XCTAssertTrue(threadList(in: app).waitForExistence(timeout: 5), app.debugDescription)
        // The new split restores the Inbox to a row anchor, not a pixel offset: the
        // previously visible standalone row stays in view and the Inbox stays scrolled.
        XCTAssertTrue(standalone.wait(for: \.isHittable, toEqual: true, timeout: 5),
                      "The Inbox keeps its scrolled rows when the thread column appears.")
        XCTAssertFalse(top.isHittable)
        let threaded = record("thread")
        standalone.tap()
        assertMessage("Inbox message", in: app)
        XCTAssertTrue(standalone.wait(for: \.isHittable, toEqual: true, timeout: 5),
                      "The Inbox keeps its scrolled rows when the thread column closes.")
        XCTAssertFalse(top.isHittable)
        let back = record("standalone-again")
        print("INBOX_POSITION offsets thread=\(threaded - start) back=\(back - start)")

        // After both replacements, the Inbox's native search still takes focus and keyboard input.
        let field = app.searchFields.firstMatch
        if field.isHittable {
            field.tap()
        } else {
            let searchButton = app.buttons.matching(
                NSPredicate(format: "label IN %@", ["Search", "Search messages"])).firstMatch
            XCTAssertTrue(searchButton.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
            searchButton.tap()
        }
        // The minimized Search button opens and focuses the field. Verify the
        // keyboard presentation before querying the expanded toolbar.
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(field.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        field.typeText("Thread message 6")
        XCTAssertTrue(member.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(standalone.exists, "Search filters the Inbox to the typed message.")
        capture("ipad-long-inbox-search-after-replacement")
    }

    func testIPadReopensOverlayAfterAnswersAndMailboxSwitches() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("Requires iPad.") }
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launch(extraArguments: ["--harklight-ui-diagnostics", "--harklight-test-overlay",
                                          "--harklight-test-settle-thread-answer"])
        defer { app.terminate() }
        let sidebar = app.collectionViews.containing(.any, identifier: "request-row-standalone").firstMatch
        let standalone = row("standalone", in: sidebar)

        for (id, title) in [("thread-open", "Workshop update"), ("thread-next", "Workshop agenda")] {
            if !standalone.isHittable { showSidebar(in: app) }
            let source = row(id, in: sidebar)
            XCTAssertTrue(source.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
            source.tap()
            assertMessage(title, in: app)
            let noComment = app.buttons["request-no-comment"]
            // Wait until the closing sidebar overlay no longer covers the answer controls.
            XCTAssertTrue(noComment.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
            noComment.tap()
            let selected = expectation(for: NSPredicate(format: "value != %@", "Not selected"), evaluatedWith: noComment)
            wait(for: [selected], timeout: 5)
            app.buttons["request-finish"].tap()
            capture("ipad-overlay-after-answer-" + id)
            assertNoCommentCompleted(in: app)

            // The overlay starts full width; the system shows the thread first, then Inbox.
            revealInboxThroughThread(standalone, threadRow: id, in: app, name: "ipad-overlay-reopened-" + id)
            XCTAssertFalse(source.isHittable)

            workspaceTab("Replied", in: app).tap()
            // Once every member is answered, Replied gathers the thread into one entry
            // that opens its newest message.
            let gathered = id == "thread-next"
            let repliedMarker = gathered ? "replied-thread-row" : "request-row-thread-answered"
            let replied = app.collectionViews.matching(NSPredicate(format: "identifier != %@", "inbox-thread-list"))
                .containing(.any, identifier: repliedMarker).firstMatch
            let completed = gathered ? replied.descendants(matching: .any)["replied-thread-row"].firstMatch
                : row(id, in: replied)
            let opened = gathered ? ("thread-open", "Workshop update") : (id, title)
            XCTAssertTrue(completed.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
            completed.tap()
            assertMessage(opened.1, in: app)
            if gathered {
                // Replied restores its remembered thread-open selection, which the gathered row
                // also opens, so the unchanged selection leaves the overlays; tapping the message closes them.
                capture("ipad-overlay-replied-gathered-over-message")
                app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
                XCTAssertTrue(completed.wait(for: \.isHittable, toEqual: false, timeout: 5), app.debugDescription)
            }
            // Opened from Replied into a full-width thread message: thread first, then the mailbox.
            revealInboxThroughThread(completed, threadRow: opened.0, in: app,
                                     name: "ipad-overlay-reopened-replied-" + id)

            workspaceTab("Inbox", in: app).tap()
            if !standalone.isHittable { showSidebar(in: app) }
            XCTAssertTrue(standalone.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        }
    }

    func testDuoReopensInboxAcrossWidthChangesWithAThreadOpen() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("Requires a host that fits both portrait Duo viewport fixtures.")
        }
        XCUIDevice.shared.orientation = .portrait
        let app = launch(extraArguments: ["--harklight-ui-diagnostics",
                                          "--harklight-test-viewport=duo-unfolded-portrait",
                                          "--harklight-test-resize-to=duo-folded-portrait",
                                          "--harklight-test-settle-thread-answer"])
        defer {
            XCUIDevice.shared.orientation = .portrait
            app.terminate()
        }

        let inbox = app.collectionViews.containing(.any, identifier: "request-row-standalone").firstMatch
        let standalone = row("standalone", in: inbox)
        let thread = threadList(in: app)
        assertDuoViewportWidth(669, in: app)
        if !standalone.isHittable { showSidebar(in: app) }
        let openMessage = row("thread-open", in: inbox)
        XCTAssertTrue(openMessage.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        openMessage.tap()
        assertMessage("Workshop update", in: app)
        // The system opens a threaded message full width at this size.
        XCTAssertFalse(standalone.isHittable, app.debugDescription)
        capture("iphone-duo-unfolded-thread-open")

        resizeDuoViewport(to: 466, in: app)
        assertMessage("Workshop update", in: app)
        goBack(in: app)
        XCTAssertTrue(thread.waitForExistence(timeout: 5), app.debugDescription)
        capture("iphone-duo-folded-thread-back")
        goBack(in: app)
        XCTAssertTrue(standalone.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        capture("iphone-duo-folded-inbox-back")

        openMessage.tap()
        assertMessage("Workshop update", in: app)
        resizeDuoViewport(to: 669, in: app)
        assertMessage("Workshop update", in: app)
        revealInboxBeneathThread(standalone, threadRow: "thread-open", in: app, name: "iphone-duo-unfolded-reopen")
        recordInboxWidth(inbox, step: "unfolded-reopen")

        let next = row("thread-next", in: inbox)
        XCTAssertTrue(next.isHittable, app.debugDescription)
        next.tap()
        assertMessage("Workshop agenda", in: app)
        // Picking a thread member from Inbox opens its thread over Inbox in the
        // same column. If that column is still over the message, tap the message.
        capture("iphone-duo-unfolded-pick-from-inbox")
        if row("thread-next", in: threadList(in: app)).isHittable {
            closeThreadOverlay(showing: "thread-next", in: app,
                               tapping: app.descendants(matching: .any)["workspace-test-viewport"].firstMatch,
                               name: "iphone-duo-unfolded-pick-from-inbox")
        }
        let noComment = app.buttons["request-no-comment"]
        // Wait until the closing sidebar overlay no longer covers the answer controls.
        XCTAssertTrue(noComment.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        noComment.tap()
        let selected = expectation(for: NSPredicate(format: "value != %@", "Not selected"), evaluatedWith: noComment)
        wait(for: [selected], timeout: 5)
        app.buttons["request-finish"].tap()
        assertNoCommentCompleted(in: app)

        revealInboxBeneathThread(standalone, threadRow: "thread-next", in: app, name: "iphone-duo-unfolded-after-answer")
        XCTAssertFalse(next.isHittable)
        workspaceTab("Replied", in: app).tap()
        let replied = app.collectionViews.containing(.any, identifier: "request-row-thread-answered").firstMatch
        let answered = row("thread-next", in: replied)
        if !answered.isHittable { showSidebar(in: app) }
        XCTAssertTrue(answered.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        answered.tap()
        assertMessage("Workshop agenda", in: app)
        capture("iphone-duo-unfolded-replied-message")

        resizeDuoViewport(to: 466, in: app)
        assertMessage("Workshop agenda", in: app)
        goBack(in: app)
        XCTAssertTrue(thread.waitForExistence(timeout: 5), app.debugDescription)
        goBack(in: app)
        XCTAssertTrue(answered.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        capture("iphone-duo-folded-replied-back")
        resizeDuoViewport(to: 669, in: app)
        if !answered.isHittable { showSidebar(in: app) }
        XCTAssertTrue(answered.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        workspaceTab("Inbox", in: app).tap()
        if !standalone.isHittable { showSidebar(in: app) }
        XCTAssertTrue(standalone.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        capture("iphone-duo-unfolded-inbox-after-replied")
    }

    func testDuoReopensThreadFromItsStillOpenMessage() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("Requires a host that fits the unfolded portrait Duo viewport fixture.")
        }
        XCUIDevice.shared.orientation = .portrait
        let app = launch(extraArguments: ["--harklight-ui-diagnostics",
                                          "--harklight-test-viewport=duo-unfolded-portrait"])
        defer { app.terminate() }

        let inbox = app.collectionViews.containing(.any, identifier: "request-row-standalone").firstMatch
        let standalone = row("standalone", in: inbox)
        let openMessage = row("thread-open", in: inbox)
        assertDuoViewportWidth(669, in: app)
        if !standalone.isHittable { showSidebar(in: app) }
        XCTAssertTrue(openMessage.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        openMessage.tap()
        assertMessage("Workshop update", in: app)

        // The thread's Back returns to Inbox and leaves its message open.
        revealInboxBeneathThread(standalone, threadRow: "thread-open", in: app, name: "iphone-duo-before-same-pick")
        assertMessage("Workshop update", in: app)

        // Picking that still-open message again brings its thread back, as the first pick did.
        openMessage.tap()
        assertMessage("Workshop update", in: app)
        capture("iphone-duo-same-pick")
        revealInboxBeneathThread(standalone, threadRow: "thread-open", in: app, name: "iphone-duo-after-same-pick")
        assertMessage("Workshop update", in: app)
    }

    func testDuoStandaloneReopensInboxOnFirstNativeAction() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("Requires a host that fits both portrait Duo viewport fixtures.")
        }
        XCUIDevice.shared.orientation = .portrait
        let app = launch(extraArguments: ["--harklight-ui-diagnostics", "--harklight-test-viewport=duo-folded-portrait",
                                          "--harklight-test-resize-to=duo-unfolded-portrait"])
        defer { app.terminate() }

        assertDuoViewportWidth(466, in: app)
        let standalone = row("standalone", in: app)
        XCTAssertTrue(standalone.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        standalone.tap()
        assertMessage("Visitor hours", in: app)
        resizeDuoViewport(to: 669, in: app)
        assertMessage("Visitor hours", in: app)
        XCTAssertFalse(threadList(in: app).isHittable)

        var neededSecondAction: [String] = []
        for action in ["button", "edge"] {
            if standalone.isHittable {
                let hide = app.navigationBars["Harklight"].buttons["Hide Sidebar"].firstMatch
                XCTAssertTrue(hide.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
                hide.tap()
            }
            XCTAssertTrue(standalone.wait(for: \.isHittable, toEqual: false, timeout: 5), app.debugDescription)
            capture("iphone-duo-standalone-before-" + action)
            let reveal = {
                if action == "button" {
                    self.showSidebar(in: app)
                } else {
                    let viewport = app.descendants(matching: .any)["workspace-test-viewport"].firstMatch
                    let start = viewport.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.44))
                        .withOffset(CGVector(dx: 2, dy: 0))
                    let end = viewport.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.44))
                    start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0)
                }
            }
            reveal()
            let visibleOnFirst = standalone.wait(for: \.isHittable, toEqual: true, timeout: 3)
            capture("iphone-duo-standalone-first-" + action)
            if !visibleOnFirst {
                neededSecondAction.append(action)
                reveal()
                let visibleOnSecond = standalone.wait(for: \.isHittable, toEqual: true, timeout: 5)
                capture("iphone-duo-standalone-second-" + action)
                XCTAssertTrue(visibleOnSecond, app.debugDescription)
            }
            assertMessage("Visitor hours", in: app)
        }
        XCTAssertEqual(neededSecondAction, [], "The Inbox must open on the first native action.")
    }

    /// On the unfolded Duo a threaded message starts full width. The system's
    /// first reveal shows the thread over the message; the next shows the Inbox.
    private func revealInboxThroughThread(_ inboxRow: XCUIElement, threadRow id: String,
                                          in app: XCUIApplication, name: String) {
        XCTAssertFalse(inboxRow.isHittable, app.debugDescription)
        tapHittableShowSidebar(in: app)
        XCTAssertTrue(row(id, in: threadList(in: app)).wait(for: \.isHittable, toEqual: true, timeout: 5),
                      app.debugDescription)
        XCTAssertFalse(inboxRow.isHittable, "The first native reveal shows the thread.")
        capture(name + "-thread")
        tapHittableShowSidebar(in: app)
        XCTAssertTrue(inboxRow.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        capture(name + "-inbox")
    }

    /// On a phone the thread opens over Inbox in the same column. The first
    /// native reveal shows the thread; its Back shows Inbox beneath it.
    private func revealInboxBeneathThread(_ inboxRow: XCUIElement, threadRow id: String,
                                          in app: XCUIApplication, name: String) {
        let member = row(id, in: threadList(in: app))
        if !member.isHittable {
            XCTAssertFalse(inboxRow.isHittable, app.debugDescription)
            tapHittableShowSidebar(in: app)
        }
        XCTAssertTrue(member.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        XCTAssertFalse(inboxRow.isHittable, "The first native reveal shows the thread.")
        recordThreadColumn(step: name)
        capture(name + "-thread")
        let back = app.navigationBars.buttons.matching(NSPredicate(format: "identifier == 'BackButton' OR label == 'Back' OR label == 'Harklight'")).allElementsBoundByIndex
            .first { $0.isHittable && $0.frame.minX < threadList(in: app).frame.maxX }
        XCTAssertNotNil(back, "The thread column has its own Back to Inbox. \(app.debugDescription)")
        back?.tap()
        XCTAssertTrue(inboxRow.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        capture(name + "-inbox")
    }

    private func recordThreadColumn(step: String) {
        let frame = threadList(in: XCUIApplication()).frame
        print("DUO_THREAD_COLUMN \(step) \(frame)")
        let attachment = XCTAttachment(string: "Thread column at \(step): \(frame)")
        attachment.name = "duo-thread-column-" + step
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func tapHittableShowSidebar(in app: XCUIApplication) {
        let buttons = app.buttons.matching(identifier: "Show Sidebar")
        XCTAssertTrue(buttons.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        guard let control = buttons.allElementsBoundByIndex.first(where: \.isHittable) else {
            return XCTFail("No hittable Show Sidebar button. \(app.debugDescription)")
        }
        control.tap()
    }

    private func recordInboxWidth(_ inbox: XCUIElement, step: String) {
        let width = inbox.frame.width
        print("DUO_INBOX_WIDTH \(step) \(width)")
        let attachment = XCTAttachment(string: "Inbox width at \(step): \(width) pt")
        attachment.name = "duo-inbox-width-" + step
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func resizeDuoViewport(to width: CGFloat, in app: XCUIApplication) {
        app.buttons["workspace-viewport-resize"].tap()
        assertDuoViewportWidth(width, in: app)
    }

    private func assertDuoViewportWidth(_ width: CGFloat, in app: XCUIApplication) {
        let viewport = app.descendants(matching: .any)["workspace-test-viewport"].firstMatch
        XCTAssertTrue(viewport.wait(for: \.frame.size.width, toEqual: width, timeout: 5), app.debugDescription)
    }

    func testCompletedThreadInReplied() {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = isPad ? .landscapeLeft : .portrait
        let app = launch(scenario: "--harklight-test-completed-thread")
        defer { app.terminate() }

        let groups = app.descendants(matching: .any).matching(identifier: "replied-thread-row")
        XCTAssertTrue(row("done-mixed-open", in: app).waitForExistence(timeout: 5))
        XCTAssertFalse(groups.firstMatch.exists)

        workspaceTab("Replied", in: app).tap()
        let group = groups.firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(groups.count, 1)
        XCTAssertTrue(group.label.contains("Thread view test — follow-up"), "The row shows the newest message's title.")
        XCTAssertTrue(group.label.contains("4 messages"))
        XCTAssertFalse(app.buttons["replied-fyi"].exists)
        XCTAssertFalse(row("done-color", in: app).exists)
        XCTAssertTrue(row("done-standalone", in: app).exists)
        XCTAssertTrue(row("done-mixed-answered", in: app).exists)
        capture(isPad ? "ipad-done-grouped" : "iphone-done-grouped")

        group.tap()
        assertMessage("Thread view test — follow-up", in: app)
        if !isPad { goBack(in: app) }
        let thread = threadList(in: app)
        XCTAssertTrue(thread.waitForExistence(timeout: 5), app.debugDescription)
        assertCompletedTimeline(in: thread)
        assertCurrent("done-followup", in: thread)
        capture(isPad ? "ipad-done-grouped-timeline" : "iphone-done-grouped-timeline")

        for (id, title) in [("done-color", "choose a color"), ("done-second", "second note"), ("done-first", "first note")] {
            row(id, in: thread).tap()
            assertMessage("Thread view test — " + title, in: app)
            if !isPad { goBack(in: app) }
            XCTAssertTrue(thread.waitForExistence(timeout: 5), app.debugDescription)
            assertCurrent(id, in: thread)
        }

        if isPad { if !group.isHittable { showSidebar(in: app) } } else { goBack(in: app) }
        XCTAssertTrue(group.waitForExistence(timeout: 5))
        XCTAssertTrue(group.isHittable)
        open("done-standalone", in: app)
        assertMessage("Standalone answer", in: app)
        if !isPad { goBack(in: app) }
        XCTAssertFalse(thread.isHittable)
        open("done-mixed-answered", in: app)
        assertMessage("Workshop answer", in: app)
        if !isPad { goBack(in: app) }
        XCTAssertTrue(row("done-mixed-open", in: thread).waitForExistence(timeout: 5))
    }

    func testRepliedThreadGathersAfterCachedAcknowledgmentRefreshes() {
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
        let app = launch(scenario: "--harklight-test-completed-thread",
                         extraArguments: ["--harklight-test-cached-thread-outcomes"])
        defer { app.terminate() }

        workspaceTab("Replied", in: app).tap()
        let group = app.descendants(matching: .any)["replied-thread-row"].firstMatch
        let individual = row("done-color", in: app)
        XCTAssertTrue(individual.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["replied-fyi"].exists)
        XCTAssertFalse(group.exists, "A cached acknowledgment must not replace individual Replied history.")

        let refresh = app.buttons["replied-thread-fixture-refresh"]
        XCTAssertTrue(refresh.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        refresh.tap()
        XCTAssertTrue(group.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(group.label.contains("4 messages"))
        XCTAssertFalse(individual.exists)
        XCTAssertFalse(app.buttons["replied-fyi"].exists)
    }

    private func assertCompletedTimeline(in thread: XCUIElement) {
        let asks = thread.staticTexts.matching(NSPredicate(
            format: "identifier == %@ AND label != %@", "inbox-thread-ask", ""
        )).allElementsBoundByIndex
        XCTAssertEqual(asks.map(\.label), ["Show me a choice and a follow-up.", "Show me a few related messages."])
        let positions = ["done-followup", "done-color", "done-second", "done-first"].map { id in
            let member = row(id, in: thread)
            XCTAssertTrue(member.exists, id)
            return member.frame.minY
        }
        for (newer, older) in zip(positions, positions.dropFirst()) {
            XCTAssertLessThan(newer, older)
        }
        guard asks.count == 2 else { return }
        XCTAssertLessThan(asks[0].frame.minY, positions[0])
        XCTAssertLessThan(positions[1], asks[1].frame.minY)
        XCTAssertLessThan(asks[1].frame.minY, positions[2])
    }

    func testReproOpenUnseenThreadedMessage() throws {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = isPad ? .landscapeLeft : .portrait
        var failures: [String] = []
        for attempt in 0..<12 {
            let app = launch(extraArguments: ["--harklight-test-viewed-on-open"])
            for (visit, member) in ["thread-open", "thread-next"].enumerated() {
                let inbox = app.collectionViews.containing(.any, identifier: "request-row-standalone").firstMatch
                let item = row(member, in: inbox)
                XCTAssertTrue(item.waitForExistence(timeout: 5), app.debugDescription)
                item.tap()
                let heading = app.buttons["request-heading"]
                let shown = heading.wait(for: \.isHittable, toEqual: true, timeout: 4)
                capture("repro-\(attempt)-\(visit)-\(shown)")
                if !shown {
                    failures.append("attempt \(attempt) visit \(visit)")
                    print("REPRO-BLANK attempt \(attempt) visit \(visit)\n\(app.debugDescription)")
                    break
                }
                if isPad { continue }
                goBack(in: app)
                XCTAssertTrue(threadList(in: app).waitForExistence(timeout: 5), app.debugDescription)
                goBack(in: app)
                XCTAssertTrue(row("standalone", in: inbox).wait(for: \.isHittable, toEqual: true, timeout: 5),
                              app.debugDescription)
            }
            app.terminate()
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: ", "))
    }

    func testReproPageIntoThreadedMessage() throws {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = isPad ? .landscapeLeft : .portrait
        var failures: [String] = []
        for attempt in 0..<6 {
            let app = launch(extraArguments: ["--harklight-test-card-navigation"])
            open("standalone", in: app)
            assertMessage("Visitor hours", in: app)
            for (step, expected) in [(-1, "Workshop agenda"), (1, "Visitor hours"), (-1, "Workshop agenda"),
                                     (-1, "Workshop update")].enumerated() {
                app.buttons[expected.0 < 0 ? "Previous message" : "Next message"].tap()
                let heading = app.buttons["request-heading"]
                let shown = heading.wait(for: \.isHittable, toEqual: true, timeout: 4)
                    && heading.label.contains(expected.1)
                capture("page-\(attempt)-\(step)-\(shown)")
                if !shown {
                    failures.append("attempt \(attempt) step \(step)")
                    print("REPRO-BLANK attempt \(attempt) step \(step)\n\(app.debugDescription)")
                    break
                }
            }
            app.terminate()
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: ", "))
    }

    func testReproAnswerThenEnterThreadedMessage() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("Requires iPhone.") }
        XCUIDevice.shared.orientation = .portrait
        var failures: [String] = []
        for attempt in 0..<6 {
            let app = launch(extraArguments: ["--harklight-test-settle-thread-answer", "--harklight-test-viewed-on-open"])
            open("thread-open", in: app)
            assertMessage("Workshop update", in: app)
            let noComment = app.buttons["request-no-comment"]
            XCTAssertTrue(noComment.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
            noComment.tap()
            app.buttons["request-finish"].tap()
            // Enter the next threaded message as soon as it can be tapped, from the thread or Inbox.
            let next = app.descendants(matching: .any).matching(identifier: "request-row-thread-next")
            let deadline = Date().addingTimeInterval(8)
            var tapped = false
            while Date() < deadline, !tapped {
                if let hit = next.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) {
                    hit.tap(); tapped = true
                }
            }
            capture("answer-\(attempt)-tapped-\(tapped)")
            let heading = app.buttons["request-heading"]
            let shown = tapped && heading.wait(for: \.isHittable, toEqual: true, timeout: 4)
                && heading.label.contains("Workshop agenda")
            sleep(2)
            capture("answer-\(attempt)-settled-\(shown)")
            let stillShown = heading.exists && heading.isHittable && heading.label.contains("Workshop agenda")
            if !shown || !stillShown {
                failures.append("attempt \(attempt) shown \(shown) settled \(stillShown)")
                print("REPRO-BLANK attempt \(attempt)\n\(app.debugDescription)")
            }
            app.terminate()
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: ", "))
    }

    private func launch(appearance: String = "light",
                        scenario: String = "--harklight-test-thread-navigation",
                        extraArguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list", scenario,
                               "--harklight-message-kind-acceptance"] + extraArguments
        app.launchEnvironment["HARKLIGHT_MESSAGE_KIND_TEST_APPEARANCE"] = appearance
        app.launch()
        return app
    }

    private func row(_ id: String, in container: XCUIElement) -> XCUIElement {
        container.descendants(matching: .any)["request-row-" + id].firstMatch
    }

    private func open(_ id: String, in app: XCUIApplication) {
        let item = row(id, in: app)
        XCTAssertTrue(item.waitForExistence(timeout: 5), app.debugDescription)
        item.tap()
    }

    private func threadList(in app: XCUIApplication) -> XCUIElement {
        app.collectionViews["inbox-thread-list"].firstMatch
    }

    private func assertThreadOrder(in thread: XCUIElement) {
        XCTAssertTrue(thread.staticTexts["Workshop plans"].exists)
        XCTAssertTrue(thread.descendants(matching: .any)["inbox-thread-summary"].firstMatch.exists)
        let answered = row("thread-answered", in: thread)
        let seen = row("thread-seen", in: thread)
        let active = row("thread-open", in: thread)
        let previous = row("thread-next", in: thread)
        XCTAssertTrue(answered.waitForExistence(timeout: 5), thread.debugDescription)
        XCTAssertTrue(seen.exists)
        XCTAssertTrue(active.exists)
        XCTAssertTrue(previous.exists)
        XCTAssertLessThan(active.frame.minY, previous.frame.minY)
        XCTAssertLessThan(previous.frame.minY, seen.frame.minY)
        XCTAssertLessThan(seen.frame.minY, answered.frame.minY)
        let asks = thread.staticTexts.matching(NSPredicate(
            format: "identifier == %@ AND label != %@", "inbox-thread-ask", ""
        )).allElementsBoundByIndex
        XCTAssertEqual(asks.map(\.label), ["Plan the workshop.", "Plan the workshop."])
        guard asks.count == 2 else { return }
        XCTAssertLessThan(asks[0].frame.minY, active.frame.minY)
        XCTAssertLessThan(seen.frame.minY, asks[1].frame.minY)
        XCTAssertLessThan(asks[1].frame.minY, answered.frame.minY)
    }

    private func assertMessage(_ title: String, in app: XCUIApplication) {
        let heading = app.buttons["request-heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(heading.label.contains(title), heading.label)
    }

    private func assertCurrent(_ id: String, in thread: XCUIElement) {
        let item = row(id, in: thread)
        XCTAssertTrue(item.exists)
        XCTAssertTrue(item.isSelected)
    }

    private func goBack(in app: XCUIApplication) {
        let back = workspaceBackButton(in: app)
        XCTAssertTrue(back.waitForExistence(timeout: 5), app.debugDescription)
        back.tap()
    }

    /// Picking a message from Inbox while its thread split is open leaves the thread over
    /// the message, as the system does in overlay mode. Tapping the message closes it.
    private func closeThreadOverlay(showing id: String, in app: XCUIApplication, tapping area: XCUIElement,
                                    name: String) {
        let member = row(id, in: threadList(in: app))
        XCTAssertTrue(member.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        capture(name + "-thread-over-message")
        area.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertTrue(member.wait(for: \.isHittable, toEqual: false, timeout: 5), app.debugDescription)
    }

    private func assertNoCommentCompleted(in app: XCUIApplication) {
        let status = app.descendants(matching: .any)["request-no-comment-status"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(status.value as? String, "Completed", app.debugDescription)
    }

    private func hideSidebar(in app: XCUIApplication) {
        let buttons = app.buttons.matching(identifier: "Hide Sidebar")
        XCTAssertTrue(buttons.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        guard let control = buttons.allElementsBoundByIndex.first(where: \.isHittable) else {
            return XCTFail("No hittable Hide Sidebar button. \(app.debugDescription)")
        }
        control.tap()
    }

    private func showSidebar(in app: XCUIApplication) {
        let sidebar = app.buttons["Show Sidebar"].firstMatch
        XCTAssertTrue(sidebar.waitForExistence(timeout: 5), app.debugDescription)
        sidebar.tap()
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

@MainActor
final class InboxThreadRowStylingUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testPaddedThreadRowsInLightAndDusk() {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = isPad ? .landscapeLeft : .portrait
        for appearance in ["light", "dark"] {
            verifyRows(appearance: appearance, capturePrefix: isPad ? "ipad" : "iphone")
        }
    }

    func testPaddedThreadRowsInDuoViewportInLightAndDusk() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("Requires a simulator large enough to host the Duo viewport.")
        }
        XCUIDevice.shared.orientation = .portrait
        for appearance in ["light", "dark"] {
            verifyRows(appearance: appearance, capturePrefix: "duo-viewport", duoViewport: true)
        }
    }

    private func verifyRows(appearance: String, capturePrefix: String, duoViewport: Bool = false) {
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list", "--harklight-test-thread-row-styling",
                               "--harklight-message-kind-acceptance"]
        if duoViewport {
            app.launchArguments += ["--harklight-ui-diagnostics", "--harklight-test-viewport=duo-unfolded-portrait"]
        }
        app.launchEnvironment["HARKLIGHT_MESSAGE_KIND_TEST_APPEARANCE"] = appearance
        app.launch()
        defer { app.terminate() }

        if duoViewport {
            let viewport = app.descendants(matching: .any)["workspace-test-viewport"].firstMatch
            XCTAssertTrue(viewport.wait(for: \.frame.size.width, toEqual: 669, timeout: 5))
        }
        let initial = row("style-request", in: app)
        if !initial.isHittable, duoViewport { showSidebar(in: app) }
        XCTAssertTrue(initial.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        initial.tap()
        assertDetail("Confirm the schedule", in: app)

        let thread = app.collectionViews["inbox-thread-list"]
        let request = row("style-request", in: thread)
        let note = row("style-note", in: thread)
        let confirmation = row("style-confirmation", in: thread)
        revealThread(ifNeeded: request, in: app, duoViewport: duoViewport)
        XCTAssertTrue(request.isSelected)
        XCTAssertFalse(note.isSelected)
        XCTAssertTrue(request.label.contains("Can we start at ten?"), request.label)
        XCTAssertTrue(note.label.contains("The handouts are printed"), note.label)
        XCTAssertTrue(confirmation.label.contains("The room is reserved"), confirmation.label)

        let firstAsk = thread.staticTexts["Prepare for the workshop."]
        let nextAsk = thread.staticTexts["Reserve the room."]
        XCTAssertTrue(firstAsk.exists)
        XCTAssertTrue(nextAsk.exists)
        capture("\(capturePrefix)-\(appearance)-selected-request", in: app)
        XCTAssertLessThanOrEqual(firstAsk.frame.maxY, request.frame.minY)
        // List accessibility frames include layout padding. Viewport captures
        // measure the visible gaps, while these frames establish the entry order.
        XCTAssertLessThan(request.frame.minY, note.frame.minY)
        XCTAssertLessThan(note.frame.minY, nextAsk.frame.minY)
        XCTAssertLessThanOrEqual(nextAsk.frame.maxY, confirmation.frame.minY)

        note.tap()
        assertDetail("Workshop setup", in: app)
        revealThread(ifNeeded: note, in: app, duoViewport: duoViewport)
        XCTAssertTrue(note.isSelected)
        XCTAssertFalse(request.isSelected)
        capture("\(capturePrefix)-\(appearance)-selected-fyi", in: app)
    }

    private func revealThread(ifNeeded item: XCUIElement, in app: XCUIApplication, duoViewport: Bool) {
        if !item.isHittable {
            if duoViewport {
                showSidebar(in: app)
            } else {
                let back = workspaceBackButton(in: app)
                XCTAssertTrue(back.wait(for: \.isHittable, toEqual: true, timeout: 5))
                back.tap()
            }
        }
        XCTAssertTrue(item.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
    }

    private func showSidebar(in app: XCUIApplication) {
        let buttons = app.buttons.matching(identifier: "Show Sidebar")
        XCTAssertTrue(buttons.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        guard let control = buttons.allElementsBoundByIndex.first(where: \.isHittable) else {
            return XCTFail("No visible Show Sidebar control. \(app.debugDescription)")
        }
        control.tap()
    }

    private func row(_ id: String, in container: XCUIElement) -> XCUIElement {
        container.descendants(matching: .any)["request-row-" + id].firstMatch
    }

    private func assertDetail(_ title: String, in app: XCUIApplication) {
        let heading = app.buttons["request-heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        XCTAssertTrue(heading.label.contains(title), heading.label)
    }

    private func capture(_ title: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = title
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
