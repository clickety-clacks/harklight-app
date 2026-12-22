import XCTest

@MainActor
final class DetailChatButtonUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = ProcessInfo.processInfo.environment["HARKLIGHT_CHAT_TEST_LANDSCAPE"] == "1"
            ? .landscapeLeft : .portrait
    }

    func testChatUsesTrailingBottomToolbarAndPresentsPopover() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples", "--harklight-ui-diagnostics"]
        app.launch()

        revealInboxIfHidden(in: app)
        XCTAssertTrue(waitForInboxToolbar(in: app, timeout: 10),
                      app.debugDescription)
        openConversationSample(in: app)
        try skipIfChatFillsScreen(app)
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

    func testDetailChatUsesNativeToolbarInLightMode() throws {
        try verifyToolbarChatButton(appearance: "Light")
    }

    func testDetailChatUsesNativeToolbarInDarkMode() throws {
        try verifyToolbarChatButton(appearance: "Dark")
    }

    func testWideDetailChatButtonAlsoPresentsDismissiblePopover() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("The wide detail presentation requires an iPad layout.")
        }
        defer { XCUIDevice.shared.orientation = .portrait }
        XCUIDevice.shared.orientation = .landscapeLeft

        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples", "--harklight-ui-diagnostics"]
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

    func testUnreadChatIsExposedAndClearedFromToolbar() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--attention-fixture", "--harklight-samples", "--harklight-ui-diagnostics"]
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

    func testHorizontalSwipeInsideChatKeepsItOpenAndOutsideTapReturnsToDetail() throws {
        for direction in ["left", "right"] {
            let app = XCUIApplication()
            app.launchArguments = ["--reset-attention-fixture", "--harklight-samples", "--harklight-ui-diagnostics"]
            app.launch()

            openConversationSample(in: app)
            try skipIfChatFillsScreen(app)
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
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples", "--harklight-ui-diagnostics"]
        app.launch()
        openConversationSample(in: app)
        try skipIfChatFillsScreen(app)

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

    func testComposerSidewaysDragsNeverCloseChatAndTapOutsideDoes() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples", "--harklight-ui-diagnostics"]
        app.launch()
        defer { app.terminate() }

        openConversationSample(in: app)
        try skipIfChatFillsScreen(app)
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

    func testKeyboardUpOutsideTapClosesChatOnceAndKeepsTheDraft() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples", "--harklight-ui-diagnostics"]
        app.launch()
        defer { app.terminate() }

        openConversationSample(in: app)
        try skipIfChatFillsScreen(app)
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
    func testOutsideTapIgnoredWhileChatShowsItsOwnPresentation() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples", "--harklight-ui-diagnostics"]
        app.launch()
        defer { app.terminate() }

        openConversationSample(in: app)
        try skipIfChatFillsScreen(app)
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

    /// A folded Duo or other short compact screen shows Chat full height, not a
    /// popover. Records the window size so the threshold can be checked per device.
    /// Turning a large iPhone collapses or expands the split view, which moves
    /// the open message to another navigation container. Chat's bottom bar
    /// has to follow it, whichever way the message was first opened.
    func testChatButtonStaysInTheBottomBarAfterEachRotation() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("Needs an iPhone window.") }
        defer { XCUIDevice.shared.orientation = .portrait }
        for start in [UIDeviceOrientation.portrait, .landscapeLeft] {
            let app = XCUIApplication()
            app.launchArguments = ["--reset-attention-fixture", "--harklight-samples", "--harklight-ui-diagnostics"]
            XCUIDevice.shared.orientation = start
            app.launch()
            openConversationSample(in: app)
            let turns: [UIDeviceOrientation] = start.isLandscape
                ? [.landscapeLeft, .portrait, .landscapeLeft, .portrait]
                : [.portrait, .landscapeLeft, .portrait, .landscapeLeft]
            for orientation in turns {
                XCUIDevice.shared.orientation = orientation
                let name = "\(orientation.isLandscape ? "landscape" : "portrait") after a \(start.isLandscape ? "landscape" : "portrait") start"
                let window = app.windows.firstMatch
                let deadline = Date().addingTimeInterval(5)
                while Date() < deadline, (window.frame.width > window.frame.height) != orientation.isLandscape {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                }
                XCTAssertEqual(window.frame.width > window.frame.height, orientation.isLandscape,
                               "The device turned to \(name).")
                let chat = app.buttons["Chat"]
                XCTAssertTrue(chat.waitForExistence(timeout: 5), "Chat stays available in \(name). \(app.debugDescription)")
                XCTAssertTrue(chat.isHittable, "Chat can be tapped in \(name). \(app.debugDescription)")
                XCTAssertGreaterThan(chat.frame.midY, window.frame.midY, "Chat stays in the bottom bar in \(name).")
            }
            app.terminate()
        }
    }

    func testShortCompactScreenShowsChatFullScreenAndSwipeDownCloses() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples", "--harklight-ui-diagnostics"]
        app.launch()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 5))
        let size = window.frame.size
        let sizeNote = XCTAttachment(string: "window \(Int(size.width))x\(Int(size.height)) points")
        sizeNote.name = "chat-layout-window-size"
        sizeNote.lifetime = .keepAlways
        add(sizeNote)
        openConversationSample(in: app)
        // The app's own size class decides; the test checks it against the
        // documented rule (compact width and shorter than 740 points).
        let layout = chatLayout(in: app)
        let sizeNote2 = XCTAttachment(string: layout.label)
        sizeNote2.name = "chat-layout-window-size-probe"
        sizeNote2.lifetime = .keepAlways
        add(sizeNote2)
        let fillsScreen = layout.compact && size.height < 740
        XCTAssertEqual(layout.fullScreen, fillsScreen, "Layout follows the size rule. \(layout.label)")
        let chatButton = app.buttons["Chat"]
        XCTAssertTrue(chatButton.waitForExistence(timeout: 5), app.debugDescription)
        chatButton.tap()
        let composer = app.textViews["sample-chat-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(app.popovers.firstMatch.exists, !fillsScreen,
                       "Popover only when the layout keeps it. \(app.debugDescription)")
        guard fillsScreen else {
            // Taller or wider screens keep the popover; rotate with Chat and a
            // draft open to check the layout follows and nothing is lost.
            composer.tap()
            composer.typeText("Rotating draft.")
            try checkRotationKeepsChatAndDraft(app, composer: composer, draft: "Rotating draft.")
            return
        }
        XCTAssertFalse(app.popovers.firstMatch.exists,
                       "A short compact screen shows Chat full height, not a popover. \(app.debugDescription)")
        // Full screen spans the screen width. (The composer itself shares its
        // row with the attachment and Send buttons, so on a 375-point screen
        // it's narrower than 60%.)
        XCTAssertEqual(app.scrollViews["conversation-history-scroll"].firstMatch.frame.width, size.width, accuracy: 1,
                       "Full-screen Chat spans the screen width. \(app.debugDescription)")

        composer.tap()
        let draft = "Typed on a short screen."
        composer.typeText(draft)
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertLessThanOrEqual(composer.frame.maxY, keyboard.frame.minY + 1,
                                 "The composer stays above the keyboard. \(app.debugDescription)")
        attachScreenshot("chat-full-screen-keyboard-up")

        // Sideways drags inside Chat never close it.
        let history = app.scrollViews["conversation-history-scroll"]
        XCTAssertTrue(history.waitForExistence(timeout: 5), app.debugDescription)
        for dx in [-0.6, 0.6] {
            let start = history.coordinate(withNormalizedOffset: CGVector(dx: dx < 0 ? 0.8 : 0.2, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: dx * size.width, dy: 0)),
                        withVelocity: .slow, thenHoldForDuration: 0.1)
            XCTAssertTrue(composer.exists, "A sideways drag keeps full-screen Chat open. \(app.debugDescription)")
        }
        // A selection drag keeps it open too.
        composer.doubleTap()
        let handle = composer.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        handle.press(forDuration: 0.6, thenDragTo: handle.withOffset(CGVector(dx: 100, dy: 0)),
                     withVelocity: .slow, thenHoldForDuration: 0.1)
        XCTAssertTrue(composer.exists, app.debugDescription)

        // The standard swipe down from the sheet's grabber closes it, keeping the draft.
        swipeChatSheetDown(in: app)
        XCTAssertTrue(composer.waitForNonExistence(timeout: 5),
                      "Swiping the sheet down closes Chat. \(app.debugDescription)")
        XCTAssertTrue(chatButton.isHittable, app.debugDescription)
        chatButton.tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(composer.value as? String, draft, "Reopening Chat keeps the draft.")
        // A short portrait start, rotated with Chat and the draft open.
        try checkRotationKeepsChatAndDraft(app, composer: composer, draft: draft)
    }

    /// A native presentation can adapt during rotation. Chat must still have a
    /// working dismissal after returning to portrait, without losing the draft.
    func testChatCanCloseAfterPortraitLandscapePortraitWithUnsentDraft() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else {
            throw XCTSkip("The reproduction requires the selected native iPhone simulator.")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples", "--harklight-ui-diagnostics"]
        app.launch()
        defer {
            XCUIDevice.shared.orientation = .portrait
            app.terminate()
        }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 5))
        guard window.frame.height >= 740 else {
            XCTFail("The selected iPhone must start with a portrait window at least 740 points tall.")
            return
        }
        openConversationSample(in: app)
        let chat = app.buttons["Chat"]
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
        chat.tap()
        let composer = app.textViews["sample-chat-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.popovers.firstMatch.exists, "Portrait starts with a native popover.")
        let draft = "Keep this unsent note through both rotations."
        composer.tap()
        composer.typeText(draft)

        // Keep this same presentation open across BOTH rotations.
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = orientation
            let landscape = orientation.isLandscape
            let oriented = NSPredicate { _, _ in
                (window.frame.width > window.frame.height) == landscape
            }
            XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: oriented, evaluatedWith: nil)], timeout: 10),
                           .completed, "The device completes the rotation.")
            XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertEqual(composer.value as? String, draft, "Rotation keeps the unsent note.")
            let name = landscape ? "landscape" : "portrait"
            let metadata = XCTAttachment(string: "window=\(window.frame); \(chatLayout(in: app).label)\n\(app.debugDescription)")
            metadata.name = "chat-round-trip-\(name)-hierarchy"
            metadata.lifetime = .keepAlways
            add(metadata)
            attachScreenshot("chat-round-trip-\(name)")
        }

        if app.popovers.firstMatch.exists {
            tapOutside(app.popovers.firstMatch, in: app)
        } else {
            // Use the actual native grabber, never a history drag.
            swipeChatSheetDown(in: app)
        }
        XCTAssertTrue(composer.waitForNonExistence(timeout: 5),
                      "Chat must remain dismissible after both rotations. \(app.debugDescription)")
        XCTAssertTrue(chat.isHittable, "Dismissal returns to the same message.")
        chat.tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(composer.value as? String, draft, "Closing and reopening preserves the unsent note.")
        XCTAssertTrue(app.popovers.firstMatch.exists, "A fresh portrait open uses the current popover layout.")
        attachScreenshot("chat-round-trip-reopened-draft")
    }

    /// Folding or rotating an iPhone Duo with Chat open converts it between a
    /// popover and a full-height sheet. The app must survive with Chat open.
    func testChatSurvivesRotationThatChangesWindowWidth() throws {
        let (app, composer) = try openChatInFoldingWindow("rotation", orientation: .portrait)
        defer {
            XCUIDevice.shared.orientation = .portrait
            app.terminate()
        }
        XCTAssertTrue(app.popovers.firstMatch.exists, "A wide window starts with a popover. \(app.debugDescription)")
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait, .landscapeRight, .portrait] {
            XCUIDevice.shared.orientation = orientation
            let width = orientation.isLandscape ? "sizeClass=compact" : "sizeClass=regular"
            waitForWindow(width, landscape: orientation.isLandscape, in: app)
            XCTAssertTrue(composer.waitForExistence(timeout: 5), "Chat stays open after rotating.")
        }
        XCTAssertTrue(app.popovers.firstMatch.exists, "Chat returns to a popover in the wide window.")
    }

    /// After the app leaves the screen, the system resizes it to picture it for
    /// the app switcher. With Chat open, that must not end the app.
    func testChatSurvivesLeavingAppWhileWindowWidthChanges() throws {
        let (app, composer) = try openChatInFoldingWindow("background", orientation: .landscapeLeft)
        defer {
            XCUIDevice.shared.orientation = .portrait
            app.terminate()
        }
        XCTAssertFalse(app.popovers.firstMatch.exists, "A narrow, short window starts with the sheet.")
        for _ in 0..<3 {
            XCUIDevice.shared.press(.home)
            XCTAssertFalse(app.wait(for: .notRunning, timeout: 5), "The app keeps running after it leaves the screen.")
            app.activate()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
            XCTAssertTrue(composer.waitForExistence(timeout: 5), "Chat is still open on return.")
        }
    }

    private func openChatInFoldingWindow(_ mode: String,
                                         orientation: UIDeviceOrientation) throws -> (XCUIApplication, XCUIElement) {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("Needs an iPhone window.") }
        XCUIDevice.shared.orientation = orientation
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples", "--harklight-ui-diagnostics",
                               "--harklight-test-fold=\(mode)"]
        app.launch()
        let sidebar = app.buttons["Show Sidebar"].firstMatch
        if sidebar.waitForExistence(timeout: 3), sidebar.isHittable { sidebar.tap() }
        openConversationSample(in: app)
        let chat = app.buttons["Chat"].firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
        chat.tap()
        let composer = app.textViews["sample-chat-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
        return (app, composer)
    }

    private func waitForWindow(_ width: String, landscape: Bool, in app: XCUIApplication) {
        let window = app.windows.firstMatch
        let probe = app.descendants(matching: .any)["chat-layout-diagnostics"].firstMatch
        let changed = NSPredicate { _, _ in
            app.state == .notRunning ||
                ((window.frame.width > window.frame.height) == landscape && probe.exists && probe.label.contains(width))
        }
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: changed, evaluatedWith: nil)], timeout: 10), .completed,
                       "The window changes to \(width).")
        XCTAssertNotEqual(app.state, .notRunning, "The app survives the change to \(width).")
    }

    /// Mike's folded-Duo report: a multi-line draft with the keyboard up squeezed
    /// the history to one line. Runs on every size: the composer caps its height
    /// and scrolls inside, and history keeps most of the space.
    func testMultilineComposerWithKeyboardUpKeepsHistoryUsable() {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples", "--harklight-ui-diagnostics"]
        app.launch()
        defer { app.terminate() }

        openConversationSample(in: app)
        let chatButton = app.buttons["Chat"]
        XCTAssertTrue(chatButton.waitForExistence(timeout: 5), app.debugDescription)
        chatButton.tap()
        let composer = app.textViews["sample-chat-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
        let history = app.scrollViews["conversation-history-scroll"]
        XCTAssertTrue(history.waitForExistence(timeout: 5), app.debugDescription)
        composer.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), app.debugDescription)
        let oneLine = composer.frame.height
        let lines = (1...8).map { "Line \($0) of a long draft that wraps on a narrow screen." }
        composer.typeText(lines.joined(separator: " "))
        XCTAssertTrue(keyboard.exists, app.debugDescription)

        let size = app.windows.firstMatch.frame.size
        let note = XCTAttachment(string: "window \(Int(size.width))x\(Int(size.height)); "
            + "composer one line \(Int(oneLine)) -> \(Int(composer.frame.height)); "
            + "history \(Int(history.frame.height)); keyboard top \(Int(keyboard.frame.minY))")
        note.name = "chat-multiline-composer-metrics"
        note.lifetime = .keepAlways
        add(note)
        attachScreenshot("chat-multiline-composer-keyboard-up")

        // Never below one line; on a very short Chat the cap may hold it there.
        XCTAssertGreaterThanOrEqual(composer.frame.height, oneLine - 1, "The composer keeps at least one line.")
        // The cap: at most a quarter of Chat's visible height (above the
        // keyboard), and never more than the five-line limit.
        let container = app.popovers.firstMatch.exists ? app.popovers.firstMatch.frame : app.windows.firstMatch.frame
        let visibleChat = min(container.maxY, keyboard.frame.minY) - container.minY
        let cap = max(oneLine, min((visibleChat * 0.25).rounded(.down), oneLine * 5))
        XCTAssertLessThanOrEqual(composer.frame.height, cap + 2,
                                 "The composer stops at its cap (\(Int(cap)) pt of \(Int(visibleChat)) pt). \(app.debugDescription)")
        XCTAssertLessThan(composer.frame.height, history.frame.height,
                          "History keeps more room than the composer. \(app.debugDescription)")
        XCTAssertLessThanOrEqual(composer.frame.maxY, keyboard.frame.minY + 1,
                                 "The composer isn't clipped by the keyboard. \(app.debugDescription)")
        XCTAssertTrue(history.isHittable, app.debugDescription)

        // Once capped, the height plateaus while the draft keeps growing, and
        // new text still lands at the end. (XCUITest can't read the text
        // view's scroll offset; the text view scrolls internally by design,
        // isScrollEnabled = true, so the plateau is the observable part.)
        let capped = composer.frame.height
        composer.typeText(" More text after the cap, typed at the end of the draft.")
        XCTAssertEqual(composer.frame.height, capped, accuracy: 1, "The composer doesn't grow past its cap.")
        XCTAssertTrue((composer.value as? String)?.hasSuffix("at the end of the draft.") == true)
        XCTAssertLessThanOrEqual(composer.frame.maxY, keyboard.frame.minY + 1, app.debugDescription)
    }

    func testDetailVersionIndicatorOpensReadOnlyHistoricalMessageAndChatHasNoVersionPicker() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples", "--harklight-ui-diagnostics"]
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

    /// On a phone, rotate to landscape and back with Chat and a draft open.
    /// Each orientation is confirmed; Chat stays open with the draft, the
    /// layout probe follows the documented rule for the new size, and the
    /// presentation actually shown is recorded.
    private func checkRotationKeepsChatAndDraft(_ app: XCUIApplication, composer: XCUIElement,
                                                draft: String) throws {
        let chatButton = app.buttons["Chat"]
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        defer { XCUIDevice.shared.orientation = .portrait }
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = orientation
            let window = app.windows.firstMatch
            let landscape = orientation.isLandscape
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline, (window.frame.width > window.frame.height) != landscape {
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            }
            let name = landscape ? "landscape" : "portrait"
            XCTAssertEqual(window.frame.width > window.frame.height, landscape, "The device turned to \(name).")
            XCTAssertTrue(composer.waitForExistence(timeout: 5), "Chat stays open in \(name). \(app.debugDescription)")
            XCTAssertEqual(composer.value as? String, draft, "The draft survives rotating to \(name).")
            let layout = chatLayout(in: app)
            XCTAssertEqual(layout.fullScreen, layout.compact && window.frame.height < 740,
                           "Layout follows the size rule in \(name). \(layout.label)")
            let note = XCTAttachment(string: "\(name): \(layout.label); popover shown: \(app.popovers.firstMatch.exists)")
            note.name = "chat-layout-rotation"
            note.lifetime = .keepAlways
            add(note)
            attachScreenshot("chat-rotated-\(name)")

            // A fresh open in this orientation must use the layout's presentation.
            if app.popovers.firstMatch.exists {
                tapOutside(app.popovers.firstMatch, in: app)
            } else {
                swipeChatSheetDown(in: app)
            }
            XCTAssertTrue(composer.waitForNonExistence(timeout: 5), "Chat closes in \(name). \(app.debugDescription)")
            // A large phone in landscape shows the Inbox sidebar beside the message,
            // and the message's Chat button is not offered while it shows (a known
            // product issue, tracked separately). Hide the sidebar natively first so
            // this checks the Chat presentation it is named for.
            let split = app.descendants(matching: .any)["inbox-split-presentation"].firstMatch
            if split.exists, split.value as? String == "presentation=sideBySide" {
                let hideSidebar = app.buttons["Hide Sidebar"].firstMatch
                XCTAssertTrue(hideSidebar.waitForExistence(timeout: 5), app.debugDescription)
                hideSidebar.tap()
            }
            XCTAssertTrue(chatButton.waitForExistence(timeout: 5), app.debugDescription)
            chatButton.tap()
            XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertEqual(app.popovers.firstMatch.exists, !layout.fullScreen,
                           "A fresh open in \(name) uses the layout's presentation. \(layout.label)")
            XCTAssertEqual(composer.value as? String, draft, "The draft survives reopening in \(name).")
        }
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

    /// Popover-only checks don't apply where Chat fills the screen (a short
    /// compact window such as a folded Duo); the app's layout probe decides.
    private func skipIfChatFillsScreen(_ app: XCUIApplication) throws {
        if chatLayout(in: app).fullScreen {
            throw XCTSkip("Chat fills the screen at this size; popover-only checks don't apply.")
        }
    }

    /// Reads the detail's layout probe (needs --harklight-ui-diagnostics).
    private func chatLayout(in app: XCUIApplication) -> (fullScreen: Bool, compact: Bool, label: String) {
        let probe = app.descendants(matching: .any)["chat-layout-diagnostics"].firstMatch
        XCTAssertTrue(probe.waitForExistence(timeout: 5), "The detail exposes its Chat layout. \(app.debugDescription)")
        let label = probe.label
        return (label.contains("layout=full-screen"), label.contains("sizeClass=compact"), label)
    }

    private func openConversationSample(in app: XCUIApplication) {
        revealInboxIfHidden(in: app)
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

    private func verifyToolbarChatButton(appearance: String) throws {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples", "--harklight-ui-diagnostics",
                               "-uiUserInterfaceStyle", appearance]
        app.launch()

        revealInboxIfHidden(in: app)
        XCTAssertTrue(waitForInboxToolbar(in: app, timeout: 10), app.debugDescription)
        openConversationSample(in: app)
        try skipIfChatFillsScreen(app)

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
        // The point here is that the keyboard never covers the last message, so the
        // message must sit vertically inside the history. Horizontally, the message
        // cards' accessibility frames start 4 pt left of the history ScrollView while
        // their drawn border sits on its edge (screenshots show nothing is clipped),
        // so the leading edge may overhang by that measured 4 pt (plus 2 pt for frame
        // rounding) and no more.
        let leadingAccessibilityOverhang: CGFloat = 6
        func lastMessageIsVisible() -> Bool {
            guard lastMessage.exists else { return false }
            let message = lastMessage.frame
            let visible = history.frame
            return message.minY >= visible.minY && message.maxY <= visible.maxY
                && message.minX >= visible.minX - leadingAccessibilityOverhang
                && message.maxX <= visible.maxX
        }
        for _ in 0..<4 {
            if lastMessageIsVisible() { break }
            history.swipeUp(velocity: .fast)
        }
        XCTAssertTrue(lastMessage.isHittable)
        XCTAssertTrue(lastMessageIsVisible(),
                      "The last message is fully visible with the keyboard \(keyboard). "
                      + "history \(history.frame), message \(lastMessage.frame)\n"
                      + popover.debugDescription)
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
