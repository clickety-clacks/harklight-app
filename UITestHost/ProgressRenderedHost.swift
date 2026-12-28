import AttentionDomain
import HarklightNativeRelay
import SwiftUI

/// Generated local content in the isolated UI-test host, never the product app.
@MainActor
struct ProgressRenderedHost: View {
    @State private var store: LivePresentationStore
    @State private var samples = SampleLibrary()
    @State private var updateApplied = false
    private let fixtureUpdate: (title: String, identifier: String, apply: () throws -> Void)?

    init() {
        do {
            let arguments = ProcessInfo.processInfo.arguments
            let startsEmpty = arguments.contains("--progress-empty-inbox")
            let projectsChat = startsEmpty || arguments.contains("--progress-chat-projection")
                || arguments.contains("--progress-widget-cases")
            let identity = ProfileIdentity(trustedRelayAuthority: ExactText("fixture-only:progress"),
                personID: ExactText("progress-person"), deviceID: ExactText("progress-device"))
            let context = ProfileContext(identity: identity, transportMode: projectsChat ? .relay : .fixture)
            let domain = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
            // The fixture exercises both the page and the Server's off override.
            let showsProgressPage = ProcessInfo.processInfo.arguments.contains("--progress-page")
            let flags = NativeRelayLifecycle.shared.featureFlags
            let connection = UUID()
            flags.connect(context: context, connectionID: connection)
            flags.replace(RemoteFeatureFlagSnapshot(field: .object([
                JSONMember("progress_page", .bool(showsProgressPage))
            ])), connectionID: connection)
            let defaults = UserDefaults(suiteName: "progress-ui-\(UUID().uuidString)")!
            var messages: [StoredRequest] = []
            var projection = ServerModelV2Store(fileURL: nil)
            var planEdit: Data?
            let widgetCases = arguments.contains("--progress-widget-cases")
            if widgetCases { try ProgressWidgetCases.add(to: &projection) }
            let count = widgetCases ? 0 : (startsEmpty ? 1 : (projectsChat ? 3 : 7))
            for index in 0..<count {
                // The Progress page fades bars as their next update comes due,
                // so its captures use fresh updates; index 5 is past due.
                let date = ProcessInfo.processInfo.arguments.contains("--progress-page")
                    ? ISO8601DateFormatter().string(from: Date().addingTimeInterval(index == 5 ? -25 * 3600 : -Double(index) * 60))
                    : "2026-11-09T10:0\(6-index):00Z"
                let percent = !projectsChat && index == 1 ? 100 : 45
                let progress: [String: Any] = [
                    "updated_at": date, "percent": percent, "stage": "packaging",
                    "note": "Preparing the generated studio handoff.",
                    "segments": [
                        ["stage": "spec_writing", "width": 10, "note": "Scope agreed.",
                         "visit_at": "2026-11-09T09:00:00Z", "reported_percent": 10, "delta": 10],
                        ["stage": "coding", "width": percent - 15, "note": "The result is ready.",
                         "visit_at": "2026-11-09T09:30:00Z", "reported_percent": 60, "delta": 50],
                        ["stage": "review", "width": 0, "note": "Review started without more width."],
                        ["stage": "packaging", "width": 5, "note": "Corrected the estimate.",
                         "visit_at": date, "reported_percent": percent, "delta": -15]
                    ]
                ]
                let title = index == 0 ? "Prepare the studio handoff" : "Generated progress work \(index + 1)"
                if projectsChat {
                    let edit = try Self.addChatProjection(index: index, title: title, progress: progress, to: &projection)
                    if let edit { planEdit = edit }
                    continue
                }
                let member = index == 6 ? NSNull() as Any : progress
                messages.append(try Self.message("progress-\(index)", title: title,
                    progress: member, context: context))
                messages.append(try Self.message("ordinary-\(index)", title: "Generated New message \(index + 1)",
                                                 progress: nil, context: context))
            }
            if projectsChat {
                let initial = startsEmpty ? ServerModelV2Store(fileURL: nil) : projection
                try domain.restoreCachedServerState(ServerModelV2Projection.cachedState(initial.snapshot, identity: identity),
                                                    context: context)
                if startsEmpty {
                    let cached = try ServerModelV2Projection.cachedState(projection.snapshot, identity: identity)
                    fixtureUpdate = ("Publish Progress", "fixture-publish-progress",
                                     { try domain.restoreCachedServerState(cached, context: context) })
                } else if let planEdit {
                    var edited = projection
                    try edited.apply([.init(rev: 4, kind: "item", data: planEdit)], cursor: 4)
                    let cached = try ServerModelV2Projection.cachedState(edited.snapshot, identity: identity)
                    fixtureUpdate = ("Apply plan revision", "fixture-apply-plan-revision",
                                     { try domain.restoreCachedServerState(cached, context: context) })
                } else {
                    fixtureUpdate = nil
                }
                let availability = NativeConversationAvailability()
                availability.confirm(for: context, conversationsUnavailable: false)
                _store = State(initialValue: try LivePresentationStore(store: domain, context: context,
                    conversationAvailability: availability, replyItemAreaDefaults: defaults))
            } else {
                fixtureUpdate = nil
                try domain.registerFixtureRequests(messages, context: context)
                _store = State(initialValue: try LivePresentationStore(localFixtureStore: domain, context: context,
                    replyItemAreaDefaults: defaults))
            }
        } catch { preconditionFailure("Progress fixture failed: \(error)") }
    }

