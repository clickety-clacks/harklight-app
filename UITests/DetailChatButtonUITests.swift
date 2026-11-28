import XCTest

@MainActor
final class DetailChatButtonUITests: XCTestCase {
    func testChatUsesTrailingBottomToolbarAndPresentsSheet() {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples"]
        app.launch()

        XCTAssertTrue(app.buttons["inbox-settings"].waitForExistence(timeout: 10),
                      app.debugDescription)
        let sample = app.descendants(matching: .any)["sample-information-2"]
        XCTAssertTrue(sample.waitForExistence(timeout: 5), app.debugDescription)
        sample.tap()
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

    func testWideDetailChatButtonAlsoPresentsDismissibleSheet() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("The wide detail presentation requires an iPad layout.")
        }
        defer { XCUIDevice.shared.orientation = .portrait }
        XCUIDevice.shared.orientation = .landscapeLeft

        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples"]
        app.launch()
        let sample = app.descendants(matching: .any)["sample-information-2"]
        XCTAssertTrue(sample.waitForExistence(timeout: 5), app.debugDescription)
        sample.tap()

        let chat = app.toolbars.buttons["Chat"].exists
            ? app.toolbars.buttons["Chat"] : app.navigationBars.buttons["Chat"]
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(chat.isHittable, app.debugDescription)
        let inputSurfaceQuery = app.otherElements.matching(
            identifier: "sample-chat-input-surface")
        let inputSurfaceCountBeforePresentation = inputSurfaceQuery.count
        XCTAssertGreaterThan(inputSurfaceCountBeforePresentation, 0,
                             "Wide landscape keeps inline Chat in the detail while the Chat button can still open its sheet.")
        attachScreenshot("wide-detail-trailing-chat-toolbar-before-tap")
        chat.tap()

