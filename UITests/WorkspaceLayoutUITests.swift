import XCTest

@MainActor
final class WorkspaceLayoutUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    func testWorkspaceAndChatAcrossOrientations() {
        defer { XCUIDevice.shared.orientation = .portrait }
        for (name, orientation) in [("portrait", UIDeviceOrientation.portrait), ("landscape", .landscapeLeft)] {
            XCUIDevice.shared.orientation = orientation
            let app = XCUIApplication()
            app.launchArguments = ["--reset-attention-fixture", "--harklight-samples", "--harklight-ui-diagnostics"]
            app.launch()
            showInboxIfNeeded(in: app)
            capture("workspace-\(name)-inbox", app)
            captureMessageAndChat("workspace-\(name)", app)
            // Rotate while the app still owns the scene, before returning to the Home Screen.
            if orientation != .portrait { XCUIDevice.shared.orientation = .portrait }
            app.terminate()
        }
    }

    func testMessageWarningsMenuKeepsBothDialogsReachable() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples", "--harklight-ui-diagnostics",
                               "--harklight-test-copy-dialog", "--harklight-test-skipped-warning"]
        app.launch()
        defer { app.terminate() }
        let row = app.descendants(matching: .any)["request-row-facilities-01"].firstMatch
        showInboxIfNeeded(in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        row.tap()
        XCTAssertTrue(app.buttons["request-heading"].waitForExistence(timeout: 5), app.debugDescription)
        capture("compact-message-warnings-toolbar", app)
        let menu = app.buttons["request-message-warnings"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5), "Both warnings share one toolbar action. \(app.debugDescription)")
        XCTAssertEqual(menu.label, "Message warnings")
        XCTAssertTrue(menu.isHittable, app.debugDescription)
        let finish = app.buttons["request-finish"]
        XCTAssertTrue(finish.exists, "The finish action stays in the toolbar.")
        XCTAssertGreaterThan(finish.frame.width, 0)
        XCTAssertTrue(app.windows.firstMatch.frame.contains(finish.frame), app.debugDescription)
        menu.tap()
        let loadWarning = app.buttons["Message not loaded"].firstMatch
        XCTAssertTrue(loadWarning.waitForExistence(timeout: 5), app.debugDescription)
        capture("compact-message-warnings-menu", app)
        loadWarning.tap()
        XCTAssertTrue(app.staticTexts["message-load-warning-title"].waitForExistence(timeout: 5), app.debugDescription)
        capture("compact-message-load-warning-dialog", app)
        app.terminate()
        app.launch()
        showInboxIfNeeded(in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        row.tap()
        XCTAssertTrue(menu.waitForExistence(timeout: 5), app.debugDescription)
        menu.tap()
        let deliveryWarning = app.buttons["Response not delivered"].firstMatch
        XCTAssertTrue(deliveryWarning.waitForExistence(timeout: 5), app.debugDescription)
        deliveryWarning.tap()
        XCTAssertTrue(app.staticTexts["failed-response-title"].waitForExistence(timeout: 5), app.debugDescription)
        capture("compact-response-warning-dialog", app)
    }

    func testSearchFocusPreservesWindowLayoutAndQuery() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples", "--harklight-ui-diagnostics",
                               "--harklight-profile-workspace"]
        app.launch()
        showInboxIfNeeded(in: app)
        let windowSize = app.windows.firstMatch.frame.size
        let focusStart = Date().timeIntervalSince1970
        let field = workspaceSearchField(in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 5), app.debugDescription)
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        let focusEnd = Date().timeIntervalSince1970
        field.typeText("library review")
        XCTAssertEqual(field.value as? String, "library review")
        XCTAssertEqual(app.windows.firstMatch.frame.size, windowSize)
        let timing = XCTAttachment(string: "focusStart=\(focusStart) focusEnd=\(focusEnd)")
        timing.name = "workspace-search-focus-timing"
        timing.lifetime = .keepAlways
        add(timing)
        capture("workspace-search-focused-keyboard", app)
        XCUIDevice.shared.press(.home)
        app.terminate()
    }

    func testUnfoldedPortraitViewportKeepsSearchChromeWhenKeyboardOpens() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("The documented viewport fixture needs a host display that fits its bounds.")
        }
        XCUIDevice.shared.orientation = .portrait
        let app = try openViewport("duo-unfolded-portrait", size: CGSize(width: 669, height: 951))
        defer { app.terminate() }
        let icons = app.descendants(matching: .any)["inbox-mailbox-picker-icons"].firstMatch
        XCTAssertTrue(icons.waitForExistence(timeout: 5), "The portrait window selects its icon chrome from the real policy.")
        capture("viewport-duo-portrait-before-keyboard", app)
        let viewport = app.descendants(matching: .any)["workspace-test-viewport"].firstMatch
        let beforeKeyboard = viewport.frame
        let search = workspaceSearchField(in: app)
        XCTAssertTrue(search.waitForExistence(timeout: 5), app.debugDescription)
        let list = app.collectionViews.firstMatch
        let inbox = app.buttons["Inbox"].firstMatch
        let replied = app.buttons["Replied"].firstMatch
        XCTAssertTrue(inbox.exists && replied.exists, "Icon tabs retain their VoiceOver labels.")
        XCTAssertTrue(search.isHittable, app.debugDescription)
        XCTAssertTrue((search.placeholderValue ?? "").isEmpty, "The portrait overlay keeps its plain Search field.")
        XCTAssertLessThanOrEqual(search.frame.maxX, list.frame.maxX + 1, "Search stays inside the panel.")
        XCTAssertGreaterThanOrEqual(inbox.frame.minX, list.frame.minX - 1)
        search.tap()
        capture("viewport-duo-portrait-after-focus", app)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        capture("viewport-duo-portrait-keyboard", app)
        let occluded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            viewport.frame.height < beforeKeyboard.height - 20
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [occluded], timeout: 5), .completed,
                       "The real keyboard must reduce the available content height.")
        XCTAssertEqual(viewport.frame.minY, beforeKeyboard.minY, accuracy: 1,
                       "The logical window stays in place while its content shrinks.")
        XCTAssertTrue(icons.exists, "Opening the keyboard must preserve the portrait window's list chrome.")
        search.typeText("library review")
        let queryRetained = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            search.value as? String == "library review"
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [queryRetained], timeout: 5), .completed,
                       "Search must retain the complete query after its UI update.")
        XCTAssertEqual(search.value as? String, "library review")
        capture("viewport-duo-portrait-typed-query", app)
    }

    func testFoldedLandscapeViewportBaseline() throws {
        try captureViewport("duo-folded-landscape", size: CGSize(width: 678, height: 466))
    }

    func testUnfoldedPortraitViewportBaseline() throws {
        try captureViewport("duo-unfolded-portrait", size: CGSize(width: 669, height: 951))
    }

    func testUnfoldedLandscapeViewportBaseline() throws {
        try captureViewport("duo-unfolded-landscape", size: CGSize(width: 951, height: 669))
    }

    func testNarrowIPadSplitViewportBaseline() throws {
        try captureViewport("ipad-split-narrow", size: CGSize(width: 507, height: 834))
    }

    func testWideIPadSplitViewportBaseline() throws {
        try captureViewport("ipad-split-wide", size: CGSize(width: 839, height: 834))
    }

    func testResizingWindowKeepsTheScrolledMessageVisible() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("Needs an iPad host display.") }
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = try openViewport("ipad-split-wide", size: CGSize(width: 839, height: 834),
                                   resizeTo: "ipad-split-narrow")
        defer {
            XCUIDevice.shared.orientation = .portrait
            app.terminate()
        }
        let list = app.collectionViews.firstMatch
        let refresh = app.descendants(matching: .any)["inbox-native-refresh-availability"].firstMatch
        XCTAssertTrue(refresh.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(refresh.label, "unavailable", "The regular sidebar retains its existing release gesture.")
        let target = app.descendants(matching: .any)["sample-information-1"].firstMatch
        for _ in 0..<8 {
            if target.exists && list.frame.insetBy(dx: 0, dy: 140).contains(target.frame) { break }
            list.swipeUp()
        }
        XCTAssertTrue(target.exists && list.frame.insetBy(dx: 0, dy: 140).contains(target.frame), app.debugDescription)
        capture("viewport-resize-scrolled-before", app)
        let before = "Inbox \(list.frame), target \(target.frame)"
        let resize = app.buttons["workspace-viewport-resize"]
        XCTAssertTrue(resize.isHittable, app.debugDescription)
        resize.tap()
        let resized = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.descendants(matching: .any)["workspace-test-viewport"].firstMatch.frame.size == CGSize(width: 507, height: 834)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [resized], timeout: 5), .completed, app.debugDescription)
        showInboxIfNeeded(in: app)
        XCTAssertEqual(refresh.label, "available", "Compact lists retain native pull-to-refresh.")
        capture("viewport-resize-scrolled-after", app)
        let after = "Inbox \(list.frame), target \(target.exists ? String(describing: target.frame) : "absent")"
        XCTAssertTrue(target.exists && list.frame.intersects(target.frame),
                      "Changing window size and refresh chrome must keep the scrolled message in view. " +
                      "Before: \(before). After: \(after).")
    }

    func testListWithoutRefreshCapabilityKeepsNativeRefreshUnavailable() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("Needs an iPad host display.") }
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = try openViewport("ipad-split-narrow", size: CGSize(width: 507, height: 834))
        defer {
            XCUIDevice.shared.orientation = .portrait
            app.terminate()
        }
        let refresh = app.descendants(matching: .any)["inbox-native-refresh-availability"].firstMatch
        XCTAssertTrue(refresh.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(refresh.label, "unavailable", "Local examples offer no server refresh action or spinner.")
    }

    private func captureViewport(_ name: String, size: CGSize) throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("Needs an iPad host display.") }
        XCUIDevice.shared.orientation = name == "duo-unfolded-portrait" ? .portrait : .landscapeLeft
        let app = try openViewport(name, size: size)
        defer {
            XCUIDevice.shared.orientation = .portrait
            app.terminate()
        }
        capture("viewport-\(name)-inbox", app)
        captureMessageAndChat("viewport-\(name)", app)
    }

    private func captureMessageAndChat(_ name: String, _ app: XCUIApplication) {
        let row = app.descendants(matching: .any)["sample-information-2"].firstMatch
        if !row.isHittable {
            let search = workspaceSearchField(in: app)
            XCTAssertTrue(search.waitForExistence(timeout: 5), app.debugDescription)
            search.tap()
            search.typeText("library review\n")
        }
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        if row.isHittable {
            row.tap()
        } else {
            let list = app.collectionViews.firstMatch
            let visible = row.frame.intersection(list.frame).intersection(app.windows.firstMatch.frame)
            XCTAssertFalse(visible.isNull, app.debugDescription)
            XCTAssertGreaterThan(visible.height, 20, app.debugDescription)
            let window = app.windows.firstMatch
            window.coordinate(withNormalizedOffset: CGVector(
                dx: (visible.midX - window.frame.minX) / window.frame.width,
                dy: (visible.midY - window.frame.minY) / window.frame.height)).tap()
        }
        let detail = app.scrollViews["message-card-scroll"]
        XCTAssertTrue(detail.waitForExistence(timeout: 5), app.debugDescription)
        let chat = app.buttons["Chat"].firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
        capture("\(name)-detail", app)
        if name == "viewport-duo-folded-landscape" {
            let policy = app.descendants(matching: .any)["chat-layout-diagnostics"].firstMatch
            XCTAssertTrue(policy.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(policy.label.contains("layout=full-screen"), policy.label)
            XCTAssertTrue(policy.label.contains("sizeClass=compact"), policy.label)
            XCTAssertTrue(policy.label.contains("scene=678x466"), policy.label)
        }
        chat.tap()
        let composer = app.textViews["sample-chat-composer"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
        capture("\(name)-chat", app)
        if name == "viewport-duo-folded-landscape" {
            let viewport = app.descendants(matching: .any)["workspace-test-chat-viewport"].firstMatch
            XCTAssertTrue(viewport.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertEqual(viewport.frame.width, 678, accuracy: 1)
            let surface = app.descendants(matching: .any)["workspace-test-chat-presentation"].firstMatch
            XCTAssertTrue(surface.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertEqual(viewport.frame.height, 466, accuracy: 1,
                           "Offered surface: \(surface.frame). \(app.debugDescription)")
            XCTAssertTrue(surface.frame.insetBy(dx: -1, dy: -1).contains(viewport.frame),
                          "The logical Chat viewport fits the offered presentation surface.")
            XCTAssertTrue(app.windows.firstMatch.frame.contains(viewport.frame), app.debugDescription)
        }
        composer.tap()
        composer.typeText("Layout proof draft")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(composer.value as? String, "Layout proof draft")
        if name == "viewport-duo-folded-landscape" {
            let surface = app.descendants(matching: .any)["workspace-test-chat-presentation"].firstMatch
            XCTAssertTrue(surface.frame.insetBy(dx: -1, dy: -1).contains(composer.frame),
                          "The composer stays inside the keyboard-adjusted presentation surface.")
            XCTAssertTrue(composer.isHittable, app.debugDescription)
            let keyboard = app.keyboards.firstMatch.frame
            if composer.frame.maxX > keyboard.minX && composer.frame.minX < keyboard.maxX {
                XCTAssertLessThanOrEqual(composer.frame.maxY, keyboard.minY + 1,
                                         "The keyboard must not cover the composer.")
            }
        }
        capture("\(name)-chat-keyboard", app)
    }

    func testDuoStandaloneFoldLayoutAndBrand() throws {
        try exerciseDuoLayout(message: "dated-message", title: "Dated Inbox message",
                              scenario: "--harklight-test-inbox-sort-reply", label: "standalone")
    }

    func testDuoThreadFoldLayoutAndBrand() throws {
        try exerciseDuoLayout(message: "thread-open", title: "Workshop update",
                              scenario: "--harklight-test-thread-navigation", label: "threaded")
    }

    private func exerciseDuoLayout(message: String, title: String, scenario: String, label: String) throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("Uses an iPad simulator to fit the unfolded and folded portrait Duo viewports.")
        }
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-fyi-list", scenario, "--harklight-ui-diagnostics",
                               "--harklight-test-viewport=duo-unfolded-portrait",
                               "--harklight-test-resize-to=duo-folded-portrait"]
        app.launch()
        defer { app.terminate() }
        let viewport = app.descendants(matching: .any)["workspace-test-viewport"].firstMatch
        let brand = app.descendants(matching: .any)["inbox-brand"].firstMatch
        let inboxList = app.collectionViews.matching(NSPredicate(format: "identifier != %@", "inbox-thread-list"))
            .containing(.any, identifier: "request-row-" + message).firstMatch
        let item = inboxList.descendants(matching: .any)["request-row-" + message].firstMatch
        let detail = app.scrollViews["message-card-scroll"].firstMatch
        let heading = app.buttons["request-heading"].firstMatch
        let toggle = app.buttons["Show Sidebar"].firstMatch
        let resize = app.buttons["workspace-viewport-resize"].firstMatch

        func record(_ state: String) {
            capture("duo-\(label)-\(state)", app)
            let listFrame = inboxList.exists ? String(describing: inboxList.frame) : "absent"
            let detailFrame = detail.exists ? String(describing: detail.frame) : "absent"
            let brandFrame = brand.exists ? String(describing: brand.frame) : "absent"
            let attachment = XCTAttachment(string:
                "viewport=\(viewport.frame) inbox=\(listFrame) detail=\(detailFrame) brand=\(brandFrame)\n" +
                "Sidebar visible: \(item.isHittable), brand hittable: \(brand.isHittable)")
            attachment.name = "measurements-duo-\(label)-\(state)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        XCTAssertTrue(viewport.wait(for: \.frame.size.width, toEqual: 669, timeout: 5), app.debugDescription)
        if !item.isHittable, toggle.waitForExistence(timeout: 3) { toggle.tap() }
        record("unfolded-inbox")
        XCTAssertTrue(item.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        XCTAssertTrue(brand.isHittable, app.debugDescription)
        item.tap()
        XCTAssertTrue(heading.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(heading.label.contains(title), app.debugDescription)
        record("unfolded-selected")

        for pass in 1...2 {
            resize.tap()
            XCTAssertTrue(viewport.wait(for: \.frame.size.width, toEqual: 466, timeout: 5), app.debugDescription)
            record("folded-selected-\(pass)")
            XCTAssertTrue(heading.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(heading.label.contains(title), app.debugDescription)

            resize.tap()
            XCTAssertTrue(viewport.wait(for: \.frame.size.width, toEqual: 669, timeout: 5), app.debugDescription)
            record("unfolded-selected-\(pass)")
            XCTAssertTrue(heading.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(heading.label.contains(title), app.debugDescription)
        }

        // The system may already show the thread column over the message after unfolding.
        let threadRow = app.collectionViews["inbox-thread-list"].firstMatch
            .descendants(matching: .any)["request-row-" + message].firstMatch
        if !item.isHittable, !(label == "threaded" && threadRow.isHittable) {
            XCTAssertTrue(toggle.waitForExistence(timeout: 5), app.debugDescription)
            toggle.tap()
        } else {
            record("unfolded-column-already-shown")
        }
        if label == "threaded" {
            // The thread opens over Inbox in the same column; the column's Back shows Inbox.
            let thread = app.collectionViews["inbox-thread-list"].firstMatch
            XCTAssertTrue(thread.descendants(matching: .any)["request-row-" + message].firstMatch
                .wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
            XCTAssertFalse(item.isHittable, app.debugDescription)
            record("unfolded-reopened-thread")
            let back = app.navigationBars.buttons.matching(NSPredicate(format: "identifier == 'BackButton' OR label == 'Back' OR label == 'Harklight'")).allElementsBoundByIndex
                .first { $0.isHittable && $0.frame.minX < thread.frame.maxX }
            XCTAssertNotNil(back, app.debugDescription)
            back?.tap()
        }
        record("unfolded-reopened")
        XCTAssertTrue(item.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        XCTAssertTrue(brand.isHittable, app.debugDescription)
    }

    private func showInboxIfNeeded(in app: XCUIApplication,
                                   file: StaticString = #filePath, line: UInt = #line) {
        let list = app.collectionViews.firstMatch
        let showSidebar = app.buttons.matching(identifier: "Show Sidebar")
        let hideSidebar = app.buttons.matching(identifier: "Hide Sidebar")
        let window = app.windows.firstMatch
        // A covered list can keep its frame. Use geometry only when the
        // native split also presents its control for hiding the sidebar.
        let inboxIsVisible = {
            list.isHittable || (list.exists && window.frame.intersects(list.frame) &&
                hideSidebar.allElementsBoundByIndex.contains { window.frame.intersects($0.frame) })
        }
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            inboxIsVisible() || showSidebar.allElementsBoundByIndex.contains(where: \.isHittable)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed, app.debugDescription,
                       file: file, line: line)
        if !inboxIsVisible(), let sidebar = showSidebar.allElementsBoundByIndex.first(where: \.isHittable) {
            sidebar.tap()
        }
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in inboxIsVisible() }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 10), .completed, app.debugDescription,
                       file: file, line: line)
    }

    private func openViewport(_ name: String, size: CGSize, resizeTo: String? = nil) throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples", "--harklight-ui-diagnostics",
                               "--harklight-test-viewport=\(name)"]
        if name == "duo-unfolded-portrait" { app.launchArguments.append("--harklight-test-overlay") }
        if let resizeTo { app.launchArguments.append("--harklight-test-resize-to=\(resizeTo)") }
        app.launch()
        let sized = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.descendants(matching: .any)["workspace-test-viewport"].firstMatch.frame.size == size
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [sized], timeout: 5), .completed, app.debugDescription)
        let list = app.collectionViews.firstMatch
        let sidebar = app.buttons["Show Sidebar"].firstMatch
        if !list.exists && sidebar.exists { sidebar.tap() }
        XCTAssertTrue(list.waitForExistence(timeout: 5), app.debugDescription)
        return app
    }

    private func capture(_ name: String, _ app: XCUIApplication) {
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let probes = ["workspace-test-viewport", "inbox-native-refresh-availability", "inbox-ui-diagnostics", "inbox-split-presentation", "chat-layout-diagnostics"]
            .map { id in
                let element = app.descendants(matching: .any)[id].firstMatch
                guard element.exists else { return "\(id): absent" }
                return "\(id): \(element.label) value=\(element.value.map { String(describing: $0) } ?? "nil")"
            }.joined(separator: "\n")
        let geometry = XCTAttachment(string: "window=\(app.windows.firstMatch.frame)\n\(probes)")
        geometry.name = name + "-geometry"
        geometry.lifetime = .keepAlways
        add(geometry)
    }
}
