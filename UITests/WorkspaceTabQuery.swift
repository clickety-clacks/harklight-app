import XCTest

@MainActor
func workspaceTab(_ title: String, in app: XCUIApplication) -> XCUIElement {
    // Inbox and Replied are segments of the list's own switch.
    let segment = app.segmentedControls["inbox-mailbox-picker"].buttons[title]
    if segment.exists { return segment }
    return app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title)).firstMatch
}

/// The native split may start with its sidebar hidden (iPad portrait, wide
/// iPhone landscape) behind a "Show Sidebar" control. Opens it when hidden and
/// waits for the Inbox list column; where the list already shows (compact
/// iPhone portrait) nothing is tapped. Call it where the list is expected:
/// after launch, or when a message closed and the split hid its sidebar again.
@MainActor
func revealInboxIfHidden(in app: XCUIApplication,
                         file: StaticString = #filePath, line: UInt = #line) {
    // A collapsed split is one stack with no sidebar to reveal; the list may
    // be covered by search or a pushed page there, which callers handle.
    let split = app.descendants(matching: .any)["inbox-split-presentation"].firstMatch
    if split.exists, split.value as? String == "presentation=compact" { return }
    // The mailbox picker lives in the list column's own bottom bar, so it is
    // present only while that column is; the detail can hold lists of its own.
    let picker = app.segmentedControls.matching(NSPredicate(
        format: "identifier IN %@", ["inbox-mailbox-picker", "inbox-mailbox-picker-icons"])).firstMatch
    let showSidebar = app.buttons.matching(identifier: "Show Sidebar")
    let hideSidebar = app.buttons.matching(identifier: "Hide Sidebar")
    let window = app.windows.firstMatch
    // The Inbox list's own top bar holds Settings, or the More overflow that
    // folds it (the iPad sidebar). The overlay panel shows no mailbox picker,
    // so this bar is the Inbox's evidence there.
    let inboxBar = app.navigationBars["Harklight"].firstMatch
    let inboxBarControls = inboxBar.buttons.matching(NSPredicate(
        format: "identifier IN %@", ["inbox-settings", "OverflowBarButtonItem"]))
    let hideSidebarShown = {
        hideSidebar.allElementsBoundByIndex.contains { window.frame.intersects($0.frame) }
    }
    // A covered column can keep its frame. Use geometry only when the native
    // split also presents its control for hiding the sidebar.
    let inboxIsVisible = {
        picker.isHittable || inboxBarControls.allElementsBoundByIndex.contains(where: \.isHittable) ||
            (hideSidebarShown() && (
                (picker.exists && window.frame.intersects(picker.frame)) ||
                (inboxBar.exists && inboxBarControls.allElementsBoundByIndex.contains {
                    window.frame.intersects($0.frame) && inboxBar.frame.contains($0.frame)
                })))
    }
    let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
        inboxIsVisible() || showSidebar.allElementsBoundByIndex.contains(where: \.isHittable)
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed,
                   "Expected the Inbox list or the native Show Sidebar control. \(app.debugDescription)",
                   file: file, line: line)
    // A message in a thread opens with its thread beside it, so the first
    // Show Sidebar can reveal the thread column, whose own Show Sidebar then
    // reveals the Inbox list.
    for _ in 0..<2 where !inboxIsVisible() {
        guard let sidebar = showSidebar.allElementsBoundByIndex.first(where: \.isHittable) else { break }
        sidebar.tap()
        // Wait for a column to open: the Inbox list, or the thread beside it.
        let thread = app.collectionViews["inbox-thread-list"].firstMatch
        let opened = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            inboxIsVisible() || (thread.exists && window.frame.intersects(thread.frame))
        }, object: nil)
        _ = XCTWaiter.wait(for: [opened], timeout: 10)
    }
    let visible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in inboxIsVisible() }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 10), .completed,
                   "Expected the Inbox list to show. \(app.debugDescription)", file: file, line: line)
}

