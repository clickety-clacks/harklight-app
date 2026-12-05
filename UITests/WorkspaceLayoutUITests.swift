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
            XCTAssertTrue(app.collectionViews.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
            capture("workspace-\(name)-inbox", app)
            captureMessageAndChat("workspace-\(name)", app)
            // Rotate while the app still owns the scene, before returning to the Home Screen.
            if orientation != .portrait { XCUIDevice.shared.orientation = .portrait }
            app.terminate()
        }
    }

    /// Synthetic existing-style comparisons only; no phase-two policy is installed.
    func testExistingStylesForWorkspaceProposal() throws {
        // One hosted job invokes this same selector once per simulator.
        // Four launches on each host give eight distinct capture contexts.
        let cases: [(String, CGSize)]
        if UIDevice.current.userInterfaceIdiom == .pad {
            cases = [
                ("preview-duo-landscape-before", CGSize(width: 951, height: 669)),
                ("preview-duo-landscape-inline", CGSize(width: 951, height: 669)),
                ("preview-ipad-portrait-before", CGSize(width: 669, height: 951)),
                ("preview-ipad-portrait-icons", CGSize(width: 669, height: 951)),
            ]
        } else {
            cases = [
                ("preview-wide-phone-before", CGSize(width: 956, height: 440)),
                ("preview-wide-phone-fullheight", CGSize(width: 956, height: 440)),
                ("preview-short-ipad-inline", CGSize(width: 956, height: 440)),
                ("preview-short-ipad-fullheight", CGSize(width: 956, height: 440)),
            ]
        }
        for (name, size) in cases {
            try XCTContext.runActivity(named: "Synthetic existing-style preview: " + name) { _ in
                XCUIDevice.shared.orientation = size.width > size.height ? .landscapeLeft : .portrait
                let app = try openViewport(name, size: size)
                defer {
                    XCUIDevice.shared.orientation = .portrait
                    app.terminate()
                }
                let viewport = app.descendants(matching: .any)["workspace-test-viewport"].firstMatch
                let physicalWindow = app.windows.firstMatch.frame
                XCTAssertTrue(physicalWindow.insetBy(dx: -1, dy: -1).contains(viewport.frame),
                              "The host must physically fit this preview: \(app.debugDescription)")
                if UIDevice.current.userInterfaceIdiom == .phone {
                    XCTAssertEqual(physicalWindow.width, size.width, accuracy: 1)
                    XCTAssertEqual(physicalWindow.height, size.height, accuracy: 1,
                                   "Popover comparisons must use a physically short window.")
                }
                let host = XCTAttachment(string: "preview=\(name) physicalWindow=\(physicalWindow) logicalWindow=\(viewport.frame) hostIdiom=\(UIDevice.current.userInterfaceIdiom.rawValue)")
                host.name = name + "-host-before-presentation"
                host.lifetime = .keepAlways
                add(host)
                capture(name + "-inbox", app)
                if name == "preview-ipad-portrait-icons" {
                    XCTAssertTrue(app.descendants(matching: .any)["inbox-mailbox-picker-icons"]
                        .firstMatch.waitForExistence(timeout: 5), app.debugDescription)
                }
                captureMessageAndChat(name, app, useExistingInline: name.hasSuffix("-inline"))
                if name.hasSuffix("-fullheight") {
                    // The matched context is the physical host window. This
                    // existing-style preview uses the offered native sheet,
                    // whose width can be inset; it does not assert full width.
                    let viewport = app.descendants(matching: .any)["workspace-test-chat-viewport"].firstMatch
                    let surface = app.descendants(matching: .any)["workspace-test-chat-presentation"].firstMatch
                    let composer = app.textViews["sample-chat-composer"].firstMatch
                    XCTAssertTrue(viewport.exists && surface.exists, app.debugDescription)
                    let viewportFrame = viewport.frame
                    let surfaceFrame = surface.frame
                    let keyboard = app.keyboards.firstMatch
                    let keyboardFrame = keyboard.exists ? String(describing: keyboard.frame) : "absent"
                    let frames = "preview=\(name) window=\(app.windows.firstMatch.frame) surface=\(surfaceFrame) viewport=\(viewportFrame) composer=\(composer.frame) keyboard=\(keyboardFrame)"
                    let geometry = XCTAttachment(string: frames)
                    geometry.name = name + "-presentation-bounds"
                    geometry.lifetime = .keepAlways
                    add(geometry)
                    XCTAssertTrue(surfaceFrame.insetBy(dx: -1, dy: -1).contains(viewportFrame), frames)
                    XCTAssertTrue(composer.isHittable, app.debugDescription)
                    XCTAssertLessThanOrEqual(composer.frame.maxY, app.keyboards.firstMatch.frame.minY + 1)
                }
            }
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
        XCTAssertTrue(app.collectionViews.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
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
        let resize = app.buttons["workspace-viewport-resize"]
        XCTAssertTrue(resize.isHittable, app.debugDescription)
        resize.tap()
        let resized = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.descendants(matching: .any)["workspace-test-viewport"].firstMatch.frame.size == CGSize(width: 507, height: 834)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [resized], timeout: 5), .completed, app.debugDescription)
        XCTAssertTrue(list.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(refresh.label, "available", "Compact lists retain native pull-to-refresh.")
        capture("viewport-resize-scrolled-after", app)
        XCTAssertTrue(target.exists && list.frame.intersects(target.frame),
                      "Changing window size and refresh chrome must keep the scrolled message in view.")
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

    private func captureMessageAndChat(_ name: String, _ app: XCUIApplication,
                                       useExistingInline: Bool = false) {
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
        if useExistingInline {
            XCTAssertFalse(app.popovers.firstMatch.exists, app.debugDescription)
            XCTAssertEqual(app.textViews.matching(identifier: "sample-chat-composer").count, 1,
                           "The inline preview has one composer and opens no second Chat.")
        } else {
            chat.tap()
        }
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

    private func openViewport(_ name: String, size: CGSize, resizeTo: String? = nil) throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples", "--harklight-ui-diagnostics",
                               "--harklight-test-viewport=\(name)"]
        if name == "duo-unfolded-portrait" || name == "preview-ipad-portrait-icons" {
            app.launchArguments.append("--harklight-test-overlay")
        }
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
