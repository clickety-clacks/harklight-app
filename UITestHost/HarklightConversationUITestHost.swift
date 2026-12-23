import SwiftUI
import AttentionDomain
import CoreFoundation
import HarklightNativeRelay
import UIKit

/// Isolated app composition used only by the UI-test bundle. The product app
/// has no launch flag or alternate root for synthetic conversation state.
@main
@MainActor
struct HarklightConversationUITestHost: App {
    @State private var samples = SampleLibrary()
    @State private var conversationFixture: SampleFixtureDomain?
    @State private var prototypeFixture: PrototypeStore?
    @State private var testNotificationNavigation: NativeInboxNavigation? = nil
    @State private var didPrepareNotificationFixture = false

    init() {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--reset-chat-hint") {
            UserDefaults.standard.removeObject(forKey: "chatAgentHintEncounterCount")
        }
        if arguments.contains("--focus-url-feed") || arguments.contains("--progress-rendered") || arguments.contains("--harklight-test-inbox-list-column")
            || arguments.contains("--free-rendered") || arguments.contains("--message-icon-comparison")
            || arguments.contains("--message-links") {
            _prototypeFixture = State(initialValue: nil)
            _conversationFixture = State(initialValue: nil)
        } else if arguments.contains("--attention-fixture") || arguments.contains("--reset-attention-fixture") {
            _prototypeFixture = State(initialValue: PrototypeStore.loadFromBundle())
            _conversationFixture = State(initialValue: nil)
        } else {
            do {
                let fixture = try SampleFixtureDomain()
                try fixture.populate()
                if arguments.contains("--harklight-test-inline-chat-sender") {
                    let message = SampleCatalog.messages.first { $0.id == "sample-information-0" }!
                    let key = fixture.key(for: message)
                    let payload = try JSONValue.parse(Data(#"{"title":"Named sender chat","display_name":"Example coordinator"}"#.utf8))
                    let sequence = try fixture.domain.conversationSnapshot(context: fixture.context).cursor + 1
                    try fixture.domain.applyConversation(ConversationEvent(sequence: sequence,
                        binding: ConversationBinding(request: key, revision: 2),
                        fact: .request(sessionHandle: ExactText("local-session-" + message.id), payload: payload)),
                        context: fixture.context)
                    try fixture.viewModel.refreshFromDurableStore()
                    precondition(fixture.viewModel.request(for: key)?.senderDisplayName == ExactText("Example coordinator"),
                                 "The sender-name fixture must expose a display name distinct from its ID.")
                }
                _conversationFixture = State(initialValue: fixture)
                _prototypeFixture = State(initialValue: nil)
            } catch {
                preconditionFailure("The isolated conversation test host could not load its local model: \(error)")
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if ProcessInfo.processInfo.arguments.contains("--focus-url-feed") {
                    #if DEBUG
                    FocusURLFeedHost()
                    #endif
                } else if ProcessInfo.processInfo.arguments.contains("--harklight-test-chat-hint") {
                    ChatHintTestHost()
                } else if ProcessInfo.processInfo.arguments.contains("--harklight-test-chat-insets") {
                    ConversationInsetTestHost()
                } else if ProcessInfo.processInfo.arguments.contains("--harklight-test-superseded-status") {
                    SupersededStatusTestHost()

                } else if ProcessInfo.processInfo.arguments.contains("--harklight-test-revised-answer") {
                    RevisedAnswerTestHost()
                } else if ProcessInfo.processInfo.arguments.contains("--harklight-test-chat-scroll") {
                    ConversationScrollTestHost()
                } else if ProcessInfo.processInfo.arguments.contains("--progress-rendered") {
                    ProgressRenderedHost()
                } else if ProcessInfo.processInfo.arguments.contains("--message-icon-comparison") {
                    MessageIconComparisonCaptureHost()
                } else if ProcessInfo.processInfo.arguments.contains("--message-links") {
                    MessageLinksHost()
                } else if ProcessInfo.processInfo.arguments.contains("--free-rendered") {
                    FreeRenderedHost()
                } else if ProcessInfo.processInfo.arguments.contains("--harklight-test-inbox-list-column") {
                    InboxListColumnCaptureHost()
                } else if let conversationFixture {
                    LiveContentView(store: conversationFixture.viewModel, samples: samples,
                                    testNotificationNavigation: testNotificationNavigation,
                                    testNotificationRouter: .shared,
                                    testNotificationChatRouteDidOpen: consumeTestChatRoute)
                } else if let prototypeFixture {
                    if let presentation = prototypeFixture.presentationStore {
                        LiveContentView(store: presentation, samples: samples,
                                        fixtureStore: prototypeFixture,
                                        testNotificationNavigation: testNotificationNavigation,
                                        testNotificationRouter: .shared,
                                        testNotificationChatRouteDidOpen: consumeTestChatRoute)
                    } else {
                        ContentUnavailableView(
                            prototypeFixture.loadError ?? "The local example could not be opened.",
                            systemImage: "exclamationmark.triangle")
                    }
                } else {
                    ContentUnavailableView("Local test model unavailable", systemImage: "questionmark.folder")
                }
            }
            .overlay(alignment: .topLeading) {
                if ProcessInfo.processInfo.arguments.contains("--harklight-test-chat-hint-counter") {
                    ChatHintCounterProbe().allowsHitTesting(false)
                }
            }
            .preferredColorScheme(testColorScheme)
            .environment(\.harklightReduceMotionOverride,
                         ProcessInfo.processInfo.arguments.contains("--harklight-test-reduce-motion-on") ? true : nil)
            .modifier(WorkspaceViewportTestChrome())
            .task {
                if ProcessInfo.processInfo.arguments.contains("--harklight-samples") { samples.populate() }
                prepareNotificationFixtureIfRequested()
                await conversationFixture?.followReplyItemReadPositions()
            }
        }
    }

    private var testColorScheme: ColorScheme? {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--harklight-test-inbox-list-dark") { return .dark }
        if arguments.contains("--harklight-test-inbox-list-light") { return .light }
        if arguments.contains("--harklight-test-chat-status-dark") { return .dark }
        if arguments.contains("--harklight-test-chat-status-light") { return .light }
        return nil
    }

    private func prepareNotificationFixtureIfRequested() {
        guard !didPrepareNotificationFixture else { return }
        didPrepareNotificationFixture = true

        guard ProcessInfo.processInfo.arguments.contains("--harklight-test-inline-chat-sender"),
              let conversationFixture else { return }
        let message = SampleCatalog.messages.first { $0.id == "sample-information-0" }!
        testNotificationNavigation = NativeInboxNavigation(
            serial: 1, request: conversationFixture.key(for: message), opensChat: false)
    }

    private func consumeTestChatRoute(_ serial: UInt64) {
        guard let route = testNotificationNavigation, route.serial == serial,
              route.opensChat, let request = route.request else { return }
        testNotificationNavigation = NativeInboxNavigation(serial: serial, request: request)
    }
}



@MainActor
private struct SupersededStatusTestHost: View {
    private let store: LivePresentationStore
    private let key: RequestKey
    @State private var samples = SampleLibrary()