/// Whether a control in the Inbox list's top bar is on screen in front. In a
/// side-by-side split the message column's navigation bar spans the whole
/// window behind the list column, and the accessibility hit test answers
/// with that bar at points the list's own bar covers, so `isHittable` is
/// false although a tap reaches the control. There the control counts when it
/// lies inside the list's own top bar on screen.
@MainActor
func isInboxTopBarControlInFront(_ control: XCUIElement, in app: XCUIApplication) -> Bool {
    if control.isHittable { return true }
    let split = app.descendants(matching: .any)["inbox-split-presentation"].firstMatch
    guard control.exists, split.exists, split.value as? String == "presentation=sideBySide" else { return false }
    let bar = app.navigationBars["Harklight"].firstMatch
    return bar.exists && app.windows.firstMatch.frame.contains(bar.frame) && bar.frame.contains(control.frame)
}

/// Whether a control in the Inbox list column's bottom bar (the mailbox
/// picker, Sort) is on screen in front. In a side-by-side split those items
/// sit in a toolbar container that spans the whole window, and the
/// accessibility hit test answers with that container, so `isHittable` is
/// false although a tap reaches the control. There the control counts when it
/// lies on screen within the list column, which the list's own top bar spans.
@MainActor
func isInboxBottomBarControlInFront(_ control: XCUIElement, in app: XCUIApplication) -> Bool {
    if control.isHittable { return true }
    let split = app.descendants(matching: .any)["inbox-split-presentation"].firstMatch
    guard control.exists, split.exists, split.value as? String == "presentation=sideBySide" else { return false }
    let bar = app.navigationBars["Harklight"].firstMatch
    guard bar.exists else { return false }
    let frame = control.frame
    return app.windows.firstMatch.frame.contains(frame) &&
        frame.minX >= bar.frame.minX && frame.maxX <= bar.frame.maxX
}

/// The system More button of the Inbox list's top bar. In the iPad sidebar the
/// 320 pt bar holds the brand, Settings, Search and Hide Sidebar, and UIKit
/// folds Settings into this overflow; compact iPhone and the unfolded-Duo
/// overlay show Settings directly and have no overflow here.
@MainActor
func inboxTopBarOverflow(in app: XCUIApplication) -> XCUIElement {
    app.navigationBars["Harklight"].buttons["OverflowBarButtonItem"].firstMatch
}

/// Waits until the Inbox toolbar is ready: Settings shows directly, or the
/// sidebar's More overflow that holds it does. Use it as the launch readiness
/// signal instead of waiting for `inbox-settings` alone.
@MainActor
func waitForInboxToolbar(in app: XCUIApplication, timeout: TimeInterval = 10) -> Bool {
    let settings = app.buttons["inbox-settings"].firstMatch
    let overflow = inboxTopBarOverflow(in: app)
    let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
        settings.exists || overflow.exists
    }, object: nil)
    return XCTWaiter.wait(for: [ready], timeout: timeout) == .completed
}

/// The top-bar control through which Settings is reached: Settings itself
/// where it shows directly, otherwise the More overflow that holds it (the
/// iPad sidebar). Resolve it after `waitForInboxToolbar` succeeds.
@MainActor
func inboxTopBarSettingsControl(in app: XCUIApplication) -> XCUIElement {
    let settings = app.buttons["inbox-settings"].firstMatch
    return settings.exists ? settings : inboxTopBarOverflow(in: app)
}