    var body: some View {
        Group {
            if ProcessInfo.processInfo.arguments.contains("--progress-menu-controls") {
                ProgressMenuControlsHost(bars: store.inboxRows.filter { $0.progress != nil })
            } else {
                LiveContentView(store: store, samples: samples)
            }
        }
            .onAppear {
                if fixtureUpdate != nil { store.startObserving() }
            }
            .onDisappear {
                if fixtureUpdate != nil { store.stopObserving() }
            }
            .safeAreaInset(edge: .bottom) {
                if let fixtureUpdate, !updateApplied {
                    Button(fixtureUpdate.title) {
                        do {
                            try fixtureUpdate.apply()
                            updateApplied = true
                        } catch {
                            preconditionFailure("Could not publish Progress fixture update: \(error)")
                        }
                    }
                    .accessibilityIdentifier(fixtureUpdate.identifier)
                }
            }
    }

    private static func addChatProjection(index: Int, title: String, progress: [String: Any],
                                          to projection: inout ServerModelV2Store) throws -> Data? {
        let id = "progress-\(index)"
        let process = index != 0
        let savedReply = index != 1
        var progress = progress
        let plans = index == 2 && ProcessInfo.processInfo.arguments.contains("--progress-plan")
        if index == 2, plans || ProcessInfo.processInfo.arguments.contains("--progress-blocked") {
            progress["blocked"] = "Waiting for the corrected artwork."
        }
        if ProcessInfo.processInfo.arguments.contains("--progress-parallel-plan") {
            progress["plan"] = ["steps": ["Collect artwork", "Review the layout", "Export final files",
                                         "Package the handoff", "Send for approval"],
                                "current_step": "Export final files",
                                "current_steps": ["Review the layout", "Package the handoff"],
                                "done_steps": ["Collect artwork"]]
        }
        if ProcessInfo.processInfo.arguments.contains("--progress-plan-variants") {
            // 0: mid-progress with no done list, 1: ten steps with a done list, 2: finished.
            let ten = (1...10).map { "Step \($0) of the studio handoff" }
            switch index {
            case 0: progress["plan"] = ["steps": ["Collect artwork", "Review the layout", "Export final files",
                                                  "Package the handoff", "Send for approval"],
                                        "current_step": "Export final files"]
            // Done out of order, the current step among them, and a label that is no step.
            case 1: progress["plan"] = ["steps": ten, "current_step": ten[3],
                                        "done_steps": [ten[6], ten[3], "Not in the plan", ten[1]]]
            default: progress["plan"] = ["steps": Array(ten.prefix(4)), "done_steps": NSNull()]
                     // Segment widths must sum to the percent.
                     progress["percent"] = 100
                     var segments = progress["segments"] as! [[String: Any]]
                     segments[1]["width"] = 85
                     segments[3]["reported_percent"] = 100
                     progress["segments"] = segments
            }
        }
        if index == 0, ProcessInfo.processInfo.arguments.contains("--progress-plan-nothing-done") {
            var plan = progress["plan"] as! [String: Any]
            plan["done_steps"] = [String]()
            progress["plan"] = plan
        }
        if plans {
            progress["plan"] = ["steps": ["Collect artwork", "Package the handoff"],
                                "current_step": "Collect artwork"]
        }
        var message: [String: Any] = [
            "title": title, "message_type": "progress", "progress": progress,
            "sender_kind": process ? "process" : "agent",
            "display_name": process ? "Studio monitor" : "Studio agent",
        ]
        // Server due times: bar 2 is past its next-update time, so it draws grey;
        // bar 1 is in its final quarter, so it is fading.
        let now = UInt64(Date().timeIntervalSince1970 * 1000)
        let hour: UInt64 = 3_600_000
        let updated = index == 0 ? now : now - 3 * hour
        let due = index == 0 ? now + 24 * hour : (index == 1 ? now + hour / 2 : now - hour)
        var item: [String: Any] = [
            "item_id": id, "rev": savedReply ? 2 : 1, "sender": "studio", "request_revision": 1,
            "next_update_due_at_ms": due, "progress_updated_at_ms": updated,
            "message": message, "files": [], "seen": false,
            "chat": ["available": !process, "started": savedReply,
                     "closed": ProcessInfo.processInfo.arguments.contains("--progress-chat-closed")],
            "rank": ["key": id, "section": "current"],
        ]
        try projection.apply([.init(rev: UInt64(index + 1), kind: "item",
            data: JSONSerialization.data(withJSONObject: item))], cursor: UInt64(index + 1))
        if savedReply {
            let text = process ? "Saved monitor conversation" : "Studio agent conversation"
            let entry = #"{"entry_id":"reply-\#(index)","item_id":"\#(id)","rev":2,"position":2,"kind":"reply","author":"origin","request_revision":1,"text":"\#(text)"}"#
            // An opened message reads an entries page; unread feed entries are not retained.
            let page = #"{"rev":2,"entries":["# + entry + #"],"older":false}"#
            try projection.apply(APIEntriesPage(json: JSONValue.parse(Data(page.utf8))), of: ExactText(id))
        }
        guard plans else { return nil }
        progress["plan"] = ["steps": ["Review corrected artwork", "Export final files", "Package the handoff"],
                            "current_step": "Export final files"]
        message["progress"] = progress
        item["message"] = message
        item["rev"] = 4
        item["request_revision"] = 2
        return try JSONSerialization.data(withJSONObject: item)
    }

