import UIKit
import XCTest

/// Opt-in diagnosis against an already enrolled disposable account on a real
/// isolated server. Enrollment and server cleanup belong to the fixture owner.
/// No invitations, credentials, sample launches or protocol doubles enter here.
@MainActor
final class IsolatedRelayActionUITests: XCTestCase {
    private let observationTimeout: TimeInterval = 30

    func testLeftSwipeThenBodySeen() throws {
        try exerciseSeen(edge: "LEFT", swipeLeft: true, control: "request-seen-action")
    }

    func testRightSwipeThenToolbarSeen() throws {
        try exerciseSeen(edge: "RIGHT", swipeLeft: false, control: "request-finish-seen")
    }

    func testReplyThroughVisibleSendControl() throws {
        let message = try configuredMessage("REPLY")
        let app = launchEnrolledApp()
        defer { collectJournal(app) }
        try openMessage(message, in: app)
        let choice = app.buttons["Reply"]
        try tap(choice, stage: "reply-choice", in: app)
        let editor = app.textViews["request-compatibility-reply-response"]
        try tap(editor, stage: "reply-editor", in: app)
        let reply = "Isolated UI diagnostic reply " + UUID().uuidString.lowercased()
        editor.typeText(reply)
        attach(reply, named: "synthetic-reply-for-server-correlation")
        snapshot("reply-draft", app)
        try tap(app.buttons["request-finish"], stage: "reply-send", in: app)
        try openRepliedMessage(message, in: app)
        let confirmation = app.descendants(matching: .any)["request-answered"].firstMatch
        // The app can show pending intent before the server accepts it. Only
        // its actual confirmation card and exact answer count as UI success.
        guard confirmation.waitForExistence(timeout: observationTimeout) else {
            snapshot("reply-unconfirmed", app)
            throw Failure.missing("request-answered")
        }
        XCTAssertTrue(app.staticTexts[reply].exists,
                      "The confirmed reply must retain the exact submitted text.")
        snapshot("reply-confirmed", app)
    }