/// Opens Settings from the Inbox list: reveals a hidden sidebar, then taps
/// Settings where it shows directly, or opens the top bar's More overflow and
/// chooses Settings there (the iPad sidebar).
@MainActor
func openInboxSettings(in app: XCUIApplication,
                       file: StaticString = #filePath, line: UInt = #line) {
    revealInboxIfHidden(in: app, file: file, line: line)
    let settings = app.buttons["inbox-settings"].firstMatch
    let overflow = inboxTopBarOverflow(in: app)
    let reachable = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
        settings.isHittable || overflow.isHittable
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [reachable], timeout: 10), .completed,
                   "Expected Settings in the Inbox top bar or its More overflow. \(app.debugDescription)",
                   file: file, line: line)
    if settings.isHittable {
        settings.tap()
        return
    }
    guard overflow.isHittable else { return }
    overflow.tap()
    let items = app.buttons.matching(NSPredicate(
        format: "label == %@ OR identifier == %@", "Settings", "inbox-settings"))
    let item = { items.allElementsBoundByIndex.first(where: \.isHittable) }
    let shown = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in item() != nil }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 5), .completed,
                   "Expected Settings in the More overflow menu. \(app.debugDescription)",
                   file: file, line: line)
    item()?.tap()
}

/// Search belongs to the list: a field, or a search button that raises it.
/// A hidden sidebar is opened first, since its search control lives there.
@MainActor
func workspaceSearchField(in app: XCUIApplication,
                          file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
    let field = app.searchFields.firstMatch
    if field.exists { return field }
    revealInboxIfHidden(in: app, file: file, line: line)
    if field.exists { return field }
    let searchTab = app.tabBars.buttons["Search"]
    if searchTab.exists {
        searchTab.tap()
    } else {
        let tab = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Search")).firstMatch
        if tab.exists { tab.tap() }
    }
    _ = field.waitForExistence(timeout: 3)
    return field
}

/// Empties the list search with the field's Clear text control. In a
/// side-by-side split the Inbox search is minimized into the list's top bar,
/// and clearing it there ends the search: the field folds back into the bar's
/// Search button. This waits for that fold, so a later lookup does not catch
/// the field while it leaves. Elsewhere (compact) the cleared field stays.
@MainActor
func clearWorkspaceSearchText(in app: XCUIApplication,
                              file: StaticString = #filePath, line: UInt = #line) {
    let field = app.searchFields.firstMatch
    let clearText = field.buttons["Clear text"]
    guard clearText.exists, clearText.isHittable else { return }
    let split = app.descendants(matching: .any)["inbox-split-presentation"].firstMatch
    let barField = app.navigationBars["Harklight"].searchFields.firstMatch
    let foldsIntoBar = split.exists && split.value as? String == "presentation=sideBySide" && barField.exists
    clearText.tap()
    guard foldsIntoBar else { return }
    let folded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !barField.exists }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [folded], timeout: 5), .completed,
                   "Clearing the minimized list search folds it back into its Search button. \(app.debugDescription)",
                   file: file, line: line)
}

/// Leaves search through the system's close control, which returns to the
/// unfiltered list the person searched.
@MainActor
func leaveWorkspaceSearch(in app: XCUIApplication) {
    for label in ["close", "cancel"] {
        let button = app.buttons.matching(NSPredicate(format: "label ==[c] %@", label)).firstMatch
        if button.exists && button.isHittable {
            button.tap()
            return
        }
    }
}

@MainActor
func workspaceBackButton(in app: XCUIApplication) -> XCUIElement {
    // The list and the message each have a toolbar; use a Back control that is on screen.
    let toolbarBack = app.toolbars.buttons.matching(identifier: "BackButton")
        .allElementsBoundByIndex.first { !$0.frame.isEmpty }
    if let toolbarBack { return toolbarBack }

    // A split-view detail can put Settings first in the navigation bar; only use an explicit Back control.
    let navigationBack = app.navigationBars.buttons.matching(
        NSPredicate(format: "identifier == 'BackButton' OR label == 'Back'")
    ).firstMatch
    if navigationBack.exists { return navigationBack }

    return app.buttons["BackButton"]
}

/// Whether the inbox list stays visible beside an open message (the iPad
/// split) rather than being replaced by it. The list has no search field of
/// its own any more, so this checks the list itself.
@MainActor
func listVisibleBesideDetail(in app: XCUIApplication) -> Bool {
    // Ask about the rows: the list container itself spans the whole column,
    // under the bars, and is not a reliable hit target.
    let list = app.collectionViews.firstMatch
    guard list.exists else { return false }
    return list.cells.allElementsBoundByIndex.prefix(8).contains { $0.isHittable }
}