    private static func message(_ id: String, title: String, progress: Any?,
                                context: ProfileContext) throws -> StoredRequest {
        var payload: [String: Any] = [
            "title": title, "body": "Generated local content for Progress acceptance.",
            "message_type": progress == nil ? "fyi" : "progress",
            "answer_ui": ["schema": "attention-client.actions/1", "actions": [
                ["id": "seen", "label": "Seen", "kind": "value", "value": ["acknowledgment": "seen"]]]]
        ]
        if let progress { payload["progress"] = progress }
        // The Progress page orders bars by sender urgency after unseen.
        if id == "progress-3", ProcessInfo.processInfo.arguments.contains("--progress-page") {
            payload["urgency"] = "high"
        }
        return StoredRequest(key: RequestKey(accountScope: context.identity.personID,
            senderID: ExactText("studio"), messageID: ExactText(id)),
            originalPayload: try JSONValue.parse(JSONSerialization.data(withJSONObject: payload)))
    }
}

/// Exercises the real page's menu callbacks without a Server or account.
@MainActor
private struct ProgressMenuControlsHost: View {
    @State private var bars: [InboxRequestRow]

    init(bars: [InboxRequestRow]) {
        _bars = State(initialValue: bars.map { row in
            var row = row
            row.canDismissProgress = true
            row.viewed = false
            return row
        })
    }