    init() {
        do {
            let arguments = ProcessInfo.processInfo.arguments
            let context = ProfileContext(identity: ProfileIdentity(
                trustedRelayAuthority: ExactText("local-test"),
                personID: ExactText("local-reader"), deviceID: ExactText("local-device")),
                transportMode: .relay)
            let domain = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
            let key = RequestKey(accountScope: context.identity.personID,
                senderID: ExactText("status-link"), messageID: ExactText("original"))
            var model = ServerModelV2()
            func item(_ id: String, title: String, supersedes: String = "", terminal: String = "") throws -> APIItem {
                let payload = #"{"item_id":"\#(id)","rev":1,"sender":"status-link","request_revision":1,"message":{"title":"\#(title)","message_id":"original-\#(id)"\#(supersedes)},"files":[],"seen":false,"chat":{"started":false,"reply_group":"earlier_chat_replies","reply_rank_key":"b"},"rank":{"key":"a","section":"current"}\#(terminal)}"#
                return try APIItem(json: JSONValue.parse(Data(payload.utf8)))
            }
            model.putForTesting(try item("original", title: "Earlier message",
                terminal: #","terminal":{"state":"superseded","at_ms":4}"#))
            let ids = arguments.contains("--multiple-replacements")
                ? ["replacement-z", "replacement-a"] : ["replacement-a"]
            for id in ids {
                model.putForTesting(try item(id, title: id,
                    supersedes: #","supersedes":["original-original"]"#))
            }
            try domain.restoreCachedServerState(
                ServerModelV2Projection.cachedState(model, identity: context.identity), context: context)

            self.key = key
            store = try LivePresentationStore(store: domain, context: context)
        } catch {
            preconditionFailure("Cannot prepare superseded-status test: \(error)")
        }
    }

    var body: some View {
        LiveContentView(store: store, samples: samples,
            testNotificationNavigation: NativeInboxNavigation(serial: 1, request: key, opensChat: false))
    }
}

@MainActor
private struct RevisedAnswerTestHost: View {
    private let domain: ClientRepository
    private let context: ProfileContext
    private let store: LivePresentationStore
    private let key: RequestKey
    @State private var revised = false

    init() {
        do {
            let context = ProfileContext(identity: ProfileIdentity(trustedRelayAuthority: ExactText("fixture.example"),
                personID: ExactText("example"), deviceID: ExactText("device")), transportMode: .fixture)
            let key = RequestKey(accountScope: context.identity.personID, senderID: ExactText("sender"), messageID: ExactText("revision"))
            let domain = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
            let payload = try Self.payload(label: "Reply")
            try domain.registerFixtureRequests([StoredRequest(key: key, originalPayload: payload)], context: context)
            try domain.applyConversation(ConversationEvent(sequence: 1, binding: ConversationBinding(request: key, revision: 1),
                fact: .request(sessionHandle: ExactText("example-session"), payload: payload)), context: context)
            self.context = context
            self.domain = domain
            self.key = key
            store = try LivePresentationStore(localFixtureStore: domain, context: context)
        } catch { preconditionFailure("Cannot prepare revised-answer fixture: \(error)") }
    }

    private static func payload(label: String) throws -> JSONValue {
        try JSONValue.parse(Data("{\"title\":\"A question\",\"answer_ui\":{\"schema\":\"attention-client.actions/1\",\"actions\":[{\"id\":\"reply\",\"label\":\"\(label)\",\"kind\":\"text\"}]}}".utf8))
    }

    var body: some View {
        NavigationStack {
            VStack {
                Button(revised ? "Sender revised" : "Revise question") {
                    do {
                        try domain.applyConversation(ConversationEvent(sequence: 2,
                            binding: ConversationBinding(request: key, revision: 2),
                            fact: .request(sessionHandle: ExactText("example-session"),
                                           payload: try Self.payload(label: "New wording"))), context: context)
                        try store.refreshFromDurableStore()
                        revised = true
                    } catch { preconditionFailure("Cannot revise question: \(error)") }
                }.disabled(revised)
                if let request = store.request(for: key) {
                    LiveRequestDetail(request: request, store: store)
                }
            }
        }
    }
}

/// Exercises the production transcript with cached history and deterministic arrivals.
@MainActor
private struct ConversationScrollTestHost: View {
    @State private var fixture: SampleFixtureDomain
    private let key: RequestKey
    @State private var arrivals = 0
    @State private var target: ConversationScrollTarget?

    init() {
        do {
            let fixture = try SampleFixtureDomain()
            try fixture.populate()
            let message = SampleCatalog.messages.first { $0.id == "sample-information-0" }!
            let key = fixture.key(for: message)
            let binding = ConversationBinding(request: key, revision: 1)
            let short = ProcessInfo.processInfo.arguments.contains("--harklight-test-chat-short")
            for index in 1...(short ? 1 : 40) {
                let sequence = try fixture.domain.conversationSnapshot(context: fixture.context).cursor + 1
                let turn = ConversationTurn(id: ExactText("scroll-history-\(index)"), binding: binding,
                    author: .origin, sessionHandle: ExactText("local-session-" + message.id),
                    text: ExactText("Cached history row \(index). A message to read before the next reply arrives."),
                    kind: .reply)
                try fixture.domain.applyConversation(ConversationEvent(sequence: sequence,
                    binding: binding, fact: .turn(turn)), context: fixture.context)
            }
            try fixture.viewModel.refreshFromDurableStore()
            // This scenario tests a first opening, independently of earlier UI launches.
            let authority = fixture.context.identity.trustedRelayAuthority
            let scope = [authority, key.accountScope, key.senderID, key.messageID]
                .map { Data($0.rawValue.utf8).base64EncodedString() }.joined(separator: ".")
            UserDefaults.standard.removeObject(forKey: "harklight.chat.viewingPosition.\(scope)")
            precondition(ConversationViewingPosition(authority: authority, request: key).turnID == nil,
                         "The cached-opening fixture must have no saved reading position.")
            _fixture = State(initialValue: fixture)
            self.key = key
        } catch { preconditionFailure("Cannot prepare scroll fixture: \(error)") }
    }

    var body: some View {
        VStack {
            Button("Receive reply \(arrivals + 1)") {
                let count = ProcessInfo.processInfo.arguments.contains("--harklight-test-arrivals-together") ? 3 : 1
                receiveReplies(count)
            }
            .accessibilityIdentifier("receive-scroll-reply")
            HStack {
                Button("Receive revision") { receiveEntry(kind: .revision, text: "Request revised") }
                    .accessibilityIdentifier("receive-scroll-revision")
                Button("Receive result") { receiveEntry(kind: .result, text: "Request resulted") }
                    .accessibilityIdentifier("receive-scroll-result")
            }
            if ProcessInfo.processInfo.arguments.contains("--harklight-test-open-chat-target") {
                Button("Open earlier reply") {
                    target = ConversationScrollTarget(serial: (target?.serial ?? 0) + 1,
                        request: key, turnID: ExactText("scroll-history-10"), replySequence: nil)
                }
                .accessibilityIdentifier("open-earlier-chat-reply")
            }
            ConversationPanel(store: fixture.viewModel, key: key, sender: "Example sender", title: "Scroll history",
                              initialScrollTarget: target)
        }
        // A reply that lands while the person's own message is still flying.
        .onChange(of: fixture.viewModel.conversation(for: key)?.turns.last?.isOwnTurn) { _, sent in
            guard sent == true,
                  ProcessInfo.processInfo.arguments.contains("--harklight-test-arrival-during-send") else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(150))
                receiveReplies(1)
            }
        }
    }

    /// A non-reply entry joins the end of the history, as a revision or result does.
    private func receiveEntry(kind: ConversationTurn.Kind, text: String) {
        do {
            arrivals += 1
            let sequence = try fixture.domain.conversationSnapshot(context: fixture.context).cursor + 1
            let binding = ConversationBinding(request: key, revision: 1)
            let turn = ConversationTurn(id: ExactText("scroll-entry-\(arrivals)"), binding: binding,
                author: .origin, sessionHandle: ExactText("local-session-sample-information-0"),
                text: ExactText(text), kind: kind)
            try fixture.domain.applyConversation(ConversationEvent(sequence: sequence,
                binding: binding, fact: .turn(turn)), context: fixture.context)
            try fixture.viewModel.refreshFromDurableStore()
        } catch { preconditionFailure("Cannot receive entry: \(error)") }
    }

    private func receiveReplies(_ count: Int) {
        do {
            for _ in 0..<count {
                arrivals += 1
                let sequence = try fixture.domain.conversationSnapshot(context: fixture.context).cursor + 1
                let binding = ConversationBinding(request: key, revision: 1)
                let long = ProcessInfo.processInfo.arguments.contains("--harklight-test-arrival-long")
                    ? String(repeating: " The build finished, every check passed and the notes are ready to read.", count: 6) : ""
                let turn = ConversationTurn(id: ExactText("scroll-arrival-\(arrivals)"), binding: binding,
                    author: .origin, sessionHandle: ExactText("local-session-sample-information-0"),
                    text: ExactText("New arrival \(arrivals)" + long), kind: .reply)
                try fixture.domain.applyConversation(ConversationEvent(sequence: sequence,
                    binding: binding, fact: .turn(turn)), context: fixture.context)
            }
            // One refresh, so replies received together reach the chat together.
            try fixture.viewModel.refreshFromDurableStore()
        } catch { preconditionFailure("Cannot receive reply: \(error)") }
    }
}

// Synthetic Server feedback belongs to the isolated test app.
extension SampleFixtureDomain {
    /// The isolated reply-item example has no Server feed to publish read results.
    /// Follow committed read positions, rather than treating an open or tap as read.
    func followReplyItemReadPositions() async {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--harklight-test-reply-item-area"),
              !arguments.contains(where: { $0.hasPrefix("--harklight-test-normal-reply-priority=") }) else { return }
        do {
            for await _ in try domain.revisions(context: context, after: 0) {
                try refreshReplyItemReadResult()
            }
        } catch {
            UIDiagnostics.shared.record("reply-item fixture read feedback failed: \(error)")
        }
    }

    private func refreshReplyItemReadResult() throws {
        guard let view = try domain.snapshot(context: context).inboxView else { return }
        let threads = try domain.conversationSnapshot(context: context).threads
        let replies = view.replies?.filter { reply in
            reply.conversationSequence > (threads[reply.key]?.accountReadThroughConversationSequence ?? 0)
        }
        let items = view.listItems?.compactMap { item -> InboxViewListItem? in
            guard item.kind == .reply,
                  threads[item.key]?.accountReadThroughConversationSequence != nil else { return item }
            let unread = (replies ?? []).filter { $0.key == item.key }
                .sorted { $0.conversationSequence < $1.conversationSequence }
            guard let first = unread.first, let last = unread.last else { return nil }
            return InboxViewListItem(kind: .reply, key: item.key,
                conversationSequence: last.conversationSequence,
                openAtConversationSequence: first.conversationSequence,
                unseenCount: unread.count, score: item.score, scoreKind: item.scoreKind,
                freeSection: item.freeSection, postedAtMilliseconds: item.postedAtMilliseconds,
                priority: item.priority)
        }
        let next = InboxView(revision: view.revision,
            algorithm: view.algorithm, basis: view.basis, entries: view.entries,
            replies: replies, listItems: items, freeOrderVersion: view.freeOrderVersion)
        // Writing the view is itself a revision; an unchanged result ends the cycle.
        guard next != view else { return }
        try domain.setFixtureInboxView(next, context: context)
        // Like populate(), publish the stored view to the presented Inbox.
        try viewModel.refreshFromDurableStore()
    }
}


#if DEBUG
private struct FocusURLFeedHost: View {
    @State private var fixture: FocusURLFeedFixture?

    var body: some View {
        ZStack {
            if let fixture {
                LiveContentView(store: fixture.store, samples: SampleLibrary(), launch: fixture.launch)
            }
        }
        .task {
            guard fixture == nil else { return }
            do {
                let fixture = try FocusURLFeedFixture()
                self.fixture = fixture
                await fixture.connection.runForeground()
            } catch {
                preconditionFailure("The Focus URL test feed could not be set up: \(error)")
            }
        }
    }
}

@MainActor
private final class FocusURLFeedFixture {
    let store: LivePresentationStore
    let launch: NativeAppLaunch
    let connection: ClientAPIv2Connection
    private let transport: FocusURLFeedTransport

    init() throws {
        let arguments = ProcessInfo.processInfo.arguments
        store = if arguments.contains("--focus-thread-shows") {
            try NativeAppLaunch.makeThreadShowTestStore()
        } else {
            try NativeAppLaunch.makeFYITestStore(includeInboxSortRows: arguments.contains("--focus-message-shows"))
        }
        launch = NativeAppLaunch(initialState: .live(store))
        let context = store.notificationContext
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let attempt = UUID()
        let lifecycle = NativeRelayLifecycle.shared
        transport = FocusURLFeedTransport(deviceID: context.identity.deviceID.rawValue,
                                          personID: context.identity.personID.rawValue,
                                          systemURL: UIApplication.openSettingsURLString)
        let focus = ClientAPIFocusChannel(transport: transport, errors: NoopErrorLog()) { show, receivedAt in
            await lifecycle.receiveV2Show(show, receivedAt: receivedAt, attempt: attempt)
        }
        connection = try ClientAPIv2Connection(transport: transport, repository: repository, context: context,
            directory: nil, errors: NoopErrorLog(), onShow: { await focus.received(feedShow: $0) })
        try connection.model.rebaseline(items: [], counts: APICounts(unresolved: 0), position: 1)
        lifecycle.installV2Connection(connection, context: context, attempt: attempt)
    }
}

private final class FocusURLFeedTransport: ClientAPITransport {
    let events = AsyncThrowingStream<FeedEvent, any Error>.makeStream()
    private let deviceID: String
    private let personID: String
    private let systemURL: String

    init(deviceID: String, personID: String, systemURL: String) {
        self.deviceID = deviceID
        self.personID = personID
        self.systemURL = systemURL
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        for event in ["web", "replacement", "system", "older-message", "newer-message", "newer-chat",
                      "older-thread", "standalone-thread"] {
            let name = "co.clicketyclacks.harklight-test.focus-url.\(event)" as CFString
            // The runner signals a feed event without tapping the app or disturbing editor focus.
            CFNotificationCenterAddObserver(center, Unmanaged.passUnretained(self).toOpaque(),
                { _, observer, name, _, _ in
                    guard let observer, let name else { return }
                    let transport = Unmanaged<FocusURLFeedTransport>.fromOpaque(observer).takeUnretainedValue()
                    transport.pushShow(named: name.rawValue as String)
                }, name, nil, .deliverImmediately)
        }
    }

    deinit {
        CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                               Unmanaged.passUnretained(self).toOpaque())
    }

    private func pushShow(named name: String) {
        let destination: String
        switch name.split(separator: ".").last {
        case "web": destination = #""target":"url","url":"https://example.com""#
        case "replacement": destination = #""target":"url","url":"https://example.org""#
        case "older-message": destination = #""target":"message","item_id":"sort-higher""#
        case "newer-message": destination = #""target":"message","item_id":"sort-newer""#
        case "newer-chat": destination = #""target":"chat","item_id":"sort-newer""#
        case "older-thread": destination = #""target":"thread","item_id":"thread-first""#
        case "standalone-thread": destination = #""target":"thread","item_id":"filler-1""#
        default: destination = #""target":"url","url":"\#(systemURL)""#
        }
        let data = Data(#"{"show_id":"\#(UUID().uuidString)","device_id":"\#(deviceID)",\#(destination),"held_ms":0}"#.utf8)
        events.continuation.yield(.show(data))
    }

    func send(_ request: APIRequest) async throws -> APIResponse {
        let body: String
        switch request.path {
        case "/v2/me":
            body = #"{"account":{"state":"active"},"features":{},"limits":{},"api":{"version":"\#(HarklightAPIVersion.pin)"},"server":{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},"principal":{"person_id":"\#(personID)","device_id":"\#(deviceID)"}}"#
        case "/v2/items/sort-higher", "/v2/items/sort-newer":
            let itemID = String(request.path.dropFirst("/v2/items/".count))
            let title = itemID == "sort-higher" ? "Older priority message" : "Newest posted message"
            body = #"{"rev":3,"item":{"item_id":"\#(itemID)","rev":3,"sender":"fixture:sort","request_revision":1,"message":{"title":"\#(title)"},"files":[],"seen":false,"rank":{"key":"a","section":"current"},"chat":{"available":true,"started":true}}}"#
        case "/v2/items/thread-first", "/v2/items/filler-1":
            let isThreadItem = request.path.hasSuffix("/thread-first")
            let itemID = isThreadItem ? "thread-first" : "filler-1"
            let title = isThreadItem ? "First in thread" : "Inbox message 1"
            let thread = isThreadItem ? #","thread":"sort-review-thread""# : ""
            body = #"{"rev":3,"item":{"item_id":"\#(itemID)","rev":3,"sender":"fixture:sort","request_revision":1,"message":{"title":"\#(title)"},"files":[],"seen":false,"chat":{"started":false},"rank":{"key":"a","section":"current"}\#(thread)}}"#
        case "/v2/items/sort-newer/entries":
            body = #"{"rev":3,"older":false,"entries":[]}"#
        default: throw URLError(.unsupportedURL)
        }
        return APIResponse(status: 200, requestID: "fixture", body: Data(body.utf8))
    }

    func changeFeed(after: Rev) -> AsyncThrowingStream<FeedEvent, any Error> {
        events.continuation.yield(.opened(requestID: "fixture"))
        return events.stream
    }

    func changeBatch(after: Rev) async throws -> FeedBatch {
        FeedBatch(changes: [], rev: after, more: false)
    }
}
#endif

/// A memory-only v2 cache exercises the real composer queue without enrolling
/// an account or attaching a transport. Queued messages stay in Sending.
@MainActor
private struct ConversationInsetTestHost: View {
    private let store: LivePresentationStore
    private let key: RequestKey
    @State private var showsChat = false

    init() {
        do {
            let context = ProfileContext(identity: ProfileIdentity(
                trustedRelayAuthority: ExactText("local-test"),
                personID: ExactText("local-reader"), deviceID: ExactText("local-device")),
                transportMode: .relay)
            let domain = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
            let key = RequestKey(accountScope: context.identity.personID,
                senderID: ExactText("margin-example"), messageID: ExactText("margin-item"))
            var model = ServerModelV2()
            let item = #"{"item_id":"margin-item","rev":1,"sender":"margin-example","request_revision":1,"message":{"title":"Chat margin example"},"files":[],"seen":false,"chat":{"started":true,"available":true,"reply_rank_key":"a"},"rank":{"key":"a","section":"current"}}"#
            model.putForTesting(try APIItem(json: JSONValue.parse(Data(item.utf8))))
            for index in 1...30 {
                let earlier = #"{"entry_id":"margin-earlier-\#(index)","item_id":"margin-item","rev":\#(index + 1),"position":\#(index),"kind":"reply","author":"person","request_revision":1,"text":"Earlier message \#(index) keeps enough conversation history to exercise opening and scrolling to a turn."}"#
                model.putForTesting(try APIEntry(json: JSONValue.parse(Data(earlier.utf8))))
            }
            let entry = #"{"entry_id":"margin-existing","item_id":"margin-item","rev":32,"position":31,"kind":"reply","author":"person","request_revision":1,"text":"An existing message keeps its margins. This longer message wraps across several lines in the chat popover before a new message is sent."}"#
            model.putForTesting(try APIEntry(json: JSONValue.parse(Data(entry.utf8))))
            try domain.restoreCachedServerState(
                ServerModelV2Projection.cachedState(model, identity: context.identity), context: context)
            self.store = ProcessInfo.processInfo.arguments.contains("--harklight-test-chat-insets-saved")
                ? try LivePresentationStore(disconnectedStore: domain, context: context)
                : try LivePresentationStore(store: domain, context: context)
            self.key = key
        } catch { preconditionFailure("Cannot prepare Chat margin example: \(error)") }
    }

    var body: some View {
        NavigationStack {
            Text("Chat margin example")
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        DetailChatPopoverButton(isPresented: $showsChat, hasUnreadReply: false,
                            fillsScreen: true, open: { showsChat = true }) {
                            ConversationPanel(store: store, key: key, sender: "Example sender", title: "Chat margin example",
                                initialScrollTarget: ConversationScrollTarget(serial: 1, request: key,
                                    turnID: ExactText("margin-existing"), replySequence: nil))
                        }
                    }
                }
        }
    }
}

/// Real detail surfaces and Chat presentations, with local-only model content.
@MainActor
private struct ChatHintTestHost: View {
    private let fixture: SampleFixtureDomain
    private let requests: [PresentedRequest]
    @AppStorage("chatAgentHintEncounterCount") private var encounterCount = 0