        let window = app.windows.firstMatch.frame
        let inputSurfaceAppears = expectation(
            for: NSPredicate(format: "count > %d", inputSurfaceCountBeforePresentation),
            evaluatedWith: inputSurfaceQuery)
        wait(for: [inputSurfaceAppears], timeout: 5)
        let inputSurfaces = inputSurfaceQuery.allElementsBoundByIndex
        let composerContainers = app.descendants(matching: .any)
            .containing(.textView, identifier: "sample-chat-composer")
            .allElementsBoundByIndex
        let presentations = inputSurfaces.compactMap { surface -> (XCUIElement, CGRect)? in
            let frames = centeredPresentationFrames(
                in: composerContainers,
                containing: surface.frame,
                window: window)
            guard frames.count == 1 else { return nil }
            return (surface, frames[0])
        }
        guard presentations.count == 1 else {
            XCTFail("Expected one composer surface inside one centered native Chat presentation. \(app.debugDescription)")
            return
        }
        let (chatInputSurface, presentationFrame) = presentations[0]
        let composers = chatInputSurface.textViews.matching(
            identifier: "sample-chat-composer")
        guard composers.count == 1 else {
            XCTFail("Expected one composer inside the native chat presentation's composer surface. \(app.debugDescription)")
            return
        }
        let composer = composers.element(boundBy: 0)
        guard composer.waitForExistence(timeout: 5) else {
            XCTFail("The native chat presentation's composer did not appear. \(app.debugDescription)")
            return
        }
        attachScreenshot("wide-detail-chat-presentation-open")
        dismissPresentedChat(app,
                             presentationFrame,
                             inputSurfaceQuery,
                             inputSurfaceCountBeforePresentation)
        XCTAssertTrue(chat.isHittable, app.debugDescription)
        attachScreenshot("wide-detail-chat-toolbar-after-presentation-dismissal")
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
        XCTAssertTrue(app.buttons["conversation-close"].exists,
                      "Chat offers the system Close button. \(app.debugDescription)")
        dismissChatSheet(app, composer)
        XCTAssertNotEqual(chat.value as? String, "1 item",
                          "Opening the conversation clears its unread indicator.")
        attachScreenshot("chat-toolbar-after-reading")
    }

    func testHorizontalSwipeInsideChatKeepsItOpenAndCloseReturnsToDetail() {
        for direction in ["left", "right"] {
            let app = XCUIApplication()
            app.launchArguments = ["--reset-attention-fixture", "--harklight-samples"]
            app.launch()

            let row = app.descendants(matching: .any)["sample-information-2"]
            XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
            row.tap()
            let chat = app.buttons["Chat"]
            XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
            chat.tap()
            let composer = app.textViews["sample-chat-composer"]
            XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
            composer.tap()
            composer.typeText("Swipe draft stays saved")
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5),
                          "The horizontal swipe is exercised while the keyboard is up.")

            let history = app.scrollViews["conversation-history-scroll"]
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

            let close = app.buttons["conversation-close"]
            XCTAssertTrue(close.waitForExistence(timeout: 5), app.debugDescription)
            close.tap()
            let detail = app.scrollViews["message-card-scroll"]
            XCTAssertTrue(detail.waitForExistence(timeout: 5),
                          "Close returns to the selected message detail, not the list. \(app.debugDescription)")
            XCTAssertTrue(chat.isHittable, app.debugDescription)
            XCTAssertFalse(composer.exists, app.debugDescription)

            let reopenedChat = app.buttons["Chat"]
            XCTAssertTrue(reopenedChat.waitForExistence(timeout: 5), app.debugDescription)
            reopenedChat.tap()
            let reopenedComposer = app.textViews["sample-chat-composer"]
            XCTAssertTrue(reopenedComposer.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertEqual(reopenedComposer.value as? String, "Swipe draft stays saved",
                           "Dismissing Chat keeps its unsent draft for an intentional reopen.")
            app.terminate()
        }
    }

    func testComposerSidewaysDragsNeverCloseChatAndTapOutsideDoes() {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples"]
        app.launch()
        defer { app.terminate() }

        let row = app.descendants(matching: .any)["sample-information-2"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        row.tap()
        let chatButton = app.buttons["Chat"]
        XCTAssertTrue(chatButton.waitForExistence(timeout: 5), app.debugDescription)
        chatButton.tap()

        let composer = app.textViews["sample-chat-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
        let addAttachment = app.buttons["Add sample attachment"]
        for _ in 0..<4 {
            XCTAssertTrue(addAttachment.isHittable, app.debugDescription)
            addAttachment.tap()
            let photo = app.buttons["Sample photo"]
            XCTAssertTrue(photo.waitForExistence(timeout: 5), app.debugDescription)
            photo.tap()
        }

        // Attachments show as thumbnails above the composer row.
        let attachmentStrip = app.scrollViews["sample-chat-attachments"]
        XCTAssertTrue(attachmentStrip.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(attachmentStrip.isHittable, app.debugDescription)

        composer.tap()
        let draft = "The composer draft survives a sideways Chat dismissal."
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
        let reopenedComposer = composer

        let shortTextDragStart = reopenedComposer.coordinate(
            withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
        shortTextDragStart.press(forDuration: 0.05,
                                 thenDragTo: shortTextDragStart.withOffset(
                                    CGVector(dx: -40, dy: 0)),
                                 withVelocity: .slow,
                                 thenHoldForDuration: 0.1)
        XCTAssertTrue(reopenedComposer.exists,
                      "A short text-editing movement does not dismiss Chat. \(app.debugDescription)")
        XCTAssertEqual(reopenedComposer.value as? String, draft)
        attachScreenshot("chat-open-after-short-composer-drag")

        // Tapping outside the popover closes Chat, as the system provides.
        if app.keyboards.firstMatch.exists {
            app.keyboards.firstMatch.buttons["Hide keyboard"].firstMatch.tapIfPresent()
        }
        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.06)).tap()
        XCTAssertTrue(reopenedComposer.waitForNonExistence(timeout: 5),
                      "Tapping outside the popover closes Chat. \(app.debugDescription)")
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
        let list = app.collectionViews.firstMatch
        for _ in 0..<8 where !revised.isHittable { list.swipeUp() }
        XCTAssertTrue(revised.isHittable, app.debugDescription)
        revised.tap()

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

    private func verifyToolbarChatButton(appearance: String) {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples",
                               "-uiUserInterfaceStyle", appearance]
        app.launch()

        XCTAssertTrue(app.buttons["inbox-settings"].waitForExistence(timeout: 10), app.debugDescription)
        let sample = app.descendants(matching: .any)["sample-information-2"]
        XCTAssertTrue(sample.waitForExistence(timeout: 5), app.debugDescription)
        sample.tap()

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
        XCTAssertFalse(app.buttons["Close"].exists, app.debugDescription)
        attachScreenshot("chat-sheet-without-header-or-close-\(appearance.lowercased())")
        if appearance == "Light" {
            composer.tap()
            composer.typeText("Draft survives dismissal")
        }
        dismissChatSheet(app, composer)
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(chat.isHittable, app.debugDescription)
        XCTAssertFalse(composer.exists, app.debugDescription)
        chat.tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 5),
                      "The toolbar Chat button must keep reopening its sheet. \(app.debugDescription)")
        if appearance == "Light" {
            XCTAssertEqual(composer.value as? String, "Draft survives dismissal",
                           "Swiping the sheet away must preserve the unsent chat draft.")
        }
        attachScreenshot("chat-sheet-reopened-\(appearance.lowercased())")
    }

    private func dismissChatSheet(_ app: XCUIApplication, _ composer: XCUIElement) {
        // Chat is a popover: Close (or a tap outside) dismisses it.
        let close = app.buttons["conversation-close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5), app.debugDescription)
        close.tap()
        XCTAssertTrue(composer.waitForNonExistence(timeout: 5),
                      "Close dismisses Chat. \(app.debugDescription)")
    }

    private func centeredPresentationFrames(in elements: [XCUIElement],
                                            containing contentFrame: CGRect,
                                            window: CGRect) -> [CGRect] {
        var frames: [CGRect] = []
        for element in elements {
            let frame = element.frame
            guard frame.contains(contentFrame),
                  frame.width > contentFrame.width + 4,
                  frame.height > contentFrame.height * 4,
                  frame.width < window.width - 4,
                  frame.height < window.height - 4,
                  abs(frame.midX - window.midX) <= 4,
                  abs(frame.midY - window.midY) <= 4,
                  !frames.contains(frame) else {
                continue
            }
            frames.append(frame)
        }
        return frames
    }

    private func dismissPresentedChat(_ app: XCUIApplication,
                                      _ presentation: CGRect,
                                      _ inputSurfaceQuery: XCUIElementQuery,
                                      _ inputSurfaceCountBeforePresentation: Int) {
        let window = app.windows.firstMatch.frame
        let outsidePoint = CGPoint(x: max(window.minX + 8, presentation.minX - 24),
                                   y: presentation.midY)
        guard !presentation.contains(outsidePoint),
              window.contains(outsidePoint) else {
            XCTFail("Expected a visible point outside the native Chat presentation. \(app.debugDescription)")
            return
        }
        let outsideTap = app.coordinate(withNormalizedOffset: CGVector(
            dx: (outsidePoint.x - window.minX) / window.width,
            dy: (outsidePoint.y - window.minY) / window.height))
        outsideTap.tap()
        let presentationDismissed = expectation(
            for: NSPredicate(format: "count == %d", inputSurfaceCountBeforePresentation),
            evaluatedWith: inputSurfaceQuery)
        wait(for: [presentationDismissed], timeout: 5)
        XCTAssertEqual(inputSurfaceQuery.count, inputSurfaceCountBeforePresentation,
                       "The centered Chat presentation should close after an outside tap. \(app.debugDescription)")
    }

    private func attachScreenshot(_ name: String) {
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}

private extension XCUIElement {
    func tapIfPresent() { if exists && isHittable { tap() } }
}