    var body: some View {
        NavigationStack {
            ProgressPage(bars: bars, clear: { cleared in
                bars.removeAll { $0.key == cleared.key }
            }, open: { _ in }, markAllSeen: { seen in
                let keys = Set(seen.map(\.key))
                for index in bars.indices where keys.contains(bars[index].key) {
                    bars[index].viewed = true
                }
            })
        }
    }
}

/// The Progress widget's design cases as Server items: step snapshots, sparse
/// reports, a long pause and the fallbacks for older items.
enum ProgressWidgetCases {
    /// percent, plan step (index into `steps`, or nil), time, stage, note
    typealias Report = (Double, Int?, String, String, String?)

    struct Case {
        let title: String
        let sender: String
        var blocked: String? = nil
        var steps: [String] = []
        var current: Int? = nil
        var dueInMinutes: Int? = nil
        /// Segments carry the Server's per-report step snapshot.
        var snapshots = true
        /// The first reports kept only their width, as older items do.
        var widthOnlyPrefix = 0
        /// Snapshots carry labels the plan no longer has, as after a rename.
        var renamedStamps = false
        let reports: [Report]
    }

    static let surfAceSteps = ["Spec & contract", "Core build", "Integration & review", "Release & packaging", "Fleet soak"]
    static let surfAceReports: [Report] = [
        (10, 0, "2026-12-14T17:20:00Z", "Spec & contract agreed", "The redesign covers the browser controls, display scaling and recovery after idle. The acceptance checklist is ready."),
        (68, 1, "2026-12-17T00:08:00Z", "Core build complete", "The new browser shell, controls and scaling settings are in place. The next check puts the pieces together."),
        (71, 2, "2026-12-17T17:17:00Z", "Browser controls connected", "Navigation and reload now work from both the touch controls and keyboard."),
        (74, 2, "2026-12-17T23:42:00Z", "Display checks passed", "The shell fits the small display. A separate check is still open for text size after restart."),
        (88, 2, "2026-12-19T01:35:00Z", "Integration review complete", "The review found a startup issue with the last open page. The fix passed a clean restart."),
        (90, 3, "2026-12-19T17:08:00Z", "Package built", "A release package is ready for an install test."),
        (92, 3, "2026-12-19T19:06:00Z", "Installation verified", "The installer upgraded the test machines and preserved browser settings."),
        (97, 3, "2026-12-20T00:10:00Z", "Ready for a 24-hour check", "The release candidate is installed. We will check that each screen stays visible overnight."),
        (98, 3, "2026-12-20T03:44:00Z", "24h soak running", "The screens are running unattended. We will check them after a full day."),
        (96, 3, "2026-12-21T03:44:00Z", "Soak found one fault", "The 24-hour soak did not pass: on one test machine the screen went black until the mouse moved. Everything else passed. We are finding the cause."),
        (96, 3, "2026-12-21T09:44:00Z", "Black screen reproduced in the lab", "The lab test reproduced the black screen as the desktop's one-hour screensaver, not the app. Live confirmation on the test machine is waiting on your go-ahead."),
        (96, 3, "2026-12-22T09:44:00Z", "Black screen: awaiting live check", "Still waiting on your go-ahead before running the live confirmation and the screensaver fix on the test machine."),
        (96, 3, "2026-12-24T09:45:00Z", "Black screen: awaiting live check", "Still waiting on your go-ahead before running the live confirmation and the screensaver fix on the test machine. Meanwhile, the next version was published with the restored font size, scaling and browser controls."),
    ]

