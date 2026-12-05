import SwiftUI
import AttentionDomain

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
    @State private var didInjectReplyWhileChatWasOpen = false

    init() {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--progress-rendered") || arguments.contains("--harklight-test-inbox-list-column")
            || arguments.contains("--free-rendered") || arguments.contains("--message-icon-comparison") {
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
                if ProcessInfo.processInfo.arguments.contains("--harklight-test-revised-answer") {
                    RevisedAnswerTestHost()
                } else if ProcessInfo.processInfo.arguments.contains("--harklight-test-chat-scroll") {
                    ConversationScrollTestHost()
                } else if ProcessInfo.processInfo.arguments.contains("--progress-rendered") {
                    ProgressRenderedHost()
                } else if ProcessInfo.processInfo.arguments.contains("--message-icon-comparison") {
                    MessageIconComparisonCaptureHost()
                } else if ProcessInfo.processInfo.arguments.contains("--free-rendered") {
                    FreeRenderedHost()
                } else if ProcessInfo.processInfo.arguments.contains("--harklight-test-inbox-list-column") {
                    InboxListColumnCaptureHost()
                } else if let conversationFixture {
                    LiveContentView(store: conversationFixture.viewModel, samples: samples,
                                    testNotificationNavigation: testNotificationNavigation,
                                    testNotificationRouter: .shared,
                                    testOpenForegroundChatIndicator: openTestChatIndicator,
                                    testConversationSheetDidAppear: testChatSheetDidAppear,
                                    testNotificationChatRouteDidOpen: consumeTestChatRoute)
                } else if let prototypeFixture {
                    if let presentation = prototypeFixture.presentationStore {
                        LiveContentView(store: presentation, samples: samples,
                                        fixtureStore: prototypeFixture,
                                        testNotificationNavigation: testNotificationNavigation,
                                        testNotificationRouter: .shared,
                                        testOpenForegroundChatIndicator: openTestChatIndicator,
                                        testConversationSheetDidAppear: testChatSheetDidAppear,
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
            .uiDiagnostics("foreground-notification-state", foregroundNotificationState)
            .preferredColorScheme(testColorScheme)
            .foregroundChatNotificationLayer(includeAppLaunch: false,
                                             testRouter: .shared,
                                             testOpen: openTestChatIndicator)
            .overlay(alignment: .bottom) {
                if ProcessInfo.processInfo.arguments.contains("--harklight-test-replace-notification") {
                    Button("Next notification") {
                        receiveTestChatReply(for: "sample-information-0", titleOverride: "Another library update")
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("replace-foreground-notification")
                    .padding(.bottom, 80)
                }
            }
            .modifier(WorkspaceViewportTestChrome())
            .task {
                if ProcessInfo.processInfo.arguments.contains("--harklight-samples") { samples.populate() }
                prepareTestChatIndicatorIfRequested()
                await conversationFixture?.followReplyItemReadPositions()
            }
        }
    }

    private var foregroundNotificationState: String {
        guard let conversationFixture,
              let message = SampleCatalog.messages.first(where: { $0.id == "sample-information-0" }) else {
            return "fixture=unavailable"
        }
        let key = conversationFixture.key(for: message)
        let seen = conversationFixture.viewModel.request(for: key)?.informationalSeenStatus
            .map { String(describing: $0) } ?? "none"
        return "seen=\(seen) navigation=\(UIDiagnostics.describe(testNotificationNavigation?.request))"
    }

    private var testColorScheme: ColorScheme? {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--harklight-test-inbox-list-dark") { return .dark }
        if arguments.contains("--harklight-test-inbox-list-light") { return .light }
        if arguments.contains("--harklight-test-chat-status-dark") { return .dark }
        if arguments.contains("--harklight-test-chat-status-light") { return .light }
        return nil
    }

    private func prepareTestChatIndicatorIfRequested() {
        guard !didPrepareNotificationFixture else { return }
        didPrepareNotificationFixture = true

        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--harklight-test-inline-chat-sender"), let conversationFixture {
            let message = SampleCatalog.messages.first { $0.id == "sample-information-0" }!
            testNotificationNavigation = NativeInboxNavigation(
                serial: 1, request: conversationFixture.key(for: message), opensChat: false)
            return
        }
        if arguments.contains("--harklight-test-foreground-chat-indicator-over-chat") {
            guard let conversationFixture,
                  let message = SampleCatalog.messages.first(where: { $0.id == "sample-information-2" }) else {
                preconditionFailure("The local fixture has no other chat to keep open while a reply arrives.")
            }
            testNotificationNavigation = NativeInboxNavigation(
                serial: 1, request: conversationFixture.key(for: message), opensChat: true)
            return
        }

        guard arguments.contains("--harklight-test-foreground-chat-indicator") else { return }
        receiveTestChatReply(for: "sample-information-0")
    }

    private func receiveTestChatReply(for messageID: String, titleOverride: String? = nil) {
        guard let conversationFixture,
              let message = SampleCatalog.messages.first(where: { $0.id == messageID }) else {
            preconditionFailure("The local chat notification fixture could not be found.")
        }
        let key = conversationFixture.key(for: message)
        guard conversationFixture.viewModel.conversation(for: key)?.latestAgentReply != nil else {
            preconditionFailure("The local chat fixture has no agent reply for the notification route.")
        }
        let locator = NativeNotificationLocator(v2Request: key, bindingID: ExactText("local-fixture-binding"),
            deviceID: ExactText("local-fixture-device"), serverID: "local-fixture-server", target: "chat")
        let router = NativeNotificationRouter.shared
        let longText = ProcessInfo.processInfo.arguments.contains("--harklight-test-long-notification")
        let title = titleOverride ?? (longText ? "The library review is ready, with an updated agenda and notes for the next planning session" : "Agent reply")
        let body = longText ? String(repeating: "The library review includes the revised timeline, a summary of the changes, and the questions we still need to discuss. You can read the details and reply when you have time; no immediate action is needed. ", count: 4) : "A new chat reply is ready."
        guard router.receiveForegroundNotification(.null, locator: locator, title: title, body: body),
              router.foregroundChatIndicator != nil else {
            preconditionFailure("The local chat fixture notification was not recognized as a chat target.")
        }
    }

    private func openTestChatIndicator() {
        guard let indicator = NativeNotificationRouter.shared.foregroundChatIndicator,
              let consumed = NativeNotificationRouter.shared.consumeForegroundChatIndicator(id: indicator.id) else {
            return
        }
        let serial = (testNotificationNavigation?.serial ?? 0) &+ 1
        testNotificationNavigation = NativeInboxNavigation(
            serial: serial, request: consumed.request, opensChat: true)
    }

    private func testChatSheetDidAppear() {
        guard ProcessInfo.processInfo.arguments.contains(
                "--harklight-test-foreground-chat-indicator-over-chat"),
              !didInjectReplyWhileChatWasOpen else { return }
        didInjectReplyWhileChatWasOpen = true
        receiveTestChatReply(for: "sample-information-0")
    }

    private func consumeTestChatRoute(_ serial: UInt64) {
        guard let route = testNotificationNavigation, route.serial == serial,
              route.opensChat, let request = route.request else { return }
        testNotificationNavigation = NativeInboxNavigation(serial: serial, request: request)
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

    init() {
        do {
            let fixture = try SampleFixtureDomain()
            try fixture.populate()
            let message = SampleCatalog.messages.first { $0.id == "sample-information-0" }!
            let key = fixture.key(for: message)
            let binding = ConversationBinding(request: key, revision: 1)
            for index in 1...40 {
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
                do {
                    let sequence = try fixture.domain.conversationSnapshot(context: fixture.context).cursor + 1
                    let binding = ConversationBinding(request: key, revision: 1)
                    let turn = ConversationTurn(id: ExactText("scroll-arrival-\(arrivals + 1)"), binding: binding,
                        author: .origin, sessionHandle: ExactText("local-session-sample-information-0"),
                        text: ExactText("New arrival \(arrivals + 1)"), kind: .reply)
                    try fixture.domain.applyConversation(ConversationEvent(sequence: sequence,
                        binding: binding, fact: .turn(turn)), context: fixture.context)
                    try fixture.viewModel.refreshFromDurableStore()
                    arrivals += 1
                } catch { preconditionFailure("Cannot receive reply: \(error)") }
            }
            .accessibilityIdentifier("receive-scroll-reply")
            ConversationPanel(store: fixture.viewModel, key: key, sender: "Example sender", title: "Scroll history")
        }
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
