import XCTest

/// IOS-03: chat on a message in the app, with a picture from the agent and the
/// delivery status of what the person sent (areas: chat, files).
@MainActor
final class IOS03ChatTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// A picture in this repository; the driver runs the Agent from the repository root.
    private let picture = ".github/review-assets/accessibility-after-393.png"

    func testChatWithAPictureAndDeliveryStatus() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("ios03-bot")
        let request = try agent.send("request", title: "IOS-03 chat", extra: ["--reply"])

        let phone = E2EApp(extraArguments: ["--harklight-ui-diagnostics"])
        phone.launch()
        try phone.join(driver: driver, invitation: try driver.invitation(), deviceName: "IOS-03 \(driver.run)")
        let app = phone.app

        // The person writes in the message's chat.
        try phone.open(titled: request.title)
        phone.tapScrolling(app.buttons["Chat"].firstMatch)
        let composer = app.textViews["sample-chat-composer"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 15), "the chat has a composer")
        composer.tap()
        let personText = "From the phone \(driver.run)"
        composer.typeText(personText)
        phone.tapScrolling(app.buttons["sample-chat-send"].firstMatch)

        // The field flies into the sent bubble and lands on it. A text send never
        // offers Cancel upload, not even for a moment, and the words show once.
        let morph = app.descendants(matching: .any)["chat-send-morph-diagnostics"].firstMatch
        let cancelUpload = app.buttons.matching(identifier: "conversation-pending-cancel-upload")
        let flightEnds = Date().addingTimeInterval(10)
        while !morph.label.contains("finished=1 active=false") {
            XCTAssertLessThan(Date(), flightEnds, "the send morph ends: \(morph.label)")
            XCTAssertEqual(cancelUpload.count, 0, "a text send shows no Cancel upload: \(morph.label)")
        }
        XCTAssertTrue(morph.label.contains("begun=1 ") && morph.label.contains("last=on-bubble"),
                      "one morph, ending on its bubble: \(morph.label)")
        let sent = app.otherElements.matching(NSPredicate(format: "identifier BEGINSWITH %@", "conversation-card-"))
            .containing(NSPredicate(format: "label == %@", personText))
        XCTAssertEqual(sent.count, 1, "the sent message has one card")
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == %@", personText)).count, 1,
                       "the sent words show once, with no copy left over")
        // The bubble is in view above the composer and stays where the field landed.
        let field = app.descendants(matching: .any)["sample-chat-input-surface"].firstMatch
        let sentHistory = app.scrollViews["conversation-history-scroll"].firstMatch
        let landed = sent.firstMatch.frame
        XCTAssertTrue(landed.minY >= sentHistory.frame.minY && landed.maxY <= field.frame.minY,
                      "the sent message shows whole above the composer: \(landed), field \(field.frame)")
        let sentWords = app.staticTexts.matching(NSPredicate(format: "label == %@", personText)).firstMatch
        let wordsLanded = sentWords.frame
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        // The card may grow below its words if the receipt that replaces
        // "Sending" wraps; the bubble and its words must not move.
        let settled = sent.firstMatch.frame
        XCTAssertEqual(CGRect(origin: settled.origin, size: CGSize(width: settled.width, height: 0)),
                       CGRect(origin: landed.origin, size: CGSize(width: landed.width, height: 0)),
                       "the sent message stays put after the handover")
        XCTAssertEqual(sentWords.frame, wordsLanded, "the sent words stay put after the handover")
        XCTAssertEqual(composer.value as? String, "Write a message…", "the composer is back and empty")
        phone.attachScreen("chat-sent-landed")

        // Until an agent takes it, the app says so.
        let waiting = app.descendants(matching: .any).matching(
            NSPredicate(format: "label BEGINSWITH %@", "Saved on Harklight")).firstMatch
        XCTAssertTrue(waiting.waitForExistence(timeout: E2EApp.timeout), "the sent chat is saved without claiming agent pickup")

        // The agent reads it and records that it took it; the app shows it as delivered.
        var entryID: String?
        try eventually("the agent reads the person's chat") {
            let stdout = try agent.run(["message-entries", "--item-id", request.itemID]).stdout
            entryID = Self.entryID(in: stdout, text: personText)
            return entryID != nil
        }
        let entries = try XCTUnwrap(try agent.run(["message-entries", "--item-id", request.itemID]).json?["entries"]
            as? [[String: Any]])
        XCTAssertEqual(entries.filter { $0["text"] as? String == personText }.count, 1, "the Server has the chat once")
        XCTAssertEqual(cancelUpload.count, 0, "a saved text send shows no Cancel upload")
        try agent.run(["receipt", "--item-id", request.itemID, "--entry-id", try XCTUnwrap(entryID)])
        let status = app.descendants(matching: .any).matching(
            NSPredicate(format: "label BEGINSWITH %@ OR label BEGINSWITH %@", "Received on", "Picked up by")).firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: E2EApp.timeout), "the sent chat shows the explicit device receipt")
        phone.attachScreen("chat-delivered")

        // The agent answers with a picture; it arrives in the open chat.
        let agentText = "Here is the screen \(driver.run)"
        _ = try agent.run(["reply", "--item-id", request.itemID, "--body", agentText, "--file", picture])
        let history = app.scrollViews["conversation-history-scroll"].firstMatch
        let words = history.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", agentText))
            .firstMatch
        XCTAssertTrue(words.waitForExistence(timeout: E2EApp.timeout), "the agent's chat arrives")
        let file = history.buttons.matching(NSPredicate(format: "label CONTAINS %@", "accessibility-after-393.png"))
            .firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: E2EApp.timeout), "the agent's picture is shown with its name")
        phone.attachScreen("chat-picture")
    }

    /// A single line break shows as it was written: in the Inbox preview, in
    /// the message (paragraph, list item and quote) and in chat bubbles.
    func testSingleLineBreaksShowAsWritten() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("ios03-lines")
        let request = try agent.send("request", title: "Garden plan", body: """
            Water the basil today
            then check the mint

            - Order potting soil
              before Friday

            > The gate key hangs
            > beside the shed door

            The full list is at https://example.com/garden
            """, extra: ["--reply"])
        let fyi = try agent.send("fyi", title: "Greenhouse check",
                           body: "Three trays sprouted\nTwo need more light")

        let phone = E2EApp()
        phone.launch()
        try phone.join(driver: driver, invitation: try driver.invitation(), deviceName: "Lines \(driver.run)")
        let app = phone.app

        let row = try XCTUnwrap(phone.row(titled: request.title))
        XCTAssertTrue(row.label.contains("Water the basil today\nthen check the mint"),
                      "the Inbox preview keeps the written line break: \(row.label)")
        phone.attachScreen("line-breaks-inbox")
        // The digest row shows a generated summary, not each title; the FYI
        // list it opens names the FYI.
        XCTAssertTrue(phone.fyiRow(fyi).exists, "the FYI arrives in the digest")

        try phone.open(titled: request.title)
        for written in ["Water the basil today\nthen check the mint",
                        "Order potting soil\nbefore Friday",
                        "▏ The gate key hangs\n▏ beside the shed door"] {
            let body = app.textViews.matching(NSPredicate(format: "value CONTAINS %@", written)).firstMatch
            XCTAssertTrue(body.waitForExistence(timeout: E2EApp.timeout), "the message shows: \(written)")
        }
        phone.attachScreen("line-breaks-message")

        // Return sends from this composer, so another of the person's devices
        // writes the multi-line chat that appears here as a sent bubble.
        let other = try SecondDevice(driver: driver, name: "lines-writer")
        let mine = "Thanks, I will do the basil\nand the mint tonight"
        _ = try other.run(["person-reply", "--item-id", request.itemID, "--text", mine])
        phone.tapScrolling(app.buttons["Chat"].firstMatch)
        let history = app.scrollViews["conversation-history-scroll"].firstMatch
        let theirs = "Good, the soil arrives Thursday\nI will remind you then"
        _ = try agent.run(["reply", "--item-id", request.itemID, "--body", theirs])
        for written in [mine, theirs] {
            let bubble = history.staticTexts.matching(NSPredicate(format: "label == %@", written)).firstMatch
            XCTAssertTrue(bubble.waitForExistence(timeout: E2EApp.timeout), "the chat shows: \(written)")
        }
        phone.attachScreen("line-breaks-chat")
    }

    func testNewestUncachedPageAppearsBeforeOlderHistory() throws {
        try verifyProgressiveHistory(manuallyScrolled: false)
    }

    func testManuallyScrolledPageStaysPutWhenOlderHistoryArrives() throws {
        try verifyProgressiveHistory(manuallyScrolled: true)
    }

    private func verifyProgressiveHistory(manuallyScrolled: Bool) throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("chat-pages")
        let request = try agent.send("request", title: "Paged Chat", extra: ["--reply"])
        // Real entries precede this device's enrollment, so no live-feed copy
        // or previously opened Chat can satisfy the newest-page assertion.
        for index in 1...205 {
            _ = try agent.run(["reply", "--item-id", request.itemID,
                               "--body", "History \(index) \(driver.run)"])
        }
        let device = E2EApp()
        let app = device.app
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        let path = try XCTUnwrap(request.itemID.addingPercentEncoding(withAllowedCharacters: allowed))
        app.launchEnvironment["HARKLIGHT_TEST_HOLD_OLDER_ENTRIES_PATH"] = "/v2/items/\(path)/entries"
        device.launch()
        defer { app.terminate() }
        try device.join(driver: driver, invitation: try driver.invitation(), deviceName: "Chat pages \(driver.run)")
        try device.open(titled: request.title)
        device.tapScrolling(app.buttons["Chat"].firstMatch)
        let release = app.buttons["chat-test-release-response"]
        XCTAssertTrue(release.waitForExistence(timeout: E2EApp.timeout), app.debugDescription)
        XCTAssertTrue((release.value as? String)?.hasSuffix("|older-page") == true)
        let state = app.descendants(matching: .any)["chat-test-history-state"].firstMatch
        let history = app.scrollViews["conversation-history-scroll"].firstMatch
        let newest = history.staticTexts.matching(NSPredicate(format: "label == %@", "History 205 \(driver.run)")).firstMatch
        try eventually("newest page visible while older response remains held") { newest.exists && newest.isHittable }
        XCTAssertTrue(release.exists, "Newest content must appear before releasing older history")
        let heldState = state.label
        let heldTree = XCTAttachment(string: app.debugDescription)
        heldTree.name = "chat-older-page-held-hierarchy"
        heldTree.lifetime = .keepAlways
        add(heldTree)
        device.attachScreen("chat-newest-page-older-held")
        XCTAssertTrue(heldState.contains("loaded=false"), heldState)
        XCTAssertTrue(heldState.contains("turns=200"), "The entire newest page must publish: \(heldState)")
        if !manuallyScrolled {
            XCTAssertFalse(app.buttons["Scroll to bottom"].exists,
                           "Opening at the newest message must not offer a jump to the bottom")
        }
        var anchoredMessage = newest
        if manuallyScrolled {
            let openingFrame = newest.frame
            history.swipeDown(velocity: .slow)
            XCTAssertTrue(!newest.exists || !newest.isHittable || abs(newest.frame.minY - openingFrame.minY) > 2,
                          "The person must actually move away from the opening position")
            let visibleEarlier = history.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "History "))
                .allElementsBoundByIndex.filter {
                    $0.label != newest.label && $0.isHittable &&
                    $0.frame.minY >= history.frame.minY && $0.frame.maxY <= history.frame.maxY
                }
            let selectedText = try XCTUnwrap(visibleEarlier.first,
                "An earlier message must be fully visible after scrolling").label
            anchoredMessage = history.staticTexts.matching(NSPredicate(format: "label == %@", selectedText)).firstMatch
            XCTAssertTrue(release.exists)
            XCTAssertTrue(state.label.contains("loaded=false"))
            XCTAssertTrue(app.buttons["Scroll to bottom"].waitForExistence(timeout: E2EApp.timeout),
                          "Manual scrolling away from newest retains the jump control")
            device.attachScreen("chat-manual-position-older-held")
        }
        let original = anchoredMessage.frame
        release.tap()
        try eventually("all history completes") { state.label.contains("loaded=true") }
        device.attachScreen("chat-completed-before-position-assertion")
        XCTAssertTrue(anchoredMessage.isHittable)
        XCTAssertEqual(anchoredMessage.frame.minY, original.minY, accuracy: 2,
                       "Older history must not move the selected message")
        XCTAssertEqual(app.descendants(matching: .any).matching(
            NSPredicate(format: "label == %@", "New message")).count, 0,
            "Hydrating older history is not an incoming reply and leaves the arrow unmarked")
        device.attachScreen("chat-all-pages-position-retained")
        let oldest = history.staticTexts.matching(NSPredicate(format: "label == %@", "History 1 \(driver.run)")).firstMatch
        for _ in 0..<80 {
            if oldest.exists && oldest.isHittable { break }
            history.swipeDown(velocity: .fast)
        }
        XCTAssertTrue(oldest.exists && oldest.isHittable, "Oldest real entry is available after releasing history")
        device.attachScreen("chat-oldest-page-loaded")
        device.closeChat()
        device.tapScrolling(app.buttons["Chat"].firstMatch)
        try eventually("saved read position survives cached reopen") { oldest.exists && oldest.isHittable }
        XCTAssertFalse(release.exists, "Cached completed history needs no held older request")
    }

    func testLiveEntrySurvivesFirstUncachedHistoryLoad() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("chat-live-page")
        let request = try agent.send("request", title: "Live Chat while paging", extra: ["--reply"])
        let other = try SecondDevice(driver: driver, name: "chat-history-writer")
        // Person entries exercise an opened Chat without the agent-reply
        // metadata that independently enables background entry retention.
        var seededIDs: [String] = []
        for index in 1...205 {
            let write = try other.run(["person-reply", "--item-id", request.itemID,
                                       "--text", "History \(index) \(driver.run)"])
            let envelope = try XCTUnwrap(write.json)
            let response = envelope["response"] as? [String: Any] ?? envelope
            let entry = try XCTUnwrap(response["entry"] as? [String: Any])
            seededIDs.append(try XCTUnwrap(entry["entry_id"] as? String))
        }
        let device = E2EApp()
        let app = device.app
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        let path = try XCTUnwrap(request.itemID.addingPercentEncoding(withAllowedCharacters: allowed))
        app.launchEnvironment["HARKLIGHT_TEST_HOLD_OLDER_ENTRIES_PATH"] = "/v2/items/\(path)/entries"
        device.launch()
        defer { app.terminate() }
        try device.join(driver: driver, invitation: try driver.invitation(), deviceName: "Live pages \(driver.run)")
        let unopened = try driver.chatState(itemID: request.itemID)
        XCTAssertFalse(unopened.loaded)
        XCTAssertTrue(unopened.entryIDs.isEmpty, "The first open must be uncached")
        XCTAssertFalse(unopened.hasOriginReply, "No agent reply may mask first-open feed retention")
        try device.open(titled: request.title)
        device.tapScrolling(app.buttons["Chat"].firstMatch)
        let release = app.buttons["chat-test-release-response"]
        XCTAssertTrue(release.waitForExistence(timeout: E2EApp.timeout))
        XCTAssertTrue((release.value as? String)?.hasSuffix("|older-page") == true)
        let history = app.scrollViews["conversation-history-scroll"].firstMatch
        let newest = history.staticTexts["History 205 \(driver.run)"].firstMatch
        try eventually("the full newest page publishes before the held older response") {
            let saved = try driver.chatState(itemID: request.itemID)
            return newest.exists && newest.isHittable && saved.entryIDs.count == 200 && !saved.loaded
        }
        XCTAssertFalse(app.buttons["Scroll to bottom"].exists)
        let opening = newest.frame
        history.swipeDown(velocity: .slow)
        XCTAssertTrue(!newest.isHittable || abs(newest.frame.minY - opening.minY) > 2)
        let visible = history.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "History "))
            .allElementsBoundByIndex.filter {
                $0.label != newest.label && $0.isHittable &&
                $0.frame.minY >= history.frame.minY && $0.frame.maxY <= history.frame.maxY
            }
        let anchorText = try XCTUnwrap(visible.first, "An earlier message must be fully visible").label
        let anchor = history.staticTexts[anchorText].firstMatch
        let original = anchor.frame
        XCTAssertTrue(app.buttons["Scroll to bottom"].waitForExistence(timeout: E2EApp.timeout))
        let liveText = "Arrived during first history load \(driver.run)"
        let write = try other.run(["person-reply", "--item-id", request.itemID, "--text", liveText])
        let envelope = try XCTUnwrap(write.json)
        let response = envelope["response"] as? [String: Any] ?? envelope
        let entry = try XCTUnwrap(response["entry"] as? [String: Any])
        let entryID = try XCTUnwrap(entry["entry_id"] as? String)
        let revision = try XCTUnwrap(response["rev"] as? NSNumber).uint64Value
        try eventually("the actual app feed cursor covers the committed live entry") {
            try driver.chatState(itemID: request.itemID).cursor >= revision
        }
        let held = try driver.chatState(itemID: request.itemID)
        XCTAssertFalse(held.hasOriginReply)
        XCTAssertFalse(held.loaded)
        XCTAssertTrue(release.exists, "The live event must arrive before older history is released")
        let trace = XCTAttachment(string: "cursor=\(held.cursor); liveRev=\(revision); heldEntries=\(held.entryIDs.count); liveRetained=\(held.entryIDs.contains(entryID))")
        trace.name = "chat-live-entry-before-older-release"
        trace.lifetime = .keepAlways
        add(trace)
        device.attachScreen("chat-live-entry-older-held")
        XCTAssertTrue(anchor.isHittable)
        XCTAssertEqual(anchor.frame.minY, original.minY, accuracy: 2, "Live arrival preserves the person's read position")
        // This writer is the same signed-in person, so its entry is their own turn, not an incoming reply.
        let unreadDot = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "New message"))
        XCTAssertEqual(unreadDot.count, 0, "The same person's live turn does not mark the arrow")
        release.tap()
        try eventually("older history completes") { try driver.chatState(itemID: request.itemID).loaded }
        let completed = try driver.chatState(itemID: request.itemID)
        device.attachScreen("chat-live-entry-history-complete")
        XCTAssertGreaterThanOrEqual(completed.cursor, revision)
        XCTAssertFalse(completed.hasOriginReply)
        XCTAssertEqual(completed.entryIDs.filter { $0 == entryID }.count, 1,
                       "Completing older history must retain the already-consumed live entry exactly once")
        XCTAssertEqual(completed.entryIDs.count, 206)
        XCTAssertEqual(Set(completed.entryIDs).count, 206)
        XCTAssertEqual(completed.entryIDs, seededIDs + [entryID], "The exact committed entries remain in creation order")
        XCTAssertTrue(held.entryIDs.contains(entryID), "The live entry is retained while history is still incomplete")
        XCTAssertTrue(anchor.isHittable)
        XCTAssertEqual(anchor.frame.minY, original.minY, accuracy: 2, "Older history preserves the same read position")
        XCTAssertEqual(unreadDot.count, 0, "Completing older history does not mark the arrow")
        device.closeChat()
        device.tapScrolling(app.buttons["Chat"].firstMatch)
        // Reopen restores a saved turn, not its former intra-row pixel offset.
        // The partly visible predecessor may become the first complete row.
        let historyLabels = (1...205).map { "History \($0) \(driver.run)" }
        let anchorIndex = try XCTUnwrap(historyLabels.firstIndex(of: anchorText))
        let expectedFirst = Set(historyLabels[max(0, anchorIndex - 1)...anchorIndex])
        func reopenedPositionIsCorrect() -> Bool {
            guard anchor.exists && anchor.isHittable else { return false }
            let viewport = history.frame
            let first = history.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "History "))
                .allElementsBoundByIndex.filter {
                    $0.isHittable && $0.frame.minY >= viewport.minY && $0.frame.maxY <= viewport.maxY
                }.min { $0.frame.minY < $1.frame.minY }
            return first.map { expectedFirst.contains($0.label) } ?? false
        }
        try eventually("cached reopen restores the exact anchor or its immediate predecessor at the top") {
            reopenedPositionIsCorrect()
        }
        let cached = try driver.chatState(itemID: request.itemID)
        XCTAssertTrue(cached.loaded)
        XCTAssertEqual(cached.entryIDs, seededIDs + [entryID])
        XCTAssertEqual(cached.entryIDs.count, 206)
        XCTAssertGreaterThanOrEqual(cached.cursor, revision)
        XCTAssertTrue(reopenedPositionIsCorrect(), "Reading the completed cache must not move the restored message")
        XCTAssertFalse(release.exists, "Reopen uses the complete cache without another older-page read")
        device.attachScreen("chat-live-entry-cached-reopen")
        device.tapScrolling(app.buttons["Scroll to bottom"])
        let live = history.staticTexts[liveText].firstMatch
        try eventually("the retained live entry is visible at the bottom") { live.exists && live.isHittable }
        XCTAssertEqual(history.staticTexts.matching(NSPredicate(format: "label == %@", liveText)).count, 1)
        let oldest = history.staticTexts["History 1 \(driver.run)"].firstMatch
        for _ in 0..<80 {
            if oldest.exists && oldest.isHittable { break }
            history.swipeDown(velocity: .fast)
        }
        XCTAssertTrue(oldest.exists && oldest.isHittable)
        let reopened = try driver.chatState(itemID: request.itemID)
        XCTAssertTrue(reopened.loaded)
        XCTAssertEqual(reopened.entryIDs, completed.entryIDs)
        XCTAssertGreaterThanOrEqual(reopened.cursor, revision)
        device.attachScreen("chat-live-entry-cached-complete-history")
    }

    /// A real Agent reply that arrives while the person reads the published newest page, with the
    /// older page still held, marks the arrow; releasing the older page marks nothing more.
    func testAgentReplyMarksTheArrowWhileOlderHistoryIsHeld() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("chat-live-agent")
        let request = try agent.send("request", title: "Agent reply while paging", extra: ["--reply"])
        let other = try SecondDevice(driver: driver, name: "chat-history-writer")
        for index in 1...205 {
            _ = try other.run(["person-reply", "--item-id", request.itemID,
                               "--text", "History \(index) \(driver.run)"])
        }
        let device = E2EApp()
        let app = device.app
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        let path = try XCTUnwrap(request.itemID.addingPercentEncoding(withAllowedCharacters: allowed))
        app.launchEnvironment["HARKLIGHT_TEST_HOLD_OLDER_ENTRIES_PATH"] = "/v2/items/\(path)/entries"
        device.launch()
        defer { app.terminate() }
        try device.join(driver: driver, invitation: try driver.invitation(), deviceName: "Agent pages \(driver.run)")
        try device.open(titled: request.title)
        device.tapScrolling(app.buttons["Chat"].firstMatch)
        let release = app.buttons["chat-test-release-response"]
        XCTAssertTrue(release.waitForExistence(timeout: E2EApp.timeout))
        XCTAssertTrue((release.value as? String)?.hasSuffix("|older-page") == true)
        let history = app.scrollViews["conversation-history-scroll"].firstMatch
        let newest = history.staticTexts["History 205 \(driver.run)"].firstMatch
        try eventually("the newest page publishes before the held older response") {
            let saved = try driver.chatState(itemID: request.itemID)
            return newest.exists && newest.isHittable && !saved.loaded
        }
        history.swipeDown(velocity: .slow)
        let visible = history.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "History "))
            .allElementsBoundByIndex.filter {
                $0.label != newest.label && $0.isHittable &&
                $0.frame.minY >= history.frame.minY && $0.frame.maxY <= history.frame.maxY
            }
        let anchorText = try XCTUnwrap(visible.first, "An earlier message must be fully visible").label
        let anchor = history.staticTexts[anchorText].firstMatch
        let original = anchor.frame
        let arrow = app.buttons["Scroll to bottom"]
        XCTAssertTrue(arrow.waitForExistence(timeout: E2EApp.timeout))
        let unreadDot = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "New message"))
        XCTAssertEqual(unreadDot.count, 0, "Nothing has arrived yet")

        let replyText = "Agent reply during history load \(driver.run)"
        _ = try agent.run(["reply", "--item-id", request.itemID, "--body", replyText])
        XCTAssertTrue(unreadDot.firstMatch.waitForExistence(timeout: E2EApp.timeout),
                      "A real reply while older history is held marks the arrow\n\(app.debugDescription)")
        XCTAssertEqual(unreadDot.count, 1)
        XCTAssertFalse(try driver.chatState(itemID: request.itemID).loaded)
        XCTAssertTrue(release.exists, "The reply must arrive before older history is released")
        XCTAssertEqual(anchor.frame.minY, original.minY, accuracy: 2, "The live reply leaves the person where they are")
        device.attachScreen("chat-agent-reply-older-held-dot")

        release.tap()
        try eventually("older history completes") { try driver.chatState(itemID: request.itemID).loaded }
        XCTAssertEqual(anchor.frame.minY, original.minY, accuracy: 2, "Older history keeps the read position")
        XCTAssertEqual(unreadDot.count, 1, "Hydrating older history neither adds nor clears the marker")
        arrow.tap()
        XCTAssertTrue(unreadDot.firstMatch.waitForNonExistence(timeout: E2EApp.timeout),
                      "Reaching the bottom clears the marker")
        XCTAssertTrue(history.staticTexts[replyText].firstMatch.waitForExistence(timeout: E2EApp.timeout))
        device.attachScreen("chat-agent-reply-dot-cleared")
    }

    func testUnsentPromptSurvivesMessageRevision() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("chat-draft")
        let request = try agent.send("request", title: "Chat draft", extra: ["--reply"])
        let device = E2EApp()
        device.launch()
        defer { device.app.terminate() }
        try device.join(driver: driver, invitation: try driver.invitation(), deviceName: "Chat draft \(driver.run)")
        try device.open(titled: request.title)
        let app = device.app
        device.tapScrolling(app.buttons["Chat"].firstMatch)
        let composer = app.textViews["sample-chat-composer"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 15), app.debugDescription)
        let send = app.buttons["sample-chat-send"].firstMatch

        func revise(from revision: Int, body: String) throws {
            try agent.run(["revise", "--item-id", request.itemID, "--base-revision", String(revision),
                           "--title", request.title, "--body", body, "--reply"])
            let updated = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label == %@", body)).firstMatch
            XCTAssertTrue(updated.waitForExistence(timeout: E2EApp.timeout),
                          "The message body must update while Chat is open.\n\(app.debugDescription)")
            XCTAssertTrue(composer.exists, app.debugDescription)
        }

        func entries(with text: String) throws -> [[String: Any]] {
            let response = try agent.run(["message-entries", "--item-id", request.itemID])
            let entries = try XCTUnwrap(response.json?["entries"] as? [[String: Any]])
            return entries.filter { $0["text"] as? String == text }
        }

        let prompt = "Keep this exact prompt, please."
        composer.tap()
        composer.typeText(prompt)
        XCTAssertEqual(composer.value as? String, prompt)
        try revise(from: 1, body: "Updated body while the prompt is unsent")
        XCTAssertEqual(composer.value as? String, prompt,
                       "The same message's revision must preserve the exact unsent prompt.")
        XCTAssertTrue(try entries(with: prompt).isEmpty, "The update must not send the draft.")

        device.tapScrolling(send)
        try eventually("the agent receives the exact prompt once") { try entries(with: prompt).count == 1 }
        let sent = try XCTUnwrap(entries(with: prompt).first?["entry_id"] as? String)
        try agent.run(["receipt", "--item-id", request.itemID, "--entry-id", sent])
        let delivered = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@ OR label BEGINSWITH %@", "Received on", "Picked up by")).firstMatch
        XCTAssertTrue(delivered.waitForExistence(timeout: E2EApp.timeout), app.debugDescription)
        XCTAssertEqual(try entries(with: prompt).count, 1)
        XCTAssertEqual(composer.value as? String, "Write a message…")

        let discarded = "Clear these unsent words"
        composer.tap()
        composer.typeText(discarded)
        XCTAssertEqual(composer.value as? String, discarded)
        composer.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: discarded.count))
        // The keyboard applies each Delete after typeText returns, so wait for the last one.
        try eventually("every Delete reaches the composer") { composer.value as? String == "Write a message…" }
        try revise(from: 2, body: "Updated body after clearing the next prompt")
        XCTAssertEqual(composer.value as? String, "Write a message…", "A cleared prompt must stay cleared.")
        XCTAssertTrue(try entries(with: discarded).isEmpty)
        XCTAssertEqual(try entries(with: prompt).count, 1)
    }

    /// Two indistinguishable texts are distinct operations. Queue them while
    /// the isolated Server is stopped, then observe the actual transport and
    /// receipts without replacing either visible user card.
    func testIdenticalPendingMessagesKeepTheirCardsThroughConfirmation() throws {
        try assertIdenticalPendingMessagesKeepTheirCards()
    }

    func testShortAgentNameKeepsNormalReceiptSpaceProportionate() throws {
        try assertIdenticalPendingMessagesKeepTheirCards(displayName: "Helper")
    }

    func testLongAgentNameKeepsCardsStableAtLargerTextSize() throws {
        // At accessibility sizes measure one fully visible card. The two
        // identical-operation ordering checks run separately at normal size.
        try assertIdenticalPendingMessagesKeepTheirCards(displayName: "Atlas — Research and delivery assistant",
            contentSize: "UICTContentSizeCategoryAccessibilityM", messageCount: 1)
    }

    private func assertIdenticalPendingMessagesKeepTheirCards(displayName: String? = nil,
                                                            contentSize: String? = nil,
                                                            messageCount: Int = 2) throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("chat-identity")
        let request = try agent.send("request", title: "Stable Chat cards",
            extra: ["--reply"] + (displayName.map { ["--display-name", $0] } ?? []))
        let device = E2EApp()
        if let contentSize {
            device.app.launchArguments += ["-UIPreferredContentSizeCategoryName", contentSize]
        }
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        let itemPath = try XCTUnwrap(request.itemID.addingPercentEncoding(withAllowedCharacters: allowed))
        device.app.launchEnvironment["HARKLIGHT_TEST_HELD_REPLY_PATH"] = "/v2/items/\(itemPath)/replies"
        device.launch()
        defer { device.app.terminate() }
        try device.join(driver: driver, invitation: try driver.invitation(), deviceName: "Chat identity \(driver.run)")
        try device.open(titled: request.title)
        let app = device.app
        device.tapScrolling(app.buttons["Chat"].firstMatch)
        let composer = app.textViews["sample-chat-composer"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 15))
        let send = app.buttons["sample-chat-send"].firstMatch
        let text = "Send these same words twice"
        let cards = app.otherElements.matching(NSPredicate(format: "identifier BEGINSWITH %@", "conversation-card-local-operation-"))

        try driver.verb(["stop"])
        var stopped = true
        defer { if stopped { _ = try? driver.verb(["start"]) } }
        for expected in 1...messageCount {
            composer.tap()
            composer.typeText(text)
            XCTAssertEqual(composer.value as? String, text)
            device.tapScrolling(send)
            try eventually("one separate pending card for each explicit Send") { cards.count == expected }
        }
        let pending = cards.allElementsBoundByIndex
        let ids = pending.map(\.identifier)
        XCTAssertEqual(Set(ids).count, messageCount)
        let textFrames = pending.map {
            $0.staticTexts.matching(NSPredicate(format: "label == %@", text)).firstMatch.frame
        }
        XCTAssertTrue(textFrames.allSatisfy { !$0.isEmpty })
        let cardFrames = pending.map(\.frame)
        // Every pending card's status is one line, "Waiting to send".
        let statusLine = pending[0].descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Waiting to send"))
            .firstMatch.frame.height
        XCTAssertGreaterThan(statusLine, 0)
        device.attachScreen("chat-identity-two-pending")

        let release = app.buttons["chat-test-release-response"]
        defer { if release.exists && release.isHittable { release.tap() } }
        // Each card keeps its identity, order and text. A card whose status
        // is still one line keeps its height, so a status change does not
        // move the cards around it; a receipt that wraps may make it taller
        // (sent cards keep even padding rather than reserving the tallest receipt).
        func assertStableCards() {
            XCTAssertEqual(cards.allElementsBoundByIndex.map(\.identifier), ids)
            var previousMaxY: CGFloat?
            for (index, id) in ids.enumerated() {
                let card = app.otherElements[id]
                let body = card.staticTexts.matching(NSPredicate(format: "label == %@", text)).firstMatch
                XCTAssertTrue(body.exists)
                XCTAssertEqual(body.frame.minX, textFrames[index].minX, accuracy: 1)
                XCTAssertEqual(body.frame.minY - card.frame.minY, textFrames[index].minY - cardFrames[index].minY, accuracy: 1,
                               "the text keeps its place in its card")
                XCTAssertEqual(body.frame.width, textFrames[index].width, accuracy: 1)
                XCTAssertEqual(body.frame.height, textFrames[index].height, accuracy: 1)
                let sentStatus = card.staticTexts["conversation-sent-chat-status"]
                if !sentStatus.exists || sentStatus.frame.height <= statusLine + 1 {
                    XCTAssertEqual(card.frame.height, cardFrames[index].height, accuracy: 1,
                                   "a one-line status change keeps the card's height")
                }
                if let previousMaxY, index > 0 {
                    XCTAssertEqual(card.frame.minY - previousMaxY, cardFrames[index].minY - cardFrames[index - 1].maxY,
                                   accuracy: 1, "the cards keep their spacing")
                }
                previousMaxY = card.frame.maxY
            }
        }

        try driver.verb(["start"])
        stopped = false
        XCTAssertTrue(release.waitForExistence(timeout: E2EApp.timeout), "the real POST committed and its response is held")
        let held = try XCTUnwrap(release.value as? String).split(separator: "|", maxSplits: 1).map(String.init)
        XCTAssertEqual(held.count, 2)
        let operation = try XCTUnwrap(held.first)
        let entry = try XCTUnwrap(held.last)
        let firstCard = "conversation-card-local-operation-" + operation.lowercased()
        XCTAssertTrue(ids.contains(firstCard), "the POST uses the original pending card operation")
        // Only a Server that names the sending operation on the entry
        // (`Entry.client_operation_id`) lets the feed confirm the card before
        // the POST result does. With an older Server the feed's entry shows as
        // its own card until the result pairs it, so the cards are checked
        // after the result below.
        let feedPairsCards = app.descendants(matching: .any)["chat-test-held-response-names-operation"].exists
        if feedPairsCards {
            try eventually("feed readback confirms the original card before its POST response is released") {
                app.otherElements[firstCard].descendants(matching: .any)["conversation-turn-" + entry].exists
            }
            print("IOS-03 pairing check: ran; feed readback joined the original card before the held response")
        } else {
            print("IOS-03 pairing check: skipped; the Server does not name the client operation on entries")
        }
        let heldReadback = try agent.run(["message-entries", "--item-id", request.itemID])
        let committed = try XCTUnwrap(heldReadback.json?["entries"] as? [[String: Any]])
            .filter { $0["text"] as? String == text }
        XCTAssertEqual(committed.count, 1, "the second same-item send stays queued behind the held first response")
        XCTAssertEqual(committed.first?["entry_id"] as? String, entry)
        if messageCount == 2 {
            let queuedID = try XCTUnwrap(ids.first { $0 != firstCard })
            XCTAssertTrue(app.otherElements[queuedID].descendants(matching: .any)
                .matching(NSPredicate(format: "label == %@", "Waiting to send")).firstMatch.exists,
                "the second operation waits; it is not yet sending")
        }
        device.attachScreen("chat-identity-feed-before-post")
        if feedPairsCards { assertStableCards() }
        release.tap()
        try eventually("the fixture actually released the held transport response") { !release.exists }
        var entries: [[String: Any]] = []
        try eventually("both explicit sends reach the real Server exactly once") {
            let result = try agent.run(["message-entries", "--item-id", request.itemID])
            entries = (result.json?["entries"] as? [[String: Any]] ?? []).filter { $0["text"] as? String == text }
            return entries.count == messageCount
        }
        let entryIDs = try entries.map { try XCTUnwrap($0["entry_id"] as? String) }
        XCTAssertEqual(Set(entryIDs).count, messageCount)
        try eventually("both original cards contain their confirmed Server entries") {
            let mapped = ids.flatMap { cardID in
                entryIDs.filter { entryID in
                    app.otherElements[cardID].descendants(matching: .any)["conversation-turn-" + entryID].exists
                }
            }
            return mapped.count == messageCount && Set(mapped) == Set(entryIDs)
        }
        device.attachScreen("chat-identity-two-saved")
        assertStableCards()
        for entry in entryIDs { try agent.run(["receipt", "--item-id", request.itemID, "--entry-id", entry]) }
        try eventually("each original card shows its explicit receipt") {
            ids.allSatisfy {
                app.otherElements[$0].descendants(matching: .any).matching(NSPredicate(
                    format: "label BEGINSWITH %@ OR label BEGINSWITH %@", "Received on", "Picked up by")).firstMatch.exists
            }
        }
        device.attachScreen("chat-identity-two-received")
        assertStableCards()
        let final = try agent.run(["message-entries", "--item-id", request.itemID])
        let finalEntries = try XCTUnwrap(final.json?["entries"] as? [[String: Any]])
        XCTAssertEqual(finalEntries.filter { $0["text"] as? String == text }.count, messageCount)
    }

    /// Sending while reading further up in a long chat shows the sent message
    /// just above the composer, never an empty screen past the end. The empty
    /// screen was intermittent, so this sends several times.
    func testSendingWhileReadingFurtherUpEndsAtTheSentMessage() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("send-end")
        // A long name would make the notice above the composer tall, and the
        // history so short that a swipe in it opens Notification Center.
        let request = try agent.send("request", title: "Garden plan", body: "Which beds first?",
                                     extra: ["--reply", "--display-name", "Atlas"])
        let long = (1...14).map {
            "Paragraph \($0). The north bed gets sun until four, and the south bed drains better after rain, so either one can take the beans."
        }.joined(separator: "\n\n")
        func reply(_ body: String) throws { try agent.run(["reply", "--item-id", request.itemID, "--body", body]) }
        for index in 0..<16 { try reply(index % 4 == 3 ? "Update \(index): the bed is ready." : long) }

        let phone = E2EApp()
        phone.launch()
        try phone.join(driver: driver, invitation: try driver.invitation(), deviceName: "Send end \(driver.run)")
        let app = phone.app
        try phone.open(titled: request.title)
        let composer = app.textViews["sample-chat-composer"].firstMatch
        if !composer.waitForExistence(timeout: 2) { phone.tapScrolling(app.buttons["Chat"].firstMatch) }
        XCTAssertTrue(composer.waitForExistence(timeout: 15))
        let history = app.scrollViews["conversation-history-scroll"].firstMatch
        let field = app.descendants(matching: .any)["sample-chat-input-surface"].firstMatch
        let cards = app.otherElements.matching(NSPredicate(format: "identifier BEGINSWITH %@", "conversation-card-"))
        let toEnd = app.buttons["Scroll to bottom"].firstMatch

        for round in 0..<12 {
            let text = "Start with bed \(round)"
            composer.tap()
            composer.typeText(text)
            for _ in 0...(round % 3 == 2 ? 2 : 0) { history.swipeDown(velocity: .fast) }
            XCTAssertTrue(toEnd.waitForExistence(timeout: 5), "round \(round): the reader is further up")
            app.buttons["sample-chat-send"].firstMatch.tap()
            var gap = CGFloat.infinity
            let settled = Date().addingTimeInterval(8)
            while !(0..<90).contains(gap), Date() < settled {
                let card = cards.containing(NSPredicate(format: "label == %@", text)).firstMatch
                gap = card.exists ? field.frame.minY - card.frame.maxY : .infinity
            }
            XCTAssertTrue((0..<90).contains(gap),
                          "round \(round): the sent message rests just above the composer, not \(gap) pt away")
            // Two long replies while the reader is at the end, so the next
            // round again has rows below that were laid out only once.
            try reply(long)
            try reply(long)
            Thread.sleep(forTimeInterval: 1.5)
            if toEnd.exists { toEnd.tap(); Thread.sleep(forTimeInterval: 1) }
        }
    }

    /// Opens a request's chat at its end, with enough history to scroll.
    private func openLongChat(_ agent: E2EUIAgent, _ driver: E2EDriver, seed: Int = 8) throws -> (E2EApp, String) {
        let request = try agent.send("request", title: "Garden plan", body: "Which beds first?",
                                     extra: ["--reply", "--display-name", "Atlas"])
        for index in 0..<seed {
            try agent.run(["reply", "--item-id", request.itemID, "--body", Self.paragraphs(6, "Note \(index)")])
        }
        let phone = E2EApp(extraArguments: ["--harklight-ui-diagnostics"])
        phone.launch()
        try phone.join(driver: driver, invitation: try driver.invitation(), deviceName: "Arrivals \(driver.run)")
        try phone.open(titled: request.title)
        let composer = phone.app.textViews["sample-chat-composer"].firstMatch
        if !composer.waitForExistence(timeout: 2) { phone.tapScrolling(phone.app.buttons["Chat"].firstMatch) }
        XCTAssertTrue(composer.waitForExistence(timeout: 15))
        Thread.sleep(forTimeInterval: 2)
        return (phone, request.itemID)
    }

    private static func paragraphs(_ count: Int, _ name: String) -> String {
        (1...count).map { "\(name), part \($0). The north bed gets sun until four, and the south bed drains better after rain." }
            .joined(separator: "\n\n")
    }

    /// The chat card that holds a message, found by words only it has.
    private func card(_ words: String, in app: XCUIApplication) -> XCUIElement {
        app.otherElements.matching(NSPredicate(format: "identifier BEGINSWITH %@", "conversation-card-"))
            .containing(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }

    /// An agent message taller than the chat stops with its top in view, and the
    /// chat stays there while more arrives and the keyboard opens. One that fits
    /// shows whole, just above the composer, and sending still goes to the end.
    func testReplyTallerThanTheChatStopsAtItsTop() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("tall-reply")
        let (phone, item) = try openLongChat(agent, driver)
        let app = phone.app
        let history = app.scrollViews["conversation-history-scroll"].firstMatch
        let field = app.descendants(matching: .any)["sample-chat-input-surface"].firstMatch
        func reply(_ body: String) throws { try agent.run(["reply", "--item-id", item, "--body", body]) }
        func assertAtEnd(_ words: String, _ what: String) throws {
            try eventually(what, timeout: 10) {
                let card = card(words, in: app)
                return card.exists && (0..<90).contains(field.frame.minY - card.frame.maxY)
            }
        }

        try reply("The short answer is the north bed.")
        try assertAtEnd("The short answer", "a reply that fits shows just above the composer")
        phone.attachScreen("arrival-short")

        try reply(Self.paragraphs(40, "Full plan"))
        let tall = card("Full plan, part 1.", in: app)
        func assertAtTop(_ what: String) {
            let offset = tall.frame.minY - history.frame.minY
            XCTAssertTrue((-2..<40).contains(offset), "\(what): the tall reply's top is \(offset) pt from the top of the chat")
        }
        XCTAssertTrue(tall.waitForExistence(timeout: 20))
        Thread.sleep(forTimeInterval: 3)
        phone.attachScreen("arrival-tall")
        assertAtTop("after it arrived")
        XCTAssertGreaterThan(tall.frame.maxY, history.frame.maxY, "the reply is taller than the chat")

        try reply("One more thing about the plan.")
        Thread.sleep(forTimeInterval: 3)
        assertAtTop("after another reply")

        let composer = app.textViews["sample-chat-composer"].firstMatch
        composer.tap()
        composer.typeText("Sounds good")
        Thread.sleep(forTimeInterval: 1)
        phone.attachScreen("arrival-tall-keyboard")
        assertAtTop("with the keyboard open")

        app.buttons["sample-chat-send"].firstMatch.tap()
        try assertAtEnd("Sounds good", "sending goes to the end")

        // The end is far below a tall reply's top, so every send from there has
        // a long way to go over rows that are not laid out yet.
        for round in 1...6 {
            try reply(Self.paragraphs(40, "Plan \(round)"))
            let top = card("Plan \(round), part 1.", in: app)
            try eventually("round \(round): the reply stops at its top", timeout: 20) {
                top.exists && (-2..<40).contains(top.frame.minY - history.frame.minY)
            }
            composer.tap()
            composer.typeText("Thanks for plan \(round)")
            app.buttons["sample-chat-send"].firstMatch.tap()
            try assertAtEnd("Thanks for plan \(round)", "round \(round): sending goes to the end")
            Thread.sleep(forTimeInterval: 1)
        }
        if UIDevice.current.userInterfaceIdiom == .pad {
            defer { XCUIDevice.shared.orientation = .portrait }
            try reply(Self.paragraphs(40, "Last plan"))
            func isAtTop() -> Bool {
                let top = card("Last plan, part 1.", in: app)
                return top.exists && history.exists && (-2..<40).contains(top.frame.minY - history.frame.minY)
            }
            try eventually("the last reply stops at its top", timeout: 20) { isAtTop() }
            XCUIDevice.shared.orientation = .landscapeLeft
            // Some iPad layouts dismiss the Chat sheet when its presentation changes.
            if !composer.waitForExistence(timeout: 3) {
                phone.tapScrolling(app.buttons["Chat"].firstMatch)
                XCTAssertTrue(composer.waitForExistence(timeout: 10), "Chat reopens after rotation")
            }
            phone.attachScreen("arrival-tall-rotated")
            try eventually("the reply stays at its top after the iPad turns", timeout: 10) { isAtTop() }
        }
    }

    /// A reply can come while the sent message is still travelling to its bubble.
    /// The message lands first, undisturbed, and then the reply joins; the chat
    /// doesn't scroll away early and wait empty.
    func testReplyRightAfterASendLetsTheSentMessageLand() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("quick-reply")
        let (phone, item) = try openLongChat(agent, driver)
        let app = phone.app
        let composer = app.textViews["sample-chat-composer"].firstMatch
        let history = app.scrollViews["conversation-history-scroll"].firstMatch
        let morph = app.descendants(matching: .any)["chat-send-morph-diagnostics"].firstMatch
        let toEnd = app.buttons["Scroll to bottom"].firstMatch
        for round in 1...4 {
            composer.tap()
            composer.typeText("Start with bed \(round)")
            if round == 1 {
                history.swipeDown(velocity: .fast)
                XCTAssertTrue(toEnd.waitForExistence(timeout: 5), "the first send starts while reading further up")
            }
            app.buttons["sample-chat-send"].firstMatch.tap()
            try agent.run(["reply", "--item-id", item, "--body", Self.paragraphs(30, "Answer \(round)")])
            let reply = card("Answer \(round), part 1.", in: app)
            try eventually("round \(round): the send ends", timeout: 10) {
                let replyIsRendered = reply.exists
                let send = morph.label
                XCTAssertFalse(replyIsRendered && send.contains("flying=true"),
                               "round \(round): the reply waits for the sent message to land")
                return send.contains("finished=\(round) active=false")
            }
            // On a slow simulator the last, invisible part of the spring can outlast the flight's limit.
            XCTAssertTrue(["on-bubble", "overdue"].contains { morph.label.contains("last=\($0)") },
                          "round \(round): \(morph.label)")
            XCTAssertTrue(reply.waitForExistence(timeout: 10), "round \(round): the reply shows")
            Thread.sleep(forTimeInterval: 2)
            let offset = reply.frame.minY - history.frame.minY
            XCTAssertTrue((-2..<40).contains(offset), "round \(round): the reply's top is \(offset) pt from the top of the chat")
            XCTAssertTrue(app.buttons["Scroll to bottom"].firstMatch.exists,
                          "round \(round): the rest of the reply is one tap away")
        }
    }

    /// Import two real PNGs, let the first upload commit, then interrupt the
    /// second transport operation. Retry must reuse the first staged handle.
    func testTwoImagesSurviveOneUploadFailureAndRetry() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("chat-images")
        let request = try agent.send("request", title: "Chat image retry", extra: ["--reply"])
        let device = E2EApp()
        device.app.launchEnvironment["HARKLIGHT_TEST_FAIL_SECOND_UPLOAD"] = "1"
        device.app.launchEnvironment["HARKLIGHT_TEST_HOLD_REPLY_BEFORE_SEND"] = "1"
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        let itemPath = try XCTUnwrap(request.itemID.addingPercentEncoding(withAllowedCharacters: allowed))
        device.app.launchEnvironment["HARKLIGHT_TEST_HELD_REPLY_PATH"] = "/v2/items/\(itemPath)/replies"
        device.launch()
        defer { device.app.terminate() }
        try device.join(driver: driver, invitation: try driver.invitation(), deviceName: "Chat images \(driver.run)")
        try device.open(titled: request.title)
        let app = device.app
        device.tapScrolling(app.buttons["Chat"].firstMatch)
        let composer = app.textViews["sample-chat-composer"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 15))
        composer.tap()
        composer.typeText("Keep both pictures and these words")
        device.tapScrolling(app.buttons["sample-chat-add-attachment"])
        device.tapScrolling(app.buttons["chat-test-add-images"])
        let attachments = app.scrollViews["sample-chat-attachments"]
        let photos = attachments.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Photo"))
        try eventually("both synthetic PNGs pass through the real image import pipeline") { photos.count == 2 }
        let names = photos.allElementsBoundByIndex.map(\.label)
        XCTAssertEqual(Set(names).count, 2)
        device.tapScrolling(app.buttons["sample-chat-send"])
        let allow = app.buttons["chat-test-allow-upload"]
        XCTAssertTrue(allow.waitForExistence(timeout: E2EApp.timeout))
        XCTAssertEqual(allow.value as? String, "firstConfirmed=true;firstAttempts=1;allowed=false")
        let cards = app.otherElements.matching(NSPredicate(format: "identifier BEGINSWITH %@", "conversation-card-local-operation-"))
        XCTAssertEqual(cards.count, 1)
        let cardID = cards.firstMatch.identifier
        let card = app.otherElements[cardID]
        XCTAssertTrue(card.staticTexts["Keep both pictures and these words"].exists)
        for name in names { XCTAssertTrue(card.staticTexts[name].exists, "a failed upload retains every image") }
        let retry = card.buttons["conversation-pending-retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 15))
        XCTAssertEqual(retry.label, "Retry upload")
        XCTAssertTrue(card.buttons["conversation-pending-cancel-upload"].exists,
                      "Edit remains available while a failed upload has not handed off the reply")
        let imageRows = card.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "conversation-attachment-"))
        let imageIDs = imageRows.allElementsBoundByIndex.map(\.identifier)
        XCTAssertEqual(imageIDs.count, 2)
        func assertImages() throws {
            XCTAssertEqual(cards.allElementsBoundByIndex.map(\.identifier), [cardID])
            XCTAssertEqual(imageRows.allElementsBoundByIndex.map(\.identifier), imageIDs)
            for name in names { XCTAssertTrue(card.staticTexts[name].exists) }
            try eventually("both original image previews remain available") {
                imageIDs.allSatisfy { card.buttons[$0].value as? String == "Image preview available" }
            }
        }
        try assertImages()
        let before = try agent.run(["message-entries", "--item-id", request.itemID])
        XCTAssertFalse((before.json?["entries"] as? [[String: Any]] ?? []).contains {
            $0["text"] as? String == "Keep both pictures and these words"
        }, "no reply is sent with missing images")
        device.attachScreen("chat-images-second-upload-failed")
        allow.tap()
        try eventually("the fixture allows the second upload before Retry") {
            allow.value as? String == "firstConfirmed=true;firstAttempts=1;allowed=true"
        }
        device.tapScrolling(retry)
        let release = app.buttons["chat-test-release-response"]
        XCTAssertTrue(release.waitForExistence(timeout: E2EApp.timeout))
        let held = try XCTUnwrap(release.value as? String).split(separator: "|", maxSplits: 1).map(String.init)
        XCTAssertEqual(held.count, 2)
        XCTAssertEqual(held.last, "before-send")
        let operation = try XCTUnwrap(held.first).lowercased()
        XCTAssertEqual(cardID, "conversation-card-local-operation-" + operation)
        XCTAssertTrue(card.descendants(matching: .any)["conversation-pending-" + operation].exists,
                      "absence must be checked on the still-pending card, not a feed replacement")
        XCTAssertFalse(card.buttons["conversation-pending-cancel-upload"].exists,
                       "an uploaded reply cannot be cancelled after its POST handoff")
        let heldRead = try agent.run(["message-entries", "--item-id", request.itemID])
        XCTAssertFalse((heldRead.json?["entries"] as? [[String: Any]] ?? []).contains {
            $0["text"] as? String == "Keep both pictures and these words"
        }, "the pending-row check precedes actual Server commit")
        try assertImages()
        device.attachScreen("chat-images-post-handoff-still-pending")
        release.tap()
        try eventually("the image POST response is released") { !release.exists }
        var committed: [[String: Any]] = []
        try eventually("one complete reply reaches the real Server after explicit retry") {
            let read = try agent.run(["message-entries", "--item-id", request.itemID])
            committed = (read.json?["entries"] as? [[String: Any]] ?? []).filter {
                $0["text"] as? String == "Keep both pictures and these words"
            }
            return committed.count == 1
        }
        let files = try XCTUnwrap(committed.first?["files"] as? [[String: Any]])
        XCTAssertEqual(files.count, 2)
        XCTAssertEqual(files.compactMap { $0["name"] as? String }, names)
        XCTAssertEqual(allow.value as? String, "firstConfirmed=true;firstAttempts=1;allowed=true",
                       "retry does not upload the already confirmed first image again")
        XCTAssertEqual(cards.allElementsBoundByIndex.map(\.identifier), [cardID])
        XCTAssertTrue(card.staticTexts["Keep both pictures and these words"].exists)
        for name in names { XCTAssertTrue(card.staticTexts[name].exists) }
        try assertImages()
        device.attachScreen("chat-images-both-saved-after-retry")
        device.closeChat()
        device.tapScrolling(app.buttons["Chat"].firstMatch)
        XCTAssertTrue(app.scrollViews["conversation-history-scroll"].waitForExistence(timeout: 15))
        try assertImages()
        device.attachScreen("chat-images-reopened")
        app.terminate()
        device.launch()
        try device.open(titled: request.title)
        device.tapScrolling(app.buttons["Chat"].firstMatch)
        XCTAssertTrue(app.scrollViews["conversation-history-scroll"].waitForExistence(timeout: 15))
        try assertImages()
        XCTAssertTrue(card.staticTexts["Keep both pictures and these words"].exists)
        device.attachScreen("chat-images-cold-relaunch")
    }

    func testQueuedImageCanBeCancelledWhileEarlierReplyIsHeld() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("chat-cancel")
        let request = try agent.send("request", title: "Cancel queued images", extra: ["--reply"])
        let device = E2EApp()
        device.app.launchEnvironment["HARKLIGHT_TEST_SEED_IMAGES"] = "1"
        device.app.launchEnvironment["HARKLIGHT_TEST_HOLD_FIRST_UPLOAD"] = "1"
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        let path = try XCTUnwrap(request.itemID.addingPercentEncoding(withAllowedCharacters: allowed))
        device.app.launchEnvironment["HARKLIGHT_TEST_HELD_REPLY_PATH"] = "/v2/items/\(path)/replies"
        device.app.launchEnvironment["HARKLIGHT_TEST_HOLD_REPLY_BEFORE_SEND"] = "1"
        device.launch()
        defer { device.app.terminate() }
        try device.join(driver: driver, invitation: try driver.invitation(), deviceName: "Chat cancel \(driver.run)")
        try device.open(titled: request.title)
        let app = device.app
        device.tapScrolling(app.buttons["Chat"].firstMatch)
        let composer = app.textViews["sample-chat-composer"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 15))
        let first = "First explicit send"
        composer.tap()
        composer.typeText(first)
        device.tapScrolling(app.buttons["sample-chat-send"])
        let release = app.buttons["chat-test-release-response"]
        XCTAssertTrue(release.waitForExistence(timeout: E2EApp.timeout))
        XCTAssertTrue((release.value as? String ?? "").hasSuffix("|before-send"))

        let cancelled = "Keep these pictures as my unsent draft"
        composer.tap()
        composer.typeText(cancelled)
        device.tapScrolling(app.buttons["sample-chat-add-attachment"])
        device.tapScrolling(app.buttons["chat-test-add-images"])
        let photos = app.scrollViews["sample-chat-attachments"].buttons
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Photo"))
        try eventually("two imported images are ready before the second send") { photos.count == 2 }
        let names = photos.allElementsBoundByIndex.map(\.label)
        device.tapScrolling(app.buttons["sample-chat-send"])
        let card = app.otherElements.matching(NSPredicate(format: "identifier BEGINSWITH %@", "conversation-card-local-operation-"))
            .containing(.staticText, identifier: cancelled).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        let cardID = card.identifier
        let releaseUpload = app.buttons["chat-test-release-upload"]
        XCTAssertTrue(releaseUpload.waitForExistence(timeout: E2EApp.timeout),
                      "the second reply is still uploading, before outbox handoff")
        let cancel = card.buttons["conversation-pending-cancel-upload"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 15), "the second image send can cancel before its outbox handoff")
        XCTAssertEqual(cancel.label, "Cancel upload")
        XCTAssertTrue(release.exists, "the first POST remains held while the second is cancelled")
        device.tapScrolling(cancel)
        try eventually("cancelling returns the exact original text and files") {
            composer.value as? String == cancelled && photos.allElementsBoundByIndex.map(\.label) == names
        }
        XCTAssertFalse(app.otherElements[cardID].exists, "the cancelled operation leaves the queue")
        device.attachScreen("chat-images-cancelled-back-to-draft")
        releaseUpload.tap()
        try eventually("the image transport delay is removed before checking for unwanted sends") { !releaseUpload.exists }
        release.tap()
        let cancelledOperation = String(cardID.dropFirst("conversation-card-local-operation-".count))
        let completedAttempt = app.staticTexts["chat-test-completed-reply-attempt-" + cancelledOperation + "|retired"]
        XCTAssertTrue(completedAttempt.waitForExistence(timeout: E2EApp.timeout),
                      "the exact cancelled worker finishes with no queued or outbox work")
        try eventually("only the first explicit send commits") {
            let result = try agent.run(["message-entries", "--item-id", request.itemID])
            let entries = result.json?["entries"] as? [[String: Any]] ?? []
            XCTAssertFalse(entries.contains { $0["text"] as? String == cancelled })
            return entries.filter { $0["text"] as? String == first }.count == 1
        }
        app.terminate()
        app.launchEnvironment.removeValue(forKey: "HARKLIGHT_TEST_HELD_REPLY_PATH")
        app.launchEnvironment.removeValue(forKey: "HARKLIGHT_TEST_HOLD_REPLY_BEFORE_SEND")
        app.launchEnvironment.removeValue(forKey: "HARKLIGHT_TEST_HOLD_FIRST_UPLOAD")
        device.launch()
        try device.open(titled: request.title)
        device.tapScrolling(app.buttons["Chat"].firstMatch)
        XCTAssertTrue(composer.waitForExistence(timeout: 15))
        let history = app.scrollViews["conversation-history-scroll"].firstMatch
        XCTAssertTrue(history.staticTexts[first].firstMatch.waitForExistence(timeout: E2EApp.timeout),
                      "the committed first reply hydrates after cold launch")
        XCTAssertFalse(app.otherElements[cardID].exists, "the exact cancelled operation stays absent after hydration")
        XCTAssertEqual(composer.value as? String, cancelled)
        XCTAssertEqual(photos.allElementsBoundByIndex.map(\.label), names)
        let result = try agent.run(["message-entries", "--item-id", request.itemID])
        let entries = try XCTUnwrap(result.json?["entries"] as? [[String: Any]])
        XCTAssertEqual(entries.filter { $0["text"] as? String == first }.count, 1)
        XCTAssertFalse(entries.contains { $0["text"] as? String == cancelled }, "cancel and restart must never send the restored draft")
    }

    /// The entry id of the person's chat with this text, from `message-entries`.
    private static func entryID(in stdout: String, text: String) -> String? {
        for line in stdout.split(separator: "\n").reversed() {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let entries = object["entries"] as? [[String: Any]] else { continue }
            return entries.first { $0["text"] as? String == text }?["entry_id"] as? String
        }
        return nil
    }
}