    func testSupersedesOpensReadOnlyPredecessorAndPreservesReplacementChat() throws {
        let replacement = try configuredMessage("SUPERSEDES")
        let originalID = try XCTUnwrap(ProcessInfo.processInfo.environment["HARKLIGHT_SUPERSEDES_ORIGINAL_ID"])
        let app = launchEnrolledApp()
        try openMessage(replacement, in: app)
        let link = app.buttons["request-supersedes-" + originalID]
        let detail = app.scrollViews["message-card-scroll"]
        for _ in 0..<4 where !link.isHittable { detail.swipeUp() }
        try tap(link, stage: "supersedes-link", in: app)
        let heading = app.buttons["request-heading"]
        let earlierHeading = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", "Supersedes Fixture Predecessor"),
            object: heading)
        XCTAssertEqual(XCTWaiter.wait(for: [earlierHeading], timeout: 10), .completed)
        try tap(app.buttons["Chat"], stage: "predecessor-chat", in: app)
        let oldReply = app.staticTexts["Predecessor fixture reply"]
        XCTAssertTrue(oldReply.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Predecessor fixture question"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["conversation-read-only-reason"].firstMatch.exists)
        XCTAssertFalse(app.textViews["sample-chat-composer"].exists)
        XCTAssertFalse(app.staticTexts["Replacement fixture question"].exists)
        snapshot("predecessor-chat-read-only", app)
        app.terminate()

        let reopened = launchEnrolledApp()
        try openMessage(replacement, in: reopened)
        try tap(reopened.buttons["Chat"], stage: "replacement-chat", in: reopened)
        XCTAssertTrue(reopened.staticTexts["Replacement fixture question"].waitForExistence(timeout: 10))
        XCTAssertFalse(reopened.staticTexts["Predecessor fixture reply"].exists)
        let composer = reopened.textViews["sample-chat-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        XCTAssertTrue(composer.isEnabled)
        snapshot("replacement-chat-writable", reopened)
    }

    func testDeclaredProcessNoticeShowsItsSenderAndKeepsSeenWithoutChat() throws {
        let message = try configuredMessage("PROCESS")
        let sender = try configuredValue("PROCESS_SENDER")
        let app = launchEnrolledApp()
        try openMessage(message, in: app, requireSettings: false)
        let detail = app.scrollViews["message-card-scroll"]
        XCTAssertTrue(detail.staticTexts["automated-notice-sender-kind"].waitForExistence(timeout: 5))
        XCTAssertTrue(detail.staticTexts[sender].exists)
        XCTAssertFalse(app.buttons["Chat"].exists)
        XCTAssertFalse(app.popovers.firstMatch.exists)
        XCTAssertFalse(app.textViews["sample-chat-composer"].exists)
        snapshot("process-identity-and-no-chat", app)

        let seen = app.buttons["request-seen-action"].firstMatch
        // An already-answered synthetic message shows its result without the action.
        let acknowledges = seen.exists ? seen.label.contains("Acknowledg")
            : app.descendants(matching: .any)["request-seen-confirmation"].firstMatch.exists
        if seen.exists && seen.isEnabled {
            try tap(seen, stage: "process-seen", in: app)
            try openRepliedMessage(message, in: app, requireSettings: false)
        }
        XCTAssertTrue(waitForCompletedSeen(in: app, acknowledges: acknowledges, timeout: observationTimeout),
                      "The synthetic account must have a confirmed Seen.")
        XCTAssertFalse(app.buttons["Chat"].exists)
        snapshot("confirmed-process-seen", app)
    }

    func testLegacySessionlessNoticeRemainsUnclassifiedAndKeepsSeen() throws {
        let message = try configuredMessage("LEGACY_NOTICE")
        let app = launchEnrolledApp()
        try openMessage(message, in: app, requireSettings: false)
        XCTAssertFalse(app.staticTexts["automated-notice-sender-kind"].exists)

        try tap(app.buttons["Chat"].firstMatch, stage: "legacy-notice-chat", in: app)
        let noChat = app.descendants(matching: .any)["conversation-no-chat-empty-state"].firstMatch
        XCTAssertTrue(noChat.waitForExistence(timeout: observationTimeout))
        XCTAssertFalse(app.textViews["sample-chat-composer"].exists)
        XCTAssertFalse(app.buttons["sample-chat-send"].exists)
        try tap(app.buttons["conversation-close"], stage: "legacy-notice-close-chat", in: app)

        let seen = app.buttons["request-seen-action"].firstMatch
        // An already-answered synthetic message shows its result without the action.
        let acknowledges = seen.exists ? seen.label.contains("Acknowledg")
            : app.descendants(matching: .any)["request-seen-confirmation"].firstMatch.exists
        if seen.exists && seen.isEnabled {
            try tap(seen, stage: "legacy-notice-seen", in: app)
            try openRepliedMessage(message, in: app, requireSettings: false)
        }
        XCTAssertTrue(waitForCompletedSeen(in: app, acknowledges: acknowledges, timeout: observationTimeout))
        snapshot("confirmed-legacy-notice-seen", app)
    }

    func testRouteEnabledAgentConversationSendsAndReopensTheCorrelatedReply() throws {
        let message = try configuredMessage("AGENT_CHAT")
        let personText = try configuredValue("AGENT_CHAT_TEXT")
        let originReply = try configuredValue("AGENT_CHAT_EXPECTED_REPLY")
        let app = launchEnrolledApp()
        try openMessage(message, in: app, requireSettings: false)
        try tap(app.buttons["Chat"].firstMatch, stage: "agent-chat", in: app)
        let composer = app.textViews["sample-chat-composer"].firstMatch
        try tap(composer, stage: "agent-composer", in: app)
        composer.typeText(personText)
        let send = app.buttons["sample-chat-send"].firstMatch
        try tap(send, stage: "agent-send", in: app)
        let history = app.scrollViews["conversation-history-scroll"].firstMatch
        XCTAssertTrue(history.staticTexts[originReply].waitForExistence(timeout: observationTimeout))
        XCTAssertTrue(history.staticTexts[personText].exists)
        snapshot("agent-correlated-reply", app)

        app.terminate()
        app.launch()
        try openMessage(message, in: app, requireSettings: false)
        try tap(app.buttons["Chat"].firstMatch, stage: "agent-reopen-chat", in: app)
        XCTAssertTrue(history.staticTexts[originReply].waitForExistence(timeout: observationTimeout))
        XCTAssertTrue(history.staticTexts[personText].exists)
        snapshot("agent-reopened-saved-reply", app)
    }

    private func exerciseSeen(edge: String, swipeLeft: Bool, control: String) throws {
        let message = try configuredMessage(edge)
        let app = launchEnrolledApp()
        defer { collectJournal(app) }
        let row = try findMessage(message, in: app)
        snapshot("before-\(edge)-swipe", app)
        if swipeLeft { row.swipeLeft() } else { row.swipeRight() }
        snapshot("after-\(edge)-swipe", app)
        let action = app.buttons["inbox-mark-seen"]
        let revealed = action.waitForExistence(timeout: 5)
        // Continue to the independent detail tap if the menu failed: otherwise
        // a swipe failure would prevent observing the reported Seen no-op.
        XCTAssertTrue(revealed, "The \(edge) row swipe must reveal Seen.")
        XCTAssertTrue(row.exists, "Revealing a menu must not submit Seen.")
        if revealed {
            try tap(row, stage: "dismiss-swipe-menu", in: app)
            let closed = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "exists == false"), object: action)
            guard XCTWaiter.wait(for: [closed], timeout: 5) == .completed else {
                throw Failure.missing("swipe menu dismissal")
            }
        }
        try openMessage(message, in: app)
        let acknowledges = app.buttons[control].label.contains("Acknowledg")
        try tap(app.buttons[control], stage: "\(edge)-seen-tap", in: app)
        try openRepliedMessage(message, in: app)
        XCTAssertTrue(waitForCompletedSeen(in: app, acknowledges: acknowledges, timeout: observationTimeout),
                      "Pending or locally selected Seen is not a confirmed response.")
        snapshot("\(edge)-seen-result", app)
    }

    /// The open detail shows a completed answer: the Acknowledged card when
    /// the Server splits Acknowledged from Seen, otherwise no Seen control and
    /// no Seen mark at all. A pending Seen keeps its sending control.
    private func waitForCompletedSeen(in app: XCUIApplication, acknowledges: Bool,
                                      timeout: TimeInterval) -> Bool {
        let completed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let card = app.descendants(matching: .any)["request-seen-confirmation"].firstMatch
            if acknowledges { return card.exists && card.staticTexts["Acknowledged"].exists }
            return app.scrollViews["message-card-scroll"].exists && !card.exists &&
                !app.descendants(matching: .any)["informational-seen-status"].firstMatch.exists &&
                !app.buttons["request-seen-action"].exists && !app.buttons["request-finish-seen"].exists
        }, object: nil)
        return XCTWaiter.wait(for: [completed], timeout: timeout) == .completed
    }

    private struct Message {
        let id: String
        let title: String
    }

    private enum Failure: Error { case missing(String) }

    private func configuredMessage(_ name: String) throws -> Message {
        let environment = ProcessInfo.processInfo.environment
        guard environment["HARKLIGHT_ISOLATED_UI_DIAGNOSTIC"] == "1" else {
            throw XCTSkip("Requires explicit isolated-server/account/device custody; no default account is used.")
        }
        continueAfterFailure = true
        return try Message(id: configuredValue(name + "_ID"), title: configuredValue(name + "_TITLE"))
    }

    private func configuredValue(_ name: String) throws -> String {
        guard let value = ProcessInfo.processInfo.environment["HARKLIGHT_DIAGNOSTIC_" + name],
              !value.isEmpty else { throw Failure.missing(name + " configuration") }
        return value
    }

    private func launchEnrolledApp() -> XCUIApplication {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        // This flag exposes existing navigation/refresh observations only. It
        // neither replaces enrollment nor supplies sample/server responses.
        app.launchArguments = ["--harklight-ui-diagnostics"]
        app.launch()
        return app
    }

    private func findMessage(_ message: Message, in app: XCUIApplication,
                             requireSettings: Bool = true) throws -> XCUIElement {
        let back = workspaceBackButton(in: app)
        if back.exists && back.isHittable { back.tap() }
        leaveWorkspaceSearch(in: app)
        if requireSettings && !inboxTopBarSettingsControl(in: app).exists {
            try tap(workspaceTab("Inbox", in: app), stage: "expand-inbox", in: app)
        }
        guard !requireSettings || waitForInboxToolbar(in: app, timeout: observationTimeout) else {
            // Do not capture an enrollment screen: invitation custody is
            // separate, and the diagnostic never enrolls or resets an account.
            throw Failure.missing("accepted signed-in inbox")
        }
        let search = workspaceSearchField(in: app)
        try tap(search, stage: "search", in: app)
        let clear = search.buttons["Clear text"]
        if clear.exists { clear.tap() }
        search.typeText(message.title + "\n")
        let row = app.descendants(matching: .any)["request-row-" + message.id].firstMatch
        guard row.waitForExistence(timeout: observationTimeout), row.isHittable else {
            snapshot("message-unavailable", app)
            throw Failure.missing("configured ordinary row")
        }
        return row
    }

    private func openMessage(_ message: Message, in app: XCUIApplication,
                             requireSettings: Bool = true) throws {
        let row = try findMessage(message, in: app, requireSettings: requireSettings)
        // The disposable messages have plain bodies without links; the row's
        // combined accessibility element is the actual navigation target.
        try tap(row, stage: "open-message", in: app)
        guard app.scrollViews["message-card-scroll"].waitForExistence(timeout: 5) else {
            snapshot("detail-unavailable", app)
            throw Failure.missing("message-card-scroll")
        }
        snapshot("detail-open", app)
    }

    private func openRepliedMessage(_ message: Message, in app: XCUIApplication,
                                    requireSettings: Bool = true) throws {
        let back = workspaceBackButton(in: app)
        if back.exists && back.isHittable { back.tap() }
        leaveWorkspaceSearch(in: app)
        try tap(workspaceTab("Inbox", in: app), stage: "expand-inbox", in: app)
        try tap(workspaceTab("Replied", in: app), stage: "replied-tab", in: app)
        try openMessage(message, in: app, requireSettings: requireSettings)
    }

    private func tap(_ element: XCUIElement, stage: String, in app: XCUIApplication) throws {
        snapshot(stage + "-before", app)
        guard element.waitForExistence(timeout: 5), element.isEnabled, element.isHittable else {
            snapshot(stage + "-unavailable", app)
            throw Failure.missing(stage)
        }
        element.tap()
        snapshot(stage + "-after", app)
    }

    private func snapshot(_ stage: String, _ app: XCUIApplication) {
        // Capture before navigating to diagnostics: that navigation can change
        // focus, layout and refresh timing. Only disposable content is allowed.
        var lines = ["time=\(ISO8601DateFormatter().string(from: Date())) stage=\(stage)"]
        for identifier in ["inbox-refreshing-badge", "inbox-status-unrefreshed",
                           "inbox-warning-message", "request-seen-action", "request-finish-seen",
                           "request-finish", "inbox-mark-seen", "inbox-no-comment",
                           "inbox-list-diagnostics", "request-delivery-warning",
                           "request-action-error", "request-action-unavailable"] {
            let element = app.descendants(matching: .any)[identifier].firstMatch
            lines.append("\(identifier): exists=\(element.exists)" + (element.exists
                ? " enabled=\(element.isEnabled) hittable=\(element.isHittable) label=\(element.label)" : ""))
        }
        attach(lines.joined(separator: "\n") + "\n" + app.debugDescription, named: stage)
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = stage
        image.lifetime = .keepAlways
        add(image)
    }

    private func collectJournal(_ app: XCUIApplication) {
        guard inboxTopBarSettingsControl(in: app).exists else { return }
        snapshot("before-diagnostics-navigation", app)
        if app.alerts["Connection needs attention"].exists {
            app.alerts["Connection needs attention"].buttons["Dismiss"].tap()
        }
        let back = workspaceBackButton(in: app)
        if back.exists && back.isHittable { back.tap() }
        // Settings, or the More that holds it in the iPad sidebar.
        guard inboxTopBarSettingsControl(in: app).isHittable else {
            XCTFail("Diagnostics settings unreachable; preserve the pre-navigation evidence.")
            return
        }
        openInboxSettings(in: app)
        let share = app.buttons["client-diagnostics-share"]
        guard share.waitForExistence(timeout: 5), share.isHittable else {
            snapshot("journal-unavailable", app)
            XCTFail("Retained client journal unavailable; replay boundary remains unproved.")
            return
        }
        share.tap()
        let preview = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@", "Harklight client diagnostics")).firstMatch
        if preview.waitForExistence(timeout: 5) {
            attach(preview.label, named: "journal-share-preview-may-be-truncated")
        }
        let copy = app.cells["Copy"]
        guard copy.waitForExistence(timeout: 5), copy.isHittable else {
            XCTFail("Cannot copy complete safe diagnostic journal; preview is not complete evidence.")
            return
        }
        let previousChange = UIPasteboard.general.changeCount
        copy.tap()
        guard UIPasteboard.general.changeCount != previousChange,
              let journal = UIPasteboard.general.string,
              journal.hasPrefix("Harklight client diagnostics"), journal.contains("format_version=1") else {
            XCTFail("Copied diagnostic journal inaccessible; do not read or attach unrelated clipboard data.")
            return
        }
        attach(journal, named: "client-journal-replay-ack-operation-boundaries")
    }

    private func attach(_ text: String, named name: String) {
        let attachment = XCTAttachment(string: text)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