@MainActor
func tapOutside(_ popover: XCUIElement, in app: XCUIApplication) {
    let window = app.windows.firstMatch
    let frame = window.frame
    let presentation = popover.frame
    // Exclude system bars and the popover arrow when looking for a backdrop point.
    var usable = frame.insetBy(dx: frame.width > frame.height ? 64 : 3, dy: 72)
    let keyboard = app.keyboards.firstMatch
    if keyboard.exists {
        var inputTop = keyboard.frame.minY
        let assistant = app.otherElements["SystemInputAssistantView"].firstMatch
        if assistant.exists { inputTop = min(inputTop, assistant.frame.minY) }
        usable.size.height = max(0, min(usable.maxY, inputTop) - usable.minY)
    }
    let arrowClearance: CGFloat = 12
    let candidates = [
        CGPoint(x: usable.midX, y: (presentation.maxY + arrowClearance + usable.maxY) / 2),
        CGPoint(x: (usable.minX + presentation.minX) / 2, y: usable.midY),
        CGPoint(x: (presentation.maxX + usable.maxX) / 2, y: usable.midY),
        CGPoint(x: usable.midX, y: (usable.minY + presentation.minY - arrowClearance) / 2)
    ]
    guard let point = candidates.first(where: { usable.contains($0) && !presentation.contains($0) })
    else {
        XCTFail("Expected room for an outside tap around the popover. \(app.debugDescription)")
        return
    }
    window.coordinate(withNormalizedOffset: CGVector(
        dx: (point.x - frame.minX) / frame.width,
        dy: (point.y - frame.minY) / frame.height)).tap()
}

// MARK: Message mounts per tap

/// How often one message's screen appeared and disappeared.
struct MessageMounts: Equatable, CustomStringConvertible {
    var appearances = 0
    var disappearances = 0

    /// A tap that opens a message cleanly mounts its screen once and never unmounts it.
    static let once = MessageMounts(appearances: 1, disappearances: 0)
    /// An open message that stays mounted through a change: nothing new.
    static let unchanged = MessageMounts()

    var description: String { "\(appearances) appearance(s), \(disappearances) disappearance(s)" }
}

/// Counts how often a message screen mounts for one tap, read from the shake
/// diagnostics report that Debug builds keep. The message screen records
/// "detail appear <id>" when it appears and "detail disappear <id>" when it
/// goes. A screen that appears, disappears and appears again within a frame
/// shows the person a blank push; this makes that visible to a test.
///
/// Call `mark()` just before the tap and `mounts(of:)` once the message shows.
/// Only events after the mark, from its first tap or navigation event on, count.
@MainActor
final class MessageMountLog {
    private let app: XCUIApplication
    private var since: String?

    init(_ app: XCUIApplication) { self.app = app }

    /// Starts a new count: the next `mounts(of:)` covers only what follows.
    func mark(file: StaticString = #filePath, line: UInt = #line) {
        _ = read(file: file, line: line)
    }

    /// The mounts of message `id` since the last mark. Waits `settle` seconds
    /// first, so a remount after the first frame is counted too. A tap counts
    /// from its first tap or navigation event; `fromMark` counts everything
    /// after the mark, for a change that arrives with no tap, such as a store
    /// update to the open message.
    func mounts(of id: String, settle: TimeInterval = 1, fromMark: Bool = false,
                file: StaticString = #filePath, line: UInt = #line) -> MessageMounts {
        _ = XCTWaiter().wait(for: [XCTestExpectation(description: "message settles")], timeout: settle)
        let start = since
        let report = read(file: file, line: line)
        let window = Self.events(in: report, after: start)
        XCTAssertTrue(window.complete, "The diagnostics events since the mark were partly overwritten; "
                      + "the count is incomplete.\n\(report)", file: file, line: line)
        let counts = Self.mounts(of: id, in: window.lines, fromMark: fromMark)
        if counts != (fromMark ? .unchanged : .once) {
            let attachment = XCTAttachment(string: report)
            attachment.name = "message-mounts-\(id)"
            attachment.lifetime = .keepAlways
            XCTContext.runActivity(named: "Diagnostics for \(id): \(counts)") { $0.add(attachment) }
        }
        return counts
    }

