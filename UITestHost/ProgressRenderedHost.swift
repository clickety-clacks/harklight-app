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
            let count = startsEmpty ? 1 : (projectsChat ? 3 : 7)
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