    static let cases: [Case] = [
        Case(title: "Surf Ace: full redesign buildout", sender: "Surf Ace lead", blocked: "Waiting on the live-check go-ahead",
             steps: surfAceSteps, current: 3, reports: surfAceReports),
        Case(title: "Search across conversations", sender: "Search agent",
             steps: ["Define the scope", "Index messages", "Match & rank results", "Connect the search field", "Test on devices"],
             current: 2, dueInMinutes: 90, reports: [
                (8, 0, "2026-12-25T15:15:00Z", "Search scope agreed", "Search includes the message, replies and sender. Archived threads stay searchable."),
                (15, 1, "2026-12-25T15:32:00Z", "First pass through the inbox", "Titles and replies are indexed. The remaining pass covers archived threads."),
                (30, 1, "2026-12-25T16:12:00Z", "Index built", "All 1,240 conversations are searchable, including replies and archived messages."),
                (36, 2, "2026-12-25T16:31:00Z", "Exact matches working", "Full title matches now appear first. Shorter phrases are next."),
                (45, 2, "2026-12-25T17:02:00Z", "Ranking partial matches", "Exact titles now come first. I’m checking how well a few words from a reply bring back the right conversation."),
             ]),
        Case(title: "Larger text in Chat", sender: "Accessibility agent",
             steps: ["Review type sizes", "Reflow messages", "Check accessibility", "Publish the update"], reports: [
                (15, 0, "2026-12-21T18:05:00Z", "Type sizes checked", "Long sender names and the reply field were the first places to clip."),
                (38, 1, "2026-12-21T22:35:00Z", "Sender names wrap", "Long names now wrap above the time at the largest text sizes."),
                (60, 1, "2026-12-22T17:25:00Z", "Reply field grows", "The reply field expands as you type. The message above stays in view."),
                (78, 2, "2026-12-22T20:10:00Z", "Screen reader checks passed", "VoiceOver reads the sender, time and message in order."),
                (91, 2, "2026-12-22T23:20:00Z", "Layout verified", "The largest accessibility sizes fit on both phone and tablet."),
                (100, 3, "2026-12-23T17:30:00Z", "Update published", "Chat now follows your text size. Sender names, replies and the send button all fit at the largest setting."),
             ]),
        Case(title: "Copy display profiles", sender: "Display agent", dueInMinutes: 45, reports: [
                (12, nil, "2026-12-25T16:35:00Z", "Profiles found", "Found 50 saved display profiles."),
                (62, nil, "2026-12-25T17:05:00Z", "Copying profiles", "31 of 50 profiles have been copied. The originals are still available."),
             ]),
        Case(title: "Index the archive", sender: "Search agent", reports: [
                (35, nil, "2026-12-25T17:15:00Z", "Reading saved conversations", nil),
             ]),
        Case(title: "Publish the desktop build", sender: "Release agent", blocked: "Waiting for signing approval", reports: [
                (62, nil, "2026-12-24T16:00:00Z", "Submitted for signing", "The build is in the signing queue."),
                (62, nil, "2026-12-24T17:00:00Z", "In the queue", "The build is in the signing queue."),
                (62, nil, "2026-12-24T18:00:00Z", "In the queue", nil),
                (62, nil, "2026-12-24T19:00:00Z", "Signing service timed out", "The request timed out. I’m checking whether it reached the service."),
                (62, nil, "2026-12-24T20:00:00Z", "Request received", nil),
                (62, nil, "2026-12-24T21:00:00Z", "Awaiting approval", "The service has the build. No resubmission is needed."),
                (62, nil, "2026-12-24T22:00:00Z", "Awaiting approval", "The service has the build. No resubmission is needed."),
                (62, nil, "2026-12-24T23:00:00Z", "Awaiting approval", nil),
             ]),
        Case(title: "Move the team library", sender: "Import agent",
             steps: ["Collect the files", "Copy the library", "Verify the copies", "Switch over"], reports: [
                (12, nil, "2026-12-24T16:04:00Z", "Opened the source library", nil),
                (28, nil, "2026-12-24T17:50:00Z", "Found 830 files", "The archive includes 17 shared folders."),
                (51, nil, "2026-12-24T18:15:00Z", "Transfer running", nil),
                (73, nil, "2026-12-24T19:40:00Z", "612 of 830 files transferred", nil),
             ]),
        // An older item: no step snapshots, and its first reports kept only their width.
        Case(title: "Surf Ace: earlier buildout", sender: "Surf Ace lead", blocked: "Waiting on the live-check go-ahead",
             steps: surfAceSteps, current: 3, snapshots: false, widthOnlyPrefix: 2, reports: surfAceReports),
        // Every report is stamped, but with labels the renamed plan doesn't have.
        Case(title: "Surf Ace: renamed steps", sender: "Surf Ace lead", blocked: "Waiting on the live-check go-ahead",
             steps: surfAceSteps, current: 3, renamedStamps: true, reports: surfAceReports),
    ]

