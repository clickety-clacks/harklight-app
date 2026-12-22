import UIKit
import XCTest

/// Uses the normal app on the second approved disposable device. The two
/// requests are reserved by the isolated server custodian; no fixtures are
/// injected and the first device's queued answer is never submitted here.
@MainActor
final class TwoDeviceServerCacheUITests: XCTestCase {
    private let observationTimeout: TimeInterval = 30

    func testBothRowSwipesThenSeen() throws {
        let message = try configuredMessage("SEEN")
        let app = launchEnrolledApp()
        defer { collectJournal(app) }
        let row = try findMessage(message, in: app)
        for left in [true, false] {
            let edge = left ? "left" : "right"
            snapshot("before-" + edge + "-swipe", app)
            if left { row.swipeLeft() } else { row.swipeRight() }
            snapshot("after-" + edge + "-swipe", app)
            let action = app.buttons["inbox-mark-seen"]
            guard action.waitForExistence(timeout: 5), action.isEnabled, action.isHittable else {
                throw Failure.missing(edge + " Seen menu")
            }
            // Closing the revealed menu consumes a row tap. Navigation is a
            // separate tap after the menu actually disappears.
            try tap(row, stage: edge + "-dismiss-menu", in: app)
            let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: action)
            guard XCTWaiter.wait(for: [closed], timeout: 5) == .completed else {
                throw Failure.missing(edge + " menu dismissal")
            }
        }
        try openMessage(message, in: app)
        let acknowledges = app.buttons["request-seen-action"].label.contains("Acknowledg")
        try tap(app.buttons["request-seen-action"], stage: "seen-submit", in: app)
        try openRepliedMessage(message, in: app)
        guard waitForCompletedSeen(in: app, acknowledges: acknowledges, timeout: observationTimeout) else {
            snapshot("seen-unconfirmed", app)
            throw Failure.missing("server-confirmed Seen")
        }
        snapshot("seen-confirmed", app)
    }

    func testReplyThroughVisibleSend() throws {
        let message = try configuredMessage("REPLY")
        guard let reply = ProcessInfo.processInfo.environment["HARKLIGHT_DIAGNOSTIC_REPLY_TEXT"], !reply.isEmpty else {
            throw Failure.missing("synthetic reply configuration")
        }
        let app = launchEnrolledApp()
        defer { collectJournal(app) }
        try openMessage(message, in: app)
        try tap(app.buttons["Reply"], stage: "reply-choice", in: app)
        let editor = app.textViews["request-compatibility-reply-response"]
        try tap(editor, stage: "reply-editor", in: app)
        editor.typeText(reply)
        attach(reply, named: "synthetic-reply-for-server-correlation")
        try tap(app.buttons["request-finish"], stage: "reply-send", in: app)
        try openRepliedMessage(message, in: app)
        guard app.descendants(matching: .any)["request-answered"].firstMatch
                .waitForExistence(timeout: observationTimeout), app.staticTexts[reply].exists else {
            snapshot("reply-unconfirmed", app)
            throw Failure.missing("server-confirmed exact reply")
        }
        snapshot("reply-confirmed", app)
    }

    func testPreUpgradeMessagesAndHistoryRemainVisible() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["HARKLIGHT_HISTORY_RELEASE_CHECK"] == "1" else {
            throw XCTSkip("Requires preserved enrollment and messages seeded before an isolated upgrade.")
        }

        let unanswered = try configuredMessage("HISTORY_UNANSWERED")
        let answered = try configuredMessage("HISTORY_ANSWERED")
        let discussed = try configuredMessage("HISTORY_DISCUSSED")
        guard let answer = environment["HARKLIGHT_HISTORY_ANSWER"], !answer.isEmpty,
              let discussion = environment["HARKLIGHT_HISTORY_DISCUSSION"], !discussion.isEmpty,
              let entryID = environment["HARKLIGHT_HISTORY_DISCUSSION_ENTRY"], !entryID.isEmpty else {
            throw Failure.missing("expected pre-upgrade answer and discussion")
        }

        // Launch the already enrolled account without sample or diagnostic overrides.
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
        for launch in 1...2 {
            app.launch()
            try openMessage(unanswered, in: app, tab: "Inbox")
            try openMessage(answered, in: app, tab: "Replied")
            XCTAssertTrue(app.descendants(matching: .any)["request-answered"].firstMatch
                .waitForExistence(timeout: observationTimeout))
            let displayedAnswer = app.staticTexts["request-account-answer"]
            XCTAssertTrue(displayedAnswer.waitForExistence(timeout: observationTimeout))
            XCTAssertEqual(displayedAnswer.label, answer)

            try openMessage(discussed, in: app, tab: "Inbox")
            try tap(app.buttons["Chat"], stage: "open-pre-upgrade-discussion", in: app)
            XCTAssertTrue(app.descendants(matching: .any)["conversation-turn-" + entryID].firstMatch
                .waitForExistence(timeout: observationTimeout))
            XCTAssertTrue(app.staticTexts[discussion].waitForExistence(timeout: observationTimeout))
            attach("Launch \(launch): \(unanswered.id) Inbox; \(answered.id) Replied with answer; \(discussed.id) Inbox with Chat",
                   named: "matched-pre-upgrade-items")
            app.terminate()
        }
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
            if environment["HARKLIGHT_HISTORY_RELEASE_CHECK"] == "1" {
                throw Failure.missing("explicit isolated-server/account/device custody")
            }
            throw XCTSkip("Requires explicit isolated-server/account/device custody; no default account is used.")
        }
        func required(_ suffix: String) throws -> String {
            guard let value = environment["HARKLIGHT_DIAGNOSTIC_\(name)_\(suffix)"],
                  !value.isEmpty else { throw Failure.missing("\(name)_\(suffix) configuration") }
            return value
        }
        continueAfterFailure = false
        return try Message(id: required("ID"), title: required("TITLE"))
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

    private func findMessage(_ message: Message, in app: XCUIApplication, tab: String? = nil) throws -> XCUIElement {
        let back = workspaceBackButton(in: app)
        if back.exists && back.isHittable { back.tap() }
        leaveWorkspaceSearch(in: app)
        let row = app.descendants(matching: .any)["request-row-" + message.id].firstMatch
        if UIDevice.current.userInterfaceIdiom == .pad, let tab,
           ProcessInfo.processInfo.environment["HARKLIGHT_HISTORY_RELEASE_CHECK"] == "1" {
            try tap(workspaceTab(tab, in: app), stage: "select-" + tab, in: app)
            if row.waitForExistence(timeout: 5), row.isHittable { return row }
        } else {
            if !inboxTopBarSettingsControl(in: app).exists {
                try tap(workspaceTab("Inbox", in: app), stage: "expand-inbox", in: app)
            }
            guard waitForInboxToolbar(in: app, timeout: observationTimeout) else {
                // Enrollment is separate and this check never resets an account.
                throw Failure.missing("accepted signed-in inbox")
            }
            if let tab {
                try tap(workspaceTab(tab, in: app), stage: "select-" + tab, in: app)
            }
        }
        let search = workspaceSearchField(in: app)
        try tap(search, stage: "search", in: app)
        let clear = search.buttons["Clear text"]
        if clear.exists { clear.tap() }
        search.typeText(message.title + "\n")
        guard row.waitForExistence(timeout: observationTimeout), row.isHittable else {
            snapshot("message-unavailable", app)
            throw Failure.missing("configured ordinary row")
        }
        return row
    }

    private func openMessage(_ message: Message, in app: XCUIApplication, tab: String? = nil) throws {
        let row = try findMessage(message, in: app, tab: tab)
        // The disposable messages have plain bodies without links; the row's
        // combined accessibility element is the actual navigation target.
        try tap(row, stage: "open-message", in: app)
        guard app.scrollViews["message-card-scroll"].waitForExistence(timeout: 5) else {
            snapshot("detail-unavailable", app)
            throw Failure.missing("message-card-scroll")
        }
        snapshot("detail-open", app)
    }

    private func openRepliedMessage(_ message: Message, in app: XCUIApplication) throws {
        let back = workspaceBackButton(in: app)
        if back.exists && back.isHittable { back.tap() }
        leaveWorkspaceSearch(in: app)
        try tap(workspaceTab("Inbox", in: app), stage: "expand-inbox", in: app)
        try tap(workspaceTab("Replied", in: app), stage: "replied-tab", in: app)
        try openMessage(message, in: app)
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
                           "request-action-error", "request-action-unavailable",
                           "conversation-ui-diagnostics", "conversation-history-diagnostics"] {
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
            print("DIAGNOSTIC_OBSERVATION_LIMIT settings_unreachable")
            return
        }
        openInboxSettings(in: app)
        let share = app.buttons["client-diagnostics-share"]
        guard share.waitForExistence(timeout: 5), share.isHittable else {
            snapshot("journal-unavailable", app)
            print("DIAGNOSTIC_OBSERVATION_LIMIT journal_unavailable")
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
            print("DIAGNOSTIC_OBSERVATION_LIMIT complete_journal_copy_unavailable")
            return
        }
        let previousChange = UIPasteboard.general.changeCount
        copy.tap()
        guard UIPasteboard.general.changeCount != previousChange,
              let journal = UIPasteboard.general.string,
              journal.hasPrefix("Harklight client diagnostics"), journal.contains("format_version=1") else {
            print("DIAGNOSTIC_OBSERVATION_LIMIT copied_journal_inaccessible")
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
