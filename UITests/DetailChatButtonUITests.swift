import XCTest

@MainActor
final class DetailChatButtonUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = ProcessInfo.processInfo.environment["HARKLIGHT_CHAT_TEST_LANDSCAPE"] == "1"
            ? .landscapeLeft : .portrait
    }

    func testChatUsesTrailingBottomToolbarAndPresentsPopover() {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples"]
        app.launch()

        XCTAssertTrue(app.buttons["inbox-settings"].waitForExistence(timeout: 10),
                      app.debugDescription)
        openConversationSample(in: app)
        XCTAssertTrue(app.scrollViews["message-card-scroll"].waitForExistence(timeout: 5),
                      app.debugDescription)

        let chat = app.buttons["Chat"]
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
        let screen = app.windows.firstMatch.frame
        XCTAssertGreaterThan(chat.frame.midY, screen.midY,
                             "Chat belongs in the message screen's bottom toolbar.")
        XCTAssertGreaterThan(chat.frame.midX, screen.midX,
                             "Chat is trailing in the bottom toolbar.")
        XCTAssertTrue(chat.isHittable, app.debugDescription)

        chat.tap()
        XCTAssertTrue(app.textViews["sample-chat-composer"].waitForExistence(timeout: 5),
                      app.debugDescription)
    }

    func testDetailChatUsesNativeToolbarInLightMode() {
        verifyToolbarChatButton(appearance: "Light")
    }

    func testDetailChatUsesNativeToolbarInDarkMode() {
        verifyToolbarChatButton(appearance: "Dark")
    }

    func testWideDetailChatButtonAlsoPresentsDismissiblePopover() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("The wide detail presentation requires an iPad layout.")
        }
        defer { XCUIDevice.shared.orientation = .portrait }
        XCUIDevice.shared.orientation = .landscapeLeft

        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples"]
        app.launch()
        openConversationSample(in: app)

        let chat = app.toolbars.buttons["Chat"].exists
            ? app.toolbars.buttons["Chat"] : app.navigationBars.buttons["Chat"]
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(chat.isHittable, app.debugDescription)
        let inlineComposer = app.textViews["sample-chat-composer"]
        XCTAssertTrue(inlineComposer.waitForExistence(timeout: 5),
                      "Wide landscape keeps inline Chat in the detail.")
        chat.tap()

        let popover = app.popovers.firstMatch
        XCTAssertTrue(popover.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(popover.textViews["sample-chat-composer"].exists, app.debugDescription)
        XCTAssertFalse(popover.buttons["conversation-close"].exists, app.debugDescription)
        attachScreenshot("wide-detail-chat-popover-open")
        tapOutside(popover, in: app)
        XCTAssertTrue(popover.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(inlineComposer.exists, "Outside tap leaves inline Chat in the detail.")
        XCTAssertTrue(chat.isHittable, app.debugDescription)
    }

    func testUnreadChatIsExposedAndClearedFromToolbar() {
        let app = XCUIApplication()
        app.launchArguments = ["--attention-fixture", "--harklight-samples"]
        app.launch()

        let search = workspaceSearchField(in: app)
        XCTAssertTrue(search.waitForExistence(timeout: 5), app.debugDescription)
        search.tap()
        search.typeText("studio collection\n")
        let sample = app.descendants(matching: .any)["sample-warning-0"]
        XCTAssertTrue(sample.waitForExistence(timeout: 5), app.debugDescription)
        sample.tap()

        let chat = app.buttons["bubble.left"]
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(chat.value as? String, "1 item",
                       "The native toolbar badge must expose the unread chat count.")
        attachScreenshot("unread-chat-toolbar-badge")
        chat.tap()
        let composer = app.textViews["sample-chat-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5),
                      app.debugDescription)
        dismissChatPopover(app, composer)
        XCTAssertNotEqual(chat.value as? String, "1 item",
                          "Opening the conversation clears its unread indicator.")
        attachScreenshot("chat-toolbar-after-reading")
    }

    func testHorizontalSwipeInsideChatKeepsItOpenAndOutsideTapReturnsToDetail() {
        for direction in ["left", "right"] {
            let app = XCUIApplication()
            app.launchArguments = ["--reset-attention-fixture", "--harklight-samples"]
            app.launch()

            openConversationSample(in: app)
            let chat = app.buttons["Chat"]
            XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
            chat.tap()
            let popover = app.popovers.firstMatch
            XCTAssertTrue(popover.waitForExistence(timeout: 5), app.debugDescription)
            let composer = popover.textViews["sample-chat-composer"]
            XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
            composer.tap()
            composer.typeText("Swipe draft stays saved")
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5),
                          "The horizontal swipe is exercised while the keyboard is up.")

            let history = popover.scrollViews["conversation-history-scroll"]
            XCTAssertTrue(history.waitForExistence(timeout: 5), app.debugDescription)
            let startX: CGFloat = direction == "left" ? 0.9 : 0.1
            let endX: CGFloat = direction == "left" ? 0.1 : 0.9
            let start = history.coordinate(withNormalizedOffset: CGVector(dx: startX, dy: 0.5))
            let end = history.coordinate(withNormalizedOffset: CGVector(dx: endX, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: end,
                        withVelocity: .slow, thenHoldForDuration: 0.1)

            XCTAssertTrue(composer.exists,
                          "A horizontal \(direction) swipe never closes Chat. \(app.debugDescription)")
            XCTAssertEqual(composer.value as? String, "Swipe draft stays saved")

            if direction == "left" {
                captureLastMessage(in: popover, keyboard: "up")
            }

            dismissChatPopover(app, composer)
            let detail = app.scrollViews["message-card-scroll"]
            XCTAssertTrue(detail.waitForExistence(timeout: 5),
                          "Dismissing Chat returns to the selected message detail. \(app.debugDescription)")
            XCTAssertTrue(chat.isHittable, app.debugDescription)
            XCTAssertFalse(composer.exists, app.debugDescription)

            let reopenedChat = app.buttons["Chat"]
            XCTAssertTrue(reopenedChat.waitForExistence(timeout: 5), app.debugDescription)
            reopenedChat.tap()
            let reopenedComposer = popover.textViews["sample-chat-composer"]
            XCTAssertTrue(reopenedComposer.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertEqual(reopenedComposer.value as? String, "Swipe draft stays saved",
                           "Dismissing Chat keeps its unsent draft for an intentional reopen.")
            if direction == "left" {
                XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
                captureLastMessage(in: popover, keyboard: "down")
            }
            app.terminate()
        }
    }

    func testLeadingEdgeSwipeKeepsChatOpenAndNavigatesBackAfterDismissal() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples"]
        app.launch()
        openConversationSample(in: app)

        guard app.buttons["BackButton"].isHittable else {
            throw XCTSkip("The current layout shows the inbox beside the detail instead of a back stack.")
        }

        let detail = app.scrollViews["message-card-scroll"]
        let chat = app.buttons["Chat"]
        let popover = app.popovers.firstMatch
        chat.tap()
        XCTAssertTrue(popover.waitForExistence(timeout: 5))
        swipeFromLeadingEdge(in: app)
        XCTAssertTrue(popover.exists, "A leading-edge swipe keeps the popover open.")
        XCTAssertTrue(detail.exists, "A leading-edge swipe cannot navigate away while Chat is open.")
        tapOutside(popover, in: app)
        XCTAssertTrue(popover.waitForNonExistence(timeout: 5))
        swipeFromLeadingEdge(in: app)
        XCTAssertTrue(detail.waitForNonExistence(timeout: 5),
                      "Swipe-back returns to the inbox after closing Chat.")
        XCTAssertTrue(app.collectionViews.firstMatch.isHittable)
    }

    private func swipeFromLeadingEdge(in app: XCUIApplication) {
        let window = app.windows.firstMatch
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.38))
        let end = window.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.38))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0)
    }

    func testComposerSidewaysDragsNeverCloseChatAndTapOutsideDoes() {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples"]
        app.launch()
        defer { app.terminate() }

        openConversationSample(in: app)
        let chatButton = app.buttons["Chat"]
        XCTAssertTrue(chatButton.waitForExistence(timeout: 5), app.debugDescription)
        chatButton.tap()

        let popover = app.popovers.firstMatch
        XCTAssertTrue(popover.waitForExistence(timeout: 5), app.debugDescription)
        let composer = popover.textViews["sample-chat-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
        let addAttachment = popover.buttons["Add sample attachment"]
        for _ in 0..<4 {
            XCTAssertTrue(addAttachment.isHittable, app.debugDescription)
            addAttachment.tap()
            let photo = app.buttons["Photos"]
            XCTAssertTrue(photo.waitForExistence(timeout: 5), app.debugDescription)
            photo.tap()
        }

        // Attachments show as thumbnails above the composer row.
        let attachmentStrip = popover.scrollViews["sample-chat-attachments"]
        XCTAssertTrue(attachmentStrip.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(attachmentStrip.isHittable, app.debugDescription)

        composer.tap()
        let draft = "The composer draft survives sideways drags."
        composer.typeText(draft)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), app.debugDescription)

        let start = attachmentStrip.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
        start.press(forDuration: 0.05,
                    thenDragTo: start.withOffset(CGVector(dx: -110, dy: 0)),
                    withVelocity: .fast,
                    thenHoldForDuration: 0.1)
        XCTAssertTrue(composer.exists,
                      "A long sideways drag over the composer area keeps Chat open. \(app.debugDescription)")
        XCTAssertEqual(composer.value as? String, draft)

        // Selecting text and dragging its handle sideways must not close Chat.
        composer.doubleTap()
        let handleStart = composer.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        handleStart.press(forDuration: 0.6,
                          thenDragTo: handleStart.withOffset(CGVector(dx: 140, dy: 0)),
                          withVelocity: .slow, thenHoldForDuration: 0.1)
        XCTAssertTrue(composer.exists,
                      "Moving the selection in the composer keeps Chat open. \(app.debugDescription)")
        attachScreenshot("chat-open-after-selection-drag")
        let shortTextDragStart = composer.coordinate(
            withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
        shortTextDragStart.press(forDuration: 0.05,
                                 thenDragTo: shortTextDragStart.withOffset(
                                    CGVector(dx: -40, dy: 0)),
                                 withVelocity: .slow,
                                 thenHoldForDuration: 0.1)
        XCTAssertTrue(composer.exists,
                      "A short text-editing movement does not dismiss Chat. \(app.debugDescription)")
        XCTAssertEqual(composer.value as? String, draft)
        attachScreenshot("chat-open-after-short-composer-drag")

        // Reopen without focusing the editor so the keyboard leaves the outside area clear.
        dismissChatPopover(app, composer)
        chatButton.tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(composer.value as? String, draft)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        tapOutside(popover, in: app)
        XCTAssertTrue(popover.waitForNonExistence(timeout: 5),
                      "Tapping outside the popover closes Chat. \(app.debugDescription)")
        XCTAssertTrue(chatButton.isHittable, app.debugDescription)
    }

    func testKeyboardUpOutsideTapClosesChatOnceAndKeepsTheDraft() {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples"]
        app.launch()
        defer { app.terminate() }

        openConversationSample(in: app)
        let chatButton = app.buttons["Chat"]
        XCTAssertTrue(chatButton.waitForExistence(timeout: 5), app.debugDescription)
        chatButton.tap()
        let popover = app.popovers.firstMatch
        XCTAssertTrue(popover.waitForExistence(timeout: 5), app.debugDescription)
        let composer = popover.textViews["sample-chat-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
        composer.tap()
        let draft = "Kept after an outside tap."
        composer.typeText(draft)
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), app.debugDescription)

        // A tap inside Chat, on its history, keeps it open.
        let history = popover.scrollViews["conversation-history-scroll"]
        XCTAssertTrue(history.waitForExistence(timeout: 5), app.debugDescription)
        history.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        XCTAssertTrue(popover.exists, "A tap inside Chat keeps it open. \(app.debugDescription)")
        XCTAssertTrue(composer.exists, app.debugDescription)

        // Scrolling the history keeps it open.
        history.swipeDown()
        XCTAssertTrue(popover.exists, "Scrolling inside Chat keeps it open. \(app.debugDescription)")

        // Moving the selection in the composer keeps it open.
        if !keyboard.exists { composer.tap() }
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), app.debugDescription)
        composer.doubleTap()
        let handleStart = composer.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        handleStart.press(forDuration: 0.6,
                          thenDragTo: handleStart.withOffset(CGVector(dx: 120, dy: 0)),
                          withVelocity: .slow, thenHoldForDuration: 0.1)
        XCTAssertTrue(popover.exists, "A selection drag keeps Chat open. \(app.debugDescription)")
        XCTAssertTrue(keyboard.exists, app.debugDescription)
        attachScreenshot("chat-keyboard-up-before-outside-tap")

        // One deliberate outside tap, with the keyboard still up, closes both.
        tapOutside(popover, in: app)
        XCTAssertTrue(popover.waitForNonExistence(timeout: 5),
                      "One outside tap closes Chat while the keyboard is up. \(app.debugDescription)")
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5),
                      "The same tap lowers the keyboard. \(app.debugDescription)")

        chatButton.tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(composer.value as? String, draft, "Reopening Chat keeps the draft.")
        attachScreenshot("chat-reopened-with-draft")
    }

    /// Something Chat shows on top of itself (here its attachment menu) owns
    /// the taps while it's up; a tap outside the popover then doesn't close
    /// Chat. Once it's gone, an outside tap closes Chat again.
    func testOutsideTapIgnoredWhileChatShowsItsOwnPresentation() {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples"]
        app.launch()
        defer { app.terminate() }

        openConversationSample(in: app)
        let chatButton = app.buttons["Chat"]
        XCTAssertTrue(chatButton.waitForExistence(timeout: 5), app.debugDescription)
        chatButton.tap()
        let popover = app.popovers.firstMatch
        XCTAssertTrue(popover.waitForExistence(timeout: 5), app.debugDescription)
        let composer = popover.textViews["sample-chat-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)

        let addAttachment = popover.buttons["Add sample attachment"]
        XCTAssertTrue(addAttachment.waitForExistence(timeout: 5), app.debugDescription)
        addAttachment.tap()
        let photos = app.buttons["Photos"]
        XCTAssertTrue(photos.waitForExistence(timeout: 5), app.debugDescription)
        let menuFrame = photos.frame
        // Tap outside the Chat popover while the menu is up.
        let window = app.windows.firstMatch
        let frame = window.frame
        let outside = CGPoint(x: frame.midX, y: max(popover.frame.maxY + 20, menuFrame.maxY + 20))
        if frame.contains(outside), !popover.frame.contains(outside) {
            window.coordinate(withNormalizedOffset: CGVector(dx: (outside.x - frame.minX) / frame.width,
                                                             dy: (outside.y - frame.minY) / frame.height)).tap()
        } else {
            tapOutside(popover, in: app)
        }
        XCTAssertTrue(composer.exists, "Chat stays while its own menu is up. \(app.debugDescription)")
        XCTAssertTrue(popover.exists, app.debugDescription)

        // With the menu gone, the outside tap closes Chat as usual.
        if photos.exists { photos.tap() }
        XCTAssertTrue(photos.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(composer.exists, app.debugDescription)
        tapOutside(popover, in: app)
        XCTAssertTrue(popover.waitForNonExistence(timeout: 5),
                      "An outside tap closes Chat once its menu is gone. \(app.debugDescription)")
    }

    func testDetailVersionIndicatorOpensReadOnlyHistoricalMessageAndChatHasNoVersionPicker() {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples"]
        app.launch()

        let search = workspaceSearchField(in: app)
        XCTAssertTrue(search.waitForExistence(timeout: 10), app.debugDescription)
        search.tap()
        search.typeText("Archive\n")
        let revised = app.descendants(matching: .any)["sample-approval-2"]
        XCTAssertTrue(revised.waitForExistence(timeout: 10), app.debugDescription)
        tapWorkspaceRow(revised, in: app)

        let versionIndicator = app.descendants(matching: .any)["request-update-fact"]
        XCTAssertTrue(versionIndicator.waitForExistence(timeout: 5), app.debugDescription)
        versionIndicator.tap()
        let original = app.buttons["Original version"]
        XCTAssertTrue(original.waitForExistence(timeout: 5), app.debugDescription)
        original.tap()

        let historicalContent = app.scrollViews["historical-message-version"]
        XCTAssertTrue(historicalContent.waitForExistence(timeout: 5), app.debugDescription)
        let historicalTitle = app.staticTexts["historical-version-title"]
        let historicalBody = app.staticTexts["historical-version-body"]
        XCTAssertTrue(historicalTitle.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(historicalBody.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(historicalTitle.isHittable, app.debugDescription)
        XCTAssertTrue(historicalBody.isHittable, app.debugDescription)
        attachScreenshot("detail-original-message-version-read-only")
        XCTAssertFalse(historicalContent.buttons["request-finish"].exists,
                       "A historical message version is available for reading and has no Send action.")

        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["sample-finish"].waitForExistence(timeout: 5),
                      "The current version's local response flow remains available.")
        let chat = app.buttons["Chat"]
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
        chat.tap()
        XCTAssertTrue(app.textViews["sample-chat-composer"].waitForExistence(timeout: 5),
                      app.debugDescription)
        XCTAssertFalse(app.buttons["conversation-revision-picker"].exists,
                       "Chat stays on the current question version without a version picker.")
    }

    private func openConversationSample(in app: XCUIApplication) {
        let row = app.descendants(matching: .any)["sample-information-2"]
        if !row.isHittable {
            let search = workspaceSearchField(in: app)
            XCTAssertTrue(search.waitForExistence(timeout: 5), app.debugDescription)
            search.tap()
            search.typeText("library review\n")
        }
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        tapWorkspaceRow(row, in: app)
    }

    private func tapWorkspaceRow(_ row: XCUIElement, in app: XCUIApplication) {
        if row.isHittable {
            row.tap()
            return
        }
        // The landscape split sidebar can expose a visible row while XCTest
        // reports the accessibility element itself as unhittable.
        let window = app.windows.firstMatch
        let frame = window.frame
        let list = app.collectionViews.firstMatch
        let viewport = list.frame.intersection(frame).insetBy(dx: 12, dy: 70)
        var visible = row.frame.intersection(viewport)
        for _ in 0..<4 where visible.isNull || visible.height < 20 {
            if row.frame.midY < viewport.midY { list.swipeDown() } else { list.swipeUp() }
            visible = row.frame.intersection(viewport)
        }
        guard !visible.isNull, visible.height >= 20 else {
            XCTFail("Expected a visible workspace row. \(app.debugDescription)")
            return
        }
        window.coordinate(withNormalizedOffset: CGVector(
            dx: (visible.midX - frame.minX) / frame.width,
            dy: (visible.midY - frame.minY) / frame.height)).tap()
    }

    private func verifyToolbarChatButton(appearance: String) {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples",
                               "-uiUserInterfaceStyle", appearance]
        app.launch()

        XCTAssertTrue(app.buttons["inbox-settings"].waitForExistence(timeout: 10), app.debugDescription)
        openConversationSample(in: app)

        XCTAssertTrue(app.scrollViews["message-card-scroll"].waitForExistence(timeout: 5), app.debugDescription)
        let chat = app.toolbars.buttons["Chat"].exists
            ? app.toolbars.buttons["Chat"] : app.navigationBars.buttons["Chat"]
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(chat.isHittable, app.debugDescription)
        XCTAssertFalse(app.scrollViews["message-card-scroll"].buttons["Chat"].exists,
                       "Chat belongs to the navigation container, not the message card.")
        XCTAssertFalse(app.buttons["Later"].exists, app.debugDescription)
        XCTAssertFalse(app.staticTexts["Not now"].exists, app.debugDescription)

        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "request-detail-chat-\(appearance.lowercased())"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.name = "request-detail-chat-\(appearance.lowercased())-hierarchy"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)

        chat.tap()
        let composer = app.textViews["sample-chat-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.popovers.buttons["conversation-close"].exists, app.debugDescription)
        attachScreenshot("chat-popover-open-\(appearance.lowercased())")
        if appearance == "Light" {
            composer.tap()
            composer.typeText("Draft survives dismissal")
        }
        dismissChatPopover(app, composer)
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(chat.isHittable, app.debugDescription)
        XCTAssertFalse(composer.exists, app.debugDescription)
        chat.tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 5),
                      "The toolbar Chat button must keep reopening its popover. \(app.debugDescription)")
        if appearance == "Light" {
            XCTAssertEqual(composer.value as? String, "Draft survives dismissal",
                           "Closing the popover must preserve the unsent chat draft.")
        }
        attachScreenshot("chat-popover-reopened-\(appearance.lowercased())")
    }

    private func dismissChatPopover(_ app: XCUIApplication, _ composer: XCUIElement) {
        let popover = app.popovers.firstMatch
        tapOutside(popover, in: app)
        XCTAssertTrue(popover.waitForNonExistence(timeout: 5),
                      "An outside tap dismisses Chat. \(app.debugDescription)")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5),
                      "The same outside tap lowers the keyboard. \(app.debugDescription)")
        XCTAssertTrue(composer.waitForNonExistence(timeout: 5),
                      "An outside tap dismisses Chat. \(app.debugDescription)")
    }

    private func captureLastMessage(in popover: XCUIElement, keyboard: String) {
        let history = popover.scrollViews["conversation-history-scroll"]
        let lastMessage = history.staticTexts["Could you check whether this message reached anyone?"]
        let composer = popover.otherElements["sample-chat-input-surface"]
        for _ in 0..<4 {
            if lastMessage.exists && history.frame.contains(lastMessage.frame) { break }
            history.swipeUp(velocity: .fast)
        }
        XCTAssertTrue(lastMessage.isHittable)
        XCTAssertTrue(history.frame.contains(lastMessage.frame),
                      "The last message is fully visible with the keyboard \(keyboard).")
        XCTAssertLessThan(lastMessage.frame.maxY, composer.frame.minY,
                          "The last message is clear of the composer with the keyboard \(keyboard).")
        attachScreenshot("chat-last-message-keyboard-\(keyboard)")
    }

    private func attachScreenshot(_ name: String) {
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