    static func add(to projection: inout ServerModelV2Store) throws {
        let now = UInt64(Date().timeIntervalSince1970 * 1000)
        for (index, item) in cases.enumerated() {
            var widths: [Double] = []
            var end = 0.0
            var segments: [[String: Any]] = []
            var previous = 0.0
            for (offset, report) in item.reports.enumerated() {
                let (percent, step, time, stage, note) = report
                if percent < end {
                    let scale = end > 0 ? percent / end : 0
                    widths = widths.map { $0 * scale }
                    widths.append(0)
                } else {
                    widths.append(percent - end)
                }
                end = percent
                var segment: [String: Any] = ["stage": stage, "note": note ?? NSNull()]
                if offset >= item.widthOnlyPrefix {
                    segment["visit_at"] = time
                    segment["reported_percent"] = percent
                    segment["delta"] = percent - previous
                }
                if item.snapshots, let step {
                    segment["step"] = item.renamedStamps ? "Earlier name of \(item.steps[step])" : item.steps[step]
                    segment["plan_revision"] = offset + 1
                }
                segments.append(segment)
                previous = percent
            }
            // Widths must add up to the percent exactly.
            let drift = item.reports.last!.0 - widths.reduce(0, +)
            widths[widths.count - 1] += drift
            for offset in segments.indices { segments[offset]["width"] = widths[offset] }
            let last = item.reports.last!
            var progress: [String: Any] = [
                "updated_at": last.2, "percent": last.0, "stage": last.3, "note": last.4 ?? NSNull(),
                "segments": segments,
            ]
            if let blocked = item.blocked { progress["blocked"] = blocked }
            if !item.steps.isEmpty {
                var plan: [String: Any] = ["steps": item.steps]
                if let current = item.current { plan["current_step"] = item.steps[current] }
                progress["plan"] = plan
            }
            var entry: [String: Any] = [
                "item_id": "widget-\(index)", "rev": 1, "sender": "studio", "request_revision": 1,
                "progress_updated_at_ms": now,
                "message": ["title": item.title, "message_type": "progress", "progress": progress,
                            "sender_kind": "agent", "display_name": item.sender],
                "files": [], "seen": false,
                "chat": ["available": true, "started": false, "closed": false],
                "rank": ["key": "widget-\(index)", "section": "current"],
            ]
            if let due = item.dueInMinutes { entry["next_update_due_at_ms"] = now + UInt64(due) * 60_000 }
            try projection.apply([.init(rev: UInt64(index + 1), kind: "item",
                data: JSONSerialization.data(withJSONObject: entry))], cursor: UInt64(index + 1))
        }
    }
}