    /// Shakes the simulator, reads the diagnostics report and closes it.
    private func read(file: StaticString, line: UInt) -> String {
        // The simulator's Device > Shake posts this; UIKit turns it into a shake in the app.
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName("com.apple.UIKit.SimulatorShake" as CFString), nil, nil, true)
        let report = app.descendants(matching: .any)["shake-diagnostics-report"].firstMatch
        XCTAssertTrue(report.waitForExistence(timeout: 5), app.debugDescription, file: file, line: line)
        let text = report.label
        let close = app.buttons["shake-diagnostics-close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5), app.debugDescription, file: file, line: line)
        close.tap()
        XCTAssertTrue(report.waitForNonExistence(timeout: 5), app.debugDescription, file: file, line: line)
        since = text.components(separatedBy: "\n").first { $0.hasPrefix("captured ") }
            .map { String($0.dropFirst("captured ".count)) }
        XCTAssertNotNil(since, "The report has no capture time.\n\(text)", file: file, line: line)
        return text
    }

    /// The report's events recorded after `start` (an HH:mm:ss.SSS time), each
    /// as its text and how many times it repeated, and whether none of them
    /// can have been pushed out of the report's fixed-size event buffer.
    nonisolated static func events(in report: String, after start: String?)
        -> (lines: [(text: String, repeats: Int)], complete: Bool) {
        let lines = report.components(separatedBy: "\n")
        guard let header = lines.firstIndex(where: { $0.hasPrefix("== recent events (") }) else {
            return ([], false)
        }
        let recorded = Int(lines[header].dropFirst("== recent events (".count).prefix { $0.isNumber }) ?? 0
        var events: [(time: String, text: String, repeats: Int)] = []
        for line in lines[(header + 1)...] {
            guard let space = line.firstIndex(of: " ") else { continue }
            var text = String(line[line.index(after: space)...])
            var repeats = 1
            // A run of identical events shows once with " (xN, last HH:mm:ss.SSS)".
            if let run = text.range(of: #" \(x[0-9]+, last [0-9:.]+\)$"#, options: .regularExpression) {
                repeats = Int(text[run].dropFirst(" (x".count).prefix { $0.isNumber }) ?? 1
                text.removeSubrange(run)
            }
            events.append((time: String(line[..<space]), text: text, repeats: repeats))
        }
        // The buffer holds 60 events; a full one may have dropped some after the mark.
        let complete = recorded < 60 || start.map { start in events.first.map { $0.time <= start } ?? false } == true
        let after = events.filter { event in start.map { event.time > $0 } ?? true }
        return (lines: after.map { (text: $0.text, repeats: $0.repeats) }, complete: complete)
    }

    /// Counts appearances and disappearances of message `id`'s screen, from the
    /// first tap or navigation event on (so closing the report itself can't
    /// count), or from the mark itself with `fromMark`.
    nonisolated static func mounts(of id: String, in events: [(text: String, repeats: Int)],
                                   fromMark: Bool = false) -> MessageMounts {
        var counts = MessageMounts()
        var counting = fromMark
        for event in events {
            if !counting { counting = event.text.hasPrefix("tap ") || event.text.hasPrefix("nav.") }
            guard counting else { continue }
            if event.text == "detail appear \(id)" { counts.appearances += event.repeats }
            if event.text == "detail disappear \(id)" { counts.disappearances += event.repeats }
        }
        return counts
    }
}