    init() {
        do {
            let fixture = try SampleFixtureDomain()
            try fixture.populate()
            let requestMessage = SampleCatalog.messages.first { $0.id == "sample-approval-0" }!
            let fyiMessage = SampleCatalog.messages.first { $0.id == "sample-information-0" }!
            let progressKey = RequestKey(accountScope: fixture.context.identity.personID,
                senderID: ExactText("Example agent"), messageID: ExactText("hint-progress"))
            let payload = try JSONValue.parse(Data(#"{"title":"Progress example","message_type":"progress","progress":{"updated_at":"2026-12-17T00:00:00Z","percent":25,"stage":"coding","segments":[{"stage":"coding","width":25}]}}"#.utf8))
            try fixture.domain.registerFixtureRequests([
                StoredRequest(key: progressKey, originalPayload: payload)
            ], context: fixture.context)
            let sequence = try fixture.domain.conversationSnapshot(context: fixture.context).cursor + 1
            try fixture.domain.applyConversation(ConversationEvent(sequence: sequence,
                binding: ConversationBinding(request: progressKey, revision: 1),
                fact: .request(sessionHandle: ExactText("local-session-hint-progress"), payload: payload)),
                context: fixture.context)
            try fixture.viewModel.refreshFromDurableStore()
            self.fixture = fixture
            requests = [fixture.viewModel.request(for: fixture.key(for: requestMessage))!,
                        fixture.viewModel.request(for: fixture.key(for: fyiMessage))!,
                        fixture.viewModel.request(for: progressKey)!]
        } catch { preconditionFailure("Cannot prepare Chat hint examples: \(error)") }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(requests.enumerated()), id: \.element.key) { index, request in
                    NavigationLink(value: index) {
                        Text(["Request example", "FYI example", "Progress example"][index])
                    }
                    .accessibilityIdentifier("chat-hint-example-\(index)")
                }
                Text("Encounters: \(encounterCount)")
                    .accessibilityIdentifier("chat-hint-count")
            }
            .navigationTitle("Messages")
            .navigationDestination(for: Int.self) { index in
                let request = requests[index]
                if let progress = request.messageProgress {
                    ProgressMessageDetail(request: request, progress: progress,
                                          store: fixture.viewModel, context: .standalone)
                } else {
                    LiveRequestDetail(request: request, store: fixture.viewModel)
                }
            }
        }
    }
}

private struct ChatHintCounterProbe: View {
    @AppStorage("chatAgentHintEncounterCount") private var encounterCount = 0
    var body: some View {
        Text("Encounters: \(encounterCount)")
            .font(.caption2)
            .accessibilityIdentifier("chat-hint-count")
    }
}
