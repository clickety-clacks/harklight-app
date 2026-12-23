import CoreFoundation
import XCTest
import UIKit

@MainActor
final class ConversationSampleUITests: XCTestCase {
    func testChatHintAppearsForThreeVisibleEncountersAcrossMessageKinds() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        // TEST_RUNNER_HARKLIGHT_CHAT_HINT_DARK=1 reruns the journey in dark.
        let appearance = ProcessInfo.processInfo.environment["HARKLIGHT_CHAT_HINT_DARK"] == "1"
            ? "--harklight-test-chat-status-dark" : "--harklight-test-chat-status-light"
        app.launchArguments = ["--harklight-test-chat-hint", "--reset-chat-hint", appearance]
        app.launch()
        defer { app.terminate() }
        let hint = app.buttons["chat-agent-hint"]
        let chat = app.buttons["Chat"].firstMatch
        let count = app.staticTexts["chat-hint-count"]
        // Found by identifier: a folded Duo keeps it in the rail, unlabeled.
        let back = app.buttons["BackButton"].firstMatch
        XCTAssertTrue(count.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(count.label, "Encounters: 0", "List indicators must not consume a hint.")

        // The same per-install budget covers request, FYI and Progress details.
        for index in 0..<3 {
            app.buttons["chat-hint-example-\(index)"].tap()
            XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(chat.isHittable, app.debugDescription)
            XCTAssertTrue(hint.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertEqual(hint.label, "Chat with your agent!")
            assertChatHintPlacement(hint, chat: chat, in: app)
            capture("chat-hint-encounter-\(index + 1)", app)
            if index == 0 {
                XCUIDevice.shared.orientation = .landscapeLeft
                XCTAssertTrue(hint.waitForExistence(timeout: 5), app.debugDescription)
                assertChatHintPlacement(hint, chat: chat, in: app)
                capture("chat-hint-rotation-landscape", app)
                XCUIDevice.shared.orientation = .portrait
                XCTAssertTrue(hint.waitForExistence(timeout: 5), app.debugDescription)
                if UIDevice.current.userInterfaceIdiom == .phone {
                    let window = app.windows.firstMatch
                    let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.001, dy: 0.5))
                    let end = window.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
                    start.press(forDuration: 0.05, thenDragTo: end,
                                withVelocity: .slow, thenHoldForDuration: 0.5)
                    XCTAssertTrue(back.isHittable,
                                  "The partial back swipe must cancel and retain this detail.")
                    XCTAssertTrue(hint.waitForExistence(timeout: 5), app.debugDescription)
                    capture("chat-hint-cancelled-back-swipe", app)
                }
                let scroll = app.scrollViews["message-card-scroll"].firstMatch
                let last = scroll.staticTexts["request-action-unavailable"].firstMatch
                for _ in 0..<6 where !last.isHittable { scroll.swipeUp() }
                XCTAssertTrue(last.isHittable, app.debugDescription)
                XCTAssertLessThanOrEqual(last.frame.maxY, hint.frame.minY,
                    "The last message content must scroll clear of the hint.")
                capture("chat-hint-last-content-clear", app)
            }
            // Opening and dismissing Chat twice keeps this encounter, even
            // when opening reads the existing unread reply on the FYI.
            for _ in 0..<2 {
                chat.tap()
                let history = app.scrollViews["conversation-history-scroll"].firstMatch
                XCTAssertTrue(history.waitForExistence(timeout: 5), app.debugDescription)
                let composer = app.textViews["sample-chat-composer"]
                XCTAssertTrue(composer.exists, app.debugDescription)
                XCTAssertFalse(hint.exists, "The hint must not cover Chat.")
                dismissChatPresentation(app)
                XCTAssertTrue(chat.isHittable, app.debugDescription)
                XCTAssertTrue(hint.waitForExistence(timeout: 5), app.debugDescription)
                XCTAssertEqual(hint.label, "Chat with your agent!")
            }
            if index == 2 {
                // Tapping the hint dismisses it for the rest of this encounter
                // without spending another impression; Chat stays usable.
                hint.tap()
                XCTAssertTrue(hint.waitForNonExistence(timeout: 5), app.debugDescription)
                XCTAssertTrue(chat.isHittable, app.debugDescription)
                capture("chat-hint-tap-dismissed", app)
                chat.tap()
                XCTAssertTrue(app.scrollViews["conversation-history-scroll"].firstMatch
                    .waitForExistence(timeout: 5), app.debugDescription)
                dismissChatPresentation(app)
                XCTAssertTrue(chat.isHittable, app.debugDescription)
                XCTAssertFalse(hint.waitForExistence(timeout: 3), "A dismissed hint must not return.")
            }
            back.tap()
            XCTAssertTrue(count.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertEqual(count.label, "Encounters: \(index + 1)")
            XCTAssertFalse(hint.exists)
        }
        // Re-enter the very first message, not a new fourth message.
        app.buttons["chat-hint-example-0"].tap()
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(chat.isHittable)
        XCTAssertFalse(hint.waitForExistence(timeout: 3), app.debugDescription)
        capture("chat-hint-fourth-encounter", app)
        back.tap()
        XCTAssertEqual(count.label, "Encounters: 3")

        app.terminate()
        app.launchArguments.removeAll { $0 == "--reset-chat-hint" }
        app.launch()
        XCTAssertTrue(count.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(count.label, "Encounters: 3")
        app.buttons["chat-hint-example-2"].tap()
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(chat.isHittable)
        XCTAssertFalse(hint.waitForExistence(timeout: 3), app.debugDescription)
        capture("chat-hint-relaunch-exhausted", app)
    }

    func testChatHintWaitsUntilInlineChatCloses() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("The inline workspace is exercised on iPad.")
        }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-inline-chat-sender", "--reset-chat-hint",
                               "--harklight-test-chat-hint-counter", "--harklight-test-chat-status-light"]
        app.launch()
        defer { app.terminate() }
        let history = app.scrollViews["conversation-history-scroll"].firstMatch
        let hint = app.buttons["chat-agent-hint"]
        let count = app.staticTexts["chat-hint-count"]
        XCTAssertTrue(history.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.popovers.firstMatch.exists)
        XCTAssertFalse(hint.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertEqual(count.label, "Encounters: 0", "An already-open Chat spends no impression.")
        let composer = app.textViews["sample-chat-composer"].firstMatch
        composer.tap()
        composer.typeText("Keep this unsent Chat draft")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(composer.isHittable)
        XCTAssertFalse(hint.exists)
        capture("chat-hint-inline-keyboard-uncovered", app)
        // The inline Close accessibility frame spans its row; tap the visible trailing label.
        app.buttons["conversation-close"].coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: -24, dy: 0)).tap()
        XCTAssertTrue(history.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(hint.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(count.label, "Encounters: 1")
        let chat = app.buttons["Chat"].firstMatch
        assertChatHintPlacement(hint, chat: chat, in: app)
        capture("chat-hint-after-inline-close", app)
        chat.tap()
        XCTAssertTrue(history.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(hint.exists)
        XCTAssertEqual(composer.value as? String, "Keep this unsent Chat draft")
        // The inline Close accessibility frame spans its row; tap the visible trailing label.
        app.buttons["conversation-close"].coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: -24, dy: 0)).tap()
        XCTAssertTrue(hint.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(count.label, "Encounters: 1", "Chat reopen does not start a new encounter.")
    }

    func testChatHintAppearsOnPushedReplacementWithoutInlineColumn() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("The replacement in an inline workspace is exercised on iPad.")
        }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-superseded-status", "--reset-chat-hint",
                               "--harklight-test-chat-hint-counter", "--harklight-test-chat-status-light"]
        app.launch()
        defer { app.terminate() }
        let status = app.buttons["request-lifecycle-status"]
        XCTAssertTrue(status.waitForExistence(timeout: 15), app.debugDescription)
        let scroll = app.scrollViews["message-card-scroll"].firstMatch
        for _ in 0..<6 where !status.isHittable { scroll.swipeUp() }
        XCTAssertEqual(status.label, "Superseded")
        let count = app.staticTexts["chat-hint-count"]
        let before = try XCTUnwrap(Int(count.label.replacingOccurrences(of: "Encounters: ", with: "")))
        XCTAssertLessThan(before, 3)
        status.tap()
        let heading = app.buttons["request-heading"]
        let destination = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", "replacement-a"), object: heading)
        XCTAssertEqual(XCTWaiter.wait(for: [destination], timeout: 10), .completed, app.debugDescription)
        let hint = app.buttons["chat-agent-hint"]
        XCTAssertTrue(hint.waitForExistence(timeout: 5), app.debugDescription)
        assertChatHintPlacement(hint, chat: app.buttons["Chat"].firstMatch, in: app)
        XCTAssertEqual(count.label, "Encounters: \(before + 1)",
                       "The pushed replacement has no inline column and must show one hint.")
        capture("chat-hint-pushed-replacement", app)
    }

    private func assertChatHintPlacement(_ hint: XCUIElement, chat: XCUIElement,
                                        in app: XCUIApplication,
                                        file: StaticString = #filePath, line: UInt = #line) {
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThan(hint.frame.width, 0, file: file, line: line)
        XCTAssertGreaterThan(hint.frame.height, 0, file: file, line: line)
        XCTAssertTrue(window.contains(hint.frame), "Hint must be fully inside the window: \(hint.frame), \(window)",
                      file: file, line: line)
        XCTAssertFalse(hint.frame.intersects(chat.frame), "Hint must leave Chat clear.", file: file, line: line)
        // The beak reaches the center of the Chat button: straight down when
        // Chat is in a bar below, sideways when it is in a rail beside the
        // hint (a folded Duo). A rotation settles the bar a moment after the
        // hint exists.
        let aligned = NSPredicate { _, _ in
            let hint = hint.frame, chat = chat.frame
            if chat.minY < hint.maxY - 8 {
                return (hint.maxX <= chat.minX || hint.minX >= chat.maxX)
                    && chat.midY >= hint.minY + 8 && chat.midY <= hint.maxY - 16
            }
            return chat.midX >= hint.minX + 8 && chat.midX <= hint.maxX - 8
        }
        let wait = XCTNSPredicateExpectation(predicate: aligned, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [wait], timeout: 5), .completed,
                       "The hint's beak must point at the Chat button: \(hint.frame) \(chat.frame)",
                       file: file, line: line)
        XCTAssertTrue(chat.isHittable, file: file, line: line)
        XCTAssertEqual(chat.label, "Chat", file: file, line: line)
        XCTAssertEqual(hint.label, "Chat with your agent!", file: file, line: line)
    }

    func testQueuedChatCardKeepsSymmetricInsetsWithoutScrolling() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-chat-insets", "--harklight-test-chat-status-light"]
        app.launch()
        defer { app.terminate() }
        let chat = app.buttons["Chat"].firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
        chat.tap()
        let history = app.scrollViews["conversation-history-scroll"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 5), app.debugDescription)
        let existing = history.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@",
            "An existing message keeps its margins.")).firstMatch
        XCTAssertTrue(existing.waitForExistence(timeout: 5), app.debugDescription)
        capture("chat-insets-queued-existing-immediate", app)
        let viewport = app.popovers.firstMatch.exists
            ? app.popovers.firstMatch.frame : app.windows.firstMatch.frame
        let existingCard = history.otherElements["conversation-card-margin-existing"]
        let existingHeading = existingCard.staticTexts["conversation-message-heading"].firstMatch
        XCTAssertTrue(existingHeading.exists, app.debugDescription)
        XCTAssertEqual(existingHeading.frame.minX - viewport.minX, 28, accuracy: 1)
        let composer = app.textViews["sample-chat-composer"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
        composer.tap()
        composer.typeText("A pending message keeps its margins immediately.")
        app.buttons["sample-chat-send"].tap()
        let pending = history.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "conversation-pending-")).firstMatch
        XCTAssertTrue(pending.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(pending.staticTexts["Waiting to send"].exists, app.debugDescription)
        capture("chat-insets-pending-send-immediate", app)
        let sentText = history.staticTexts["A pending message keeps its margins immediately."]
        XCTAssertTrue(sentText.exists, app.debugDescription)
        let turnPrefix = "conversation-turn-"
        let turnIdentifier = sentText.identifier
        XCTAssertTrue(turnIdentifier.hasPrefix(turnPrefix), "Expected a Chat turn, found \(turnIdentifier).")
        let cardID = String(turnIdentifier.dropFirst(turnPrefix.count))
        let card = history.otherElements["conversation-card-\(cardID)"]
        let heading = card.staticTexts["conversation-message-heading"].firstMatch
        XCTAssertTrue(heading.exists, app.debugDescription)
        // Selectable text widens the accessible frame on the leading side.
        // The fixed heading starts 12 points inside the card.
        assertChatInsets(leading: heading.frame.minX - viewport.minX - 12,
                         trailing: viewport.maxX - card.frame.maxX)
    }

    /// Sending a chat morphs the input field into the new message's bubble:
    /// the copy lands exactly on the bubble, the sent words show once (no
    /// ghost copy left behind) and the composer is back, empty and usable.
    func testChatSendMorphsTheFieldIntoTheBubbleWithoutAGhost() {
        assertChatSendMorph(reduceMotion: false, expectedLanding: "on-bubble", expectedInfo: "faded")
    }

    /// Reduce Motion: nothing travels; the bubble only fades in.
    func testChatSendFadesInWithReducedMotion() {
        assertChatSendMorph(reduceMotion: true, expectedLanding: "fade", expectedInfo: "with-bubble")
    }

    /// A morph whose bubble never reports still ends: the composer and the
    /// sent bubble show normally, with nothing left hidden.
    func testChatSendMorphEndsWhenItsBubbleNeverReports() {
        assertChatSendMorph(reduceMotion: false, expectedLanding: "abandoned", expectedInfo: "shown",
                            extraArguments: ["--harklight-test-chat-send-morph-no-target"])
    }

    private func assertChatSendMorph(reduceMotion: Bool, expectedLanding: String, expectedInfo: String,
                                     extraArguments: [String] = [],
                                     file: StaticString = #filePath, line: UInt = #line) {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        // No forced appearance: recordings follow the simulator's light or dark.
        app.launchArguments = ["--harklight-test-chat-insets", "--harklight-ui-diagnostics"]
            + (reduceMotion ? ["--harklight-test-reduce-motion-on"] : []) + extraArguments
        app.launch()
        defer { app.terminate() }
        let chat = app.buttons["Chat"].firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription, file: file, line: line)
        chat.tap()
        let history = app.scrollViews["conversation-history-scroll"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 5), app.debugDescription, file: file, line: line)
        let composer = app.textViews["sample-chat-composer"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription, file: file, line: line)
        composer.tap()
        // Long enough to wrap onto several lines in the composer.
        let sent = "The whole field travels into the bubble. It keeps every word, "
            + "wraps across several lines and lands where the message sits."
        composer.typeText(sent)
        app.buttons["sample-chat-send"].tap()

        let diagnostics = app.descendants(matching: .any)["chat-send-morph-diagnostics"].firstMatch
        XCTAssertTrue(diagnostics.waitForExistence(timeout: 5), app.debugDescription, file: file, line: line)
        let settled = NSPredicate(format: "label CONTAINS %@",
                                  "begun=1 finished=1 active=false last=" + expectedLanding)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: settled, evaluatedWith: diagnostics)], timeout: 5),
                       .completed, String(describing: diagnostics.label), file: file, line: line)
        // The time and status stay hidden until the field lands, then fade in.
        let info = NSPredicate(format: "label CONTAINS %@", "info=" + expectedInfo)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: info, evaluatedWith: diagnostics)], timeout: 5),
                       .completed, String(describing: diagnostics.label), file: file, line: line)
        capture("chat-send-morph-settled" + (reduceMotion ? "-reduced-motion" : ""), app)

        let pending = history.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "conversation-pending-")).firstMatch
        XCTAssertTrue(pending.exists, app.debugDescription, file: file, line: line)
        let status = pending.descendants(matching: .any).matching(
            NSPredicate(format: "label BEGINSWITH %@ OR label BEGINSWITH %@", "Sending", "Waiting")).firstMatch
        XCTAssertTrue(status.exists, app.debugDescription, file: file, line: line)
        let copies = app.staticTexts.matching(NSPredicate(format: "label == %@", sent))
        XCTAssertEqual(copies.count, 1, "The sent words show once: \(app.debugDescription)", file: file, line: line)
        XCTAssertTrue(copies.firstMatch.isHittable, app.debugDescription, file: file, line: line)
        let field = app.descendants(matching: .any)["sample-chat-input-surface"].firstMatch
        XCTAssertTrue(field.isHittable, app.debugDescription, file: file, line: line)
        // The empty field reports its placeholder; the sent words are gone from it.
        XCTAssertEqual(composer.value as? String ?? "", "Write a message…", file: file, line: line)
        // Nothing moves after the morph has handed over to the bubble.
        let landed = pending.frame
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(pending.frame, landed, file: file, line: line)
    }

    /// An agent's message arriving in an open chat rises from the prompt field
    /// into place once. The history shown on opening, all agent messages, never moves.
    func testAgentMessageRisesIntoAnOpenChatOnce() {
        assertArrival(begun: 1, motion: "rise")
    }

    /// With room in the chat, the message travels all the way up from the prompt field.
    func testAgentMessageRisesThroughAShortChat() {
        assertArrival(begun: 1, motion: "rise", arguments: ["--harklight-test-chat-short"])
    }

    func testLongAgentMessageRisesIntoAnOpenChat() {
        assertArrival(begun: 1, motion: "rise", arguments: ["--harklight-test-arrival-long"])
    }

    func testAgentMessagesArrivingTogetherRiseTogether() {
        let app = assertArrival(begun: 3, motion: "rise", arguments: ["--harklight-test-arrivals-together"])
        let frames = (1...3).map { app.staticTexts["New arrival \($0)"].firstMatch.frame }
        XCTAssertLessThan(frames[0].maxY, frames[1].minY)
        XCTAssertLessThan(frames[1].maxY, frames[2].minY)
    }

    func testAgentMessageFadesInWithReducedMotion() {
        assertArrival(begun: 1, motion: "fade", arguments: ["--harklight-test-reduce-motion-on"])
    }

    /// A reply that lands mid-send waits for the person's own message, whose
    /// morph still lands exactly on its bubble.
    func testAgentMessageArrivingDuringASendLeavesTheSendMorphAlone() {
        let app = openArrivalChat(arguments: ["--harklight-test-arrival-during-send"])
        let composer = app.textViews["sample-chat-composer"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
        composer.tap()
        composer.typeText("How is the build going?")
        app.buttons["sample-chat-send"].tap()
        waitForDiagnostics("chat-send-morph-diagnostics", "begun=1 finished=1 active=false last=on-bubble", app)
        waitForDiagnostics("chat-arrival-diagnostics", "begun=1 finished=1 last=rise", app)
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == %@", "New arrival 1")).count, 1)
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == %@", "How is the build going?")).count, 1)
    }

    /// Someone reading further up stays exactly where they are, and the new
    /// message is already still when they scroll down to it.
    func testAgentMessageLeavesAReaderFurtherUpInPlace() {
        let app = openArrivalChat()
        let history = app.scrollViews["conversation-history-scroll"].firstMatch
        history.swipeDown()
        let arrow = app.buttons["Scroll to bottom"]
        XCTAssertTrue(arrow.waitForExistence(timeout: 5), app.debugDescription)
        let read = history.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Cached history row"))
            .allElementsBoundByIndex.first { $0.isHittable }
        guard let read else { return XCTFail(app.debugDescription) }
        let row = history.staticTexts[read.label].firstMatch
        let place = row.frame
        app.buttons["receive-scroll-reply"].tap()
        waitForDiagnostics("chat-arrival-diagnostics", "begun=1 finished=1 last=fade", app)
        XCTAssertEqual(row.frame, place)
        arrow.tap()
        let message = history.staticTexts["New arrival 1"].firstMatch
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in message.exists && message.isHittable },
                                              object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 5), .completed, app.debugDescription)
        waitForDiagnostics("chat-arrival-diagnostics", "begun=1 finished=1 last=fade", app)
    }

    /// A message that arrives while someone reads further up puts one dot on the
    /// scroll-to-bottom arrow, and it clears on reaching the bottom either way.
    func testArrivalWhileReadingFurtherUpMarksTheArrowUntilBottomIsReached() {
        for appearance in ["light", "dusk"] {
            for tapsArrow in [true, false] {
                let app = openArrivalChat(arguments: ["--harklight-test-chat-status-" + (appearance == "dusk" ? "dark" : "light")])
                let history = app.scrollViews["conversation-history-scroll"].firstMatch
                let arrow = app.buttons["Scroll to bottom"]
                let unreadDots = app.descendants(matching: .any).matching(
                    NSPredicate(format: "label == %@", "New message"))
                let dot = unreadDots.firstMatch
                history.swipeDown()
                XCTAssertTrue(arrow.waitForExistence(timeout: 5), app.debugDescription)
                XCTAssertFalse(dot.exists, "No dot before anything arrives.")
                app.buttons["receive-scroll-reply"].tap()
                waitForDiagnostics("chat-arrival-diagnostics", "begun=1 finished=1 last=fade", app)
                XCTAssertTrue(dot.waitForExistence(timeout: 5), app.debugDescription)
                XCTAssertEqual(unreadDots.count, 1)
                if tapsArrow { capture("chat-unread-dot-\(appearance)", app) }
                if tapsArrow {
                    arrow.tap()
                } else {
                    for _ in 0..<12 where !app.staticTexts["New arrival 1"].firstMatch.isHittable { history.swipeUp() }
                }
                XCTAssertTrue(dot.waitForNonExistence(timeout: 5), "Reaching the bottom clears the dot.\n\(app.debugDescription)")
                XCTAssertTrue(arrow.waitForNonExistence(timeout: 5), app.debugDescription)
                app.terminate()
            }
        }
    }

    /// Revision and result entries, and the person's own message, are not
    /// incoming replies: none of them marks the arrow while reading further up.
    func testNonReplyEntriesAndOwnSendsDoNotMarkTheArrow() {
        let app = openArrivalChat()
        let history = app.scrollViews["conversation-history-scroll"].firstMatch
        let arrow = app.buttons["Scroll to bottom"]
        let dot = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "New message"))
        history.swipeDown()
        XCTAssertTrue(arrow.waitForExistence(timeout: 5), app.debugDescription)
        for button in ["receive-scroll-revision", "receive-scroll-result"] {
            app.buttons[button].tap()
            Thread.sleep(forTimeInterval: 1.5)
            XCTAssertEqual(dot.count, 0, "\(button) is not an incoming reply.\n\(app.debugDescription)")
            XCTAssertTrue(arrow.exists, app.debugDescription)
        }
        // A real reply after them still marks it.
        app.buttons["receive-scroll-reply"].tap()
        XCTAssertTrue(dot.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(dot.count, 1)
        app.buttons["Scroll to bottom"].tap()
        XCTAssertTrue(dot.firstMatch.waitForNonExistence(timeout: 5))
        // The person's own message, sent from further up, brings itself into view and marks nothing.
        history.swipeDown()
        XCTAssertTrue(arrow.waitForExistence(timeout: 5), app.debugDescription)
        let composer = app.textViews["sample-chat-composer"].firstMatch
        composer.tap()
        composer.typeText("My own message")
        app.buttons["sample-chat-send"].tap()
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertEqual(dot.count, 0, "An own send is not an incoming reply.\n\(app.debugDescription)")
    }

    private func openArrivalChat(arguments: [String] = []) -> XCUIApplication {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-chat-scroll", "--harklight-ui-diagnostics"] + arguments
        app.launch()
        addTeardownBlock { @MainActor in app.terminate() }
        let history = app.scrollViews["conversation-history-scroll"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 10), app.debugDescription)
        let newest = arguments.contains("--harklight-test-chat-short") ? 1 : 40
        let latest = history.staticTexts["Cached history row \(newest). A message to read before the next reply arrives."]
        XCTAssertTrue(latest.waitForExistence(timeout: 5), app.debugDescription)
        // Someone is in the chat for a moment before anything arrives.
        Thread.sleep(forTimeInterval: 1.5)
        waitForDiagnostics("chat-arrival-diagnostics", "begun=0 finished=0 last=none", app)
        return app
    }

    @discardableResult
    private func assertArrival(begun: Int, motion: String, arguments: [String] = []) -> XCUIApplication {
        let app = openArrivalChat(arguments: arguments)
        app.buttons["receive-scroll-reply"].tap()
        waitForDiagnostics("chat-arrival-diagnostics", "begun=\(begun) finished=\(begun) last=\(motion)", app)
        let copies = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "New arrival \(begun)"))
        XCTAssertEqual(copies.count, 1, "The message shows once: \(app.debugDescription)")
        XCTAssertTrue(copies.firstMatch.isHittable, app.debugDescription)
        let landed = copies.firstMatch.frame
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(copies.firstMatch.frame, landed)
        if motion == "rise" {
            // It started with its top (the first one's, for several) at the composer,
            // where the history ends, so it was never over the prompt field.
            let history = app.scrollViews["conversation-history-scroll"].firstMatch.frame
            let first = app.descendants(matching: .any)["conversation-card-scroll-arrival-1"].firstMatch.frame
            let summary = app.descendants(matching: .any)["chat-arrival-diagnostics"].firstMatch.label
            let started = summary.components(separatedBy: "from=").last.flatMap { Double($0.prefix { $0.isNumber }) }
            XCTAssertEqual(started ?? 0, history.maxY - first.minY, accuracy: 2, summary)
            XCTAssertLessThanOrEqual(history.maxY,
                app.descendants(matching: .any)["sample-chat-input-surface"].firstMatch.frame.minY)
        }
        return app
    }

    private func waitForDiagnostics(_ identifier: String, _ summary: String, _ app: XCUIApplication,
                                    file: StaticString = #filePath, line: UInt = #line) {
        let diagnostics = app.descendants(matching: .any)[identifier].firstMatch
        XCTAssertTrue(diagnostics.waitForExistence(timeout: 5), app.debugDescription, file: file, line: line)
        let settled = expectation(for: NSPredicate(format: "label CONTAINS %@", summary), evaluatedWith: diagnostics)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 8), .completed, diagnostics.label, file: file, line: line)
    }

    func testSavedChatKeepsItsLeadingInsetOnOpeningWithoutScrolling() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-chat-insets", "--harklight-test-chat-insets-saved",
                               "--harklight-test-chat-status-light"]
        app.launch()
        defer { app.terminate() }
        let chat = app.buttons["Chat"].firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
        chat.tap()
        let history = app.scrollViews["conversation-history-scroll"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 5), app.debugDescription)
        let text = history.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@",
            "An existing message keeps its margins.")).firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 5), app.debugDescription)
        let viewport = app.popovers.firstMatch.exists
            ? app.popovers.firstMatch.frame : app.windows.firstMatch.frame
        capture("chat-insets-saved-opening-immediate", app)
        let card = history.otherElements["conversation-card-margin-existing"]
        let heading = card.staticTexts["conversation-message-heading"].firstMatch
        XCTAssertTrue(heading.exists, app.debugDescription)
        XCTAssertEqual(heading.frame.minX - viewport.minX, 28, accuracy: 1)
    }

    private func assertChatInsets(leading: CGFloat, trailing: CGFloat,
                                  file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(leading, trailing, accuracy: 1,
                       "Chat card margins must match before any scrolling: \(leading), \(trailing)",
                       file: file, line: line)
        XCTAssertEqual(leading, 16, accuracy: 1, file: file, line: line)
    }

    func testSupersededStatusOpensReplacement() {
        verifySupersededStatus(multiple: false)
    }

    func testSupersededStatusOffersOrderedReplacements() {
        verifySupersededStatus(multiple: true)
    }

    private func verifySupersededStatus(multiple: Bool) {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-superseded-status"]
        if multiple { app.launchArguments.append("--multiple-replacements") }
        app.launch()
        let status = app.buttons["request-lifecycle-status"]
        XCTAssertTrue(status.waitForExistence(timeout: 15), app.debugDescription)
        let scroll = app.scrollViews["message-card-scroll"].firstMatch
        for _ in 0..<6 where !status.isHittable { scroll.swipeUp() }
        XCTAssertEqual(status.label, "Superseded")
        let before = XCTAttachment(screenshot: app.screenshot())
        before.name = multiple ? "superseded-multiple" : "superseded-single"
        before.lifetime = .keepAlways
        add(before)
        status.tap()
        if multiple {
            let first = app.buttons["replacement-a"].firstMatch
            let second = app.buttons["replacement-z"].firstMatch
            XCTAssertTrue(first.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(second.exists)
            XCTAssertLessThan(first.frame.minY, second.frame.minY)
            let choices = XCTAttachment(screenshot: app.screenshot())
            choices.name = "superseding-choices"
            choices.lifetime = .keepAlways
            add(choices)
            first.tap()
        }
        let heading = app.buttons["request-heading"]
        let destination = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", "replacement-a"), object: heading)
        XCTAssertEqual(XCTWaiter.wait(for: [destination], timeout: 10), .completed, app.debugDescription)
        let after = XCTAttachment(screenshot: app.screenshot())
        after.name = "superseding-message"
        after.lifetime = .keepAlways
        add(after)

        if !multiple {
            let predecessor = app.buttons["request-supersedes-original-original"]
            XCTAssertTrue(predecessor.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertEqual(predecessor.label, "original-ori…")
            predecessor.tap()
            let earlier = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "label CONTAINS %@", "Earlier message"), object: heading)
            XCTAssertEqual(XCTWaiter.wait(for: [earlier], timeout: 10), .completed, app.debugDescription)
        }
    }

    func testSenderRevisionPreservesEarlierAnswerAboveTheRevisedForm() {
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-revised-answer"]
        app.launch()
        let reply = app.buttons["Reply"].firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 10), app.debugDescription)
        reply.tap()
        let editor = app.textViews["request-compatibility-reply-response"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5), app.debugDescription)
        editor.tap()
        editor.typeText("Keep these exact words")
        app.buttons["Revise question"].tap()
        let saved = app.staticTexts.matching(NSPredicate(
            format: "label == %@", "Reply\nKeep these exact words")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(saved.label, "Reply\nKeep these exact words")
        XCTAssertTrue(app.buttons["Copy earlier draft"].exists)
    }

    func testCachedChatOpensAtLatestMessage() {
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-chat-scroll"]
        app.launch()
        let history = app.scrollViews["conversation-history-scroll"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 10), app.debugDescription)
        let latest = history.staticTexts["Cached history row 40. A message to read before the next reply arrives."]
        XCTAssertTrue(latest.isHittable, "Cached Chat should open at its latest message.\n\(app.debugDescription)")
    }

    func testEarlierTargetInOpenChatRestoresJumpToBottomControl() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-chat-scroll", "--harklight-test-open-chat-target"]
        app.launch()
        defer { app.terminate() }
        let history = app.scrollViews["conversation-history-scroll"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 10), app.debugDescription)
        let latest = history.staticTexts["Cached history row 40. A message to read before the next reply arrives."]
        let earlier = history.staticTexts["Cached history row 10. A message to read before the next reply arrives."]
        let arrow = app.buttons["Scroll to bottom"]
        let atBottom = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in latest.isHittable && !arrow.exists }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [atBottom], timeout: 5), .completed, app.debugDescription)
        // Change the same input that a notification/reply route supplies, while
        // retaining the open panel and its initial bottom-edge scroll position.
        app.buttons["open-earlier-chat-reply"].tap()
        let atTarget = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in earlier.isHittable && !latest.isHittable }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [atTarget], timeout: 5), .completed, app.debugDescription)
        capture("chat-open-earlier-target", app)
        XCTAssertTrue(arrow.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(arrow.isHittable, app.debugDescription)
        arrow.tap()
        let returned = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in latest.isHittable && !arrow.exists }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [returned], timeout: 5), .completed, app.debugDescription)
        capture("chat-open-target-returned-to-bottom", app)
    }

    func testInlineChatUsesTheSameSenderNameAsThePopover() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("Inline Chat needs an iPad landscape workspace.")
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-inline-chat-sender"]
        app.launch()
        let history = app.scrollViews["conversation-history-scroll"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.popovers.firstMatch.exists, "Check the inline panel first.")
        let namedHeadings = history.staticTexts.matching(NSPredicate(
            format: "label BEGINSWITH %@", "Example coordinator"))
        XCTAssertTrue(namedHeadings.firstMatch.waitForExistence(timeout: 5),
                      "Inline Chat must use the visible sender name.\n\(app.debugDescription)")
        let composer = app.textViews["sample-chat-composer"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
        composer.tap()
        let sentBody = "A landscape Chat message keeps its leading margin immediately after Send, without scrolling the inline conversation column."
        composer.typeText(sentBody)
        app.buttons["sample-chat-send"].tap()
        let sentText = history.staticTexts[sentBody].firstMatch
        XCTAssertTrue(sentText.waitForExistence(timeout: 5), app.debugDescription)
        // The composer controls are 12 points inside the inline panel. The
        // card text is 16 points inside the panel plus its own 12-point inset.
        let panelLeading = app.buttons["sample-chat-add-attachment"].frame.minX - 12
        // The accessibility element for the sent text spans its whole card, so
        // measure the heading of the sent card itself (an earlier own-person card
        // also reads "You"), which sits on the card's content inset.
        let turnPrefix = "conversation-turn-"
        XCTAssertTrue(sentText.identifier.hasPrefix(turnPrefix), "Expected a Chat turn, found \(sentText.identifier).")
        let card = history.otherElements["conversation-card-" + String(sentText.identifier.dropFirst(turnPrefix.count))]
        let sentHeading = card.staticTexts["conversation-message-heading"].firstMatch
        XCTAssertTrue(sentHeading.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(sentHeading.frame.minX - panelLeading, 28, accuracy: 1,
                       "The inline message must retain its leading margin immediately after Send.")
        capture("chat-insets-landscape-inline-send-immediate", app)
        // The landscape Chat action keeps the inline panel open. Portrait uses the popover path.
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(history.waitForNonExistence(timeout: 5), app.debugDescription)
        let toolbarChat = app.toolbars.buttons["Chat"].firstMatch
        let chat = toolbarChat.exists ? toolbarChat : app.buttons["Chat"].firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
        chat.tap()
        let popover = app.popovers.firstMatch
        XCTAssertTrue(popover.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(popover.staticTexts.matching(NSPredicate(
            format: "label BEGINSWITH %@", "Example coordinator"
        )).firstMatch.waitForExistence(timeout: 5), app.debugDescription)
    }

    func testPriorityAndReplyRowsRenderIn250PointListColumn() throws {
        // The capture host measures rows in a real 250 point split sidebar. On
        // iPhone the split collapses to one full-width stack even in landscape,
        // so there is no sidebar column to measure.
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("The 250 point list column needs an iPad split sidebar.")
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        let states: [(name: String, rowIdentifier: String, selectedMessageID: String?,
                      selectedTitle: String?, comparisonIdentifier: String?, fullWidth: Bool)] = [
            ("selectedPlainAndUnselectedComparison", "request-row-sample-approval-0",
             "sample-approval-0", "Archive the old studio sketches?",
             "request-row-sample-textChoice-0", false),
            ("selectedHigh", "request-row-sample-approval-0", "sample-approval-0",
             "Archive the old studio sketches?", nil, false),
            ("fullWidthHigh", "request-row-sample-approval-0", nil, nil, nil, true),
            ("replyItem", "normal-reply-item-sample-information-0",
             nil, nil, nil, false),
            ("replyItemFullWidth", "normal-reply-item-sample-information-0",
             nil, nil, nil, true),
        ]

        for appearance in ["light", "dark"] {
            for state in states {
                let app = XCUIApplication()
                app.launchArguments = [
                    "--harklight-test-inbox-list-column",
                    "--harklight-test-inbox-list-\(appearance)",
                    "--harklight-test-inbox-list-state=\(state.name)"
                ]
                if state.name == "replyItem" || state.name == "replyItemFullWidth" {
                    app.launchArguments.append("--harklight-test-reply-item-area")
                }
                app.launch()

                let appWindow = app.windows.firstMatch
                XCTAssertTrue(appWindow.waitForExistence(timeout: 10), app.debugDescription)
                XCTAssertGreaterThan(appWindow.frame.width, 500,
                                     "Only the NavigationSplitView sidebar may be constrained to 250 points.\n\(app.debugDescription)")

                let columnWidth = app.descendants(matching: .any)["priority-capture-list-column-width"]
                XCTAssertTrue(columnWidth.waitForExistence(timeout: 10), app.debugDescription)

                let list = app.collectionViews.firstMatch
                XCTAssertTrue(list.waitForExistence(timeout: 5), app.debugDescription)
                let expectedColumnWidth = state.fullWidth ? Int(list.frame.width.rounded()) : 250
                XCTAssertEqual(columnWidth.value as? String, String(expectedColumnWidth),
                               "The host's measured List width must match the requested state.\n\(app.debugDescription)")
                XCTAssertEqual(list.frame.width, CGFloat(expectedColumnWidth), accuracy: 5,
                               "The List itself must match its measured width.\n\(app.debugDescription)")
                if state.fullWidth {
                    XCTAssertGreaterThanOrEqual(list.frame.width, 500,
                                                "The full-width comparison must use the app window, not a narrow list column.\n\(app.debugDescription)")
                } else {
                    XCTAssertEqual(list.frame.width, 250, accuracy: 5,
                                   "The selected-row target is a 250-point list column.\n\(app.debugDescription)")
                }

                let row = app.descendants(matching: .any)[state.rowIdentifier]
                XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
                XCTAssertTrue(row.isHittable,
                              "The capture target must be visible before it is inspected.\n\(app.debugDescription)")
                XCTAssertEqual(row.frame.width, CGFloat(expectedColumnWidth), accuracy: 5)
                XCTAssertGreaterThanOrEqual(row.frame.minY, list.frame.minY - 1)
                XCTAssertLessThanOrEqual(row.frame.maxY, list.frame.maxY + 1)
                let captureSelection = app.descendants(matching: .any)["priority-capture-selection"]
                XCTAssertTrue(captureSelection.waitForExistence(timeout: 5), app.debugDescription)
                XCTAssertEqual(captureSelection.value as? String, "none",
                               "The test host must begin with no preselected row.\n\(app.debugDescription)")
                if let selectedMessageID = state.selectedMessageID,
                   let selectedTitle = state.selectedTitle {
                    row.tap()
                    let selected = XCTNSPredicateExpectation(
                        predicate: NSPredicate(format: "value == %@", selectedMessageID),
                        object: captureSelection)
                    XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed,
                                   "A real row press must update the List selection.\n\(app.debugDescription)")
                    XCTAssertTrue(row.isSelected,
                                  "The pressed product row must expose the native selected state.\n\(app.debugDescription)")
                    let detailHeading = app.buttons["request-heading"]
                    XCTAssertTrue(detailHeading.waitForExistence(timeout: 5), app.debugDescription)
                    XCTAssertTrue(detailHeading.isHittable, app.debugDescription)
                    XCTAssertTrue(detailHeading.label.contains(selectedTitle),
                                  "The detail must show the same selected request.\n\(app.debugDescription)")
                }
                if state.fullWidth {
                    XCTAssertTrue(row.isEnabled,
                                  "The full-width comparison must keep production NavigationLinks active.\n\(app.debugDescription)")
                }

                if state.name == "selectedPlainAndUnselectedComparison" {
                    guard let comparisonIdentifier = state.comparisonIdentifier else {
                        XCTFail("The selected Plain comparison needs an unselected request row.")
                        return
                    }
                    let comparison = app.descendants(matching: .any)[comparisonIdentifier]
                    XCTAssertTrue(comparison.waitForExistence(timeout: 5), app.debugDescription)
                    XCTAssertTrue(comparison.isHittable, comparison.debugDescription)
                    XCTAssertFalse(comparison.isSelected,
                                   "The comparison row must remain unselected.\n\(comparison.debugDescription)")
                    XCTAssertTrue(comparison.label.contains("Which approach for the studio?"),
                                  comparison.debugDescription)
                }
                if state.name == "selectedHigh" || state.name == "fullWidthHigh" {
                    let marker = app.descendants(matching: .any)["inbox-priority-high"]
                    let duePhrase = app.descendants(matching: .any)["inbox-due-phrase"]
                    XCTAssertTrue(marker.waitForExistence(timeout: 5), app.debugDescription)
                    XCTAssertEqual(marker.label, "High priority", marker.debugDescription)
                    XCTAssertTrue(duePhrase.waitForExistence(timeout: 5), app.debugDescription)
                    XCTAssertEqual(duePhrase.label, "Due tomorrow at 9:00 AM", duePhrase.debugDescription)
                }
                XCTAssertFalse(app.descendants(matching: .any)["new-message-area-header"].exists)
                captureInboxColumnState("inbox-250-\(appearance)-\(state.name)", app)
                app.terminate()
            }
        }
    }

    func testMarkdownRendersInNormalDetailAndConversationWithoutChangingRowTaps() {
        XCUIDevice.shared.orientation = .landscapeLeft

        for appearance in ["light", "dark"] {
            let app = XCUIApplication()
            app.launchArguments = [
                "--harklight-test-inbox-list-column",
                "--harklight-test-inbox-list-\(appearance)",
                "--harklight-test-inbox-list-state=markdown",
                "--harklight-markdown-acceptance",
                "--harklight-test-markdown-reply-item"
            ]
            app.launch()

            let selection = app.descendants(matching: .any)["priority-capture-selection"]
            XCTAssertTrue(selection.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertEqual(selection.value as? String, "none", app.debugDescription)
            let replyRow = app.descendants(matching: .any)[
                "normal-reply-item-sample-markdown-acceptance"
            ]
            XCTAssertTrue(replyRow.waitForExistence(timeout: 5), app.debugDescription)
            let list = app.collectionViews.firstMatch
            XCTAssertTrue(list.waitForExistence(timeout: 5), app.debugDescription)
            captureInboxColumnState("markdown-\(appearance)-reply-row", app)

            let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
            let normalReplyRow = app.descendants(matching: .any)[
                "normal-reply-item-sample-markdown-acceptance"
            ]
            for _ in 0..<8 where !normalReplyRow.isHittable { list.swipeUp() }
            XCTAssertTrue(normalReplyRow.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(normalReplyRow.isHittable,
                          "The reply must also retain its normal prioritized row.\n\(app.debugDescription)")
            XCTAssertTrue(normalReplyRow.label.contains("A Markdown note"), normalReplyRow.debugDescription)
            XCTAssertFalse(normalReplyRow.label.contains("**"), normalReplyRow.debugDescription)
            captureInboxColumnState("markdown-\(appearance)-normal-reply-row", app)

            let normalReplyGuide = normalReplyRow.links.matching(
                NSPredicate(format: "label CONTAINS %@", "reply guide")
            ).firstMatch
            XCTAssertTrue(normalReplyGuide.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(normalReplyGuide.isHittable, normalReplyGuide.debugDescription)
            normalReplyGuide.tap()
            XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 10), app.debugDescription)
            app.activate()
            XCTAssertEqual(selection.value as? String, "none",
                           "Opening a normal reply link must leave its parent unselected.")
            XCTAssertTrue(normalReplyRow.exists,
                          "Opening a normal reply link must preserve the normal reply row.\n\(app.debugDescription)")

            let normalRow = app.descendants(matching: .any)["request-row-sample-markdown-acceptance"]
            for _ in 0..<8 where !normalRow.isHittable { list.swipeUp() }
            XCTAssertTrue(normalRow.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(normalRow.isHittable,
                          "The same request must remain in its normal prioritized position.\n\(app.debugDescription)")
            captureInboxColumnState("markdown-\(appearance)-normal-row", app)

            let normalGuide = normalRow.links.matching(
                NSPredicate(format: "label CONTAINS %@", "Open guide")
            ).firstMatch
            XCTAssertTrue(normalGuide.waitForExistence(timeout: 5), app.debugDescription)
            // Taller rows can leave the link below a short landscape window.
            for _ in 0..<4 where !normalGuide.isHittable { list.swipeUp() }
            XCTAssertTrue(normalGuide.isHittable, normalGuide.debugDescription)
            normalGuide.tap()
            XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 10), app.debugDescription)
            app.activate()
            XCTAssertEqual(selection.value as? String, "none",
                           "Opening a normal-row link must not select or mark the request seen.")
            XCTAssertTrue(normalRow.exists, app.debugDescription)

            XCTAssertTrue(normalRow.isHittable, app.debugDescription)
            // The row can extend beyond the landscape window during a split-view transition.
            // Pick a trailing point in the visible portion, clear of the Markdown link.
            let window = app.windows.firstMatch
            let visibleRow = normalRow.frame.intersection(list.frame).intersection(window.frame)
            XCTAssertFalse(visibleRow.isEmpty, app.debugDescription)
            guard !visibleRow.isEmpty else { return }
            let tapPoint = CGPoint(x: visibleRow.minX + visibleRow.width * 0.88,
                                   y: visibleRow.minY + visibleRow.height * 0.82)
            XCTAssertFalse(normalGuide.frame.contains(tapPoint), normalRow.debugDescription)
            window.coordinate(withNormalizedOffset: .zero).withOffset(
                CGVector(dx: tapPoint.x - window.frame.minX, dy: tapPoint.y - window.frame.minY)
            ).tap()
            let selected = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "value == %@", "sample-markdown-acceptance"),
                object: selection)
            XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed,
                           "A non-link tap in the normal list keeps the existing request navigation.\n\(app.debugDescription)")
            let heading = app.buttons["request-heading"]
            XCTAssertTrue(heading.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(heading.label.contains("A Markdown note"), heading.debugDescription)
            XCTAssertFalse(heading.label.contains("**"), heading.debugDescription)
            let body = app.textViews["request-message-body"]
            XCTAssertTrue(body.waitForExistence(timeout: 5), app.debugDescription)
            let bodyText = body.value as? String ?? body.label
            XCTAssertTrue(bodyText.contains("First item"), bodyText)
            XCTAssertTrue(bodyText.contains("A quoted sentence"), bodyText)
            XCTAssertTrue(bodyText.contains("let answer = 42"), bodyText)
            XCTAssertFalse(bodyText.contains("**"), bodyText)
            XCTAssertFalse(bodyText.contains("```"), bodyText)
            let stake = app.staticTexts["request-stake"]
            XCTAssertTrue(stake.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(stake.label.contains("main risk"), stake.debugDescription)
            capture("markdown-\(appearance)-detail", app)

            app.buttons["Chat"].tap()
            let history = app.scrollViews["conversation-history-scroll"]
            XCTAssertTrue(history.waitForExistence(timeout: 5), app.debugDescription)
            let conversationText = app.staticTexts.matching(
                NSPredicate(format: "label CONTAINS %@", "Could you explain")
            ).firstMatch
            XCTAssertTrue(conversationText.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertFalse(conversationText.label.contains("**"), conversationText.debugDescription)
            XCTAssertTrue(app.links.matching(
                NSPredicate(format: "label CONTAINS %@", "guide")
            ).firstMatch.exists, app.debugDescription)
            XCTAssertTrue(app.links.matching(
                NSPredicate(format: "label CONTAINS %@", "reply guide")
            ).firstMatch.exists, app.debugDescription)
            capture("markdown-\(appearance)-conversation", app)
            app.terminate()
        }
    }

    func testMarkdownUsesAccessibilityDynamicTypeInNormalListAndDetail() {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments = [
            "--harklight-test-inbox-list-column",
            "--harklight-test-inbox-list-light",
            "--harklight-test-inbox-list-state=markdown",
            "--harklight-markdown-acceptance",
            "--harklight-test-markdown-reply-item",
            "-UIPreferredContentSizeCategoryName",
            UIContentSizeCategory.accessibilityLarge.rawValue
        ]
        app.launch()

        let replyRow = app.descendants(matching: .any)[
            "normal-reply-item-sample-markdown-acceptance"
        ]
        XCTAssertTrue(replyRow.waitForExistence(timeout: 5), app.debugDescription)
        let replyGuide = replyRow.links.matching(NSPredicate(format: "label CONTAINS %@", "reply guide")).firstMatch
        XCTAssertTrue(replyGuide.waitForExistence(timeout: 5), replyRow.debugDescription)
        captureInboxColumnState("markdown-accessibility-reply-row", app)

        let list = app.collectionViews.firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 5), app.debugDescription)
        let normalRow = app.descendants(matching: .any)["request-row-sample-markdown-acceptance"]
        for _ in 0..<8 where !normalRow.isHittable { list.swipeUp() }
        XCTAssertTrue(normalRow.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(normalRow.isHittable, normalRow.debugDescription)
        XCTAssertTrue(normalRow.label.contains("A Markdown note"), normalRow.debugDescription)
        captureInboxColumnState("markdown-accessibility-normal-row", app)

        let title = normalRow.staticTexts["A Markdown note"]
        for _ in 0..<8 where !title.isHittable { list.swipeUp() }
        XCTAssertTrue(title.isHittable, normalRow.debugDescription)
        title.tap()
        let selection = app.descendants(matching: .any)["priority-capture-selection"]
        XCTAssertTrue(selection.waitForExistence(timeout: 5), app.debugDescription)
        let selected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "sample-markdown-acceptance"),
            object: selection)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed,
                       "A non-link tap in the larger-text row must keep existing navigation.\n\(app.debugDescription)")
        let heading = app.buttons["request-heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(heading.label.contains("A Markdown note"), heading.debugDescription)
        let body = app.textViews["request-message-body"]
        XCTAssertTrue(body.waitForExistence(timeout: 5), app.debugDescription)
        let bodyText = body.value as? String ?? body.label
        XCTAssertTrue(bodyText.contains("First item"), bodyText)
        XCTAssertTrue(bodyText.contains("let answer = 42"), bodyText)
        XCTAssertFalse(bodyText.contains("```"), bodyText)
        capture("markdown-accessibility-detail", app)
        app.terminate()
    }

    func testPlainTextRemainsReadableInNormalListAndDetailInLightAndDark() {
        XCUIDevice.shared.orientation = .landscapeLeft

        for appearance in ["light", "dark"] {
            let app = XCUIApplication()
            app.launchArguments = [
                "--harklight-test-inbox-list-column",
                "--harklight-test-inbox-list-\(appearance)",
                "--harklight-test-inbox-list-state=acceptedMessage"
            ]
            app.launch()

            let selection = app.descendants(matching: .any)["priority-capture-selection"]
            XCTAssertTrue(selection.waitForExistence(timeout: 5), app.debugDescription)
            let list = app.collectionViews.firstMatch
            XCTAssertTrue(list.waitForExistence(timeout: 5), app.debugDescription)
            let normalRow = app.descendants(matching: .any)["request-row-sample-information-0"]
            for _ in 0..<8 where !normalRow.isHittable { list.swipeUp() }
            XCTAssertTrue(normalRow.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(normalRow.label.contains("Thursday"), normalRow.debugDescription)
            XCTAssertFalse(normalRow.label.contains("**"), normalRow.debugDescription)
            captureInboxColumnState("plain-\(appearance)-normal-row", app)

            normalRow.tap()
            let selected = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "value == %@", "sample-information-0"),
                object: selection)
            XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed,
                           "Plain-text row selection should keep existing navigation.\n\(app.debugDescription)")
            let body = app.textViews["request-message-body"]
            XCTAssertTrue(body.waitForExistence(timeout: 5), app.debugDescription)
            let bodyText = body.value as? String ?? body.label
            XCTAssertTrue(bodyText.contains("The new time is 2 PM."), bodyText)
            XCTAssertFalse(bodyText.contains("**"), bodyText)
            capture("plain-\(appearance)-detail", app)
            app.terminate()
        }
    }

    func testOrdinaryReplyPriorityUsesScorelessServerMetadata() {
        XCUIDevice.shared.orientation = .portrait
        let scenarios: [(String, String?)] = [
            ("now", "Urgent"), ("high", "High priority"), ("normal", nil), ("low", nil),
            ("normal-score", nil), ("row-level", "High priority"), ("historical", nil),
            ("history-scoreless", nil)
        ]
        for (scenario, label) in scenarios {
            let app = XCUIApplication()
            let historical = scenario == "historical" || scenario == "history-scoreless"
            app.launchArguments = (historical ? ["--harklight-samples"] : [
                "--harklight-test-inbox-list-column",
                "--harklight-test-inbox-list-state=replyItemFullWidth"
            ]) + ["--harklight-test-reply-item-area",
                  "--harklight-test-normal-reply-priority=\(scenario)"]
            app.launch()
            let row = app.descendants(matching: .any)["normal-reply-item-sample-information-0"]
            let list = app.collectionViews.firstMatch
            XCTAssertTrue(list.waitForExistence(timeout: 10), app.debugDescription)
            if historical {
                // Seen Chat replies remain in Chat, never in either message list.
                for tab in ["Inbox", "Replied"] {
                    workspaceTab(tab, in: app).tap()
                    XCTAssertTrue(row.waitForNonExistence(timeout: 5),
                                  "Seen replies stay hidden in \(tab).\n\(app.debugDescription)")
                }
                app.terminate()
                continue
            }
            for _ in 0..<8 where !row.isHittable { list.swipeUp() }
            XCTAssertTrue(row.isHittable, app.debugDescription)
            let badges = row.staticTexts.matching(
                NSPredicate(format: "identifier BEGINSWITH 'normal-reply-item-priority-'"))
            if let label {
                let exists = badges.firstMatch.waitForExistence(timeout: 3)
                XCTAssertTrue(exists, app.debugDescription)
                if exists { XCTAssertEqual(badges.firstMatch.label, label, app.debugDescription) }
            } else {
                XCTAssertEqual(badges.count, 0, app.debugDescription)
            }
            capture("ordinary-reply-priority-\(scenario)", app)
            let ax = XCTAttachment(string: app.debugDescription)
            ax.name = "ordinary-reply-priority-\(scenario)-AX"
            ax.lifetime = .keepAlways
            add(ax)
            app.terminate()
        }
    }

    func testNormalChatRestoresEarlierHistoryAfterCloseAndRelaunch() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        let arguments = ["--harklight-samples", "--harklight-test-reply-item-area",
                         "--harklight-test-notification-navigation", "--harklight-test-notification-chat",
                         "--harklight-test-notification-item=sample-information-0",
                         "--harklight-test-notification-entry=reply-area-history-20"]
        app.launchArguments = arguments
        let history = app.scrollViews["conversation-history-scroll"]
        let earlier = history.staticTexts["Earlier local discussion turn 9 keeps this example history long."]
        let exact = history.staticTexts["Earlier local discussion turn 20 keeps this example history long."]
        let newest = history.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Newest unseen chat reply:")
        ).firstMatch

        func openChatFromInbox() -> Bool {
            guard app.buttons["inbox-settings"].waitForExistence(timeout: 10) else { return false }
            enterSearch("Thursday", in: app)
            let row = app.descendants(matching: .any)["request-row-sample-information-0"].firstMatch
            guard row.waitForExistence(timeout: 5), row.isHittable else { return false }
            row.tap()
            let chat = app.buttons["Chat"]
            guard chat.waitForExistence(timeout: 5) else { return false }
            chat.tap()
            return history.waitForExistence(timeout: 10)
        }

        func scrollToEarlierTurn() {
            for _ in 0..<25 where !earlier.isHittable {
                let start = history.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
                let end = history.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
                start.press(forDuration: 0.08, thenDragTo: end,
                            withVelocity: .slow, thenHoldForDuration: 0.15)
            }
            XCTAssertTrue(earlier.isHittable, app.debugDescription)
            XCTAssertFalse(exact.isHittable, "The saved position must differ from the notification target.")
        }

        app.launch()
        guard openChatFromInbox() else { return XCTFail(app.debugDescription) }
        for _ in 0..<12 where !newest.isHittable { history.swipeUp() }
        XCTAssertTrue(newest.isHittable, app.debugDescription)
        scrollToEarlierTurn()
        XCTAssertFalse(newest.isHittable)
        capture("chat-position-before-dismissal", app)

        dismissSampleChat(in: app, surface: history)
        app.buttons["Chat"].tap()
        XCTAssertTrue(history.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(earlier.isHittable, app.debugDescription)
        XCTAssertFalse(newest.isHittable)
        capture("chat-position-reopened", app)

        app.terminate()
        app.launch()
        guard openChatFromInbox() else { return XCTFail(app.debugDescription) }
        XCTAssertTrue(earlier.isHittable, app.debugDescription)
        XCTAssertFalse(newest.isHittable)
        capture("chat-position-after-relaunch", app)

        dismissSampleChat(in: app, surface: history)
        showInbox(app)
        let notification = app.buttons["harklight-test-notification"]
        let list = app.collectionViews.firstMatch
        for _ in 0..<5 where !notification.isHittable { list.swipeUp() }
        XCTAssertTrue(notification.isHittable, app.debugDescription)
        notification.tap()
        XCTAssertTrue(exact.waitForExistence(timeout: 10), app.debugDescription)
        // The native Chat popover and its centring scroll settle after the turn exists.
        let exactSettled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"),
                                                     object: exact)
        XCTAssertEqual(XCTWaiter.wait(for: [exactSettled], timeout: 5), .completed, app.debugDescription)
        XCTAssertFalse(earlier.isHittable)
        capture("chat-position-synthetic-warm-push-target", app)

        scrollToEarlierTurn()
        dismissSampleChat(in: app, surface: history)
        app.terminate()
        app.launchArguments = arguments + ["--harklight-test-notification-at-launch"]
        app.launch()
        XCTAssertTrue(exact.waitForExistence(timeout: 10), app.debugDescription)
        let coldSettled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"),
                                                    object: exact)
        XCTAssertEqual(XCTWaiter.wait(for: [coldSettled], timeout: 5), .completed, app.debugDescription)
        XCTAssertFalse(earlier.isHittable)
        capture("chat-position-synthetic-cold-push-target", app)
    }

    func testReplyItemOpensParentChatScrolledToEarliestUnseenReply() {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = isPad ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-samples", "--harklight-test-reply-item-area"]
        app.launch()
        defer { app.terminate() }

        let inboxList = app.collectionViews.firstMatch
        XCTAssertTrue(inboxList.waitForExistence(timeout: 5), app.debugDescription)
        let normalReply = app.buttons["normal-reply-item-sample-information-0"]
        for _ in 0..<8 where !normalReply.isHittable {
            inboxList.swipeUp()
        }
        XCTAssertTrue(normalReply.isHittable,
                      "The server-ordered reply row must stay reachable in the normal list.\n\(app.debugDescription)")
        XCTAssertEqual(normalReply.value as? String, "2 unread")
        let normalQuote = normalReply.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "Newest unseen chat reply")
        ).firstMatch
        XCTAssertTrue(normalQuote.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(normalQuote.isHittable, normalQuote.debugDescription)
        let normalPriority = app.staticTexts["normal-reply-item-priority-now"]
        XCTAssertTrue(normalPriority.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(normalPriority.label.contains("Urgent"), normalPriority.debugDescription)
        capture("reply-item-normal-row-in-samples-inbox", app)

        normalReply.tap()
        let history = app.scrollViews["conversation-history-scroll"]
        guard history.waitForExistence(timeout: 10) else {
            XCTFail("The reply row must open Chat.\n\(app.debugDescription)")
            return
        }
        // The turn identifier is inherited by its author, quote and body.
        // Select the body whose visibility establishes the read position.
        func turnBody(_ id: String, startingWith text: String) -> XCUIElement {
            history.staticTexts.matching(identifier: "conversation-turn-\(id)")
                .matching(NSPredicate(format: "label BEGINSWITH %@", text)).firstMatch
        }
        let earliestReply = turnBody("reply-area-earliest", startingWith: "Earliest unseen chat reply:")
        XCTAssertTrue(earliestReply.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(earliestReply.label,
                       "Earliest unseen chat reply: the middle section of the draft now reads better.")
        XCTAssertTrue(earliestReply.isHittable,
                      "The chat must open scrolled to the earliest unseen reply, past the long earlier history.\n\(app.debugDescription)")
        XCTAssertFalse(turnBody("reply-area-history-1", startingWith: "Earlier local discussion turn 1 ").isHittable,
                       "The top of the long history must be off screen when the chat lands on the reply.\n\(app.debugDescription)")
        capture("reply-item-tap-landed-on-earliest-unseen-reply", app)

        let newestReply = turnBody("reply-area-newest", startingWith: "Newest unseen chat reply:")
        XCTAssertFalse(newestReply.isHittable,
                       "The later reply must remain offscreen when the earliest unseen reply opens.")

        func returnToInbox() {
            dismissSampleChat(in: app, surface: history)
            let back = workspaceBackButton(in: app)
            XCTAssertTrue(back.waitForExistence(timeout: 5), app.debugDescription)
            back.tap()
            XCTAssertTrue(inboxList.waitForExistence(timeout: 5), app.debugDescription)
        }

        // The sidebar stays accessible during inline Chat. On iPhone, return
        // to Inbox to verify what the first visit actually marked as read.
        if !isPad { returnToInbox() }
        let oneUnread = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND value == %@", "1 unread"),
            object: normalReply)
        XCTAssertEqual(XCTWaiter.wait(for: [oneUnread], timeout: 5), .completed, app.debugDescription)
        if isPad {
            for _ in 0..<12 where !newestReply.isHittable {
                history.swipeUp()
            }
        } else {
            XCTAssertTrue(normalReply.isHittable, app.debugDescription)
            normalReply.tap()
            XCTAssertTrue(newestReply.waitForExistence(timeout: 5), app.debugDescription)
        }
        // The reopened Chat popover and its scroll settle after the reply exists.
        let newestSettled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"),
                                                      object: newestReply)
        XCTAssertEqual(XCTWaiter.wait(for: [newestSettled], timeout: 5), .completed,
                       "The later reply must enter the chat viewport.\n\(app.debugDescription)")
        if !isPad { returnToInbox() }
        XCTAssertTrue(normalReply.waitForNonExistence(timeout: 5),
                      "The sample reply row should clear after both replies have been visible.\n\(app.debugDescription)")
    }

    private func dismissSampleChat(in app: XCUIApplication, surface: XCUIElement) {
        let close = app.buttons["conversation-close"]
        let popover = app.popovers.firstMatch
        let window = app.windows.firstMatch
        let frame = window.frame
        if close.isHittable {
            close.tap()
        } else if popover.exists {
            tapOutside(popover, in: app)
        } else {
            // Short phones present Chat as a full-height sheet with a native grabber.
            let top = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
                .withOffset(CGVector(dx: 0, dy: frame.height * 0.12))
            top.press(forDuration: 0.05,
                      thenDragTo: top.withOffset(CGVector(dx: 0, dy: frame.height * 0.7)),
                      withVelocity: .fast, thenHoldForDuration: 0)
        }
        XCTAssertTrue(surface.waitForNonExistence(timeout: 5), app.debugDescription)
    }

    func testScrollToBottomPreservesKeyboardAndDraft() {
        verifyFloatingScrollToBottom(appearance: "Light")
    }

    func testFloatingScrollToBottomInDarkMode() {
        verifyFloatingScrollToBottom(appearance: "Dark")
    }

    func testFriendlyChatDatesInLightMode() {
        verifyFriendlyChatDates(appearance: "Light")
    }

    func testFriendlyChatDatesInDarkMode() {
        verifyFriendlyChatDates(appearance: "Dark")
    }

    func testFriendlyChatDatesInWidePhoneLayout() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("The documented unfolded portrait viewport needs an iPad host display.")
        }
        verifyFriendlyChatDates(appearance: "Light", widePhone: true)
        verifyFriendlyChatDates(appearance: "Dark", widePhone: true)
    }

    private func verifyFriendlyChatDates(appearance: String, widePhone: Bool = false) {
        continueAfterFailure = false
        let isPad = UIDevice.current.userInterfaceIdiom == .pad && !widePhone
        XCUIDevice.shared.orientation = isPad ? .landscapeLeft : .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples",
                               "-uiUserInterfaceStyle", appearance,
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if widePhone { configureUnfoldedDuoViewport(in: app) }
        app.launch()
        if widePhone { assertUnfoldedDuoViewport(in: app) }
        defer { app.terminate() }

        XCTAssertTrue(app.buttons["inbox-settings"].waitForExistence(timeout: 10), app.debugDescription)
        enterSearch("Thursday", in: app)
        let row = app.descendants(matching: .any)["sample-information-0"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()
        let toolbarChat = app.toolbars.buttons["Chat"].firstMatch
        let chat = isPad && toolbarChat.exists ? toolbarChat : app.buttons["Chat"].firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
        chat.tap()

        let surface: XCUIElement = isPad ? app.popovers.firstMatch : app
        let history = surface.scrollViews["conversation-history-scroll"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 10), app.debugDescription)
        let headings = history.staticTexts
        for sender in ["You", "Agent"] {
            let heading = headings.matching(NSPredicate(format: "label BEGINSWITH %@", "\(sender), Today, "))
                .firstMatch
            XCTAssertTrue(heading.waitForExistence(timeout: 5), app.debugDescription)
        }
        let layout = isPad ? "ipad-popover" : (widePhone ? "wide-phone" : "compact-phone")
        capture("friendly-chat-dates-\(layout)-\(appearance.lowercased())", app)
    }

    func testSeenButtonSitsTwoPageStepsBelowTheMessageText() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--reset-attention-fixture", "--harklight-samples",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }

        let row = app.descendants(matching: .any)["sample-information-2"].firstMatch
        if !row.waitForExistence(timeout: 10) || !row.isHittable { enterSearch("Thursday", in: app) }
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()
        let text = app.textViews["request-message-body"].firstMatch
        let seen = app.buttons["request-seen-action"]
        XCTAssertTrue(seen.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(seen.frame.minY - text.frame.maxY, 24, accuracy: 1)
    }

    func testAnsweredStatusScrollsInsideTheConversation() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-samples", "--harklight-test-reply-item-area",
                               "--harklight-test-answered-long-chat"]
        app.launch()
        let inbox = app.collectionViews.firstMatch
        XCTAssertTrue(inbox.waitForExistence(timeout: 5), app.debugDescription)
        let reply = app.descendants(matching: .any)["normal-reply-item-sample-information-0"].firstMatch
        for _ in 0..<8 where !reply.isHittable { inbox.swipeUp() }
        XCTAssertTrue(reply.isHittable, app.debugDescription)
        reply.tap()

        let history = app.scrollViews["conversation-history-scroll"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 10), app.debugDescription)
        let status = history.staticTexts.matching(NSPredicate(
            format: "identifier == %@ AND label == %@", "conversation-terminal-status", "Request answered"
        )).firstMatch
        XCTAssertFalse(status.isHittable, "Status should scroll away with the transcript.")
        let button = app.buttons["Scroll to bottom"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5), app.debugDescription)
        button.tap()
        XCTAssertTrue(button.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(status.isHittable, app.debugDescription)
        XCTAssertTrue(status.label.contains("Request answered"), status.debugDescription)
        XCTAssertTrue(history.frame.contains(status.frame), "Status belongs inside scrollable history.")
        capture("answered-chat-inline-status", app)
    }

    func testFloatingScrollToBottomInWidePhoneLayout() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("The documented unfolded portrait viewport needs an iPad host display.")
        }
        verifyFloatingScrollToBottom(appearance: "Light", widePhone: true)
    }

    private func verifyFloatingScrollToBottom(appearance: String, widePhone: Bool = false) {
        continueAfterFailure = false
        let isPad = UIDevice.current.userInterfaceIdiom == .pad && !widePhone
        XCUIDevice.shared.orientation = isPad ? .landscapeLeft : .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-samples", "--harklight-test-reply-item-area",
                               "-uiUserInterfaceStyle", appearance]
        if widePhone { configureUnfoldedDuoViewport(in: app) }
        app.launch()
        if widePhone { assertUnfoldedDuoViewport(in: app) }

        let inbox = app.collectionViews.firstMatch
        XCTAssertTrue(inbox.waitForExistence(timeout: 5), app.debugDescription)
        let replyRow = app.descendants(matching: .any)["normal-reply-item-sample-information-0"]
        for _ in 0..<8 where !replyRow.isHittable { inbox.swipeUp() }
        XCTAssertTrue(replyRow.isHittable, app.debugDescription)
        replyRow.tap()

        // The native landscape iPad workspace keeps Chat inline. The reply
        // row has already opened that history; tapping Chat does not present it.
        if isPad {
            XCTAssertFalse(app.popovers.firstMatch.exists, "Landscape iPad Chat stays inline.")
        }
        let surface = app
        let history = surface.scrollViews["conversation-history-scroll"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 10), app.debugDescription)
        let composer = surface.textViews["sample-chat-composer"].firstMatch
        let keyboard = app.keyboards.firstMatch
        let button = surface.buttons["Scroll to bottom"].firstMatch
        let newestReply = history.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Newest unseen chat reply:")
        ).firstMatch

        if !newestReply.isHittable {
            guard button.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
            button.tap()
        }
        XCTAssertTrue(button.waitForNonExistence(timeout: 5), app.debugDescription)

        let draft = "Keep this draft while I read."
        for keyboardUp in [false, true] {
            let layout = isPad ? "ipad-inline" : (widePhone ? "wide-phone" : "compact-phone")
            let state = "\(layout)-\(appearance.lowercased())-keyboard-\(keyboardUp ? "up" : "down")"
            if keyboardUp {
                composer.tap()
                composer.typeText(draft)
                XCTAssertTrue(keyboard.waitForExistence(timeout: 5), app.debugDescription)
                XCTAssertTrue(newestReply.isHittable || button.exists,
                              "Opening the keyboard must keep the newest reply reachable.\n\(app.debugDescription)")
                if button.exists {
                    capture("scroll-to-bottom-\(state)-keyboard-ready", app)
                    let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: button)
                    guard XCTWaiter.wait(for: [ready], timeout: 5) == .completed else {
                        return XCTFail("The jump button stays reachable after the keyboard appears. \(app.debugDescription)")
                    }
                    button.tap()
                    XCTAssertTrue(button.waitForNonExistence(timeout: 5), app.debugDescription)
                }
            }

            for _ in 0..<5 where !button.exists {
                // The inline panel reserves its top edge for dismissal. Start
                // lower in the history, including when the keyboard shrinks it.
                let lowerHistoryDrag = isPad || widePhone
                let start = history.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: lowerHistoryDrag ? 0.6 : 0.2))
                let end = history.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: lowerHistoryDrag ? 0.95 : 0.85))
                start.press(forDuration: 0.05, thenDragTo: end,
                            withVelocity: .default, thenHoldForDuration: 0.1)
            }
            XCTAssertTrue(button.isHittable, app.debugDescription)
            XCTAssertTrue(history.frame.contains(button.frame),
                          "The arrow must float inside the history viewport.")
            XCTAssertLessThanOrEqual(button.frame.maxY, composer.frame.minY)
            XCTAssertEqual(keyboard.exists, keyboardUp)
            if keyboardUp { XCTAssertEqual(composer.value as? String, draft) }
            capture("scroll-to-bottom-\(state)-shown", app)

            button.tap()
            XCTAssertTrue(button.waitForNonExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(newestReply.isHittable, app.debugDescription)
            XCTAssertLessThanOrEqual(newestReply.frame.maxY, history.frame.maxY + 1,
                                     "The end of the latest reply clears the bottom of the history.")
            XCTAssertEqual(keyboard.exists, keyboardUp)
            if keyboardUp { XCTAssertEqual(composer.value as? String, draft) }
            capture("scroll-to-bottom-\(state)-hidden", app)
        }
    }

    func testLastNormalReplyCanScrollAboveRevisionSevenTabBarAtXXLAndXXXL() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else {
            throw XCTSkip("The floating revision 7 tab bar is tested on iPhone.")
        }

        let sizes: [(name: String, category: UIContentSizeCategory)] = [
            ("large", .large),
            ("xxl", .extraExtraLarge),
            ("xxxl", .extraExtraExtraLarge)
        ]

        for size in sizes {
            XCUIDevice.shared.orientation = .portrait
            let app = XCUIApplication()
            app.launchArguments = [
                "--harklight-test-reply-item-area",
                "-UIPreferredContentSizeCategoryName",
                size.category.rawValue
            ]
            app.launch()

            let inboxList = app.collectionViews.firstMatch
            XCTAssertTrue(inboxList.waitForExistence(timeout: 10), app.debugDescription)
            let normalReply = app.descendants(matching: .any)[
                "normal-reply-item-sample-information-0"
            ]
            XCTAssertTrue(normalReply.waitForExistence(timeout: 10), app.debugDescription)
            let normalQuote = normalReply.staticTexts.matching(
                NSPredicate(format: "label CONTAINS %@", "Newest unseen chat reply")
            ).firstMatch
            XCTAssertTrue(normalQuote.waitForExistence(timeout: 5), app.debugDescription)

            // The parent FYI is now represented by the Inbox digest. The
            // reply itself is the final row in this fixture.
            for _ in 0..<12 { inboxList.swipeUp() }
            guard normalReply.waitForExistence(timeout: 5) else {
                XCTFail("The final reply row was not reachable at \(size.name).\n\(app.debugDescription)")
                return
            }
            let endRowFrame = normalReply.frame
            inboxList.swipeUp()
            XCTAssertEqual(normalReply.frame.minY, endRowFrame.minY, accuracy: 1,
                           "The list should already be at its end before measuring reply clearance at \(size.name).\n\(app.debugDescription)")
            XCTAssertTrue(normalReply.isHittable,
                          "The last reply must remain visible at the list end at \(size.name).\n\(app.debugDescription)")
            XCTAssertTrue(normalQuote.isHittable,
                          "Reply text must be fully hittable at the list end at \(size.name).\n\(app.debugDescription)")
            let inboxTab = workspaceTab("Inbox", in: app)
            let repliedTab = workspaceTab("Replied", in: app)
            let searchTab = workspaceTab("Search", in: app)
            XCTAssertTrue(inboxTab.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(repliedTab.exists, app.debugDescription)
            // Search sits beside the list switch where the width allows a bottom bar.
            let tabFrames = [inboxTab, repliedTab] + (searchTab.exists ? [searchTab] : [])
            let tabBarTop = tabFrames.map(\.frame.minY).min()!
            capture("last-normal-reply-above-tab-bar-\(size.name)", app)
            let geometry = XCTAttachment(string: "size=\(size.name) replyText=\(normalQuote.frame) tabBarTop=\(tabBarTop)")
            geometry.name = "last-normal-reply-clearance-\(size.name)"
            geometry.lifetime = .keepAlways
            add(geometry)
            XCTAssertGreaterThanOrEqual(normalQuote.frame.minY, inboxList.frame.minY,
                                        "Reply text must remain inside the list at \(size.name). " +
                                        "reply=\(normalQuote.frame), list=\(inboxList.frame).\n\(app.debugDescription)")
            XCTAssertLessThanOrEqual(normalQuote.frame.maxY, tabBarTop,
                                     "The last reply text must clear the floating tab bar at the list end at \(size.name). " +
                                     "reply=\(normalQuote.frame), tabTop=\(tabBarTop).\n\(app.debugDescription)")
            app.terminate()
        }
    }

    func testInlineChatHistoryDragWithKeyboardKeepsChatOpen() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("This regression requires the landscape iPad inline Chat.")
        }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-samples", "--harklight-test-reply-item-area",
                               "--harklight-ui-diagnostics"]
        app.launch()
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }

        let inbox = app.collectionViews.firstMatch
        XCTAssertTrue(inbox.waitForExistence(timeout: 5), app.debugDescription)
        let replyRow = app.descendants(matching: .any)["normal-reply-item-sample-information-0"]
        for _ in 0..<8 where !replyRow.isHittable { inbox.swipeUp() }
        XCTAssertTrue(replyRow.isHittable, app.debugDescription)
        replyRow.tap()

        let history = app.scrollViews["conversation-history-scroll"].firstMatch
        let close = app.buttons["conversation-close"].firstMatch
        let composer = app.textViews["sample-chat-composer"].firstMatch
        let keyboard = app.keyboards.firstMatch
        let jumpToBottom = app.buttons["Scroll to bottom"].firstMatch
        let heading = app.buttons["request-heading"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(close.isHittable)
        XCTAssertFalse(app.popovers.firstMatch.exists)
        XCTAssertTrue(heading.exists)
        let selectedRequest = heading.label

        let draft = "Keep this draft while I scroll the history."
        composer.tap()
        composer.typeText(draft)
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), app.debugDescription)
        if jumpToBottom.exists {
            XCTAssertTrue(jumpToBottom.isHittable, app.debugDescription)
            jumpToBottom.tap()
        }
        XCTAssertTrue(jumpToBottom.waitForNonExistence(timeout: 5), app.debugDescription)
        let newest = history.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Newest unseen chat reply:")
        ).firstMatch
        XCTAssertTrue(newest.isHittable, app.debugDescription)

        // Match the measured failing drag relative to the keyboard-shortened
        // history, so this also exercises other landscape iPad window sizes.
        let viewport = history.frame
        let newestY = newest.frame.minY
        let historyStart = history.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
        let historyEnd = history.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
        let measured = XCTAttachment(string: "window=\(app.windows.firstMatch.frame) history=\(viewport) " +
            "close=\(close.frame) keyboard=\(keyboard.frame) " +
            "start=(\(viewport.midX), \(viewport.minY + viewport.height * 0.2)) " +
            "end=(\(viewport.midX), \(viewport.minY + viewport.height * 0.85))")
        measured.name = "inline-chat-history-drag-geometry"
        measured.lifetime = .keepAlways
        add(measured)
        capture("inline-chat-keyboard-before-history-drag", app)
        historyStart.press(forDuration: 0.05, thenDragTo: historyEnd,
                           withVelocity: .default, thenHoldForDuration: 0.1)
        XCTAssertFalse(history.waitForNonExistence(timeout: 1),
                       "A downward drag inside history must keep inline Chat open. \(app.debugDescription)")
        let scrolled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !newest.isHittable || newest.frame.minY > newestY
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [scrolled], timeout: 5), .completed,
                       "The history drag must actually scroll toward older messages. \(app.debugDescription)")
        XCTAssertTrue(keyboard.exists)
        XCTAssertEqual(composer.value as? String, draft)
        capture("inline-chat-keyboard-after-history-drag", app)

        // Start in the Close button's header row, horizontally clear of the
        // button itself. This remains an intentional top-edge dismissal.
        let top = history.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
            .withOffset(CGVector(dx: 0, dy: close.frame.midY - history.frame.minY))
        let topEnd = top.withOffset(CGVector(dx: 0, dy: viewport.height * (0.85 - 0.2)))
        top.press(forDuration: 0.05, thenDragTo: topEnd,
                  withVelocity: .default, thenHoldForDuration: 0.1)
        XCTAssertTrue(history.waitForNonExistence(timeout: 5),
                      "A deliberate downward drag from the inline header closes Chat. \(app.debugDescription)")
        XCTAssertTrue(heading.isHittable)
        XCTAssertEqual(heading.label, selectedRequest)

        let chat = app.buttons["Chat"].firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
        chat.tap()
        XCTAssertTrue(history.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(composer.value as? String, draft)
    }

    func testChatGesturesAndDismissalPreserveRequestAndDraft() {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = isPad ? .landscapeLeft : .portrait
        defer { XCUIDevice.shared.orientation = .portrait }

        let replyText = "Agent example: the shorter path is faster, while the longer path is easier to revise."
        let gestures: [(name: String, origin: String, startX: CGFloat, startY: CGFloat,
                        deltaX: CGFloat, deltaY: CGFloat)] = [
            ("down-from-chat-top", "history", 0.5, 0.01, 0, 110),
            ("left-from-history", "history", 0.8, 0.5, -110, 0),
            ("right-from-history", "history", 0.2, 0.5, 110, 0),
            ("left-from-composer", "composer", 0.8, 0.5, -110, 0),
            ("right-from-composer", "composer", 0.2, 0.5, 110, 0),
        ]
        for gesture in gestures {
            let app = XCUIApplication()
            app.launchArguments = ["--harklight-samples"]
            app.launch()

            XCTAssertTrue(app.buttons["inbox-settings"].waitForExistence(timeout: 10), app.debugDescription)
            enterSearch("Thursday", in: app)
            let row = app.descendants(matching: .any)["request-row-sample-information-0"]
            XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
            row.tap()
            let chat = app.buttons["Chat"]
            XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
            chat.tap()

            let heading = app.buttons["request-heading"]
            XCTAssertTrue(heading.waitForExistence(timeout: 10), app.debugDescription)
            let selectedRequest = heading.label
            let history = app.scrollViews["conversation-history-scroll"]
            XCTAssertTrue(history.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(app.staticTexts[replyText].waitForExistence(timeout: 5),
                          "The routed conversation must have its fixture history. \(app.debugDescription)")

            let composer = app.textViews["sample-chat-composer"]
            XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
            composer.tap()
            let draft = "Unsent draft survives \(gesture.name)."
            composer.typeText(draft)
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5),
                          "The dismissal starts with the keyboard up.")

            let popoverWasOpen = app.popovers.firstMatch.exists
            let dragClosesChat = gesture.deltaY > 0 && !popoverWasOpen
            let startElement = gesture.origin == "history" ? history : composer
            var start = startElement.coordinate(
                withNormalizedOffset: CGVector(dx: gesture.startX, dy: gesture.startY))
            // The history can now reach the window top, under the message's
            // navigation bar, which takes a drag that starts there. Begin just
            // below that bar, at the top of the visible Chat content.
            let bars = app.navigationBars.allElementsBoundByIndex.filter {
                $0.frame.minX <= startElement.frame.midX && $0.frame.maxX >= startElement.frame.midX
            }
            let barBottom = bars.map(\.frame.maxY).filter { $0 > startElement.frame.minY }.max()
            // A side panel's zone counts from its visible content, below that bar;
            // a sheet keeps its drag from the top of the history.
            let isSidePanel = app.buttons["conversation-close"].isHittable
            if gesture.deltaY > 0, isSidePanel, let barBottom {
                start = startElement.coordinate(withNormalizedOffset: CGVector(dx: gesture.startX, dy: 0))
                    .withOffset(CGVector(dx: 0, dy: barBottom + 24 - startElement.frame.minY))
            }
            let end = start.withOffset(CGVector(dx: gesture.deltaX, dy: gesture.deltaY))
            start.press(forDuration: 0.05, thenDragTo: end,
                        withVelocity: .fast, thenHoldForDuration: 0.1)

            if !dragClosesChat {
                XCTAssertFalse(history.waitForNonExistence(timeout: 1),
                               "A \(gesture.name) drag keeps this Chat presentation open. \(app.debugDescription)")
                XCTAssertEqual(composer.value as? String, draft,
                               "Dragging inside Chat preserves the unsent draft.")
                dismissSampleChat(in: app, surface: history)
            }
            XCTAssertTrue(history.waitForNonExistence(timeout: 5),
                          "Chat closes through its supported dismissal. \(app.debugDescription)")
            XCTAssertFalse(history.waitForExistence(timeout: 2),
                           "Closed Chat must stay closed during the two-second watch.")
            XCTAssertFalse(composer.exists, app.debugDescription)
            capture("request-chat-closed-\(gesture.name)", app)

            XCTAssertTrue(heading.waitForExistence(timeout: 5),
                          "Dismissal must return to the same request detail, not the message list. \(app.debugDescription)")
            XCTAssertTrue(heading.isHittable, app.debugDescription)
            XCTAssertEqual(heading.label, selectedRequest)

            let chatButton = app.buttons["Chat"]
            XCTAssertTrue(chatButton.waitForExistence(timeout: 5), app.debugDescription)
            chatButton.tap()
            XCTAssertTrue(history.waitForExistence(timeout: 5), app.debugDescription)
            if isPad {
                XCTAssertGreaterThan(
                    history.frame.minX,
                    heading.frame.maxX,
                    "On iPad, reopening Chat must place it beside the same request detail. \(app.debugDescription)"
                )
            }
            let reopenedComposer = app.textViews["sample-chat-composer"]
            XCTAssertTrue(reopenedComposer.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertEqual(reopenedComposer.value as? String, draft,
                           "An intentional reopen must retain the unsent draft.")
            XCTAssertTrue(app.staticTexts[replyText].waitForExistence(timeout: 5),
                          "An intentional reopen must retain the same chat history. \(app.debugDescription)")
            XCTAssertEqual(heading.label, selectedRequest,
                           "An intentional reopen must retain the same selected request.")
            capture("request-chat-reopened-\(gesture.name)", app)
            app.terminate()
        }
    }

    func testSentChatStatusLightShowsAReplyAsEvidence() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-samples", "--harklight-test-chat-status-light"]
        app.launch()

        XCTAssertTrue(app.buttons["inbox-settings"].waitForExistence(timeout: 10), app.debugDescription)
        enterSearch("Thursday", in: app)
        let row = app.descendants(matching: .any)["request-row-sample-information-0"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()
        app.buttons["Chat"].tap()

        let history = app.scrollViews["conversation-history-scroll"]
        XCTAssertTrue(history.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Local example · status is simulated; nothing was sent."].exists,
                      app.debugDescription)
        assertReceipt("Agent replied", for: "30", in: history)
        XCTAssertTrue(app.staticTexts["Agent example: the shorter path is faster, while the longer path is easier to revise."].exists,
                      app.debugDescription)
        XCTAssertFalse(app.staticTexts["The agent marked this handled."].exists,
                       "The receipt does not add a separate activity row; the reply remains a chat turn.")
        XCTAssertFalse(app.staticTexts["Nothing's listening right now"].exists,
                       "A listening report does not add a composer warning.")
        capture("sent-chat-status-listening-light", app)
    }

    private var chatStatusTestOrientation: UIDeviceOrientation {
        ProcessInfo.processInfo.environment["HARKLIGHT_CHAT_TEST_LANDSCAPE"] == "1"
            ? .landscapeLeft : .portrait
    }

    func testSentChatStatusDarkShowsSavedMessageWaitingForAgent() {
        XCUIDevice.shared.orientation = chatStatusTestOrientation
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-samples", "--harklight-test-chat-status-dark"]
        app.launch()

        enterSearch("Thursday", in: app)
        let row = app.descendants(matching: .any)["request-row-sample-information-2"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()
        app.buttons["Chat"].tap()

        let history = app.scrollViews["conversation-history-scroll"]
        XCTAssertTrue(history.waitForExistence(timeout: 5), app.debugDescription)
        history.swipeUp()
        assertReceipt("Saved on Harklight · Waiting for Calendar assistant", for: "sample-information-2-file", in: history)
        XCTAssertFalse(app.staticTexts["Nothing's listening right now"].exists,
                       "Chat shows no standing availability line above the composer. \(app.debugDescription)")
        XCTAssertTrue(app.staticTexts["Local example · status is simulated; nothing was sent."].exists,
                      app.debugDescription)
        XCTAssertFalse(app.staticTexts["No one will get this"].exists,
                       "A delayed message is not presented as definitively undeliverable.")
        capture("sent-chat-status-not-listening-dark", app)
    }

    func testUnsupportedLocalExampleKeepsPriorReplyAndReportsUnreceivedMessageAsSaved() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-samples", "--harklight-test-chat-status-dark",
                              "--harklight-test-chat-status-unsupported"]
        app.launch()

        XCTAssertTrue(app.buttons["inbox-settings"].waitForExistence(timeout: 10), app.debugDescription)
        enterSearch("Thursday", in: app)
        let row = app.descendants(matching: .any)["request-row-sample-information-2"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()
        app.buttons["Chat"].tap()

        let history = app.scrollViews["conversation-history-scroll"]
        XCTAssertTrue(history.waitForExistence(timeout: 5), app.debugDescription)
        history.swipeUp()
        let latestMessage = history.staticTexts["Could you check whether this message reached anyone?"]
        XCTAssertTrue(latestMessage.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(latestMessage.isHittable, app.debugDescription)
        assertReceipt("Agent replied", for: "sample-information-2-question", in: history)
        let turnPrefix = "conversation-turn-"
        let turnIdentifier = latestMessage.identifier
        XCTAssertTrue(turnIdentifier.hasPrefix(turnPrefix), "Expected a Chat turn, found \(turnIdentifier).")
        let latestCardID = String(turnIdentifier.dropFirst(turnPrefix.count))
        assertReceipt("Saved on Harklight", for: latestCardID, in: history)
        XCTAssertTrue(app.textViews["sample-chat-composer"].isHittable, app.debugDescription)
        let warning = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "can’t receive chat here")).firstMatch
        XCTAssertFalse(warning.exists, "A local example does not show a live availability warning.")
        capture("sent-chat-status-unsupported-composer-dark", app)
    }

    func testTwoAckStatusLightDistinguishesReceiptPickupWaitingAndFailure() {
        XCUIDevice.shared.orientation = chatStatusTestOrientation
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-samples", "--harklight-test-chat-status-light",
                               "--harklight-test-chat-status-two-ack"]
        app.launch()

        enterSearch("Thursday", in: app)
        let row = app.descendants(matching: .any)["request-row-sample-information-0"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()
        app.buttons["Chat"].tap()

        let history = app.scrollViews["conversation-history-scroll"]
        XCTAssertTrue(history.waitForExistence(timeout: 5), app.debugDescription)
        history.swipeUp()
        XCTAssertTrue(app.staticTexts["Local example · status is simulated; nothing was sent."].exists,
                      "These rows are synthetic display fixtures, not Server acceptance evidence.\n\(app.debugDescription)")
        assertReceipt("Received on agent device", for: "two-ack-sending", in: history)
        assertReceipt("Received on agent device", for: "two-ack-waiting", in: history)
        assertReceipt("Picked up by Release orchestrator", for: "two-ack-rerouted", in: history)
        assertReceipt("Picked up by Release orchestrator", for: "two-ack-handed", in: history)
        assertReceipt("Saved on Harklight. The agent couldn’t receive it.", for: "two-ack-not-handed", in: history)
        assertReceipt("The receiving system is unavailable.", for: "two-ack-not-handed", in: history)
        assertReceipt("Saved on Harklight · Waiting for Calendar assistant", for: "two-ack-no-listener", in: history)
        XCTAssertFalse(app.staticTexts["Nothing's listening right now"].exists,
                       "Chat shows no standing availability line above the composer. \(app.debugDescription)")
        capture("sent-chat-two-ack-light", app)
    }

    func testAck1OnlyListenerShowsDeviceReceiptLight() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-samples", "--harklight-test-chat-status-light",
                               "--harklight-test-chat-status-two-ack",
                               "--harklight-test-chat-status-ack1-final-only"]
        app.launch()

        XCTAssertTrue(app.buttons["inbox-settings"].waitForExistence(timeout: 10), app.debugDescription)
        enterSearch("Thursday", in: app)
        let row = app.descendants(matching: .any)["request-row-sample-information-0"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()
        app.buttons["Chat"].tap()

        let history = app.scrollViews["conversation-history-scroll"]
        XCTAssertTrue(history.waitForExistence(timeout: 5), app.debugDescription)
        let incapableListener = app.staticTexts["This listener cannot send ACK2."]
        XCTAssertTrue(incapableListener.waitForExistence(timeout: 5), app.debugDescription)
        assertReceipt("Received on agent device", for: "two-ack-ack1-final", in: history)
        XCTAssertTrue(app.staticTexts["Local example · status is simulated; nothing was sent."].exists,
                      app.debugDescription)
        capture("sent-chat-two-ack-ack1-final-light", app)
    }

    func testTwoAckStatusDarkShowsReceiptAndPickupWithoutStandingWarning() {
        XCUIDevice.shared.orientation = chatStatusTestOrientation
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-samples", "--harklight-test-chat-status-dark",
                               "--harklight-test-chat-status-two-ack"]
        app.launch()

        enterSearch("Thursday", in: app)
        let row = app.descendants(matching: .any)["request-row-sample-information-0"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()
        app.buttons["Chat"].tap()

        let history = app.scrollViews["conversation-history-scroll"]
        XCTAssertTrue(history.waitForExistence(timeout: 5), app.debugDescription)
        history.swipeUp()
        assertReceipt("Received on agent device", for: "two-ack-waiting", in: history)
        assertReceipt("Picked up by Release orchestrator", for: "two-ack-rerouted", in: history)
        XCTAssertFalse(app.staticTexts["Nothing's listening right now"].exists,
                       "Chat shows no standing availability line above the composer. \(app.debugDescription)")
        capture("sent-chat-two-ack-dark", app)
    }

    private func assertReceipt(_ label: String, for cardID: String, in history: XCUIElement,
                               file: StaticString = #filePath, line: UInt = #line) {
        let card = history.otherElements["conversation-card-\(cardID)"]
        let receipt = card.staticTexts.matching(
            NSPredicate(format: "identifier == %@ AND label == %@", "conversation-sent-chat-status", label)).firstMatch
        XCTAssertTrue(receipt.waitForExistence(timeout: 5), "Expected \(label) on \(cardID).\n\(history.debugDescription)",
                      file: file, line: line)
    }

    func testSendButtonAndReturnClearAcceptedLocalDiscussion() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        startFromInboxOnLaunch(app)
        app.launch()
        XCTAssertTrue(app.buttons["inbox-settings"].waitForExistence(timeout: 10), app.debugDescription)
        enterSearch("Thursday", in: app)
        let row = app.descendants(matching: .any)["request-row-sample-information-0"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()
        app.buttons["Chat"].tap()
        let composer = app.textViews["sample-chat-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
        let history = app.scrollViews["conversation-history-scroll"]
        XCTAssertTrue(history.waitForExistence(timeout: 5), app.debugDescription)
        composer.tap()
        composer.typeText("A note submitted with Send.")
        let send = app.buttons["Send locally"]
        XCTAssertTrue(send.isEnabled)
        send.tap()
        XCTAssertTrue(history.staticTexts["A note submitted with Send."].waitForExistence(timeout: 5),
                      app.debugDescription)
        XCTAssertEqual(composer.value as? String, "Write a message…")
        XCTAssertFalse(send.isEnabled)
        composer.tap()
        composer.typeText("A note submitted with Return.")
        let keyboardSend = app.keyboards.buttons["Send"]
        XCTAssertTrue(keyboardSend.waitForExistence(timeout: 5), app.debugDescription)
        keyboardSend.tap()
        XCTAssertTrue(history.staticTexts["A note submitted with Return."].waitForExistence(timeout: 5),
                      app.debugDescription)
        XCTAssertEqual(composer.value as? String, "Write a message…")
        XCTAssertFalse(send.isEnabled)
    }

    func testOrdinaryConversationSharesAdaptivePanelWithoutLiveServices() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        startFromInboxOnLaunch(app)
        app.launch()
        XCTAssertTrue(app.buttons["inbox-settings"].waitForExistence(timeout: 10), app.debugDescription)
        enterSearch("Thursday", in: app)
        let row = app.descendants(matching: .any)["request-row-sample-information-0"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()
        app.buttons["Chat"].tap()
        let composers = app.textViews.matching(identifier: "sample-chat-composer")
        XCTAssertTrue(composers.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(composers.count, 1)
        XCTAssertTrue(app.staticTexts["Could you explain the tradeoff?"].exists,
                      "Ordinary request chat must project its domain history")
        let prompt = app.staticTexts["Could you explain the tradeoff?"]
        let reply = app.staticTexts["The first option favors speed; the second leaves more room to revise. This is an example conversation."]
        let agentReply = app.staticTexts["Agent example: the shorter path is faster, while the longer path is easier to revise."]
        XCTAssertTrue(prompt.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(reply.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(agentReply.waitForExistence(timeout: 5), app.debugDescription)
        let versionOneLabel = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] %@", "version 1")).firstMatch
        XCTAssertFalse(versionOneLabel.exists,
                       "Original-revision message headers omit the version-one label.")
        XCTAssertLessThan(prompt.frame.minY, reply.frame.minY,
                          "A reply must appear below the prompt it answers even when its ID sorts first")
        XCTAssertLessThan(reply.frame.minY, agentReply.frame.minY,
                          "The later reply must remain below the earlier reply it answers")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(
            format: "label CONTAINS %@", "Replying to: Could you explain the tradeoff?"
        )).firstMatch.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(
            format: "label CONTAINS %@", "Replying to: The first option favors speed"
        )).firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Local example · status is simulated; nothing was sent."].exists,
                      "The fixture must keep its local delivery state truthful")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Agent, "))
            .firstMatch.waitForExistence(timeout: 5),
            "An agent-authored answer must expose its distinct author and time together")
        XCTAssertTrue(app.staticTexts["Agent example: the shorter path is faster, while the longer path is easier to revise."].exists)
        XCTAssertTrue(app.buttons["Add sample attachment"].isHittable)
        capture("ordinary-conversation-agent-answer", app)
        capture("ordinary-conversation-portrait", app)
        XCUIDevice.shared.orientation = .landscapeLeft
        let singleComposer = expectation(for: NSPredicate(format: "count == 1"), evaluatedWith: composers)
        wait(for: [singleComposer], timeout: 5)
        XCTAssertTrue(app.buttons["Add sample attachment"].isHittable)
        capture("ordinary-conversation-landscape", app)
        XCUIDevice.shared.orientation = .portrait
    }

    func testNoChatStateExplainsMissingThreadAndKeepsMessageActionAvailable() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        startFromInboxOnLaunch(app)
        app.launch()
        XCTAssertTrue(app.buttons["inbox-settings"].waitForExistence(timeout: 10), app.debugDescription)
        enterSearch("Thursday", in: app)
        let row = app.descendants(matching: .any)["request-row-sample-information-1"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()

        let seenAction = app.buttons["request-seen-action"]
        XCTAssertTrue(seenAction.waitForExistence(timeout: 5), app.debugDescription)
        let requestHeading = app.buttons["request-heading"]
        XCTAssertTrue(requestHeading.waitForExistence(timeout: 5), app.debugDescription)
        let selectedRequestLabel = requestHeading.label
        let chat = app.buttons["Chat"]
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
        chat.tap()

        let noChatTitle = app.staticTexts["No chat"]
        let noChatDescription = app.staticTexts[
            "The agent that sent this didn’t open a chat for it. You can still respond to the message itself."
        ]
        XCTAssertTrue(noChatTitle.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(noChatDescription.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Chat unavailable"].exists,
                       "A confirmed local no-chat example must not be presented as a server failure.")
        XCTAssertFalse(app.textViews["sample-chat-composer"].exists,
                       "A missing chat thread must not show a chat composer.")
        capture("conversation-no-chat-empty-state", app)

        let start = noChatDescription.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        let end = noChatDescription.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end,
                    withVelocity: .slow, thenHoldForDuration: 0.1)
        XCTAssertFalse(noChatTitle.waitForNonExistence(timeout: 1),
                       "A sideways drag inside Chat keeps it open. \(app.debugDescription)")
        dismissSampleChat(in: app, surface: noChatTitle)
        XCTAssertTrue(noChatTitle.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(requestHeading.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(requestHeading.label, selectedRequestLabel,
                       "Dismissing no-chat Chat returns to the same request detail, not the list.")
        XCTAssertTrue(seenAction.waitForExistence(timeout: 5),
                      "The message's Seen response remains available on the detail after Chat closes.")
    }

    func testChatPanelRemovesRedundantRowsAndKeepsComposerControlsAlignedAsPromptGrows() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        startFromInboxOnLaunch(app)
        app.launch()
        XCTAssertTrue(app.buttons["inbox-settings"].waitForExistence(timeout: 10), app.debugDescription)
        enterSearch("Thursday", in: app)
        let row = app.descendants(matching: .any)["request-row-sample-information-0"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()
        let chat = app.buttons["Chat"]
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
        chat.tap()

        let composer = app.textViews["sample-chat-composer"]
        let inputSurface = app.otherElements["sample-chat-input-surface"]
        let add = app.buttons["sample-chat-add-attachment"]
        let send = app.buttons["sample-chat-send"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(inputSurface.exists, app.debugDescription)
        XCTAssertTrue(add.exists && send.exists, app.debugDescription)
        XCTAssertTrue(inputSurface.isHittable,
                      "The Chat presentation exposes its composer surface.")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "About ")).firstMatch.exists,
                       "The conversation panel no longer shows request-context title text.")
        XCTAssertFalse(app.staticTexts["Local conversation · nothing sent"].exists,
                       "The redundant conversation footer is not shown.")
        XCTAssertFalse(app.staticTexts["conversation-availability"].exists,
                       "The standalone listening row is not shown.")
        XCTAssertFalse(app.buttons["Close"].exists,
                       "The conversation panel no longer needs a large toolbar X.")
        XCTAssertFalse(send.isEnabled,
                       "Removing the footer and listening row does not make an empty draft sendable.")

        let singleLineTextHeight = composer.frame.height
        let singleLineControlHeight = inputSurface.frame.height
        XCTAssertEqual(singleLineControlHeight, 44, accuracy: 1,
                       "The single-line text field surface uses the shared 44-point control height.")
        XCTAssertEqual(add.frame.height, singleLineControlHeight, accuracy: 1,
                       "The plus control matches the single-line prompt height.")
        XCTAssertEqual(send.frame.height, singleLineControlHeight, accuracy: 1,
                       "The send control matches the single-line prompt height.")
        capture("chat-panel-headerless-equal-composer", app)

        composer.tap()
        composer.typeText("This prompt grows onto multiple lines inside the native chat panel.")
        XCTAssertTrue(send.isEnabled,
                      "A nonempty draft remains sendable after removing the redundant rows.")
        let multilineTextHeight = composer.frame.height
        let multilineSurfaceHeight = inputSurface.frame.height
        XCTAssertGreaterThan(multilineTextHeight, singleLineTextHeight + 8,
                             "The vertical text field expands to show its wrapped text.")
        XCTAssertGreaterThan(multilineSurfaceHeight, singleLineControlHeight + 8,
                             "The glass input surface grows with the multiline prompt.")
        XCTAssertEqual(add.frame.height, singleLineControlHeight, accuracy: 1,
                       "Multiline growth does not stretch the plus button.")
        XCTAssertEqual(send.frame.height, singleLineControlHeight, accuracy: 1,
                       "Multiline growth does not stretch the send button.")
        capture("chat-panel-multiline-prompt", app)
    }

    func testAttachmentMenuOffersPhotosCameraAndFilesAndPastedImageBecomesAttachment() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        startFromInboxOnLaunch(app)
        app.launch()
        enterSearch("Thursday", in: app)
        let row = app.descendants(matching: .any)["request-row-sample-information-0"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()
        let chat = app.buttons["Chat"]
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)
        chat.tap()

        let composer = app.textViews["sample-chat-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
        let add = app.buttons["sample-chat-add-attachment"]
        XCTAssertTrue(add.isHittable, app.debugDescription)
        add.tap()
        XCTAssertTrue(app.buttons["Photos"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["Files"].exists, app.debugDescription)
        XCTAssertEqual(app.buttons["Camera"].exists, UIImagePickerController.isSourceTypeAvailable(.camera),
                       "The Camera action follows the device’s camera availability.")
        capture("chat-add-attachment-menu", app)
        // Dismiss the menu without choosing anything.
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        XCTAssertFalse(app.buttons["Photos"].waitForExistence(timeout: 2), app.debugDescription)

        let size = CGSize(width: 240, height: 160)
        UIPasteboard.general.image = UIGraphicsImageRenderer(size: size).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor.systemOrange.setFill()
            context.fill(CGRect(x: 40, y: 40, width: 160, height: 80))
        }
        composer.tap()
        composer.press(forDuration: 1.0)
        let paste = app.menuItems["Paste"].firstMatch.exists ? app.menuItems["Paste"].firstMatch : app.buttons["Paste"].firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout: 5), app.debugDescription)
        paste.tap()
        let attachments = app.scrollViews["sample-chat-attachments"]
        let pasted = app.descendants(matching: .any).matching(
            NSPredicate(format: "label BEGINSWITH %@ AND label ENDSWITH %@", "Photo ", ".png")).firstMatch
        XCTAssertTrue(pasted.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(attachments.exists || pasted.exists, app.debugDescription)
        XCTAssertEqual(composer.value as? String, "Write a message…",
                       "A pasted image is not inserted into the text.")
        capture("chat-pasted-image-attachment", app)
    }

    func testChatHistoryKeepsKeyboardUntilDownwardSwipe() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        startFromInboxOnLaunch(app)
        app.launch()
        XCTAssertTrue(app.buttons["inbox-settings"].waitForExistence(timeout: 10), app.debugDescription)
        enterSearch("Thursday", in: app)
        let row = app.descendants(matching: .any)["request-row-sample-information-0"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()
        app.buttons["Chat"].tap()

        let composer = app.textViews["sample-chat-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
        let history = app.scrollViews["conversation-history-scroll"]
        XCTAssertTrue(history.waitForExistence(timeout: 5), app.debugDescription)
        history.swipeUp()
        let latestMessage = history.staticTexts[
            "Agent example: the shorter path is faster, while the longer path is easier to revise."
        ]
        let firstMessage = history.staticTexts["Could you explain the tradeoff?"]
        XCTAssertTrue(latestMessage.isHittable, app.debugDescription)

        let chatDraft = "Keep this unsent prompt while I read the conversation."
        composer.tap()
        composer.typeText(chatDraft)
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), app.debugDescription)

        latestMessage.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 2),
                      "Tapping conversation content leaves the composer keyboard open.")
        XCTAssertEqual(composer.value as? String, chatDraft,
                       "Tapping conversation content preserves the unsent prompt.")

        let addAttachment = app.buttons["sample-chat-add-attachment"]
        XCTAssertTrue(addAttachment.isHittable, app.debugDescription)
        addAttachment.tap()
        let samplePhoto = app.buttons["Photos"]
        XCTAssertTrue(samplePhoto.waitForExistence(timeout: 5), app.debugDescription)
        samplePhoto.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 2),
                      "Returning from the attachment action leaves the composer keyboard open.")
        XCTAssertEqual(composer.value as? String, chatDraft,
                       "The attachment action preserves the unsent prompt.")

        history.swipeUp()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 2),
                      "Scrolling toward older conversation content keeps the keyboard open.")
        history.swipeDown()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 2),
                      "Scrolling back through the history keeps the keyboard open until the content reaches its start.")
        XCTAssertTrue(firstMessage.isHittable,
                      "The downward content swipe has returned the history to its first message.")

        // Interactive dismissal tracks a downward scroll gesture after it enters
        // the keyboard area, so begin on history and continue through the composer.
        let dismissalStart = history.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95))
        let dismissalEnd = keyboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
        dismissalStart.press(forDuration: 0.1, thenDragTo: dismissalEnd)
        XCTAssertFalse(keyboard.waitForExistence(timeout: 1.5),
                       "A downward swipe at the start of conversation history dismisses the keyboard interactively.")
        XCTAssertEqual(composer.value as? String, chatDraft,
                       "Interactive dismissal preserves the unsent chat draft.")
        composer.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5),
                      "The composer can be focused again after interactive dismissal.")
        XCTAssertEqual(composer.value as? String, chatDraft,
                       "Refocusing the composer preserves the unsent draft.")
    }

    func testAcceptedSenderUpdateIsVisibleInTheSameOrdinaryRequestAndHistory() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-test-markdown-history"]
        app.launch()
        XCTAssertTrue(app.buttons["inbox-settings"].waitForExistence(timeout: 10))
        enterSearch("Archive", in: app)
        let row = app.descendants(matching: .any)["request-row-sample-approval-2"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("Updated"))
        row.tap()
        let versionIndicator = app.descendants(matching: .any)["request-update-fact"]
        XCTAssertTrue(versionIndicator.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(versionIndicator.label, "Updated · version 2")
        capture("sender-updated-current-request", app)
        openOriginalVersionFromDetail(in: app)
        assertHistoricalQuestionAndSavedAnswer(in: app)
        capture("sender-updated-earlier-question-and-draft", app)
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["Chat"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["Chat"].tap()
        XCTAssertTrue(app.staticTexts["Updated"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["conversation-revision-picker"].exists,
                       "Chat stays on the current message version.")
    }

    func testMixedCleanupRetainsUnidentifiedFilesWithoutInventedCommittedHistory() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.buttons["inbox-settings"].waitForExistence(timeout: 10))
        enterSearch("welcome", in: app)
        let row = app.descendants(matching: .any)["request-row-sample-review-0"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        app.buttons["Chat"].tap()
        let composer = app.textViews["sample-chat-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        XCTAssertEqual(composer.value as? String, "Keep the original mixed-result note.")
        // The drawn attachment is a thumbnail; its file name is the thumbnail's label.
        XCTAssertTrue(app.buttons["Unidentified example.txt"].exists, app.debugDescription)
        XCTAssertFalse(app.staticTexts["Not ready · reselect after cleanup"].exists)
        XCTAssertTrue(app.buttons["Send locally"].isEnabled)
        XCTAssertFalse(app.staticTexts["Committed file references remain available in history. This result does not identify individual files."].exists)
        capture("mixed-cleanup-retained-unidentified-reference", app)
    }

    func testCompactBackLeavesMessageButClosingChatDoesNotAbandonItsUpload() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        startFromInboxOnLaunch(app)
        app.launch()
        XCTAssertTrue(app.buttons["inbox-settings"].waitForExistence(timeout: 10))
        enterSearch("welcome", in: app)
        let row = app.descendants(matching: .any)["request-row-sample-review-2"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        app.buttons["Chat"].tap()
        let composer = app.textViews["sample-chat-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        XCTAssertFalse(app.otherElements["conversation-upload-cleanup-status"].exists)
        dismissChatPresentation(app)
        app.buttons["Chat"].tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        XCTAssertFalse(app.otherElements["conversation-upload-cleanup-status"].exists, "Closing chat alone does not leave its message")
        dismissChatPresentation(app)
        let back = workspaceBackButton(in: app)
        if UIDevice.current.userInterfaceIdiom != .pad || (back.exists && back.isHittable) {
            XCTAssertTrue(back.waitForExistence(timeout: 5), app.debugDescription)
            back.tap()
        } else {
            showInbox(app)
            let other = app.descendants(matching: .any)["request-row-sample-review-0"]
            guard let list = listContainer(app, containing: other),
                  reveal(other, in: list, app: app) else { return }
            other.tap()
            let detail = app.scrollViews["message-card-scroll"]
            XCTAssertTrue(detail.staticTexts["Review the studio welcome text"].waitForExistence(timeout: 5),
                          "Selecting another row leaves the message in a split view.")
            showInbox(app)
            guard let list = listContainer(app, containing: row),
                  reveal(row, in: list, app: app) else { return }
        }
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        app.buttons["Chat"].tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        XCTAssertEqual(composer.value as? String, "Keep this file note.")
        XCTAssertFalse(app.buttons["conversation-retry-cleanup"].exists)
        XCTAssertFalse(app.otherElements["conversation-upload-cleanup-status"].exists)
        XCTAssertTrue(app.buttons["Send locally"].isEnabled)
        capture("compact-back-upload-cleanup-retained-draft", app)
    }

    func testNavigationKeepsUnsubmittedUploadCleanupTruthfulAcrossAdaptiveRebuild() {
        // Keep adaptive cleanup coverage on both idioms. The separate sheet test
        // reports the unsupported iPad dismissal/reopen path as an explicit skip.
        checkUploadCleanupAcrossAdaptiveRebuild(
            exerciseSheetLifecycle: UIDevice.current.userInterfaceIdiom != .pad)
    }

    func testUploadChatSheetDismissalAndReopenAfterAdaptiveRebuild() throws {
        guard UIDevice.current.userInterfaceIdiom != .pad else {
            throw XCTSkip("iPad moves Chat into the inline detail panel after rotation; sheet dismissal and button-driven Chat reopening require the iPhone presentation. Adaptive upload cleanup is covered separately on iPad.")
        }
        checkUploadCleanupAcrossAdaptiveRebuild(exerciseSheetLifecycle: true)
    }

    private func checkUploadCleanupAcrossAdaptiveRebuild(exerciseSheetLifecycle: Bool) {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--harklight-ui-diagnostics"]
        app.launch()
        XCTAssertTrue(app.buttons["inbox-settings"].waitForExistence(timeout: 10))
        enterSearch("welcome", in: app)
        let row = app.descendants(matching: .any)["request-row-sample-review-2"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        app.buttons["Chat"].tap()
        let composer = app.textViews["sample-chat-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        XCTAssertEqual(composer.value as? String, "Keep this file note.")
        XCTAssertFalse(app.otherElements["conversation-upload-cleanup-status"].exists)
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        XCTAssertFalse(app.otherElements["conversation-upload-cleanup-status"].exists, "Adaptive reconstruction is not message departure")
        capture("upload-before-message-departure", app)
        XCUIDevice.shared.orientation = .portrait
        // A wide landscape layout may reveal its passive inline panel and
        // dismiss the sheet during rotation. Reopen the button presentation.
        if !app.textViews["sample-chat-composer"].exists { app.buttons["Chat"].tap() }
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        if exerciseSheetLifecycle {
            dismissChatPresentation(app)
            XCTAssertTrue(composer.waitForNonExistence(timeout: 5), app.debugDescription)
        }
        // On iPad, the landscape rebuild moves Chat into the inline detail panel.
        XCUIDevice.shared.orientation = .landscapeLeft
        if isPad { XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription) }
        showInbox(app)
        let other = app.descendants(matching: .any)["request-row-sample-review-0"]
        XCTAssertTrue(other.waitForExistence(timeout: 5))
        guard let otherList = listContainer(app, containing: other) else { return }
        guard reveal(other, in: otherList, app: app) else {
            XCTFail("Cannot test message departure: the other request row could not be revealed.")
            return
        }
        other.tap()
        // In a regular-width split view the sidebar rows expose these titles too,
        // so only the detail card can show that the selection changed.
        let detail = app.scrollViews["message-card-scroll"]
        let departed = detail.staticTexts["Review the studio welcome text"].waitForExistence(timeout: 5)
        recordDiagnostics("after-departure", app)
        XCTAssertTrue(departed, "Selecting another row must change the detail identity before cleanup is assessed")
        showInbox(app)
        guard let originalList = listContainer(app, containing: row) else { return }
        guard reveal(row, in: originalList, app: app) else {
            XCTFail("Cannot test upload cleanup on return: the original request row could not be revealed.")
            return
        }
        row.tap()
        let returned = detail.staticTexts["Review the library welcome text"].waitForExistence(timeout: 5)
        recordDiagnostics("after-return", app)
        XCTAssertTrue(returned, "Returning to the original row must restore its exact detail identity")
        if exerciseSheetLifecycle { app.buttons["Chat"].tap() }
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["conversation-retry-cleanup"].exists)
        recordDiagnostics("after-return-chat", app)
        XCTAssertFalse(app.otherElements["conversation-upload-cleanup-status"].exists)
        XCTAssertEqual(composer.value as? String, "Keep this file note.")
        XCTAssertTrue(app.buttons["Send locally"].isEnabled)
        XCTAssertFalse(app.staticTexts["Not ready · reselect after cleanup"].exists)
        capture("upload-return-draft-ready-to-send", app)
        XCUIDevice.shared.orientation = .portrait
        if !composer.exists { app.buttons["Chat"].tap() }
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        XCTAssertEqual(composer.value as? String, "Keep this file note.")
        XCTAssertTrue(app.buttons["Send locally"].isEnabled)
        capture("upload-cleanup-portrait-retained-draft", app)
    }

    func testRetractedItemKeepsItsSelectedChoiceHistoryAndUnsentDiscussion() {
        // iPad shows its Inbox list beside the detail in landscape.
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        startFromInboxOnLaunch(app)
        app.launch()
        // The iPad Inbox list has no settings button; its mailbox switch is the ready signal.
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCTAssertTrue(workspaceTab("Inbox", in: app).waitForExistence(timeout: 10), app.debugDescription)
        } else {
            XCTAssertTrue(app.buttons["inbox-settings"].waitForExistence(timeout: 10))
        }
        workspaceTab("Inbox", in: app).tap()
        enterSearch("Archive", in: app)
        let retracted = app.buttons["inbox-retracted-section"]
        guard retracted.waitForExistence(timeout: 5) else {
            XCTFail("The retracted message must remain available in its disclosure.\n\(app.debugDescription)")
            return
        }
        retracted.tap()
        let row = app.descendants(matching: .any)["request-row-sample-approval-1"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        XCTAssertTrue(app.staticTexts["Retracted"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["The sender retracted this request. Saved work and its original delivery status are retained; no further answer will be sent."].exists)
        XCTAssertFalse(app.descendants(matching: .any)["request-not-accepted-status"].exists,
                        "An unsent saved draft is not presented as a refused answer.")
        capture("sender-retracted-retained-request", app)
        app.buttons["Chat"].tap()
        // Retraction closes the chat: no composer or Send (chat messaging spec R4),
        // while the unsent discussion stays readable outside a composer.
        XCTAssertTrue(app.staticTexts["Please keep this unsent note."].waitForExistence(timeout: 5),
                      "The unsent discussion stays reachable after retraction.\n\(app.debugDescription)")
        XCTAssertFalse(app.textViews["sample-chat-composer"].exists)
        XCTAssertFalse(app.buttons["Send locally"].exists)
        let savedDraft = app.buttons["conversation-earlier-answer"]
        XCTAssertTrue(savedDraft.waitForExistence(timeout: 5),
                      "The unrelated unsent draft remains available when no answer was refused.")
        savedDraft.tap()
        XCTAssertTrue(app.staticTexts["Saved answer · request retracted. Its original wording and choices are retained."].waitForExistence(timeout: 5))
        let savedChoice = app.buttons.matching(NSPredicate(format: "label == %@", "Archive")).firstMatch
        XCTAssertTrue(savedChoice.exists)
        XCTAssertEqual(savedChoice.value as? String, "Selected")
        capture("sender-retracted-history-and-unsent-note", app)
    }

    func testConversationRevisionFileFactsAndClosureUseTheOrdinaryApp() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        startFromInboxOnLaunch(app)
        func open(_ id: String, search: String, closed: Bool = false) {
            app.terminate()
            app.launch()
            let sidebar = app.buttons["Show Sidebar"]
            if sidebar.exists && sidebar.isHittable { sidebar.tap() }
            XCTAssertTrue(app.buttons["inbox-settings"].waitForExistence(timeout: 10))
            enterSearch(search, in: app)
            let row = app.descendants(matching: .any)["request-row-" + id]
            XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
            row.tap()
            app.buttons["Chat"].tap()
            XCTAssertTrue(app.scrollViews["conversation-history-scroll"].waitForExistence(timeout: 5),
                          app.debugDescription)
            if !closed {
                XCTAssertTrue(app.textViews["sample-chat-composer"].waitForExistence(timeout: 5))
            }
        }
        open("sample-approval-2", search: "Archive")
        XCTAssertTrue(app.staticTexts["Please review the sketches before archiving. The earlier answer draft is retained."].exists)
        capture("conversation-current-revision", app)
        dismissChatPresentation(app)
        openOriginalVersionFromDetail(in: app)
        assertHistoricalQuestionAndSavedAnswer(in: app)
        capture("conversation-archived-answer", app)
        app.buttons["Done"].tap()
        open("sample-information-2", search: "Thursday")
        let history = app.scrollViews["conversation-history-scroll"]
        XCTAssertTrue(history.staticTexts["Example · Agent couldn’t open this file: Fictional unsupported format"].exists,
                      app.debugDescription)
        capture("conversation-distinct-file-facts", app)
        let attachment = history.buttons["conversation-attachment-example.txt"]
        XCTAssertTrue(attachment.isHittable, app.debugDescription)
        attachment.tap()
        XCTAssertTrue(app.staticTexts["Original bytes"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Open file"].exists, "Local examples cannot fetch from a real service")
        capture("conversation-file-metadata", app)
        open("sample-completed-2", search: "journal is ready", closed: true)
        XCTAssertTrue(app.staticTexts["Request cleared"].exists)
        // A closed chat shows its history with no composer or Send (chat messaging spec R4).
        XCTAssertFalse(app.textViews["sample-chat-composer"].exists)
        XCTAssertFalse(app.buttons["Send locally"].exists)
        capture("conversation-explicit-closure", app)
    }

    private func openOriginalVersionFromDetail(in app: XCUIApplication) {
        let versionIndicator = app.descendants(matching: .any)["request-update-fact"]
        XCTAssertTrue(versionIndicator.waitForExistence(timeout: 5), app.debugDescription)
        versionIndicator.tap()
        let originalVersion = app.buttons["Original version"]
        XCTAssertTrue(originalVersion.waitForExistence(timeout: 5), app.debugDescription)
        originalVersion.tap()
        XCTAssertTrue(app.scrollViews["historical-message-version"].waitForExistence(timeout: 5),
                      app.debugDescription)
    }

    private func assertHistoricalQuestionAndSavedAnswer(in app: XCUIApplication) {
        let title = app.staticTexts["historical-version-title"]
        let body = app.staticTexts["historical-version-body"]
        XCTAssertTrue(title.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(title.label.contains("Archive the old"), title.debugDescription)
        XCTAssertFalse(title.label.contains("*"), title.debugDescription)
        XCTAssertTrue(body.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(body.label.contains("earlier sketches"), body.debugDescription)
        XCTAssertTrue(body.label.contains("new collection"), body.debugDescription)
        XCTAssertFalse(body.label.contains("*"), body.debugDescription)

        let savedChoice = app.buttons.matching(NSPredicate(format: "label == %@", "Archive")).firstMatch
        XCTAssertTrue(savedChoice.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(savedChoice.value as? String, "Selected", savedChoice.debugDescription)
        XCTAssertFalse(savedChoice.isEnabled,
                       "An earlier answer remains visible as read-only in its historical version.")
    }

    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func captureInboxColumnState(_ name: String, _ app: XCUIApplication) {
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)

        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.name = "\(name)-accessibility-hierarchy"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
    }

    private func dismissChatPresentation(_ app: XCUIApplication) {
        let composer = app.textViews["sample-chat-composer"]
        let inputSurface = app.otherElements["sample-chat-input-surface"]
        // Choose the actual presentation: dragging inside a native popover
        // scrolls its content and must not be used as a dismissal.
        let history = app.scrollViews["conversation-history-scroll"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(inputSurface.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(history.exists, app.debugDescription)
        let popover = app.popovers.firstMatch
        if popover.exists {
            tapOutside(popover, in: app)
        } else if UIDevice.current.userInterfaceIdiom == .pad {
            let window = app.windows.firstMatch
            let sheetLeft = history.frame.minX
            XCTAssertGreaterThan(sheetLeft, window.frame.minX,
                                 "The centered Chat sheet needs a visible dismissal area.")
            window.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
                .withOffset(CGVector(dx: (sheetLeft - window.frame.minX) / 2,
                                     dy: history.frame.midY - window.frame.minY)).tap()
        } else {
            let start = history.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.03))
            let end = history.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
            start.press(forDuration: 0.1, thenDragTo: end)
        }
        XCTAssertTrue(inputSurface.waitForNonExistence(timeout: 5), app.debugDescription)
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

    private func startFromInboxOnLaunch(_ app: XCUIApplication) {
        // Debug launches with a fixture argument do not restore a message
        // saved by an earlier journey. These cases navigate from the Inbox.
        app.launchArguments.append("--harklight-test-fresh-workspace")
    }

    private func enterSearch(_ query: String, in app: XCUIApplication) {
        let field = workspaceSearchField(in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 5), app.debugDescription)
        let clearText = field.buttons["Clear text"]
        if clearText.exists && clearText.isHittable { clearText.tap() }
        field.tap()
        field.typeText(query + "\n")
    }

    private func showInbox(_ app: XCUIApplication) {
        guard app.scrollViews["message-card-scroll"].exists else { return }
        let searchField = app.searchFields.firstMatch
        let back = workspaceBackButton(in: app)
        if back.exists && back.isHittable {
            back.tap()
        } else {
            let sidebar = app.buttons["Show Sidebar"]
            if sidebar.exists && sidebar.isHittable { sidebar.tap() }
        }
        XCTAssertTrue(workspaceTab("Inbox", in: app).waitForExistence(timeout: 5) ||
                      workspaceTab("Replied", in: app).waitForExistence(timeout: 5) ||
                      searchField.waitForExistence(timeout: 5), app.debugDescription)
    }

    private func listContainer(_ app: XCUIApplication, containing row: XCUIElement) -> XCUIElement? {
        guard !row.identifier.isEmpty else {
            XCTFail("Cannot locate the list for a row without an accessibility identifier.\n\(app.debugDescription)")
            return nil
        }
        // A split-view detail or Settings page can also expose a collection view.
        // Never fall back to an unrelated container when this row is missing.
        let collectionView = app.collectionViews.containing(.any, identifier: row.identifier).firstMatch
        if collectionView.exists { return collectionView }
        let table = app.tables.containing(.any, identifier: row.identifier).firstMatch
        if table.exists { return table }
        let scrollView = app.scrollViews
            .matching(NSPredicate(format: "identifier != %@", "message-card-scroll"))
            .containing(.any, identifier: row.identifier).firstMatch
        if scrollView.exists { return scrollView }
        XCTFail("No list container contains row \(row.identifier).\n\(app.debugDescription)")
        return nil
    }

    /// Scrolls until the whole row clears visible controls above and below
    /// the list. Returns false with a screenshot if it remains blocked.
    private func reveal(_ element: XCUIElement, in scrollView: XCUIElement, app: XCUIApplication) -> Bool {
        guard element.waitForExistence(timeout: 5) else {
            XCTFail("Row does not exist: \(app.debugDescription)")
            return false
        }
        func unobscured() -> Bool {
            let bottom = bottomControlsTop(app, in: scrollView)
            let top = topControlsBottom(app, in: scrollView)
            let frame = element.frame
            return element.isHittable && frame.minY >= top && frame.maxY <= bottom
        }
        for _ in 0..<8 {
            if unobscured() { return true }
            let direction: CGFloat = element.frame.midY < scrollView.frame.midY ? 180 : -180
            let start = scrollView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.1,
                        thenDragTo: start.withOffset(CGVector(dx: 0, dy: direction)),
                        withVelocity: .slow,
                        thenHoldForDuration: 0.3)
        }
        if unobscured() { return true }
        capture("row-outside-list-after-scrolling", app)
        XCTFail("Row stayed outside the unobscured list after scrolling: frame=\(element.frame), hittable=\(element.isHittable), list=\(scrollView.frame)\n\(app.debugDescription)")
        return false
    }

    /// Returns the bottom of visible controls above the list, without treating
    /// the navigation bar's empty background as an obstruction.
    private func topControlsBottom(_ app: XCUIApplication, in scrollView: XCUIElement) -> CGFloat {
        var controls = app.navigationBars.allElementsBoundByIndex.flatMap { navigationBar in
            navigationBar.buttons.allElementsBoundByIndex + navigationBar.searchFields.allElementsBoundByIndex
        }
        controls.append(contentsOf: [
            workspaceTab("Inbox", in: app),
            workspaceTab("Replied", in: app),
        ].filter { $0.exists && $0.frame.minY <= scrollView.frame.midY })
        let searchField = app.searchFields.firstMatch
        if searchField.exists && searchField.frame.minY <= scrollView.frame.midY {
            controls.append(searchField)
        }
        let controlBottom = controls
            .filter { $0.exists && $0.frame.minY <= scrollView.frame.midY && $0.frame.intersects(scrollView.frame) }
            .map { $0.frame.maxY }
            .max() ?? scrollView.frame.minY
        return max(scrollView.frame.minY, controlBottom)
    }

    private func bottomControlsTop(_ app: XCUIApplication, in scrollView: XCUIElement) -> CGFloat {
        // iPad can put workspace tabs at the top while other controls remain at
        // the bottom. Inspect every tab, toolbar button and search field rather
        // than treating top-positioned Inbox/Replied tabs as proof of no footer.
        let controls = app.tabBars.buttons.allElementsBoundByIndex
            + app.toolbars.buttons.allElementsBoundByIndex
            + app.searchFields.allElementsBoundByIndex
            + [workspaceTab("Inbox", in: app), workspaceTab("Replied", in: app)]
        let listFrame = scrollView.frame
        let controlTop = controls.filter { control in
            guard control.exists else { return false }
            let frame = control.frame
            return !frame.isEmpty && frame.intersects(app.windows.firstMatch.frame)
                && frame.maxY > listFrame.midY
                && frame.minX < listFrame.maxX && frame.maxX > listFrame.minX
        }.map { $0.frame.minY }.min() ?? listFrame.maxY
        return min(listFrame.maxY, controlTop)
    }
}


@MainActor
final class FocusURLFeedUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    func testRemoteShowDismissesSafariAndShowsTheRequestedMessageOrChat() {
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCUIDevice.shared.orientation = .landscapeLeft
        }
        let app = launchFeedHost(additionalArguments: ["--focus-message-shows"])
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }

        let older = app.buttons.matching(NSPredicate(
            format: "identifier == 'request-heading' AND label CONTAINS %@", "Older priority message")).firstMatch
        let newer = app.buttons.matching(NSPredicate(
            format: "identifier == 'request-heading' AND label CONTAINS %@", "Newest posted message")).firstMatch
        let address = safariAddress("example.com", in: app)
        let chat = app.scrollViews["conversation-history-scroll"].firstMatch

        sendShow("older-message")
        XCTAssertTrue(older.waitForExistence(timeout: 10), app.debugDescription)
        sendShow("web")
        XCTAssertTrue(address.waitForExistence(timeout: 10), app.debugDescription)
        sendShow("newer-message")
        XCTAssertTrue(address.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(newer.waitForExistence(timeout: 5), app.debugDescription)

        sendShow("web")
        XCTAssertTrue(address.waitForExistence(timeout: 10), app.debugDescription)
        sendShow("newer-chat")
        XCTAssertTrue(address.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(chat.waitForExistence(timeout: 5), app.debugDescription)

        sendShow("newer-message")
        XCTAssertTrue(chat.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(newer.waitForExistence(timeout: 5), app.debugDescription)
    }

    func testRemoteThreadShowDismissesSafariAndRevealsTheAddressedRow() {
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCUIDevice.shared.orientation = .landscapeLeft
        }
        let app = launchFeedHost(additionalArguments: ["--focus-thread-shows"])
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }

        let address = safariAddress("example.com", in: app)
        sendShow("web")
        XCTAssertTrue(address.waitForExistence(timeout: 10), app.debugDescription)
        sendShow("older-thread")
        XCTAssertTrue(address.waitForNonExistence(timeout: 5), app.debugDescription)

        let thread = app.collectionViews["inbox-thread-list"].firstMatch
        let addressedRow = thread.descendants(matching: .any)["request-row-thread-first"].firstMatch
        XCTAssertTrue(addressedRow.wait(for: \.isHittable, toEqual: true, timeout: 10), app.debugDescription)
        XCTAssertTrue(addressedRow.isSelected, thread.debugDescription)

        sendShow("standalone-thread")
        let standaloneHeading = app.buttons.matching(NSPredicate(
            format: "identifier == 'request-heading' AND label CONTAINS %@", "Inbox message 1")).firstMatch
        XCTAssertTrue(standaloneHeading.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        XCTAssertTrue(thread.waitForNonExistence(timeout: 5), app.debugDescription)
    }

    func testRemoteThreadShowRevealsHiddenWidePhoneSidebar() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Requires a wide landscape iPhone.")
        let app = launchFeedHost(additionalArguments: ["--focus-thread-shows"])
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }

        sendShow("standalone-thread")
        let heading = app.buttons.matching(NSPredicate(
            format: "identifier == 'request-heading' AND label CONTAINS %@", "Inbox message 1")).firstMatch
        XCTAssertTrue(heading.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        XCUIDevice.shared.orientation = .landscapeLeft

        let showSidebar = app.buttons["Show Sidebar"].firstMatch
        let hideSidebar = app.buttons["Hide Sidebar"].firstMatch
        let splitReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            showSidebar.isHittable || hideSidebar.isHittable
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [splitReady], timeout: 10), .completed, app.debugDescription)
        if hideSidebar.isHittable { hideSidebar.tap() }
        XCTAssertTrue(showSidebar.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)

        let thread = app.collectionViews["inbox-thread-list"].firstMatch
        XCTAssertFalse(thread.isHittable, app.debugDescription)
        sendShow("older-thread")

        let row = thread.descendants(matching: .any)["request-row-thread-first"].firstMatch
        XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 10), app.debugDescription)
        XCTAssertTrue(row.isSelected, thread.debugDescription)
    }

    func testWebShowWaitsWhileTypingAndReplacesTheOpenSafariPage() {
        let app = launchFeedHost()
        let field = typeInitialSearch(in: app)
        sendShow("web")
        let address = app.buttons["URL"]
        XCTAssertFalse(address.waitForExistence(timeout: 1), "The URL must wait while the editor is active.")
        XCTAssertTrue(safariAddress("example.com", in: app).waitForExistence(timeout: 10), app.debugDescription)
        sendShow("replacement")
        XCTAssertTrue(safariAddress("example.org", in: app).waitForExistence(timeout: 10), app.debugDescription)

        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Focus URL in Safari"
        capture.lifetime = .keepAlways
        add(capture)
        let done = app.buttons.matching(NSPredicate(format: "identifier IN %@", ["Done", "Close"])).firstMatch
        XCTAssertTrue(done.exists, app.debugDescription)
        done.tap()
        XCTAssertTrue(address.waitForNonExistence(timeout: 5), "One tap must dismiss the only Safari sheet.")
        typeIntoPreservedSearch(field)
    }

    func testSwipingDownTheSafariSheetRestoresEditableSearch() {
        let app = launchFeedHost()
        let field = typeInitialSearch(in: app)
        sendShow("web")
        let address = safariAddress("example.com", in: app)
        XCTAssertTrue(address.waitForExistence(timeout: 10), app.debugDescription)

        let grabber = app.buttons["Sheet Grabber"].firstMatch
        XCTAssertTrue(grabber.isHittable, app.debugDescription)
        let start = grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let belowSheet = start.withOffset(CGVector(dx: 0, dy: app.frame.height * 0.60))
        start.press(forDuration: 0.05, thenDragTo: belowSheet)
        XCTAssertTrue(address.waitForNonExistence(timeout: 5), "The swipe must dismiss the Safari sheet.")
        typeIntoPreservedSearch(field)
    }

    func testNonWebShowOpensSystemSettings() {
        _ = launchFeedHost()
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        XCTAssertNotEqual(settings.state, .runningForeground)
        sendShow("system")
        XCTAssertTrue(settings.wait(for: .runningForeground, timeout: 10))
    }

    private func typeInitialSearch(in app: XCUIApplication) -> XCUIElement {
        let field = workspaceSearchField(in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("garden")
        return field
    }

    private func typeIntoPreservedSearch(_ field: XCUIElement) {
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "garden")
        field.tap()
        field.typeText(" beds")
        XCTAssertEqual(field.value as? String, "garden beds")
    }

    private func safariAddress(_ domain: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(
            format: "identifier == 'URL' AND value CONTAINS[c] %@", domain)).firstMatch
    }

    private func sendShow(_ event: String) {
        let name = CFNotificationName(rawValue: "co.clicketyclacks.harklight-test.focus-url.\(event)" as CFString)
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), name, nil, nil, true)
    }

    private func launchFeedHost(additionalArguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--focus-url-feed"] + additionalArguments
        app.launch()
        XCTAssertTrue(workspaceTab("Inbox", in: app).waitForExistence(timeout: 10), app.debugDescription)
        return app
    }
}
