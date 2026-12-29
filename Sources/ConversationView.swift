import HarklightNativeRelay
import AttentionDomain
import Observation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import QuickLook

private struct V2DiscussionOnOpen: ViewModifier {
    let store: LivePresentationStore
    let key: RequestKey
    @Binding var loadedHistoryKey: RequestKey?
    @Environment(\.scenePhase) private var scenePhase
    @State private var retry = 0
    @State private var loadFailed = false

    private struct Load: Equatable {
        let key: RequestKey
        let retry: Int
        let isActive: Bool
    }

    func body(content: Content) -> some View {
        if !store.isLocalExample, !store.isReadOnly {
            VStack(spacing: 0) {
                if loadFailed {
                    HStack {
                        Text("Couldn’t load this conversation.")
                        Button("Retry") { retry += 1 }
                    }
                }
                content
            }
            .task(id: Load(key: key, retry: retry, isActive: scenePhase == .active)) {
                guard scenePhase == .active else { return }
                loadFailed = false
                let loaded = await store.loadDiscussionOnOpen(key)
                guard !Task.isCancelled else { return }
                loadFailed = !loaded
                if loaded, loadedHistoryKey != key, store.refreshCompletedDiscussionLoad(key) {
                    loadedHistoryKey = key
                }
            }
        } else {
            content
        }
    }
}

enum ConversationPanelEmptyState: Equatable {
    case noChat
    case historyPending
    case chatUnavailable
    case connectionUnavailable
    case offline

    @MainActor
    static func resolve(availability: NativeConversationAvailability.State,
                        isRefreshing: Bool,
                        hasConnectionWarning: Bool,
                        canCheckAvailability: Bool) -> Self {
        if availability == .unavailable { return .chatUnavailable }
        if isRefreshing { return .historyPending }
        if hasConnectionWarning { return .connectionUnavailable }

        switch availability {
        case .unavailable:
            return .chatUnavailable
        case .available:
            return .noChat
        case .unconfirmed:
            return canCheckAvailability ? .historyPending : .offline
        }
    }
}

enum ConversationPanelText {
    static let supersededReadOnlyReason: LocalizedStringResource =
        "This request was replaced. You can browse its chat history, but cannot send new messages."
}

private struct FocusVisibleGeometry: Equatable {
    var frames: [String: CGRect] = [:]
    var visibleRect: CGRect = .null
}

private struct FocusVisibleGeometryKey: PreferenceKey {
    static let defaultValue = FocusVisibleGeometry()

    static func reduce(value: inout FocusVisibleGeometry,
                       nextValue: () -> FocusVisibleGeometry) {
        let next = nextValue()
        value.frames.merge(next.frames, uniquingKeysWith: { _, latest in latest })
        if !next.visibleRect.isNull { value.visibleRect = next.visibleRect }
    }
}

extension EnvironmentValues {
    @Entry var isFYIDetail = false
    @Entry var chatUsesPresentationCorners = false
}

@MainActor
struct ConversationPanel: View {
    let store: LivePresentationStore
    let key: RequestKey
    let sender: String
    let title: String
    /// Scrolls this turn into view when the panel opens from a reply item.
    var initialScrollTarget: ConversationScrollTarget? = nil
    var onDismissChat: (() -> Void)? = nil
    var discussionUnavailableReason: LocalizedStringResource? = nil
    var showsSavedHistoryOnly = false
    @State private var inspectedFile: ConversationFile?
    /// Chat's current height, which shrinks while the keyboard is up.
    @State private var panelHeight: CGFloat = 0
    @State private var inspectedFileRevision: UInt64?
    @State private var previewURL: URL?
    @State private var openingFile = false
    @State private var fileOpenRequest: UUID?
    @State private var fileError: String?
    /// Where Chat's visible content starts, below any bar over it, in global
    /// coordinates. A side panel can reach the window top under the message's
    /// navigation bar, so the top-drag zone is measured from here too.
    @State private var visibleContentTop: CGFloat = 0
    @State private var loadedHistoryKey: RequestKey?
    @State private var sendMorph = ChatSendMorph()
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.chatUsesPresentationCorners) private var usesPresentationCorners
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.messageTextSize) private var messageTextSize
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isFYIDetail) private var isFYIDetail

    private var canReportItemFocus: Bool {
        !store.isReadOnly && (!isFYIDetail || NativeFocusSelection.canReportFYIItem(in: store))
    }

    private var thread: ConversationThread? { store.conversation(for: key) }
    private var revision: UInt64 { thread?.currentRevision ?? 1 }
    private var draft: ConversationDraft { store.conversationDraft(for: key, revision: revision) }
    /// Discussion that was never sent. Closure marks a saved draft rejected
    /// without an operation; a draft that was sent shows as a pending submission.
    private var closedChatUnsentDraft: ConversationDraft? {
        let draft = draft
        guard draft.operationID == nil,
              !draft.text.rawValue.isEmpty || !draft.files.isEmpty else { return nil }
        switch draft.disposition {
        case .saved, .rejected: return draft
        case .submitting, .outcomeUnknown, .acceptedPendingReplay: return nil
        }
    }
    private var composerEdgeInset: CGFloat {
        if verticalSizeClass == .compact { return 4 }
        return usesPresentationCorners ? 16 : 12
    }

    private func dismissChat() {
        guard !showsSavedHistoryOnly else { return }
        if let onDismissChat {
            onDismissChat()
        } else {
            dismiss()
        }
    }

    /// Measure the inline dismissal zone from the visible panel below the
    /// navigation bar, in the same coordinate space as the drag.
    private var topDragLimit: CGFloat {
        onDismissChat == nil ? 96 : max(96, visibleContentTop + 46)
    }

    /// The inline side panel closes with a downward drag from its top. Sideways
    /// drags never close Chat: they move the composer's cursor and selection.
    private var chatDismissGesture: some Gesture {
        DragGesture(minimumDistance: 80, coordinateSpace: .global)
            .onEnded { value in
                let horizontal = value.translation.width
                let vertical = value.translation.height
                guard vertical >= 80, vertical > abs(horizontal) * 1.35,
                      value.startLocation.y <= topDragLimit else { return }
                dismissChat()
            }
    }

    private func hasNotAcceptedCardForRetainedAnswer(thread: ConversationThread,
                                                      request: PresentedRequest?) -> Bool {
        guard thread.isRetracted,
              let request,
              request.lifecycleStatus != .superseded,
              request.supersededByMessageKeys.isEmpty else { return false }
        let attemptedAnswer = AnswerConfirmationText.formatted(
            accountAnswerOutcome: nil,
            submittedAnswer: request.submittedAnswer,
            projection: request.projection)
        return LiveRequestDetail.shouldShowNotAcceptedConfirmation(
            isRetracted: true,
            isSupersedesReadOnly: false,
            ownOutcome: request.receiptFacts?.ownOutcome,
            relayOutcome: request.intentReceipt?.relayOutcome,
            attemptedAnswerText: attemptedAnswer,
            ownAnswerWasRefusedByRetraction: request.ownAnswerWasRefusedByRetraction)
    }

    var body: some View {
        VStack(spacing: 0) {
            if !showsSavedHistoryOnly, onDismissChat != nil {
                // Close has its own row so it never covers a banner or its action.
                HStack {
                    Spacer()
                    Button(role: .close) { dismissChat() }
                        .accessibilityIdentifier("conversation-close")
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .contentShape(Rectangle())
            }
            ErrorLogContextBanner(surface: .thread)
            if let thread {
                let request = store.request(for: key)
                let hasNotAcceptedCard = hasNotAcceptedCardForRetainedAnswer(thread: thread,
                                                                              request: request)
                ConversationHistoryContent(store: store, key: key, revision: revision,
                    thread: thread, pendingSubmissions: showsSavedHistoryOnly
                        ? [] : ConversationPendingSubmission.rows(in: thread),
                    request: request, sender: sender,
                    local: store.isLocalExample,
                    terminalLabel: thread.terminal.map {
                        thread.isRetracted ? store.retractionLabel(key) : "Request \($0.rawValue)"
                    },
                    hasNotAcceptedCardForRetainedAnswer: hasNotAcceptedCard,
                    retractedUnsentDraft: !showsSavedHistoryOnly && thread.isRetracted && !thread.isComposerOpen
                        ? closedChatUnsentDraft : nil,
                    initialScrollTarget: initialScrollTarget,
                    historyLoaded: store.isLocalExample || store.isReadOnly || loadedHistoryKey == key,
                    dynamicTypeSize: dynamicTypeSize,
                    messageTextSize: messageTextSize,
                    inspect: { file, fileRevision in
                        fileError = nil
                        inspectedFile = file
                        inspectedFileRevision = fileRevision
                    })
                    .equatable()
                    .id([store.notificationContext.identity.trustedRelayAuthority,
                         key.accountScope, key.senderID, key.messageID])
                if let error = store.conversationError(for: key, revision: revision) {
                    Text(error).font(.caption).foregroundStyle(.hkSecondary).padding(.horizontal)
                }
                if showsSavedHistoryOnly || !thread.isComposerOpen || store.isReadOnly {
                    Label(thread.isComposerOpen ? "Read only" : "Chat closed · Read only", systemImage: "lock")
                        .font(.caption).foregroundStyle(.hkSecondary)
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .accessibilityIdentifier("conversation-availability")
                }
                if !showsSavedHistoryOnly && thread.isComposerOpen && !store.isReadOnly {
                    if let message = store.conversationUnavailableMessage {
                        Text(message)
                            .font(.callout)
                            .foregroundStyle(.hkSecondary)
                            .padding()
                            .accessibilityIdentifier("conversation-unavailable")
                    } else if let discussionUnavailableReason {
                        Label(discussionUnavailableReason, systemImage: "lock")
                            .font(.callout)
                            .foregroundStyle(.hkSecondary)
                            .padding(.horizontal)
                            .accessibilityIdentifier("conversation-read-only-reason")
                    } else if !store.isReadOnly {
                        ConversationComposer(store: store, key: key, revision: revision, agentName: sender,
                            inspect: { file, fileRevision in
                                fileError = nil
                                inspectedFile = file
                                inspectedFileRevision = fileRevision
                            }, onContentTouch: { activatePassivePushContent() })
                            .padding(.top, verticalSizeClass == .compact ? 4 : 12)
                            .padding([.horizontal, .bottom], composerEdgeInset)
                            .simultaneousGesture(TapGesture().onEnded { activatePassivePushContent() })
                    }
                }
            } else {
                Group {
                    switch ConversationPanelEmptyState.resolve(
                        availability: store.conversationAvailabilityState,
                        isRefreshing: store.isRefreshing,
                        hasConnectionWarning: store.connectionWarning != nil,
                        canCheckAvailability: store.canCheckConversationAvailability
                    ) {
                    case .noChat:
                        ContentUnavailableView("No chat", systemImage: "bubble.left.and.bubble.right",
                            description: Text("The agent that sent this didn’t open a chat for it. You can still respond to the message itself."))
                            .accessibilityIdentifier("conversation-no-chat-empty-state")
                    case .historyPending:
                        ContentUnavailableView("Chat history hasn’t arrived yet", systemImage: "bubble.left.and.bubble.right",
                            description: Text("Messages will appear here as they arrive."))
                            .accessibilityIdentifier("conversation-history-pending")
                    case .chatUnavailable:
                        ContentUnavailableView("Chat unavailable", systemImage: "bubble.left.and.bubble.right",
                            description: Text("Chat is not available on this server yet."))
                            .accessibilityIdentifier("conversation-unavailable")
                    case .connectionUnavailable:
                        ContentUnavailableView("Chat status unavailable", systemImage: "wifi.slash",
                            description: Text("The server connection could not confirm whether a chat was opened."))
                            .accessibilityIdentifier("conversation-status-unavailable")
                    case .offline:
                        ContentUnavailableView("Chat status unavailable offline", systemImage: "wifi.slash",
                            description: Text("This offline view cannot confirm whether a chat was opened."))
                            .accessibilityIdentifier("conversation-status-offline")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
            }
        }
        // Only the inline side panel keeps the pull-down from its top edge;
        // the popover closes by Close or a tap outside, never by a drag inside.
        .simultaneousGesture(chatDismissGesture, isEnabled: onDismissChat != nil)
        .overlay(alignment: .topLeading) { ChatSendMorphCopy(morph: sendMorph) }
        .uiDiagnostics("chat-send-morph-diagnostics", sendMorph.diagnosticSummary)
        .coordinateSpace(.named(ChatSendMorph.coordinateSpace))
        .environment(\.chatSendMorph, sendMorph)
        .onGeometryChange(for: CGFloat.self) { proxy in
            // The global frame starts below the navigation bar already.
            // The drag's global start location uses that same origin.
            proxy.frame(in: .global).minY
        } action: { visibleContentTop = $0 }
        .modifier(V2DiscussionOnOpen(store: store, key: key, loadedHistoryKey: $loadedHistoryKey))
        .onAppear {
            reportEmptyChatFocusIfNeeded()
        }
        .onDisappear {
            if canReportItemFocus {
                NativeFocusReporter.shared.conversationDismissed(
                    senderID: key.senderID.rawValue, messageID: key.messageID.rawValue)
            }
        }
        .onChange(of: key) { _, _ in
            reportEmptyChatFocusIfNeeded()
        }
        .onChange(of: thread == nil) { _, _ in reportEmptyChatFocusIfNeeded() }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panelHeight = $0 }
        .environment(\.chatComposerMaxHeight, ChatComposerSizing.maxHeight(forPanelHeight: panelHeight))
        .accessibilityAction(.escape) { dismissChat() }
        .accessibilityAction(named: "Dismiss chat") { dismissChat() }
        .uiDiagnostics("conversation-ui-diagnostics", store.uiDiagnosticSummary(for: key, revision: revision))
        .chatReplyResponseTestControls(historyLoaded: loadedHistoryKey == key, turnCount: thread?.turns.count ?? 0)
        .sheet(item: $inspectedFile) { file in
            NavigationStack {
                Form {
                    LabeledContent("File", value: file.name.rawValue)
                    LabeledContent("Original bytes", value: String(file.byteCount))
                    Text("SHA-256").font(.headline)
                    Text(file.sha256.rawValue).font(.caption.monospaced()).textSelection(.enabled)
                    if !store.isLocalExample {
                        Button {
                            openingFile = true
                            fileError = nil
                            fileOpenRequest = UUID()
                        } label: {
                            HStack(spacing: 6) {
                                if openingFile { ConversationActivitySymbol() }
                                Text(openingFile ? "Downloading…" : (fileError != nil ? "Retry download" : (store.isReadOnly ? "Open saved file" : "Open file")))
                            }.frame(minHeight: 50)
                        }.disabled(openingFile || (store.isReadOnly && !store.hasCachedConversationPreview(file)))
                        if store.isReadOnly && !store.hasCachedConversationPreview(file) {
                            Text("This file is not saved locally on this phone. The archive will not download it.")
                                .font(.caption).foregroundStyle(.hkSecondary)
                        }
                    }
                    if let fileError { Text(fileError).font(.caption).foregroundStyle(.hkSecondary) }
                    Text("Transfer and agent-reported use are separate facts. A completed transfer does not establish that the agent read this file.")
                        .font(.caption).foregroundStyle(.hkSecondary)
                }
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { inspectedFile = nil } } }
                .task(id: fileOpenRequest) {
                    guard fileOpenRequest != nil else { return }
                    do {
                        let url = try await store.prepareConversationPreview(file, for: key,
                            revision: inspectedFileRevision ?? revision)
                        guard !Task.isCancelled else { return }
                        previewURL = url
                    } catch {
                        guard !Task.isCancelled else { return }
                        if case ConversationError.fileMediaTypeMismatch = error {
                            fileError = "\(file.name.rawValue) could not be opened. The downloaded file type did not match the attachment."
                        } else {
                            fileError = "\(file.name.rawValue) could not be opened (\(error)). Its saved metadata and draft are retained."
                        }
                    }
                    openingFile = false
                }
                .onDisappear { fileOpenRequest = nil; openingFile = false }
                .quickLookPreview($previewURL)
            }
        }
    }

    private func activatePassivePushContent() {
        guard !store.isLocalExample else { return }
        NativePushedViewCoordinator.shared.contentWasTouched(key)
    }

    private func reportEmptyChatFocusIfNeeded() {
        guard canReportItemFocus, !store.isLocalExample, thread == nil else { return }
        NativeFocusReporter.shared.conversationAppeared(
            senderID: key.senderID.rawValue,
            messageID: key.messageID.rawValue,
            visibility: .noTurns)
    }

}

enum ConversationHistoryAnchor: Hashable {
    case terminalStatus

    /// The space below the newest message.
    static let endGap: CGFloat = 16

    static func arrivalTarget<ID: Hashable>(last: ID?, showsTerminalStatus: Bool) -> AnyHashable? {
        guard let last else { return nil }
        return showsTerminalStatus ? AnyHashable(Self.terminalStatus) : AnyHashable(last)
    }
}

struct ConversationScrollTarget: Equatable {
    let serial: UInt64
    let request: RequestKey
    let turnID: ExactText?
    let replySequence: UInt64?

    func loadedTurn(in turns: [ConversationTurn]) -> ExactText? {
        if let turnID {
            return turns.first { $0.binding.request == request && $0.id == turnID }?.id
        }
        guard let replySequence else { return nil }
        return turns.first {
            $0.binding.request == request && $0.conversationSequence == replySequence &&
                $0.kind == .reply && $0.author == .origin
        }?.id
    }
}

struct ConversationOpeningPosition {
    struct History: Equatable {
        let turns: [ConversationTurn]
        let loaded: Bool
    }

    enum Move: Equatable {
        case target(ExactText)
        case restore(ExactText)
        case newest(ExactText)
        case initialNewest(ExactText)
        /// The person's own message joined the history; it always comes into view.
        case ownSend(ExactText)
    }

    private var initialized = false
    private var needsDefaultPosition = false
    private var pendingTarget: ConversationScrollTarget?
    private var savedTurn: ExactText?
    private var preserveThroughLoad = false
    /// The operation the person just sent, until its replayed turn lands or they move.
    private var justSentOperation: UUID?

    var hasPendingPosition: Bool { pendingTarget != nil || savedTurn != nil }

    mutating func begin(target: ConversationScrollTarget?, saved: ExactText?) {
        if let target {
            needsDefaultPosition = false
            pendingTarget = target
            savedTurn = nil
            preserveThroughLoad = true
        } else if !initialized {
            needsDefaultPosition = saved == nil
            savedTurn = saved
            preserveThroughLoad = saved != nil
        }
        initialized = true
    }

    mutating func movedByUser() {
        justSentOperation = nil
        needsDefaultPosition = false
        pendingTarget = nil
        savedTurn = nil
        preserveThroughLoad = true
    }

    func permitsArrivalScroll(afterLoadedHistory: Bool) -> Bool {
        !hasPendingPosition && (afterLoadedHistory || !preserveThroughLoad)
    }

    mutating func resolve(in history: History, fallback: ExactText?) -> Move? {
        if let pendingTarget {
            if let turn = pendingTarget.loadedTurn(in: history.turns) {
                self.pendingTarget = nil
                return .target(turn)
            }
            guard history.loaded else { return nil }
            self.pendingTarget = nil
            savedTurn = fallback
        }
        if needsDefaultPosition, let newest = history.turns.last {
            needsDefaultPosition = false
            return .initialNewest(newest.id)
        }
        let turn = savedTurn.flatMap { saved in history.turns.first { $0.id == saved }?.id }
        if turn != nil || history.loaded { savedTurn = nil }
        return turn.map(Move.restore)
    }

    /// A send replaces any saved or targeted position, including one restored after rotation.
    /// `operation` is the queued message whose replayed turn should land in view.
    mutating func ownMessageSent(operation: UUID?) {
        justSentOperation = operation
        needsDefaultPosition = false
        pendingTarget = nil
        savedTurn = nil
        preserveThroughLoad = true
    }

    /// `localExample`: a local example has no server or other device, so a new
    /// person-authored turn there is always the person's own just-sent message.
    mutating func historyChanged(from previous: History, to current: History, fallback: ExactText?,
                                 localExample: Bool = false) -> Move? {
        if previous.loaded, current.loaded, let newest = current.turns.last, newest.author == .person,
           !previous.turns.contains(where: { $0.id == newest.id }),
           localExample || (justSentOperation != nil && newest.operationID == justSentOperation) {
            ownMessageSent(operation: nil)
            return .ownSend(newest.id)
        }
        let permitsArrival = permitsArrivalScroll(afterLoadedHistory: previous.loaded)
        if let move = resolve(in: current, fallback: fallback) { return move }
        guard permitsArrival, previous.turns.count != current.turns.count, let newest = current.turns.last,
              newest.id != previous.turns.last?.id else {
            // Prepending older pages is history hydration, not a new arrival.
            // Keep the current edge or saved/manual position unchanged.
            return nil
        }
        return .newest(newest.id)
    }
}

struct ConversationViewingPosition {
    let authority: ExactText
    let request: RequestKey
    var defaults: UserDefaults = .standard

    private var storageKey: String {
        let scope = [authority, request.accountScope, request.senderID, request.messageID]
            .map { Data($0.rawValue.utf8).base64EncodedString() }
            .joined(separator: ".")
        return "harklight.chat.viewingPosition.\(scope)"
    }

    var turnID: ExactText? {
        defaults.string(forKey: storageKey).map(ExactText.init)
    }

    func save(_ turnID: ExactText) {
        guard self.turnID != turnID else { return }
        defaults.set(turnID.rawValue, forKey: storageKey)
    }
}

@MainActor
private struct ConversationHistoryContent: View, Equatable {
    let store: LivePresentationStore
    let key: RequestKey
    @Environment(\.chatUsesPresentationCorners) private var usesPresentationCorners
    let revision: UInt64
    let thread: ConversationThread
    let pendingSubmissions: [ConversationPendingSubmission]
    let request: PresentedRequest?
    let sender: String
    let local: Bool
    let terminalLabel: String?
    let hasNotAcceptedCardForRetainedAnswer: Bool
    /// Chat messaging spec R4: a retracted request's never-sent discussion,
    /// read-only, in the same scrolling history as everything else.
    let retractedUnsentDraft: ConversationDraft?
    let initialScrollTarget: ConversationScrollTarget?
    let historyLoaded: Bool
    let dynamicTypeSize: DynamicTypeSize
    let messageTextSize: MessageTextSize
    let inspect: (ConversationFile, UInt64) -> Void
    @State private var transcript = ConversationTranscriptMemo()
    @State private var visibleAgentReplyTurnIDs = Set<ExactText>()
    @State private var focusTurnTracker = NativeFocusVisibleTurnTracker()
    @State private var focusScrollSampling = NativeFocusScrollSampling()
    @State private var scrollPosition = ScrollPosition(idType: ExactText.self)
    @State private var isAwayFromBottom = false
    /// A message arrived while the reader was further up; the arrow carries a dot.
    @State private var hasUnreadBelow = false
    @State private var timestampDay = Date.now
    @ScaledMetric(relativeTo: .body) private var jumpLabelSize: CGFloat = 30
    @State private var openingPosition = ConversationOpeningPosition()
    @State private var arrivalMotion = ChatArrivalMotion()
    @Environment(\.chatSendMorph) private var sendMorph
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.harklightReduceMotionOverride) private var reduceMotionOverride
    @Environment(\.isFYIDetail) private var isFYIDetail
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase

    private var timestampCalendar: Calendar {
        var calendar = calendar
        calendar.timeZone = timeZone
        return calendar
    }

    private var viewingPosition: ConversationViewingPosition {
        ConversationViewingPosition(authority: store.notificationContext.identity.trustedRelayAuthority,
                                    request: key)
    }

    private enum BottomProximity {
        case near, between, away

        static func canScroll(_ geometry: ScrollGeometry) -> Bool {
            // The arrow's additional clearance is scrollable space, not history.
            geometry.contentSize.height + geometry.contentInsets.top > geometry.containerSize.height
        }

        init(_ geometry: ScrollGeometry) {
            let gap = geometry.contentSize.height - geometry.contentOffset.y - geometry.containerSize.height
            if !Self.canScroll(geometry) || gap <= 44 {
                self = .near
            } else if gap >= 150 {
                self = .away
            } else {
                self = .between
            }
        }
    }

    private struct ReaderPlace: Equatable {
        let isAtBottom: Bool
        let viewportHeight: CGFloat
    }

    private var canReportItemFocus: Bool {
        !store.isReadOnly && (!isFYIDetail || NativeFocusSelection.canReportFYIItem(in: store))
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        // The account read cursor controls the incoming reply’s New mark.
        lhs.store === rhs.store &&
        lhs.key == rhs.key &&
        lhs.revision == rhs.revision &&
        lhs.thread.currentRevision == rhs.thread.currentRevision &&
        lhs.thread.revisions == rhs.thread.revisions &&
        lhs.thread.turns == rhs.thread.turns &&
        lhs.pendingSubmissions == rhs.pendingSubmissions &&
        lhs.thread.facts == rhs.thread.facts &&
        lhs.thread.localSubmissions == rhs.thread.localSubmissions &&
        lhs.thread.accountReadThroughConversationSequence == rhs.thread.accountReadThroughConversationSequence &&
        lhs.thread.handoffCaptions == rhs.thread.handoffCaptions &&
        lhs.thread.answerDrafts == rhs.thread.answerDrafts &&
        lhs.thread.latestReportedAvailabilityObservation == rhs.thread.latestReportedAvailabilityObservation &&
        lhs.thread.terminalTurn == rhs.thread.terminalTurn &&
        lhs.thread.isRetracted == rhs.thread.isRetracted &&
        lhs.request == rhs.request &&
        lhs.sender == rhs.sender &&
        lhs.local == rhs.local &&
        lhs.terminalLabel == rhs.terminalLabel &&
        lhs.hasNotAcceptedCardForRetainedAnswer == rhs.hasNotAcceptedCardForRetainedAnswer &&
        lhs.retractedUnsentDraft == rhs.retractedUnsentDraft &&
        lhs.initialScrollTarget == rhs.initialScrollTarget &&
        lhs.historyLoaded == rhs.historyLoaded &&
        lhs.dynamicTypeSize == rhs.dynamicTypeSize &&
        lhs.messageTextSize == rhs.messageTextSize
        // `inspect` writes through the same ConversationPanel @State slots;
        // closure identity changes on body re-evaluation but its target does not.
    }

    var body: some View {
        history
        .onAppear(perform: refreshTimestampDay)
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            refreshTimestampDay()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            refreshTimestampDay()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refreshTimestampDay() }
        }
        .onChange(of: timeZone) { _, _ in refreshTimestampDay() }
    }

    private func refreshTimestampDay() {
        let now = Date.now
        if !timestampCalendar.isDate(timestampDay, inSameDayAs: now) {
            timestampDay = now
        }
    }

    private var history: some View {
        var thread = thread
        thread.turns = arrivalMotion.heldBack(thread.turns, isFlying: sendMorph?.isFlying == true)
        return history(of: thread)
    }

    private func history(of thread: ConversationThread) -> some View {
        let rows = transcript.rows(thread: thread, pending: pendingSubmissions)
        let textByTurnID = Dictionary(
            thread.turns.map { ($0.id, $0.text.rawValue) },
            uniquingKeysWith: { first, _ in first })
        let replyTargetIDs = ConversationSentChatStatusPresentation.replyTargets(in: thread)
        let turnIDs = Set(thread.turns.map(\.id))
        let timestamps = InboxFriendlyDate.DetailFormatter(now: timestampDay,
                                                           calendar: timestampCalendar, locale: locale)
        let visibleHistory = ConversationOpeningPosition.History(turns: thread.turns, loaded: historyLoaded)
        let _ = arrivalMotion.observe(thread.turns, loaded: historyLoaded, isActive: scenePhase == .active,
                                      reduceMotion: reduceMotionOverride ?? systemReduceMotion)

        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if let earlier = store.historicalAnswerDraft(for: key, revision: revision),
                       !hasNotAcceptedCardForRetainedAnswer {
                        DisclosureGroup(thread.isRetracted ? "Saved answer draft · request retracted" : "Earlier answer draft · not delivered") {
                            HistoricalAnswerDraftView(request: earlier, store: store, retracted: thread.isRetracted)
                        }.accessibilityIdentifier("conversation-earlier-answer")
                    }
                    ForEach(rows) { row in
                        VStack(spacing: 0) {
                        ConversationTurnView(turn: row.turn, facts: thread.facts[row.turn.id] ?? ConversationTurnFacts(),
                            timestamps: timestamps,
                            sender: sender, local: local,
                            personFeed: thread.chatNeverCloses == true,
                            handoffCaptions: thread.handoffCaptions == true,
                            availability: thread.latestReportedAvailabilityObservation,
                            hasReply: replyTargetIDs.contains(row.turn.id),
                            replyContext: row.turn.inReplyTo.flatMap { textByTurnID[$0] },
                            retracted: thread.isRetracted && thread.terminalTurn == row.turn.id,
                            inspect: inspect,
                            submittedAt: row.submittedAt,
                            pending: row.pending,
                            morphRowID: row.id,
                            attachments: row.attachments,
                            thumbnailStorage: store.conversationThumbnailStorage,
                            messageFilesEnabled: store.messageFilesEnabled,
                            fileLoader: { file in try await store.prepareConversationPreview(file, for: key, revision: row.turn.binding.revision) },
                            storageBillingURL: store.storageBillingURL(for: key),
                            isUnread: row.turn.isIncomingReply && (row.turn.conversationSequence.map {
                                $0 > (thread.accountReadThroughConversationSequence ?? 0)
                            } ?? false),
                            pendingActions: ConversationPendingActions(
                                isClosed: !thread.isComposerOpen,
                                waitingForConnection: !local && store.connectionWarning != nil,
                                retryEnabled: row.pending.map { pending in
                                    pending.isQueued ? store.canRetryQueuedChatMessage(pending.id, for: key)
                                        : store.canSendDiscussion(for: key) && !store.isSendingDiscussion(for: key, revision: pending.revision)
                                } ?? false,
                                editEnabled: store.canEditDiscussionDraft(for: key),
                                retry: {
                                    guard let pending = row.pending else { return }
                                    if pending.isQueued { store.retryQueuedChatMessage(pending.id, for: key) }
                                    else { store.sendDiscussion(for: key, revision: pending.revision) }
                                },
                                edit: {
                                    guard let pending = row.pending else { return }
                                    if pending.isQueued { store.editQueuedChatMessage(pending.id, for: key) }
                                    else { store.editRejectedDiscussion(for: key, revision: pending.revision) }
                                },
                                cancelUpload: {
                                    guard let pending = row.pending else { return }
                                    await store.cancelQueuedAttachmentReply(pending.id, for: key)
                                },
                                checkAgain: { await store.checkAcceptedDiscussion(for: key) }))
                        }
                            .chatArrivalRow(row.id, motion: arrivalMotion)
                            .chatSendMorphBubble(row.id)
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("conversation-card-" + row.id.rawValue)
                            .id(row.id)
                            .onScrollVisibilityChange(threshold: 0.01) { isVisible in
                                if isVisible {
                                    arrivalMotion.visibleRows.insert(row.id)
                                } else {
                                    arrivalMotion.visibleRows.remove(row.id)
                                }
                            }
                            .onDisappear { arrivalMotion.visibleRows.remove(row.id) }
                            .background {
                                if focusScrollSampling.shouldMeasureTurnFrames, row.pending == nil {
                                    GeometryReader { geometry in
                                        Color.clear.preference(
                                            key: FocusVisibleGeometryKey.self,
                                            value: FocusVisibleGeometry(
                                                frames: [row.turn.id.rawValue: geometry.frame(in: .global)]))
                                    }
                                }
                            }
                            .onScrollVisibilityChange(threshold: 0.5) { isVisible in
                                guard row.pending == nil, row.turn.isIncomingReply else { return }
                                if isVisible {
                                    visibleAgentReplyTurnIDs.insert(row.turn.id)
                                    NativePushedViewCoordinator.shared.performReadIfContentIsActive(for: key) {
                                        store.markConversationRead(key, through: row.turn.id)
                                    }
                                } else {
                                    visibleAgentReplyTurnIDs.remove(row.turn.id)
                                }
                            }
                    }
                    if let terminalLabel {
                        Label(terminalLabel, systemImage: "checkmark.circle")
                            .font(.caption)
                            .frame(maxWidth: .infinity)
                            .accessibilityIdentifier("conversation-terminal-status")
                            .id(ConversationHistoryAnchor.terminalStatus)
                    }
                    if let unsent = retractedUnsentDraft {
                        ReadOnlyConversationDraftView(
                            draft: unsent,
                            note: "This chat is closed. Its saved discussion cannot be edited or sent."
                        ) { file in inspect(file, revision) }
                    }
                }
                .scrollTargetLayout()
                // Part of the content, not a margin: a bottom margin is counted
                // twice when the history is held at its end, and the next message
                // would then start its glide with a jump back.
                .padding(.bottom, ConversationHistoryAnchor.endGap)
            }
            .padding(.horizontal, 16)
            // Keep the top and side gaps equal inside presented Chat, and
            // leave the gap inside the scroll content for the dismissal drag.
            .contentMargins(.top, usesPresentationCorners ? 16 : 20, for: .scrollContent)
            .modifier(ConversationBottomControls(
                scrollPosition: $scrollPosition,
                isAwayFromBottom: isAwayFromBottom && !arrivalMotion.isMakingRoom,
                hasUnreadBelow: hasUnreadBelow,
                jumpLabelSize: jumpLabelSize,
                jumpToBottom: {
                    hasUnreadBelow = false
                    openingPosition.movedByUser()
                    arrivalMotion.stopFollowing()
                    activatePassivePushContent()
                    withAnimation(.easeInOut(duration: 0.35)) {
                        scrollPosition.scrollTo(edge: .bottom)
                    }
                }))
            .accessibilityIdentifier("conversation-history-scroll")
            .uiDiagnostics("conversation-history-diagnostics",
                "renderedTurns=\(thread.turns.count) pending=\(pendingSubmissions.count) latestTurn=\(thread.turns.last?.id.rawValue ?? "nil")")
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(
                        key: FocusVisibleGeometryKey.self,
                        value: FocusVisibleGeometry(visibleRect: geometry.frame(in: .global)))
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollPosition($scrollPosition, anchor: .top)
            .onScrollGeometryChange(for: BottomProximity.self) { geometry in
                BottomProximity(geometry)
            } action: { _, proximity in
                if proximity == .away && !isAwayFromBottom {
                    isAwayFromBottom = true
                } else if proximity == .near && isAwayFromBottom {
                    isAwayFromBottom = false
                }
            }
            .onScrollGeometryChange(for: ReaderPlace.self) { geometry in
                ReaderPlace(isAtBottom: BottomProximity(geometry) == .near,
                            viewportHeight: geometry.containerSize.height)
            } action: { previous, place in
                // The keyboard covering the newest message is not reading further up,
                // and neither is a glide to the end that is still under way.
                if place.isAtBottom || (place.viewportHeight == previous.viewportHeight
                                        && scrollPosition.edge != .bottom) {
                    arrivalMotion.readerIsAtBottom = place.isAtBottom
                }
            }
            .onScrollGeometryChange(for: ScrollGeometry.self, of: { $0 }) { _, geometry in
                arrivalMotion.geometry = geometry
            }
            .onScrollGeometryChange(for: CGFloat.self, of: \.containerSize.width) { _, _ in
                holdArrivalTop()
            }
            .onScrollGeometryChange(for: Bool.self, of: BottomProximity.canScroll) { _, canScroll in
                arrivalMotion.historyOverflows = canScroll
            }
            .chatArrivalStarts(arrivalMotion, newest: thread.turns.last?.id)
            .simultaneousGesture(TapGesture().onEnded { activatePassivePushContent() })
            .onPreferenceChange(FocusVisibleGeometryKey.self) { geometry in
                focusTurnTracker.updateVisibleRect(geometry.visibleRect)
                guard focusScrollSampling.shouldMeasureTurnFrames,
                      !geometry.frames.isEmpty else { return }
                focusTurnTracker.retainEventIDs(Set(geometry.frames.keys))
                for (eventID, frame) in geometry.frames {
                    focusTurnTracker.updateFrame(frame, for: eventID)
                }
                if reportVisibleChatTurn() {
                    focusScrollSampling.didMeasureTurnFrames()
                }
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.visibleRect.maxY >= geometry.contentSize.height - ConversationHistoryAnchor.endGap - 24
            } action: { _, isAtNewestTurn in
                focusTurnTracker.updateIsAtNewestTurn(isAtNewestTurn)
            }
            .onScrollPhaseChange { _, phase, context in
                arrivalMotion.readerIsScrolling = phase == .tracking || phase == .interacting
                if phase == .idle {
                    arrivalMotion.readerIsAtBottom = BottomProximity(context.geometry) == .near
                    updateIsAwayFromBottom(context.geometry)
                }
                focusScrollSampling.phaseChanged(isIdle: phase == .idle)
                if canReportItemFocus, phase != .idle {
                    NativeFocusReporter.shared.conversationScrollBegan(
                        senderID: key.senderID.rawValue,
                        messageID: key.messageID.rawValue)
                }
                if phase == .interacting {
                    openingPosition.movedByUser()
                    arrivalMotion.stopFollowing()
                    activatePassivePushContent()
                }
                if phase == .idle { saveViewingPosition(in: turnIDs) }
                // Back at the end of the history, hold that edge again: the next
                // message's glide then knows its exact height from the start.
                if phase == .idle, context.geometry.isAtEnd, scrollPosition.edge != .bottom,
                   !openingPosition.hasPendingPosition {
                    scrollPosition.scrollTo(edge: .bottom)
                }
            }
            .onChange(of: store.canUseCurrentServerState(for: key)) { _, canUseCurrentServerState in
                guard canUseCurrentServerState else { return }
                NativePushedViewCoordinator.shared.performReadIfContentIsActive(for: key) {
                    for turnID in visibleAgentReplyTurnIDs {
                        store.markConversationRead(key, through: turnID)
                    }
                }
            }
            .onChange(of: thread.turns.map { $0.id.rawValue }) { _, eventIDs in
                focusTurnTracker.retainEventIDs(Set(eventIDs))
            }
            .onChange(of: NativePushedViewCoordinator.shared.contentTouchRevision) { _, _ in
                guard NativePushedViewCoordinator.shared.lastTouchedPair?.matches(key) == true else { return }
                NativePushedViewCoordinator.shared.performReadIfContentIsActive(for: key) {
                    for turnID in visibleAgentReplyTurnIDs {
                        store.markConversationRead(key, through: turnID)
                    }
                }
            }
            .onAppear {
                if thread.turns.isEmpty { reportVisibleChatTurn() }
            }
            .onChange(of: pendingSubmissions.map(\.id)) { previous, ids in
                if let sent = ids.last, !previous.contains(sent) {
                    // Your own queued message always comes into view.
                    openingPosition.ownMessageSent(operation: sent)
                    showOwnMessage(ConversationTranscriptRow.operationID(sent), in: rows)
                    return
                }
                // Removing a pending entry is a receipt update, not an arrival.
                // The same presentation row is already in place.
            }
            .onChange(of: initialScrollTarget, initial: true) { _, target in
                let matchingTarget = target.flatMap { $0.request == key ? $0 : nil }
                let saved = viewingPosition.turnID
                openingPosition.begin(target: matchingTarget, saved: saved)
                applyPosition(openingPosition.resolve(in: visibleHistory, fallback: saved), proxy: proxy)
            }
            .onChange(of: visibleHistory) { previous, current in
                let move = openingPosition.historyChanged(from: previous, to: current,
                    fallback: viewingPosition.turnID, localExample: local)
                switch move {
                case .ownSend(let entry), .newest(let entry):
                    if thread.localSubmissions?[entry] != nil { return }
                default: break
                }
                // A message that arrives while the person reads further up leaves them there.
                if case .newest = move, previous.loaded, !arrivalMotion.readerIsAtBottom,
                   arrivalMotion.arrivalTop == nil, scrollPosition.edge != .bottom { return }
                // So does one that arrives while their finger is on the history.
                if case .newest = move, arrivalMotion.readerIsScrolling { return }
                // A message that joins the open chat makes the history glide up;
                // what a chat shows as it opens or loads is simply there.
                switch move {
                case .ownSend(let entry): showOwnMessage(transcript.presentationID(for: entry), in: rows)
                case .newest where previous.loaded && current.loaded:
                    glideToArrival(firstArrival(after: previous, in: current))
                default: applyPosition(move, proxy: proxy)
                }
            }
            .onChange(of: thread.turns) { previous, current in
                markUnreadIfIncomingReplyArrived(from: previous, to: current)
            }
            .onChange(of: isAwayFromBottom) { _, away in
                if !away { hasUnreadBelow = false }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { saveViewingPosition(in: turnIDs) }
            }
            .onDisappear {
                saveViewingPosition(in: turnIDs)
            }
        }
    }

    /// An incoming reply that joins the end of the history while the arrow is
    /// showing leaves a dot on it. Older pages prepended, revision and result
    /// entries, receipts and the person's own messages are not replies; a first
    /// snapshot is the baseline, not an arrival.
    private func markUnreadIfIncomingReplyArrived(from previous: [ConversationTurn],
                                                  to current: [ConversationTurn]) {
        guard isAwayFromBottom, !arrivalMotion.isMakingRoom, scrollPosition.edge != .bottom,
              let tail = previous.last,
              let index = current.lastIndex(where: { $0.id == tail.id }),
              current[(index + 1)...].contains(where: \.isIncomingReply) else { return }
        hasUnreadBelow = true
    }

    /// Brings the message the person just sent into view.
    private func showOwnMessage(_ sent: ExactText, in rows: [ConversationTranscriptRow]) {
        arrivalMotion.sentRow = nil
        arrivalMotion.stopFollowing()
        guard isAwayFromBottom, scrollPosition.edge != .bottom,
              rows.contains(where: { $0.id == sent }) else {
            glideToBottom()
            return
        }
        // Aim at the rendered send, then hold the end while its height settles.
        arrivalMotion.sentRow = sent
        scrollPosition = ScrollPosition(id: sent, anchor: .bottom)
        Task {
            let end = ScrollPosition(idType: ExactText.self, edge: .bottom)
            try? await Task.sleep(for: .milliseconds(50))
            guard !scrollPosition.isPositionedByUser, arrivalMotion.arrivalTop == nil else { return }
            scrollPosition = end
            try? await Task.sleep(for: .milliseconds(100))
            await keepShowing(sent, at: end) { arrivalMotion.sentRow == sent && arrivalMotion.arrivalTop == nil }
        }
    }

    /// A scroll to a long reply can pass the end and leave it in one update, and
    /// then only the first of the two is reported. So look again once it is still.
    private func updateIsAwayFromBottom(_ geometry: ScrollGeometry) {
        let proximity = BottomProximity(geometry)
        if proximity != .between { isAwayFromBottom = proximity == .away }
    }

    /// The heights can still be corrected for a while after a scroll ends, and that
    /// can move the history off its row again. So look for a little longer.
    private func keepShowing(_ row: ExactText, at place: ScrollPosition, while isWanted: () -> Bool) async {
        let end = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < end, isWanted(), !scrollPosition.isPositionedByUser {
            await settle(on: row, at: place, while: isWanted)
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Makes sure a scroll ended with its row showing. Rows further down have only
    /// estimated heights, so a scroll can stop screens past the last message, where
    /// nothing is drawn and no height is ever corrected. Going back up until a row
    /// shows corrects them, and then the same place is the right one.
    private func settle(on row: ExactText, at place: ScrollPosition, while isWanted: () -> Bool) async {
        var back = 2 * (arrivalMotion.geometry?.containerSize.height ?? 0)
        for _ in 0..<40 {
            guard isWanted(), !scrollPosition.isPositionedByUser else { return }
            let isHeld = scrollPosition.edge == place.edge
            if isHeld, arrivalMotion.visibleRows.contains(row) { return }
            if arrivalMotion.visibleRows.isEmpty {
                scrollPosition.scrollTo(y: max(0, (arrivalMotion.geometry?.contentOffset.y ?? 0) - back))
                back *= 2
            } else if isHeld, place.edge != nil {
                scrollPosition = ScrollPosition(id: row, anchor: .bottom)
            } else {
                scrollPosition = place
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func firstArrival(after previous: ConversationOpeningPosition.History,
                              in current: ConversationOpeningPosition.History) -> ExactText? {
        let known = Set(previous.turns.map(\.id))
        return current.turns.reversed().prefix { !known.contains($0.id) }
            .last { $0.author == .origin || $0.author == .agent }?.id
    }

    /// Makes room for an agent's message, but scrolls no further than its top, so
    /// a message taller than the chat is read from its start. The scroll stops at
    /// the end of the history by itself for one that fits. Until the end has been
    /// shown, later arrivals keep the first one's top.
    private func glideToArrival(_ first: ExactText?) {
        if arrivalMotion.readerIsAtBottom || arrivalMotion.arrivalTop == nil {
            arrivalMotion.arrivalTop = first
            arrivalMotion.isMakingRoom = first != nil
        }
        guard let top = arrivalMotion.arrivalTop else { return glideToBottom() }
        // A width change can rebuild Chat. Restore the top of the reply if it reopens.
        viewingPosition.save(top)
        arrivalMotion.readerIsAtBottom = false
        let reduceMotion = reduceMotionOverride ?? systemReduceMotion
        withAnimation(reduceMotion ? nil : ChatSendMorph.scrollGlide) {
            scrollPosition.scrollTo(id: transcript.presentationID(for: top), anchor: .top)
        }
        Task {
            // Once still: a message that fits leaves the chat at its end, which
            // it then holds. Without a glide no scroll phase reports that.
            try? await Task.sleep(for: .seconds(ChatSendMorph.scrollGlideDuration + 0.1))
            let row = transcript.presentationID(for: top)
            var place = ScrollPosition(id: row, anchor: .top)
            await settle(on: row, at: place) { arrivalMotion.arrivalTop == top && arrivalMotion.isMakingRoom }
            guard arrivalMotion.arrivalTop == top, arrivalMotion.isMakingRoom else { return }
            if let geometry = arrivalMotion.geometry { updateIsAwayFromBottom(geometry) }
            if arrivalMotion.geometry?.showsEnd == true, !arrivalMotion.readerIsScrolling, scrollPosition.edge != .bottom {
                place = ScrollPosition(idType: ExactText.self, edge: .bottom)
                scrollPosition = place
            }
            arrivalMotion.isMakingRoom = false
            await keepShowing(row, at: place) { arrivalMotion.arrivalTop == top && !arrivalMotion.isMakingRoom }
        }
    }

    /// A new width, as after a rotation, wraps every message again, which moves the
    /// history away from the top it rests at. Go back there.
    private func holdArrivalTop() {
        guard let top = arrivalMotion.arrivalTop, scrollPosition.edge == nil else { return }
        Task {
            for delay in [50, 350] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard arrivalMotion.arrivalTop == top, scrollPosition.edge == nil,
                      !scrollPosition.isPositionedByUser else { return }
                // Asking for the same place again does nothing, so let go of it first.
                scrollPosition = ScrollPosition(idType: ExactText.self)
                await Task.yield()
                scrollPosition = ScrollPosition(id: transcript.presentationID(for: top), anchor: .top)
            }
        }
    }

    /// Scrolls the history up to make room for a message that just joined it.
    private func glideToBottom() {
        let reduceMotion = reduceMotionOverride ?? systemReduceMotion
        withAnimation(reduceMotion ? nil : ChatSendMorph.scrollGlide) {
            scrollPosition.scrollTo(edge: .bottom)
        }
    }

    private func scrollForArrival<ID: Hashable>(_ last: ID?, proxy: ScrollViewProxy) {
        if let target = ConversationHistoryAnchor.arrivalTarget(last: last,
                                                                showsTerminalStatus: terminalLabel != nil) {
            proxy.scrollTo(target, anchor: .bottom)
        }
    }

    private func applyPosition(_ move: ConversationOpeningPosition.Move?, proxy: ScrollViewProxy) {
        switch move {
        case .target(let turn):
            // An explicit destination supersedes the retained opening edge.
            scrollPosition = ScrollPosition(idType: ExactText.self)
            proxy.scrollTo(transcript.presentationID(for: turn), anchor: .center)
        case .restore(let turn):
            scrollPosition = ScrollPosition(idType: ExactText.self)
            let row = transcript.presentationID(for: turn)
            proxy.scrollTo(row, anchor: .top)
            Task {
                try? await Task.sleep(for: .milliseconds(150))
                await keepShowing(row, at: ScrollPosition(id: row, anchor: .top)) {
                    scrollPosition.edge == nil && arrivalMotion.arrivalTop == nil
                }
            }
        case .initialNewest, .ownSend:
            // A bound edge survives the lazy layout (including a rotation rebuild);
            // an immediate proxy jump can precede it.
            scrollPosition.scrollTo(edge: .bottom)
        case .newest(let turn): scrollForArrival(transcript.presentationID(for: turn), proxy: proxy)
        case nil: break
        }
    }

    private func saveViewingPosition(in turnIDs: Set<ExactText>) {
        guard !openingPosition.hasPendingPosition,
              let visibleTurnID = scrollPosition.viewID(type: ExactText.self).flatMap(transcript.entryID(for:)) ??
                  (scrollPosition.edge == .bottom ? thread.turns.last?.id : nil),
              turnIDs.contains(visibleTurnID) else { return }
        viewingPosition.save(visibleTurnID)
    }

    @discardableResult
    private func reportVisibleChatTurn() -> Bool {
        guard canReportItemFocus, !local else { return false }
        guard let visibility = focusTurnTracker.chatVisibility(for: thread.turns) else { return false }
        let reporter = NativeFocusReporter.shared
        if reporter.currentFocus?.screen == .chat,
           reporter.currentFocus?.senderID == key.senderID.rawValue,
           reporter.currentFocus?.messageID == key.messageID.rawValue {
            reporter.conversationVisibleTurnChanged(senderID: key.senderID.rawValue,
                                                    messageID: key.messageID.rawValue,
                                                    visibility: visibility)
        } else {
            reporter.conversationAppeared(senderID: key.senderID.rawValue,
                                          messageID: key.messageID.rawValue,
                                          visibility: visibility)
        }
        return true
    }

    private func activatePassivePushContent() {
        NativePushedViewCoordinator.shared.contentWasTouched(key)
    }
}

private extension ScrollGeometry {
    /// Nothing is left to scroll. The container's height leaves out the top margin.
    var showsEnd: Bool {
        contentSize.height + contentInsets.bottom - contentOffset.y - containerSize.height
            < contentInsets.top + 2
    }

    /// Nothing is left to scroll below what is showing.
    var isAtEnd: Bool {
        contentSize.height + contentInsets.bottom - contentOffset.y - containerSize.height < 1
    }
}

/// Observe scroll position only in the controls, not the history projection.
private struct ConversationBottomControls: ViewModifier {
    @Binding var scrollPosition: ScrollPosition
    let isAwayFromBottom: Bool
    let hasUnreadBelow: Bool
    let jumpLabelSize: CGFloat
    let jumpToBottom: () -> Void

    func body(content: Content) -> some View {
        // A requested bottom edge remains authoritative while the lazy stack
        // refines its height. User scrolling clears it and resumes proximity UI.
        let showsArrow = isAwayFromBottom && scrollPosition.edge != .bottom
        content
            // Regular glass adds 14 points around the label. Reserve room
            // inside the scroll content for the arrow and its bottom padding,
            // on top of the gap the history already ends with.
            .contentMargins(.bottom, showsArrow ? 36 + max(30, jumpLabelSize) - ConversationHistoryAnchor.endGap : 0,
                            for: .scrollContent)
            .overlay(alignment: .bottomTrailing) {
                if showsArrow {
                    ZStack(alignment: .topTrailing) {
                        Button(action: jumpToBottom) {
                            Image(systemName: "arrow.down")
                                .font(.body.weight(.semibold))
                                .frame(minWidth: max(30, jumpLabelSize), minHeight: max(30, jumpLabelSize))
                        }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .controlSize(.regular)
                        .accessibilityLabel("Scroll to bottom")
                        if hasUnreadBelow {
                            // The amber that marks unread Chat elsewhere in the app.
                            Image(systemName: "circle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(.hkAmber)
                                .allowsHitTesting(false)
                                .accessibilityLabel("New message")
                        }
                    }
                    .padding(.trailing, 16)
                    .padding(.bottom, 6)
                }
            }
    }
}

/// One presentation row survives the handoff from local work to a Server entry.
/// The transcript rows a just-sent message can appear under: its pending row,
/// or (sample chat) the person's turn it was saved as.
enum ConversationSendMorphTarget {
    /// UI tests can send a message whose bubble never matches the morph.
    static func targets(_ ids: Set<ExactText>) -> Set<ExactText> {
#if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--harklight-test-chat-send-morph-no-target") {
            return ids.isEmpty ? ids : [ExactText("chat-send-morph-test-no-such-row")]
        }
#endif
        return ids
    }

    static func ownRowIDs(in thread: ConversationThread?) -> Set<ExactText> {
        guard let thread else { return [] }
        var ids = Set(ConversationPendingSubmission.rows(in: thread).map { ConversationTranscriptRow.operationID($0.id) })
        for turn in thread.turns where turn.isOwnTurn {
            ids.insert(turn.id)
            if let operation = thread.localSubmissions?[turn.id]?.operationID ?? turn.operationID {
                ids.insert(ConversationTranscriptRow.operationID(operation))
            }
        }
        return ids
    }
}

/// A pending turn is a rendering value only; it is never written to server history.
private struct ConversationTranscriptAttachment: Identifiable {
    let id: ExactText
    let file: ConversationFile
    let preview: ConversationFile
}

private struct ConversationTranscriptRow: Identifiable {
    let id: ExactText
    let turn: ConversationTurn
    let pending: ConversationPendingSubmission?
    let submittedAt: Date?
    let attachments: [ConversationTranscriptAttachment]

    static func operationID(_ operation: UUID) -> ExactText {
        ExactText("local-operation-" + operation.uuidString.lowercased())
    }
}

/// Non-observed projection cache. Receipt-only changes don't rebuild ordering.
/// Existing cards keep their positions when the corresponding entry arrives;
/// newly hydrated history is inserted relative to the known Server neighbors.
private final class ConversationTranscriptMemo {
    private var turns: [ConversationTurn] = []
    private var pending: [ConversationPendingSubmission] = []
    private var submissions: [ExactText: ConversationLocalSubmission]?
    private var cached: [ConversationTranscriptRow] = []
    private var presentationByEntry: [ExactText: ExactText] = [:]
    private var entryByPresentation: [ExactText: ExactText] = [:]
    private var originalFiles: [UUID: [ConversationFile]] = [:]

    func presentationID(for entry: ExactText) -> ExactText { presentationByEntry[entry] ?? entry }
    func entryID(for presentation: ExactText) -> ExactText? { entryByPresentation[presentation] }

    func rows(thread: ConversationThread, pending: [ConversationPendingSubmission]) -> [ConversationTranscriptRow] {
        guard turns != thread.turns || self.pending != pending || submissions != thread.localSubmissions else { return cached }
        turns = thread.turns
        self.pending = pending
        submissions = thread.localSubmissions
        for submission in (submissions ?? [:]).values {
            if let files = submission.originalFiles { originalFiles[submission.operationID] = files }
        }
        for message in pending where originalFiles[message.id] == nil {
            originalFiles[message.id] = message.files
        }
        var candidates = turns.map { turn in
            let local = turn.isOwnTurn ? submissions?[turn.id] : nil
            let operation = local?.operationID ?? (turn.isOwnTurn ? turn.operationID : nil)
            return ConversationTranscriptRow(id: operation.map(ConversationTranscriptRow.operationID) ?? turn.id,
                turn: turn, pending: nil, submittedAt: local?.submittedAt,
                attachments: attachments(for: turn.files, operation: operation))
        }
        let committedIDs = Set(candidates.map(\.id))
        candidates += pending.compactMap { message in
            let id = ConversationTranscriptRow.operationID(message.id)
            guard !committedIDs.contains(id) else { return nil }
            let turn = ConversationTurn(id: id,
                binding: ConversationBinding(request: thread.request, revision: message.revision),
                author: .person, sessionHandle: thread.sessionHandle, text: message.text,
                operationID: message.id, files: message.files, kind: .discussion)
            return ConversationTranscriptRow(id: id, turn: turn, pending: message, submittedAt: message.submittedAt,
                attachments: attachments(for: message.files, operation: message.id))
        }
        let byID = Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, $0) })
        var order = cached.map(\.id).filter { byID[$0] != nil }
        var known = Set(order)
        var next: ExactText?
        for row in candidates.reversed() {
            if known.insert(row.id).inserted {
                if let next, let index = order.firstIndex(of: next) { order.insert(row.id, at: index) }
                else { order.append(row.id) }
            }
            next = row.id
        }
        cached = order.compactMap { byID[$0] }
        presentationByEntry = Dictionary(uniqueKeysWithValues: cached.filter { $0.pending == nil }.map { ($0.turn.id, $0.id) })
        entryByPresentation = Dictionary(uniqueKeysWithValues: cached.filter { $0.pending == nil }.map { ($0.id, $0.turn.id) })
        let visibleOperations = Set(cached.compactMap { row in
            row.pending?.id ?? submissions?[row.turn.id]?.operationID ?? row.turn.operationID
        })
        originalFiles = originalFiles.filter { visibleOperations.contains($0.key) }
        return cached
    }

    private func attachments(for files: [ConversationFile], operation: UUID?) -> [ConversationTranscriptAttachment] {
        // Only an exact operation match reaches this pairing. A reply keeps
        // its frozen attachment order; no file property identifies a message.
        if let operation, let original = originalFiles[operation], original.count == files.count,
           zip(original, files).allSatisfy({ $0.name == $1.name && $0.byteCount == $1.byteCount && $0.sha256 == $1.sha256 }) {
            return zip(original, files).map {
                ConversationTranscriptAttachment(id: $0.id, file: $1, preview: $0)
            }
        }
        return files.map { ConversationTranscriptAttachment(id: $0.id, file: $0, preview: $0) }
    }
}

@MainActor
private struct ReadOnlyConversationDraftView: View {
    let draft: ConversationDraft
    let note: LocalizedStringResource
    let inspect: (ConversationFile) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Saved discussion draft", systemImage: "lock")
                .font(.caption).foregroundStyle(.hkSecondary)
            if !draft.text.rawValue.isEmpty {
                Text(draft.text.rawValue)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            ForEach(draft.files) { file in
                Button { inspect(file) } label: {
                    Label(file.name.rawValue, systemImage: "paperclip")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
            }
            Text(note)
                .font(.caption2).foregroundStyle(.hkSecondary)
        }
        .accessibilityIdentifier("read-only-conversation-draft")
    }
}

/// Local accepted work is visible in the transcript without pretending it is
/// a Server turn. Its operation identity joins it to exactly one replayed turn.
struct ConversationPendingSubmission: Identifiable, Equatable {
    let id: UUID
    let revision: UInt64
    let text: ExactText
    let files: [ConversationFile]
    let disposition: ConversationDraft.Disposition
    /// A client API v2 chat message: Retry and Edit act on it by its id.
    var isQueued = false
    var submittedAt: Date?
    var fileUploadStates: [ExactText: ConversationFileUploadState]?
    var isSending = false
    var canCancelUpload = false

    static func rows(in thread: ConversationThread) -> [Self] {
        let replayedOperations = Set(thread.turns.filter(\.isOwnTurn).compactMap(\.operationID))
        let replayedTurns = Set(thread.turns.map(\.id))
        let queuedOperations = Set((thread.queuedMessages ?? []).compactMap(\.operationID))
        let queued = thread.queuedMessages ?? []
        return (thread.drafts.values.sorted { $0.binding.revision < $1.binding.revision } + queued)
            .compactMap { draft -> Self? in
            let operation: UUID
            switch draft.disposition {
            case .saved: return nil
            case let .submitting(id), let .outcomeUnknown(id): operation = id
            case let .acceptedPendingReplay(id, turn):
                guard !replayedTurns.contains(turn) else { return nil }
                operation = id
            case .rejected:
                guard let id = draft.operationID else { return nil }
                operation = id
            }
            guard !replayedOperations.contains(operation) else { return nil }
            return Self(id: operation, revision: draft.binding.revision, text: draft.text,
                        files: draft.files, disposition: draft.disposition,
                        isQueued: queuedOperations.contains(operation) && draft.operationID == operation,
                        submittedAt: draft.submittedAt, fileUploadStates: draft.fileUploadStates, isSending: draft.isSending,
                        canCancelUpload: draft.canCancelUpload)
        }
    }
}

private struct ConversationPendingActions {
    let isClosed: Bool
    let waitingForConnection: Bool
    let retryEnabled: Bool
    let editEnabled: Bool
    let retry: () -> Void
    let edit: () -> Void
    let cancelUpload: () async -> Void
    let checkAgain: () async -> Void
}

private struct ConversationPendingSubmissionView: View {
    let submission: ConversationPendingSubmission
    let actions: ConversationPendingActions
    var storageBillingURL: URL? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if submission.isQueued, case .acceptedPendingReplay = submission.disposition {
                Text("Saved on Harklight · Syncing chat").harklightType(.delivered).foregroundStyle(.hkSecondary)
                Button { Task { await actions.checkAgain() } } label: {
                    Label("Check again", systemImage: "arrow.clockwise").frame(minHeight: 50)
                }.buttonStyle(.bordered)
                    .accessibilityIdentifier("conversation-pending-check-again")
            } else {
                if submission.fileUploadStates?.values.contains(.failed) == true {
                    Label("Upload failed. Message not sent.", systemImage: "xmark.octagon")
                        .labelStyle(.chatStatus).harklightType(.delivered).foregroundStyle(.hkCoral)
                } else if actions.waitingForConnection, case .submitting = submission.disposition {
                    Label("Waiting for connection", systemImage: "hourglass")
                        .labelStyle(.chatStatus).harklightType(.delivered).foregroundStyle(.hkAmber)
                } else if case .submitting = submission.disposition, !submission.isSending {
                    Label("Waiting to send", systemImage: "hourglass")
                        .labelStyle(.chatStatus).harklightType(.delivered).foregroundStyle(.hkAmber)
                } else {
                    ConversationDraftStatus(disposition: submission.disposition)
                }
            }
            if submission.isQueued, !submission.files.isEmpty, !actions.isClosed, actions.editEnabled,
               case .submitting = submission.disposition {
                if submission.fileUploadStates?.values.contains(.failed) == true {
                    Button(action: actions.retry) {
                        Label("Retry upload", systemImage: "arrow.clockwise").frame(minHeight: 50)
                    }
                        .disabled(!actions.retryEnabled)
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("conversation-pending-retry")
                }
                if submission.canCancelUpload {
                    Button { Task { await actions.cancelUpload() } } label: {
                        Label(submission.fileUploadStates?.values.contains(.failed) == true ? "Edit" : "Cancel upload",
                              systemImage: submission.fileUploadStates?.values.contains(.failed) == true ? "pencil" : "xmark")
                            .frame(minHeight: 50)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("conversation-pending-cancel-upload")
                }
            }
            if submission.isQueued, case .outcomeUnknown = submission.disposition {
                ErrorLogContextBanner(surface: .item(clientOperationID: submission.id))
                Button(action: actions.retry) {
                    Label("Check again", systemImage: "arrow.clockwise").frame(minHeight: 50)
                }.buttonStyle(.bordered)
                    .disabled(!actions.retryEnabled || actions.isClosed)
                    .accessibilityIdentifier("conversation-pending-retry")
            }
            if case let .rejected(reason) = submission.disposition, !actions.isClosed {
                if reason.rawValue == "storage_quota_exceeded", let storageBillingURL {
                    Link("Manage storage", destination: storageBillingURL)
                        .accessibilityIdentifier("conversation-storage-upgrade")
                }
                ConversationRejectedActions(
                    retryLabel: submission.fileUploadStates?.values.contains(.failed) == true ? "Retry upload" : "Retry",
                    retryEnabled: actions.retryEnabled && !["closed", "already_closed", "not_found", "unknown_message"].contains(reason.rawValue),
                    editEnabled: actions.editEnabled, retry: actions.retry, edit: actions.edit)
            }
        }
        .animation(ChatSendMorph.infoFade, value: submission.disposition)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conversation-pending-" + submission.id.uuidString.lowercased())
    }
}

private struct ConversationRejectedActions: View {
    let retryLabel: String
    let retryEnabled: Bool
    let editEnabled: Bool
    let retry: () -> Void
    let edit: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        let layout = dynamicType.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        layout {
            Button(action: retry) {
                Label(retryLabel, systemImage: "arrow.clockwise").frame(minHeight: 50)
            }
            .buttonStyle(.borderedProminent).disabled(!retryEnabled)
            .accessibilityIdentifier("conversation-pending-retry")
            Button(action: edit) {
                Label("Edit", systemImage: "pencil").frame(minHeight: 50)
            }
            .buttonStyle(.bordered).disabled(!editEnabled)
            .accessibilityIdentifier("conversation-pending-edit")
        }
    }
}

enum ConversationDraftPresentationText {

    enum Status: Equatable {
        case submitting
        case outcomeUnknown
        case acceptedPendingReplay
        case rejected(ExactText)
    }

    static func rejectionMessage(_ reason: ExactText) -> String {
        switch reason.rawValue {
        case "closed": "This request was already closed. Your message is saved."
        case "already_closed": "Chat closed. Your message is saved."
        case "not_found": "This request is no longer available. Your message is saved."
        case "forbidden": "The server did not allow this message. Your message is saved."
        case "storage_quota_exceeded": "Storage is full. Your message and files are saved. Ask your billing manager for space, edit the message, or retry when space is available."
        case "payload_too_large": "An attachment is too large for this server. Your message and files are saved."
        case "attachment_unavailable": "A saved attachment could not be read. Edit the message to remove or add it again. Your text is saved."
        case "stale_revision": "This request changed before the message was sent. Your message is saved."
        default: "Message not sent. Your text and files are saved."
        }
    }

    static func status(for disposition: ConversationDraft.Disposition) -> Status? {
        switch disposition {
        case .saved: nil
        case .submitting: .submitting
        case .outcomeUnknown: .outcomeUnknown
        case .acceptedPendingReplay: .acceptedPendingReplay
        case let .rejected(reason): .rejected(reason)
        }
    }
}

enum ConversationSubmittedText {
    static func composerText(for draft: ConversationDraft) -> String {
        switch draft.disposition {
        case .saved: return draft.text.rawValue
        case .rejected where draft.operationID == nil: return draft.text.rawValue
        default: return ""
        }
    }

    static func afterResult(accepted: Bool, submitted: String, submittedEdit: UInt64,
                            current: String, currentEdit: UInt64) -> String {
        accepted && currentEdit == submittedEdit && current == submitted ? "" : current
    }
}

@MainActor
@Observable
final class ConversationComposerTextSession {
    // Keystroke updates stay in the editor/send leaves instead of invalidating
    // the composer that also builds attachment and control content.
    var stagedText = ""
    var textEditRevision: UInt64 = 0
    var savedText = ""
    var stagedBinding: ConversationBinding?
    var stagedIdentity: ProfileIdentity?
    @ObservationIgnored var textSaveTask: Task<Void, Never>?
    // Pause saves still writing, per draft. Until they finish, matching the
    // last saved text proves nothing: a different in-flight text could land.
    @ObservationIgnored private var pauseSavesInFlight: [ConversationBinding: Int] = [:]

    /// The immediate save (send, leaving Chat, attachment changes). It always
    /// writes while a pause save is in flight, which makes that save stale.
    @discardableResult
    func persist(in store: LivePresentationStore) -> Bool {
        guard let binding = stagedBinding else { return false }
        guard stagedText != savedText || pauseSavesInFlight[binding, default: 0] > 0 else { return true }
        guard store.updateConversation(for: binding.request, revision: binding.revision,
                                       text: stagedText) else { return false }
        savedText = stagedText
        return true
    }

    /// The save after a pause in typing. The write runs off the main actor;
    /// an immediate `persist` during it wins and keeps its own result.
    func persistAfterTypingPause(in store: LivePresentationStore) async {
        guard let binding = stagedBinding else { return }
        let text = stagedText
        let previouslySaved = savedText
        // Matching the last saved text proves nothing while another pause save
        // of different text is still writing; this one must land after it.
        guard text != previouslySaved || pauseSavesInFlight[binding, default: 0] > 0 else { return }
        pauseSavesInFlight[binding, default: 0] += 1
        defer {
            pauseSavesInFlight[binding, default: 1] -= 1
            if pauseSavesInFlight[binding] == 0 { pauseSavesInFlight.removeValue(forKey: binding) }
        }
        guard await store.saveConversationTextInBackground(for: binding.request,
                                                           revision: binding.revision, text: text),
              stagedBinding == binding, savedText == previouslySaved else { return }
        savedText = text
    }
}

@MainActor
private struct ConversationComposerTextInput: View {
    @Environment(\.chatComposerMaxHeight) private var composerMaxHeight
    let session: ConversationComposerTextSession
    let isEnabled: Bool
    let onTextChange: () -> Void
    let onFocusChange: (Bool) -> Void
    let onReturn: () -> Void
    var onPasteImages: ([NSItemProvider]) -> Void = { _ in }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ConversationReturnTextView(text: Binding(get: { session.stagedText }, set: { text in
                guard session.stagedText != text else { return }
                session.textEditRevision &+= 1
                session.stagedText = text
                onTextChange()
            }), isEnabled: isEnabled, onReturn: onReturn, onFocusChange: onFocusChange,
                onPasteImages: onPasteImages, maxHeight: composerMaxHeight)
                .padding(.vertical, 11)
            if session.stagedText.isEmpty {
                Text("Write a message…")
                    .foregroundStyle(.hkSecondary)
                    .harklightType(.chatTurn)
                    .padding(.vertical, 11)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

@MainActor
/// Availability governs Send and the single composer status line.
enum ConversationSendButtonState: Equatable {
    case ready
    /// The app is reconnecting; messages still queue and send when it's back.
    case connecting
    /// Nothing is listening right now; a message waits for a listener.
    case waitingForListener
    /// Nobody can receive messages in this chat.
    case unavailable

    static func state(connectionWarning: String?,
                      availability: ConversationAvailabilityObservation?) -> Self {
        // While reconnecting, a retained negative report may be stale, so
        // reconnecting wins over it.
        if connectionWarning != nil { return .connecting }
        switch availability?.state {
        case .unsupported?, .gone?: return .unavailable
        case .notListening?: return .waitingForListener
        default: return .ready
        }
    }
}

private extension ButtonBorderShape {
    var chatComposerLabelWidth: CGFloat {
        // Regular glass adds 12 points on each side of a rounded rectangle
        // label and 7 on each side of a circle. Both controls stay 44 points wide.
        self == .circle ? 30 : 20
    }
}

private struct ConversationAvailabilityLine: View {
    let agentName: String
    let availability: ConversationAvailabilityObservation?
    let connectionWarning: String?
    let closesAt: Date?
    let checking: Bool
    let checkAndSend: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if connectionWarning != nil {
                Label("Reconnecting to Harklight.", systemImage: "hourglass")
                    .foregroundStyle(.hkAmber)
            } else if checking {
                HStack(spacing: 6) {
                    ConversationActivitySymbol()
                    Text("Checking chat availability…")
                }
            } else {
                switch availability?.state {
                case .notListening:
                    Label("\(agentName) isn’t listening. Harklight can hold your message.", systemImage: "hourglass")
                        .foregroundStyle(.hkAmber)
                case .unsupported, .gone:
                    Label(availability?.state == .gone ? "This chat has ended" : "\(agentName) can’t receive chat here", systemImage: "xmark.octagon")
                        .foregroundStyle(.hkCoral)
                    Button(action: checkAndSend) {
                        Label("Check and send", systemImage: "arrow.clockwise").frame(minHeight: 50)
                    }.buttonStyle(.bordered)
                        .accessibilityIdentifier("conversation-check-and-send")
                default:
                    if let closesAt {
                        Text("Chat closes at \(closesAt, style: .time)")
                            .foregroundStyle(.hkSecondary)
                    }
                }
            }
        }
        .font(.caption)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("conversation-availability")
    }
}

private struct ConversationComposerSendButton: View {
    let session: ConversationComposerTextSession
    let isLocalExample: Bool
    let frozen: Bool
    let isSendingDiscussion: Bool
    let allowsDiscussion: Bool
    let hasFiles: Bool
    var state: ConversationSendButtonState = .ready
    let borderShape: ButtonBorderShape
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Image(systemName: symbol)
                    .font(.headline)
                    .foregroundStyle(.hkOnAccent)
                    .opacity(state == .connecting ? 0.45 : 1)
                if state == .connecting {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(HarklightColor(token: .onAccent))
                }
            }
            .frame(width: borderShape.chatComposerLabelWidth, height: 30)
            .contentShape(Circle())
        }
        .buttonStyle(.glassProminent).buttonBorderShape(borderShape).controlSize(.regular)
        .tint(state == .unavailable ? HarklightColor(token: .coral) : HarklightColor(token: .accentFill))
        .accessibilityLabel(accessibilityLabel)
        .accessibilityIdentifier("sample-chat-send")
        .accessibilityValue(Text(verbatim: accessibilityState))
        .disabled(state == .unavailable || isSendingDiscussion || !allowsDiscussion ||
                  (!frozen && session.stagedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !hasFiles))
    }

    private var symbol: String {
        if state == .unavailable { return "exclamationmark" }
        return frozen ? "arrow.clockwise" : "arrow.up"
    }

    private var accessibilityLabel: String {
        if isLocalExample { return "Send locally" }
        if state == .unavailable { return "Can't send: nobody can receive this chat" }
        return frozen ? "Retry" : "Send message"
    }

    private var accessibilityState: String {
        switch state {
        case .ready: return ""
        case .connecting: return "Reconnecting. Your draft is kept."
        case .waitingForListener: return "Nothing is listening right now. Your message will wait."
        case .unavailable: return "Nobody can receive this chat."
        }
    }
}

@MainActor
private struct ConversationComposer: View {
    let store: LivePresentationStore
    let key: RequestKey
    let revision: UInt64
    let agentName: String
    let inspect: (ConversationFile, UInt64) -> Void
    let onContentTouch: () -> Void
    @State private var pickingFiles = false
    @State private var pickingPhotos = false
    @State private var takingPhoto = false
    @State private var pickerImportGeneration: UInt64?
    @State private var photoSelection: [PhotosPickerItem] = []
    @State private var textSession = ConversationComposerTextSession()
    @State private var retryTask: Task<Void, Never>?
    @State private var retryID: UUID?
    @State private var unsentPrompts: [UnsentConversationPrompt] = []
    @State private var showsUnsentPrompts = false
    @State private var presentationCorners: RectangleCornerRadii?
    /// The input field's frame in the chat panel, where a send morph starts.
    @State private var fieldFrame: CGRect = .zero
    @Environment(\.chatUsesPresentationCorners) private var usesPresentationCorners
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.chatSendMorph) private var sendMorph
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.harklightReduceMotionOverride) private var reduceMotionOverride
    private var reduceMotion: Bool { reduceMotionOverride ?? systemReduceMotion }
    private var thread: ConversationThread? { store.conversation(for: key) }
    private var draft: ConversationDraft { store.conversationDraft(for: key, revision: revision) }
    private var allowsDraftEditing: Bool { store.canEditDiscussionDraft(for: key) }
    private var allowsDiscussion: Bool { !frozen && store.canSendDiscussion(for: key) }
    private var frozen: Bool {
        switch draft.disposition {
        case .saved: return false
        case .rejected where draft.operationID == nil: return false
        default: return true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
        ConversationAvailabilityLine(
            agentName: agentName,
            availability: store.isLocalExample ? nil : store.discussionAvailability(for: key),
            connectionWarning: store.isLocalExample ? nil : store.connectionWarning,
            closesAt: thread?.chatClosesAt,
            checking: retryTask != nil,
            checkAndSend: retryUnavailableSend)
        ConversationPreparingImages(store: store, key: key, revision: revision)
        if store.hasFailedImageImport(for: key, revision: revision) {
            Button {
                guard persistStagedText() else { return }
                pickerImportGeneration = store.conversationImportGeneration(for: key, revision: revision)
                pickingPhotos = true
            } label: {
                Label("Choose again", systemImage: "photo.on.rectangle").frame(minHeight: 50)
            }
            .buttonStyle(.bordered)
            .disabled(frozen || !allowsDraftEditing)
            .accessibilityIdentifier("conversation-image-choose-again")
        }
        if !frozen && !draft.files.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach(draft.files) { file in
                        VStack(alignment: .leading, spacing: 4) {
                            Button { inspect(file, revision) } label: {
                                ConversationAttachmentThumbnail(file: file, local: store.isLocalExample, storage: store.conversationThumbnailStorage)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(file.name.rawValue)
                            .overlay(alignment: .topTrailing) {
                                Button("Remove", systemImage: "xmark.circle.fill") {
                                    guard persistStagedText() else { return }
                                    let remaining = draft.files.filter { $0.id != file.id }
                                    if store.messageFilesEnabled, let index = draft.files.firstIndex(where: { $0.id == file.id }) {
                                        let updated = MessageFilePlacement.removingFile(at: index + 1, from: textSession.stagedText)
                                        if store.updateConversation(for: key, revision: revision, text: updated, files: remaining) {
                                            textSession.stagedText = updated
                                            textSession.savedText = updated
                                        }
                                    } else {
                                        store.updateConversation(for: key, revision: revision, files: remaining)
                                    }
                                }
                                .labelStyle(.iconOnly)
                                .font(.title3)
                                .foregroundStyle(.hkSecondary, .hkPanel)
                                .offset(x: 8, y: -8)
                                .disabled(frozen)
                            }
                            if store.messageFilesEnabled {
                                Button("Insert in message") {
                                    guard let index = draft.files.firstIndex(where: { $0.id == file.id }) else { return }
                                    let name = file.name.rawValue.replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]", with: "")
                                    textSession.stagedText += (textSession.stagedText.isEmpty ? "" : "\n\n") + "[\(name)](attachment:\(index + 1))\n\n"
                                    _ = persistStagedText()
                                }
                                .font(.caption)
                                .accessibilityIdentifier("insert-attachment-" + file.id.rawValue)
                            }
                        }
                    }
                }
                .padding(.top, 10)
                .padding(.trailing, 10)
            }
            .scrollIndicators(.hidden)
            .accessibilityIdentifier("sample-chat-attachments")
        }
        let addBorderShape = composerButtonShape(radius: presentationCorners?.bottomLeading)
        HStack(alignment: .bottom, spacing: 10) {
            Menu {
                if canRecoverPrompts && !unsentPrompts.isEmpty {
                    Button("Unsent prompts", systemImage: "text.bubble") {
                        refreshUnsentPrompts()
                        showsUnsentPrompts = !unsentPrompts.isEmpty
                    }
                    .accessibilityIdentifier("chat-unsent-prompts")
                }
#if DEBUG
                if ChatUploadTestFault.shared.seedsImages {
                    Button("Add test images") {
                        guard persistStagedText() else { return }
                        let images = [UIColor.systemRed, UIColor.systemBlue].compactMap { color in
                            UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { context in
                                color.setFill()
                                context.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
                            }.pngData()
                        }
                        importImages(images)
                    }.accessibilityIdentifier("chat-test-add-images")
                        .disabled(frozen || !allowsDraftEditing)
                }
#endif
                Button("Photos", systemImage: "photo.on.rectangle") {
                    guard persistStagedText() else { return }
                    if store.isLocalExample { addExample("Photo") } else {
                        pickerImportGeneration = store.conversationImportGeneration(for: key, revision: revision)
                        pickingPhotos = true
                    }
                }
                .accessibilityIdentifier("sample-chat-add-photos")
                .disabled(frozen || !allowsDraftEditing)
                if ConversationCameraPicker.isAvailable {
                    Button("Camera", systemImage: "camera") {
                        guard persistStagedText() else { return }
                        if store.isLocalExample { addExample("Camera") } else {
                            pickerImportGeneration = store.conversationImportGeneration(for: key, revision: revision)
                            takingPhoto = true
                        }
                    }
                    .accessibilityIdentifier("sample-chat-add-camera")
                    .disabled(frozen || !allowsDraftEditing)
                }
                Button("Files", systemImage: "folder") {
                    guard persistStagedText() else { return }
                    if store.isLocalExample { addExample("Document") } else {
                        pickerImportGeneration = store.conversationImportGeneration(for: key, revision: revision)
                        pickingFiles = true
                    }
                }
                .accessibilityIdentifier("sample-chat-add-files")
                .disabled(frozen || !allowsDraftEditing)
            } label: {
                Image(systemName: "plus")
                    .foregroundStyle(.hkText)
                    .frame(width: addBorderShape.chatComposerLabelWidth, height: 30)
                    .contentShape(Circle())
            }
                .menuIndicator(.hidden)
                .buttonStyle(.glass)
                .buttonBorderShape(addBorderShape)
                .controlSize(.regular)
                .accessibilityLabel(store.isLocalExample ? "Add sample attachment" : "Add attachment")
                .accessibilityIdentifier("sample-chat-add-attachment")
                .disabled(frozen || !allowsDraftEditing)
            VStack(alignment: .leading, spacing: 8) {
                ConversationComposerTextInput(session: textSession,
                    isEnabled: !frozen && allowsDraftEditing,
                    onTextChange: {
                        NativePushedViewCoordinator.shared.noteReplyTextChanged()
                        scheduleTextSave()
                    },
                    onFocusChange: {
                        if $0 { onContentTouch() }
                        NativePushedViewCoordinator.shared.conversationComposerFocusChanged($0)
                    },
                    onReturn: sendStagedText,
                    onPasteImages: importPastedImages)
            }
            .padding(.horizontal, 12)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20))
            .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .named(ChatSendMorph.coordinateSpace))
            } action: { fieldFrame = $0 }
            // The sent words leave as a copy of the field; a fresh field fades in.
            .opacity(sendMorph?.hidesComposerField == true ? 0 : 1)
            .animation(.easeOut(duration: 0.3), value: sendMorph?.hidesComposerField == true)
            .accessibilityElement(children: .contain).accessibilityIdentifier("sample-chat-input-surface")
            ConversationComposerSendButton(session: textSession,
                isLocalExample: store.isLocalExample, frozen: frozen,
                isSendingDiscussion: store.isSendingDiscussion(for: key, revision: revision),
                allowsDiscussion: allowsDiscussion,
                hasFiles: !draft.files.isEmpty,
                state: store.isLocalExample ? .ready : .state(
                    connectionWarning: store.connectionWarning,
                    availability: store.discussionAvailability(for: key)),
                borderShape: composerButtonShape(radius: presentationCorners?.bottomTrailing),
                action: sendStagedText)
        }
        .onGeometryChange(for: RectangleCornerRadii?.self) { geometry in
            geometry.concentricCornerRadii
        } action: { presentationCorners = $0 }
        }
        .sheet(isPresented: $showsUnsentPrompts) {
            ConversationUnsentPromptsView(prompts: unsentPrompts,
                titleForRequest: { store.request(for: $0)?.title?.rawValue ?? "Chat" },
                select: insertUnsentPrompt)
                .harklightSheetSurface()
        }
        .onChange(of: store.notificationContext.identity) {
            showsUnsentPrompts = false
            refreshUnsentPrompts()
        }
        .onChange(of: ConversationBinding(request: key, revision: revision), initial: true) { _, binding in
            textSession.textSaveTask?.cancel()
            let identity = store.notificationContext.identity
            if let stagedBinding = textSession.stagedBinding, stagedBinding != binding,
               textSession.stagedIdentity == identity {
                store.endConversationImports(for: stagedBinding.request, revision: stagedBinding.revision)
                if stagedBinding.request == binding.request,
                   !textSession.stagedText.isEmpty,
                   store.carryConversationDraftText(textSession.stagedText, from: stagedBinding, to: binding) {
                    textSession.stagedBinding = binding
                    textSession.savedText = textSession.stagedText
                    refreshUnsentPrompts()
                    return
                }
                _ = persistStagedText()
            }
            textSession.stagedBinding = binding
            textSession.stagedIdentity = identity
            refreshUnsentPrompts()
            let current = store.conversationDraft(for: binding.request, revision: binding.revision)
            if let unsaved = store.unsavedConversationText(for: binding) {
                textSession.stagedText = unsaved
                textSession.savedText = current.text.rawValue
                return
            }
            textSession.stagedText = ConversationSubmittedText.composerText(for: current)
            textSession.savedText = textSession.stagedText
        }
        .onChange(of: draft.text) { old, new in
            guard case .saved = draft.disposition,
                  textSession.stagedText == textSession.savedText else { return }
            if old != new {
                textSession.stagedText = new.rawValue
                textSession.savedText = textSession.stagedText
            }
        }
        .onChange(of: draft.disposition) { _, _ in
            refreshUnsentPrompts()
            textSession.textSaveTask?.cancel()
            guard thread?.terminal == nil else {
                _ = persistStagedText()
                return
            }
            textSession.stagedText = ConversationSubmittedText.composerText(for: draft)
            textSession.savedText = textSession.stagedText
        }
        .onDisappear {
            if !takingPhoto { store.endConversationImports(for: key, revision: revision) }
            retryTask?.cancel()
            retryTask = nil
            textSession.textSaveTask?.cancel()
            _ = persistStagedText()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                textSession.textSaveTask?.cancel()
                _ = persistStagedText()
            }
        }
        .photosPicker(isPresented: $pickingPhotos, selection: $photoSelection, matching: .images)
        .onChange(of: photoSelection) { _, items in
            guard !items.isEmpty, let generation = pickerImportGeneration else { return }
            photoSelection = []
            importPickedPhotos(items, generation: generation)
        }
        .fullScreenCover(isPresented: $takingPhoto) {
            ConversationCameraPicker { image in
                takingPhoto = false
                guard let generation = pickerImportGeneration else { return }
                if let data = image.jpegData(compressionQuality: 0.9) {
                    importImages([data], generation: generation)
                } else {
                    importImages([], unreadableCount: 1, generation: generation)
                }
            } onCancel: { takingPhoto = false }
            .ignoresSafeArea()
        }
        .fileImporter(isPresented: $pickingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard let generation = pickerImportGeneration else { return }
            if case let .success(urls) = result {
                let addressedRevision = revision
                Task {
                    await store.importConversationFiles(urls, for: key, revision: addressedRevision, generation: generation)
                }
            } else if case let .failure(error) = result {
                store.reportConversationImportError(error, for: key, revision: revision, generation: generation)
            }
        }
    }

    private func composerButtonShape(radius: CGFloat?) -> ButtonBorderShape {
        // Keep the circular controls when the composer is away from the panel corners.
        guard usesPresentationCorners, let radius, radius > 0 else { return .circle }
        return .roundedRectangle(radius: radius)
    }

    private func scheduleTextSave() {
        textSession.textSaveTask?.cancel()
        let expected = textSession.stagedText
        let binding = textSession.stagedBinding
        textSession.textSaveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, textSession.stagedBinding == binding,
                  textSession.stagedText == expected else { return }
            await textSession.persistAfterTypingPause(in: store)
            if !Task.isCancelled { refreshUnsentPrompts() }
        }
    }

    @discardableResult
    private func persistStagedText() -> Bool {
        guard textSession.persist(in: store) else { return false }
        refreshUnsentPrompts()
        return true
    }

    private var canRecoverPrompts: Bool {
        !store.isLocalExample && allowsDraftEditing && !frozen &&
            ConversationSendButtonState.state(connectionWarning: store.connectionWarning,
                availability: store.discussionAvailability(for: key)) != .unavailable
    }

    private func refreshUnsentPrompts() {
        unsentPrompts = Array(store.unsentConversationPrompts().lazy.filter { $0.timestamp != nil }.prefix(5))
    }

    private func insertUnsentPrompt(_ prompt: UnsentConversationPrompt) {
        showsUnsentPrompts = false
        guard canRecoverPrompts, unsentPrompts.contains(prompt),
              textSession.stagedBinding == ConversationBinding(request: key, revision: revision),
              textSession.stagedText != prompt.text.rawValue else { return }
        let text = textSession.stagedText
        textSession.stagedText = text.isEmpty ? prompt.text.rawValue : text + "\n" + prompt.text.rawValue
        scheduleTextSave()
    }

    /// Re-checks the connection, then sends the draft once if someone can now
    /// receive it. sendStagedText's in-flight guard keeps a repeat tap from
    /// sending the message twice.
    ///
    /// Only one Retry runs at a time. It sends only the draft the person was
    /// looking at when they tapped Retry: an edit, a different chat, closing
    /// Chat, an attachment change or a newer Retry cancels it, and it sends only once the refresh
    /// confirms someone can receive (not while still reconnecting).
    private func retryUnavailableSend() {
        retryTask?.cancel()
        let binding = textSession.stagedBinding
        let edit = textSession.textEditRevision
        let files = draft.files
        let attempt = UUID()
        retryID = attempt
        retryTask = Task { @MainActor in
            defer { if retryID == attempt { retryTask = nil; retryID = nil } }
            await store.refreshDiscussionHistory()
            guard !Task.isCancelled,
                  textSession.stagedBinding == binding,
                  textSession.textEditRevision == edit,
                  draft.files == files else { return }
            let state = ConversationSendButtonState.state(
                connectionWarning: store.connectionWarning,
                availability: store.discussionAvailability(for: key))
            guard state == .ready || state == .waitingForListener else { return }
            sendStagedText()
        }
    }

    private func sendStagedText() {
        textSession.textSaveTask?.cancel()
        guard !store.isSendingDiscussion(for: key, revision: revision), allowsDiscussion,
              frozen || !textSession.stagedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.files.isEmpty else { return }
        guard persistStagedText(), let binding = textSession.stagedBinding else { return }
        let submittedText = textSession.stagedText
        let submittedEdit = textSession.textEditRevision
        let rowsBeforeSend = ConversationSendMorphTarget.ownRowIDs(in: store.conversation(for: binding.request))
        let source = fieldFrame
        store.sendDiscussion(for: binding.request, revision: binding.revision, onQueued: {
            // Only a message that was actually queued gets a bubble to morph into.
            sendMorph?.begin(text: submittedText, source: source,
                targetRowIDs: ConversationSendMorphTarget.targets(
                    ConversationSendMorphTarget.ownRowIDs(in: store.conversation(for: binding.request))
                        .subtracting(rowsBeforeSend)),
                reduceMotion: reduceMotion)
            guard textSession.stagedBinding == binding else { return }
            let remaining = ConversationSubmittedText.afterResult(
                accepted: true, submitted: submittedText, submittedEdit: submittedEdit,
                current: textSession.stagedText, currentEdit: textSession.textEditRevision)
            if remaining != textSession.stagedText {
                textSession.stagedText = remaining
                textSession.savedText = remaining
            }
        })
    }



    private func importPickedPhotos(_ items: [PhotosPickerItem], generation: UInt64) {
        Task { @MainActor in
            var loaded: [Data] = []
            for item in items {
                if let data = try? await item.loadTransferable(type: Data.self) { loaded.append(data) }
            }
            importImages(loaded, unreadableCount: items.count - loaded.count, generation: generation)
        }
    }

    private func importPastedImages(_ providers: [NSItemProvider]) {
        let generation = store.conversationImportGeneration(for: key, revision: revision)
        Task { @MainActor in
            var loaded: [Data] = []
            for provider in providers {
                if let data = await ConversationPasteRouting.loadImageData(from: provider) { loaded.append(data) }
            }
            importImages(loaded, unreadableCount: providers.count - loaded.count, generation: generation)
        }
    }

    private func importImages(_ datas: [Data], unreadableCount: Int = 0, generation: UInt64? = nil) {
        guard !datas.isEmpty || unreadableCount > 0 else { return }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let stamp = formatter.string(from: Date())
        let inputs = datas.enumerated().map { index, data in
            ConversationImageInput(data: data,
                                   baseName: "Photo \(stamp)" + (datas.count > 1 ? " \(index + 1)" : ""))
        }
        let key = key, revision = revision
        let generation = generation ?? store.conversationImportGeneration(for: key, revision: revision)
        Task {
            await store.importConversationImages(inputs, for: key, revision: revision,
                                                 unreadableCount: unreadableCount, generation: generation)
        }
    }

    private func addExample(_ kind: String) {
        var number = 1
        while draft.files.contains(where: { $0.name.rawValue == "\(kind) \(number)" }) { number += 1 }
        store.addLocalAttachment("\(kind) \(number)", for: key, revision: revision)
    }
}

private struct ConversationPreparingImages: View {
    let store: LivePresentationStore
    let key: RequestKey
    let revision: UInt64

    var body: some View {
        ForEach(store.preparingImages(for: key, revision: revision)) { image in
            HStack(spacing: 6) {
                ConversationActivitySymbol()
                Text("\(image.name) · Preparing image…")
            }
            .font(.caption).foregroundStyle(.hkSecondary)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("conversation-preparing-image-" + image.id.uuidString)
        }
    }
}

/// A chat status line. The text alone sets the line's height: the symbol is
/// drawn on the first line's baseline without taking space of its own, so a
/// one-line status is never taller than its text and replacing one status with
/// another does not resize the card. The symbol column matches the delivery
/// receipts' check marks, so the words don't shift sideways either.
private struct ChatStatusLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.title
            .padding(.leading, ChatStatusSymbolColumn.width + ChatStatusSymbolColumn.spacing)
            .overlay(alignment: Alignment(horizontal: .leading, vertical: .firstTextBaseline)) {
                configuration.icon.frame(width: ChatStatusSymbolColumn.width)
            }
    }
}

/// The leading symbol column shared by chat status lines and receipts.
private enum ChatStatusSymbolColumn {
    static let width: CGFloat = 20
    static let spacing: CGFloat = 6
}

private extension LabelStyle where Self == ChatStatusLabelStyle {
    static var chatStatus: ChatStatusLabelStyle { ChatStatusLabelStyle() }
}

private struct ConversationDraftStatus: View {
    let disposition: ConversationDraft.Disposition
    @ViewBuilder var body: some View {
        if let status = ConversationDraftPresentationText.status(for: disposition) {
            switch status {
            case .submitting:
                HStack(spacing: 6) {
                    ConversationActivitySymbol()
                    Text("Sending to Harklight…")
                }
                .harklightType(.delivered).foregroundStyle(HarklightColor(token: .sky))
                .accessibilityElement(children: .combine)
            case .outcomeUnknown:
                Label("Send unconfirmed", systemImage: "hourglass").labelStyle(.chatStatus).harklightType(.delivered).foregroundStyle(.hkAmber)
            case .acceptedPendingReplay:
                Text("Saved on Harklight · Syncing chat").harklightType(.delivered).foregroundStyle(.hkSecondary)
            case let .rejected(reason):
                Label("Not sent", systemImage: "xmark.octagon").labelStyle(.chatStatus).harklightType(.delivered).foregroundStyle(.hkCoral)
                Text(ConversationDraftPresentationText.rejectionMessage(reason)).harklightType(.delivered).foregroundStyle(.hkSecondary)
            }
        }
    }
}

/// Activity belongs to an actual operation. Removing this leaf stops it;
/// Reduce Motion keeps the same ring and caption without rotation.
private struct ConversationActivitySymbol: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .caption) private var size: CGFloat = 14
    @State private var spinning = false

    var body: some View {
        Circle().trim(from: 0.08, to: 0.84)
            .stroke(HarklightColor(token: .sky), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .frame(width: size, height: size)
            .rotationEffect(.degrees(spinning ? 360 : 0))
            .animation(reduceMotion ? nil : .linear(duration: 1).repeatForever(autoreverses: false), value: spinning)
            .onAppear { spinning = !reduceMotion }
            .onChange(of: reduceMotion) { _, reduced in spinning = !reduced }
            .accessibilityHidden(true)
    }
}

enum ConversationSentChatStatusPresentation {
    enum Delivery: Hashable {
        case noCaption
        case sent
        case notDeliveredYet
        case noOneWillGetThis
        case delivered
        case sending
        case noListenerPickedThisUp
        case waitingFor(String)
        case notDelivered(String)
        case deliveredAck
        case deliveredTo(String)
        case saved
        case awaitingPickup
        case receivedBy(String?)
        case pickedUpBy(String?)
        case seenBy(String?)
        case actedBy(String?)
        case repliedBy(String?)
        case handoffFailed(String?)
    }

    static func delivery(for facts: ConversationTurnFacts,
                         availability: ConversationAvailabilityObservation? = nil, hasReply: Bool,
                         nowMilliseconds: UInt64) -> Delivery {
        // Receipt, action, and an actual reply all establish delivery. They
        // remain separate stored facts; this is only their shared presentation.
        if facts.delivered || facts.actedBy != nil || hasReply { return .delivered }
        if let availability {
            switch availability.state {
            case .notListening: return .notDeliveredYet
            case .unsupported, .gone: return .noOneWillGetThis
            case .listening: break
            }
        }
        return .sent
    }

    static func delivery(for turn: ConversationTurn, facts: ConversationTurnFacts,
                         availability: ConversationAvailabilityObservation? = nil, hasReply: Bool,
                         conversationAgentName: String, nowMilliseconds: UInt64,
                         personFeed: Bool = false, handoffCaptions: Bool = false) -> Delivery {
        guard turn.kind == nil || turn.kind == .discussion || turn.kind == .reply else {
            return delivery(for: facts, availability: availability, hasReply: hasReply,
                            nowMilliseconds: nowMilliseconds)
        }
        let evidence = facts.personDelivery
        func name(_ value: ExactText?) -> String? {
            value.flatMap { $0.rawValue.isEmpty ? nil : $0.rawValue }
        }
        // Presence and generic feed delivery never establish receipt or action.
        // A later availability change cannot erase a proven handoff or reply.
        if hasReply { return .repliedBy(nil) }
        if evidence?.agentActed == true { return .actedBy(name(evidence?.agent)) }
        if evidence?.agentSeen == true { return .seenBy(name(evidence?.agent)) }
        if !personFeed, let actor = facts.actedBy { return .actedBy(name(actor)) }
        // Legacy delivered events are explicit device receipts. V2's similarly
        // named feed-served flag is deliberately not used for this claim.
        if case let .handed(_, _, _, agent)? = facts.deliveryAck2 {
            return .pickedUpBy(name(agent) ?? name(evidence?.agent))
        }
        if case let .notHanded(_, _, _, agent)? = facts.deliveryAck2 {
            return .handoffFailed(name(agent) ?? name(evidence?.agent))
        }
        if case let .listenerReceived(_, _, _, agent)? = facts.deliveryAck1 {
            return .receivedBy(name(agent))
        }
        if evidence?.listenerReceived == true { return .receivedBy(name(evidence?.agent)) }
        if !personFeed, facts.delivered { return .receivedBy(nil) }
        // Old Servers can save Chat without supporting pickup receipts.
        if evidence?.receiptExpected == false { return .saved }
        if case .notListening? = availability?.state {
            return .waitingFor(conversationAgentName)
        }
        if case .gone? = availability?.state { return .saved }
        if case .unsupported? = availability?.state { return .saved }
        if facts.delivered { return .awaitingPickup }
        return .saved
    }

    static func replyTargets(in thread: ConversationThread) -> Set<ExactText> {
        Set(thread.turns.compactMap { turn -> ExactText? in
            guard turn.author == .origin || turn.author == .agent,
                  turn.kind == nil || turn.kind == .reply,
                  turn.contentRedacted != true,
                  let target = turn.inReplyTo else { return nil }
            return target
        })
    }

    static func failureCaption(_ reason: String) -> String {
        reason.isEmpty ? "Not delivered" : "Not delivered: " + reason
    }
}

private struct ConversationSentChatStatus: View {
    let turn: ConversationTurn
    let facts: ConversationTurnFacts
    let availability: ConversationAvailabilityObservation?
    let hasReply: Bool
    let conversationAgentName: String
    let local: Bool
    let personFeed: Bool
    let handoffCaptions: Bool

    // Unreceived turns use the latest reported conversation availability.
    // Receipt, action, and reply facts take precedence and remain independent.
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if local {
                Text("Local example · status is simulated; nothing was sent.")
                    .foregroundStyle(.hkSecondary)
            }
            // A new status fades in over the old one (or over nothing).
            deliveryLabel(delivery).id(delivery).transition(.opacity)
            if !hasReply, facts.personDelivery?.agentActed != true, facts.personDelivery?.agentSeen != true,
               case let .notHanded(_, reason, _, _)? = facts.deliveryAck2, !reason.rawValue.isEmpty {
                Text(verbatim: reason.rawValue).foregroundStyle(.hkCoral)
            }
        }
        .animation(ChatSendMorph.infoFade, value: delivery)
        .labelStyle(.chatStatus)
        .harklightType(.delivered)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("conversation-sent-chat-status")
    }

    private var delivery: ConversationSentChatStatusPresentation.Delivery {
        ConversationSentChatStatusPresentation.delivery(
            for: turn, facts: facts, availability: availability, hasReply: hasReply,
            conversationAgentName: conversationAgentName,
            nowMilliseconds: Self.milliseconds(.now), personFeed: personFeed, handoffCaptions: handoffCaptions)
    }

    @ViewBuilder
    private func deliveryLabel(_ delivery: ConversationSentChatStatusPresentation.Delivery) -> some View {
        switch delivery {
        case .noCaption:
            EmptyView()
        case .saved:
            Text("Saved on Harklight").foregroundStyle(.hkSecondary)
        case .awaitingPickup:
            Label("Saved on Harklight · Awaiting pickup", systemImage: "hourglass")
                .foregroundStyle(.hkAmber)
        case let .receivedBy(agent):
            deliveredLabel(Text(agent.map { "Received on \($0)’s device" } ?? "Received on agent device"))
        case let .pickedUpBy(agent):
            deliveredLabel(Text(agent.map { "Picked up by \($0)" } ?? "Picked up by agent"))
        case let .seenBy(agent):
            deliveredLabel(Text(agent.map { "Seen by \($0)" } ?? "Seen by agent"))
        case let .actedBy(agent):
            deliveredLabel(Text(agent.map { "\($0) acted on this" } ?? "Agent acted on this"))
        case let .repliedBy(agent):
            deliveredLabel(Text(agent.map { "\($0) replied" } ?? "Agent replied"))
        case let .handoffFailed(agent):
            Label(agent.map { "Saved on Harklight. \($0) couldn’t receive it." }
                  ?? "Saved on Harklight. The agent couldn’t receive it.", systemImage: "xmark.octagon")
                .foregroundStyle(.hkCoral)
        case .sent:
            Text("Sent")
                .foregroundStyle(.hkLabel)
        case .notDeliveredYet:
            Text("Not delivered yet")
                .fontWeight(.semibold)
                .foregroundStyle(.hkAmber)
        case .noOneWillGetThis:
            Label("No one will get this", systemImage: "xmark.circle.fill")
                .fontWeight(.semibold)
                .foregroundStyle(.hkCoral)
        case .delivered:
            deliveredLabel(Text("Delivered"))
        case .sending:
            Text("Sending…")
                .foregroundStyle(.hkLabel)
        case .noListenerPickedThisUp:
            Text("No listener has picked this up")
                .fontWeight(.semibold)
                .foregroundStyle(.hkAmber)
        case let .waitingFor(agent):
            Label("Saved on Harklight · Waiting for \(agent)", systemImage: "hourglass")
                .foregroundStyle(.hkAmber)
        case let .notDelivered(reason):
            Text(verbatim: ConversationSentChatStatusPresentation.failureCaption(reason))
                .accessibilityLabel(Text(verbatim: ConversationSentChatStatusPresentation.failureCaption(reason)))
                .fontWeight(.semibold)
                .foregroundStyle(.hkCoral)
        case .deliveredAck:
            deliveredLabel(Text("Delivered"))
        case let .deliveredTo(agent):
            deliveredLabel(Text("Delivered to \(agent)"))
        }
    }

    private func deliveredLabel(_ text: Text) -> some View {
        HStack(spacing: ChatStatusSymbolColumn.spacing) {
            ZStack {
                Image(systemName: "checkmark").offset(x: -3)
                Image(systemName: "checkmark").offset(x: 3)
            }
            .harklightScaledSystemFont(size: 10, weight: .semibold, relativeTo: .caption)
            .frame(width: ChatStatusSymbolColumn.width).accessibilityHidden(true)
            text
        }
        .foregroundStyle(.hkTeal)
        .accessibilityElement(children: .combine)
    }

    private static func milliseconds(_ date: Date) -> UInt64 {
        let value = date.timeIntervalSince1970 * 1_000
        return value > 0 ? UInt64(value) : 0
    }
}

private struct ConversationTurnView: View {
    let turn: ConversationTurn
    let facts: ConversationTurnFacts
    let timestamps: InboxFriendlyDate.DetailFormatter
    let sender: String
    let local: Bool
    let personFeed: Bool
    let handoffCaptions: Bool
    let availability: ConversationAvailabilityObservation?
    let hasReply: Bool
    let replyContext: String?
    let retracted: Bool
    let inspect: (ConversationFile, UInt64) -> Void
    var submittedAt: Date? = nil
    var pending: ConversationPendingSubmission? = nil
    var morphRowID: ExactText? = nil
    var attachments: [ConversationTranscriptAttachment] = []
    var thumbnailStorage: ConversationFileStorage? = nil
    var messageFilesEnabled = false
    var fileLoader: SenderPictureLoader? = nil
    var storageBillingURL: URL? = nil
    @State private var availablePreviews: Set<ExactText> = []
    @State private var placedFileIDs: Set<ExactText> = []
    var isUnread = false
    var pendingActions: ConversationPendingActions? = nil
    @Environment(\.chatUsesPresentationCorners) private var usesPresentationCorners
    private var isOwnTurn: Bool { turn.isOwnTurn }
    private var receiptAnnouncement: String? {
        guard isOwnTurn, !local else { return nil }
        if let pending {
            if pending.fileUploadStates?.values.contains(.failed) == true { return "Upload failed. Message not sent." }
            switch pending.disposition {
            case .saved: return nil
            case .submitting:
                if pendingActions?.waitingForConnection == true { return "Waiting for connection" }
                return pending.isSending ? "Sending to Harklight" : "Waiting to send"
            case .outcomeUnknown: return "Send not confirmed. Check again."
            case .acceptedPendingReplay: return "Saved on Harklight"
            case let .rejected(reason): return ConversationDraftPresentationText.rejectionMessage(reason)
            }
        }
        let delivery = ConversationSentChatStatusPresentation.delivery(for: turn, facts: facts,
            availability: availability, hasReply: hasReply, conversationAgentName: sender,
            nowMilliseconds: 0, personFeed: personFeed, handoffCaptions: handoffCaptions)
        switch delivery {
        case .saved: return "Saved on Harklight"
        case .awaitingPickup: return "Saved on Harklight. Awaiting pickup."
        case let .receivedBy(agent): return agent.map { "Received on \($0)’s device" } ?? "Received on agent device"
        case let .pickedUpBy(agent): return agent.map { "Picked up by \($0)" } ?? "Picked up by agent"
        case let .seenBy(agent): return agent.map { "Seen by \($0)" } ?? "Seen by agent"
        case let .actedBy(agent): return agent.map { "\($0) acted on this" } ?? "Agent acted on this"
        case let .repliedBy(agent): return agent.map { "\($0) replied" } ?? "Agent replied"
        case let .handoffFailed(agent): return agent.map { "Saved on Harklight. \($0) couldn’t receive it." }
            ?? "Saved on Harklight. The agent couldn’t receive it."
        case let .waitingFor(agent): return "Saved on Harklight. Waiting for \(agent)."
        default: return nil
        }
    }
    private var timestamp: Date? {
        if let submittedAt { return submittedAt }
        if let milliseconds = turn.createdAtMilliseconds {
            return Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
        }
        // Older local turns can have a submission time but no Server timestamp.
        guard let submittedAt = facts.submittedAt, submittedAt > .distantPast else { return nil }
        return submittedAt
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ConversationMessageHeading(
                sender: authorLabel,
                time: timestamp.map(timestamps.label(for:)),
                revision: turn.binding.revision != 1 ? turn.binding.revision : nil)
                .accessibilityIdentifier(turn.text.rawValue.isEmpty || turn.kind == .unrecognized || turn.contentRedacted == true
                    ? "conversation-turn-" + turn.id.rawValue : "conversation-message-heading")
                .chatSendMorphInfo(morphRowID ?? turn.id)
            if isUnread {
                HStack(spacing: 6) {
                    Circle().fill(.hkLink).frame(width: 7, height: 7).accessibilityHidden(true)
                    Text("New")
                }
                .font(.caption).foregroundStyle(.hkSecondary)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("conversation-new-reply")
            }
            if let replyContext {
                Text(MessageMarkdown.attributed(replyContext, prefixedBy: "Replying to: "))
                    .harklightMessageFont(.caption2, relativeTo: .caption2, weight: .regular)
                    .lineLimit(2).foregroundStyle(.hkSecondary)
                    .chatSendMorphInfo(morphRowID ?? turn.id)
            }
            if turn.contentRedacted == true {
                Text("Person-authored content is not included in this device projection.")
                    .font(.caption).foregroundStyle(.hkSecondary)
            } else {
                if turn.kind == .unrecognized { UpdateHarklightPlaceholder(secondaryTextColor: .hkSecondary) }
                if turn.kind == .revision { Text(turn.binding.revision == 1 ? "Original question" : "Updated").font(.caption.weight(.semibold)) }
                if turn.kind == .terminal { Text(retracted ? "Retracted" : "Request closed").font(.caption.weight(.semibold)) }
                if let status = turn.resultStatus {
                    Text("Original answer result: " + status.rawValue).font(.caption.weight(.semibold))
                }
                if !turn.text.rawValue.isEmpty, turn.kind != .unrecognized {
                    Group {
                        if messageFilesEnabled {
                            InlineMessageBody(text: turn.text.rawValue, files: turn.files, enabled: true, loader: fileLoader, chatStyle: true)
                        } else {
                            Text(MessageMarkdown.attributed(turn.text.rawValue))
                                .accessibilityIdentifier("conversation-turn-" + turn.id.rawValue)
                        }
                    }
                        .harklightType(.chatTurn, scalesWithMessageText: true)
                        .foregroundStyle(.hkText)
                        .textSelection(.enabled)
                        .chatSendMorphBubbleText(morphRowID ?? turn.id)
                }
            }
            ForEach(turn.kind == .unrecognized ? [] : attachments) { attachment in
                let file = attachment.file
                if !messageFilesEnabled || !placedFileIDs.contains(file.id) {
                Button { inspect(file, turn.binding.revision) } label: {
                    HStack(spacing: 10) {
                        ConversationAttachmentThumbnail(file: attachment.preview, local: local, storage: thumbnailStorage) { available in
                            if available { availablePreviews.insert(attachment.preview.id) }
                            else { availablePreviews.remove(attachment.preview.id) }
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(file.name.rawValue)
                            Text(ByteCountFormatter.string(fromByteCount: Int64(clamping: file.byteCount), countStyle: .file))
                                .foregroundStyle(.hkSecondary)
                        }
                    }
                }
                .font(.caption).buttonStyle(.plain)
                .accessibilityIdentifier("conversation-attachment-" + attachment.id.rawValue)
                .accessibilityValue(availablePreviews.contains(attachment.preview.id) ? "Image preview available" : "")
                }
                if let pending {
                    ConversationFileUploadCaption(file: file, state: pending.fileUploadStates?[file.id] ?? .waiting,
                        completed: pending.fileUploadStates?.values.filter { $0 == .uploaded }.count ?? 0,
                        total: pending.files.count)
                }
                if isOwnTurn, pending == nil {
                    ConversationFileReceipt(file: file, facts: facts, local: local)
                }
            }
            .chatSendMorphInfo(morphRowID ?? turn.id)
            .task(id: turn) {
                let positions = MessageFilePlacement.blocks(turn.text.rawValue).compactMap(\.index)
                placedFileIDs = Set(positions.compactMap { index in
                    index <= turn.files.count ? turn.files[index - 1].id : nil
                })
            }
            if isOwnTurn {
                ZStack(alignment: .topLeading) {
                    if let pending, let pendingActions {
                        ConversationPendingSubmissionView(submission: pending, actions: pendingActions, storageBillingURL: storageBillingURL)
                    } else {
                        ConversationSentChatStatus(turn: turn, facts: facts, availability: availability,
                            hasReply: hasReply, conversationAgentName: sender, local: local, personFeed: personFeed, handoffCaptions: handoffCaptions)
                    }
                }
                // "Sending" gives way to the sent status with a fade.
                .animation(ChatSendMorph.infoFade, value: pending == nil)
                .conversationSettlingHeight()
                .chatSendMorphInfo(morphRowID ?? turn.id)
            }
        }
        .accessibilityElement(children: .contain)
        .onChange(of: receiptAnnouncement) { _, announcement in
            guard UIAccessibility.isVoiceOverRunning, let announcement else { return }
            // Queue the changed receipt without moving focus or interrupting
            // the person's current speech. Unchanged failures are not repeated.
            UIAccessibility.post(notification: .announcement, argument: NSAttributedString(
                string: announcement, attributes: [.accessibilitySpeechQueueAnnouncement: true]))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, isOwnTurn ? 12 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if isOwnTurn {
                if usesPresentationCorners {
                    GeometryReader { geometry in
                        ownBubbleSurface(UnevenRoundedRectangle(cornerRadii: bubbleCorners(in: geometry)))
                    }
                } else {
                    ownBubbleSurface(RoundedRectangle(cornerRadius: HarklightDesignSystem.shape(.card)))
                }
            }
        }
    }

    private func ownBubbleSurface(_ shape: some InsettableShape) -> some View {
        shape.fill(.hkRaised)
            .overlay(shape.strokeBorder(.hkLine, lineWidth: HarklightDesignSystem.shape(.lineWidth)))
    }

    private func bubbleCorners(in geometry: GeometryProxy) -> RectangleCornerRadii {
        let card = HarklightDesignSystem.shape(.card)
        var corners = geometry.concentricCornerRadii ?? RectangleCornerRadii()
        // Away from a presentation corner, keep the ordinary card radius.
        if corners.topLeading == 0 { corners.topLeading = card }
        if corners.topTrailing == 0 { corners.topTrailing = card }
        if corners.bottomLeading == 0 { corners.bottomLeading = card }
        if corners.bottomTrailing == 0 { corners.bottomTrailing = card }
        return corners
    }

    /// Non-person entries show the connection they came through (`entry.via`).
    private var authorLabel: String { SenderLine.text(label: authorName, via: turn.via) }

    private var authorName: String {
        switch turn.author {
        case .person:
            if isOwnTurn {
                return String(localized: "You", locale: timestamps.locale)
            }
            return turn.speaker?.displayName.rawValue ?? ""
        case .origin: return sender
        case .agent: return String(localized: "Agent", locale: timestamps.locale)
        case .server: return String(localized: "Harklight", locale: timestamps.locale)
        }
    }
}

/// A sent card's status can change while the card is still moving, or just after
/// it lands. The space it takes then follows over the same fade, so the card and
/// the history around it never jump.
private struct ConversationSettlingHeight: ViewModifier {
    @State private var height: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.harklightReduceMotionOverride) private var reduceMotionOverride

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { newHeight in
                let settles = height != nil && !(reduceMotionOverride ?? systemReduceMotion)
                withAnimation(settles ? ChatSendMorph.infoFade : nil) { height = newHeight }
            }
            .modifier(ConversationStatusLayoutHeight(height: height))
    }
}

/// Give the transcript the interpolated height on each frame, so the bottom
/// anchor follows the status as it resizes.
private struct ConversationStatusLayoutHeight: ViewModifier, Animatable {
    nonisolated var height: CGFloat?

    nonisolated var animatableData: CGFloat {
        get { height ?? 0 }
        set { height = newValue }
    }

    func body(content: Content) -> some View {
        content.frame(height: height, alignment: .top)
    }
}

private extension View {
    func conversationSettlingHeight() -> some View { modifier(ConversationSettlingHeight()) }
}

private struct ConversationFileReceipt: View {
    let file: ConversationFile
    let facts: ConversationTurnFacts
    let local: Bool

    var body: some View {
        if let caption {
            Text((local ? "Example · " : "") + caption)
                .font(.caption).foregroundStyle(.hkSecondary)
        }
    }

    private var noun: String {
        UTType(filenameExtension: (file.name.rawValue as NSString).pathExtension)?.conforms(to: .image) == true ? "image" : "file"
    }

    private var caption: String? {
        switch facts.fileUses[file.id] {
        case .used: return "Agent opened this \(noun)"
        case let .unusable(reason):
            return "Agent couldn’t open this \(noun)" + (reason.map { ": " + $0.rawValue } ?? "")
        default: break
        }
        switch facts.fileTransfers[file.id] {
        case .transferred: return "Reached agent device"
        case let .notTransferred(reason):
            return "\(noun.capitalized) didn’t reach agent" + (reason.rawValue.isEmpty ? "" : ": " + reason.rawValue)
        default: return "Uploaded"
        }
    }
}

private struct ConversationFileUploadCaption: View {
    let file: ConversationFile
    let state: ConversationFileUploadState
    let completed: Int
    let total: Int

    var body: some View {
        HStack(spacing: 6) {
            if state == .preparing || state == .uploading {
                ConversationActivitySymbol()
            }
            Text(caption)
        }
        .font(.caption)
        .foregroundStyle(state == .failed ? HarklightColor(token: .coral) : HarklightColor(token: .secondary))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("conversation-file-upload-status")
    }

    private var noun: String {
        let ext = (file.name.rawValue as NSString).pathExtension
        return UTType(filenameExtension: ext)?.conforms(to: .image) == true ? "image" : "file"
    }

    private var caption: String {
        switch state {
        case .preparing: "Preparing \(noun)…"
        case .uploading: "Uploading \(noun) \(completed + 1) of \(total)"
        case .uploaded: "Uploaded"
        case .failed: "Upload failed"
        case .waiting: "Waiting to upload"
        }
    }
}

private struct ConversationMessageHeading: View {
    let sender: String
    let time: String?
    let revision: UInt64?
    @Environment(\.locale) private var locale

    var body: some View {
        let version = revision.map { String(localized: "version \($0)", locale: locale) }
        HStack(spacing: 0) {
            Text(verbatim: sender)
            if let time {
                Text(verbatim: sender.isEmpty ? time : " · " + time)
                    .layoutPriority(1)
            }
            if let version {
                Text(verbatim: " · " + version)
            }
        }
        .lineLimit(1)
        .harklightType(.chatSpeaker)
        .foregroundStyle(.hkSecondary)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel(Text(verbatim: [sender.isEmpty ? nil : sender, time, version]
            .compactMap { $0 }.joined(separator: ", ")))
        .accessibilityIdentifier("conversation-message-heading")
    }
}

/// Content bytes identify a thumbnail even when an attachment is replaced in place.
private actor ConversationThumbnailCache {
    static let shared = ConversationThumbnailCache()
    private let images: NSCache<NSData, UIImage> = {
        let cache = NSCache<NSData, UIImage>()
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }()

    func image(for bytes: Data) async -> UIImage? {
        if let image = images.object(forKey: bytes as NSData) { return image }
        let image = await Task.detached(priority: .userInitiated) {
            UIImage(data: bytes)?.preparingForDisplay()
        }.value
        if let image {
            images.setObject(image, forKey: bytes as NSData,
                             cost: Int(image.size.width * image.scale * image.size.height * image.scale * 4))
        }
        return image
    }
}

private struct ConversationAttachmentThumbnail: View {
    let file: ConversationFile
    let local: Bool
    var storage: ConversationFileStorage? = nil
    var previewAvailable: (Bool) -> Void = { _ in }

    @State private var thumbnail: UIImage?
    @State private var loadedFile: ConversationFile?

    private var fileLabel: String {
        let ext = (file.name.rawValue as NSString).pathExtension
        return ext.isEmpty ? String(localized: "File") : ext.uppercased()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HarklightDesignSystem.shape(.small))
        Group {
            if loadedFile == file, let image = thumbnail {
                Image(uiImage: image).resizable().scaledToFill()
                    .accessibilityIdentifier("conversation-thumbnail-" + file.id.rawValue)
            } else if local && (file.name.rawValue.hasPrefix("Photo") || file.name.rawValue.hasPrefix("Camera")) {
                SamplePicture(name: "harbor")
            } else {
                Text(verbatim: fileLabel)
                    .font(.caption)
                    .foregroundStyle(.hkSecondary)
            }
        }
        .task(id: file) {
            let source = file
            let storage = storage
            let bytes = await Task.detached(priority: .utility) { () -> Data? in
                if case let .inline(bytes) = source.content { return bytes }
                guard let url = try? storage?.cachedPreview(for: source) else { return nil as Data? }
                return try? Data(contentsOf: url)
            }.value
            let image = if let bytes { await ConversationThumbnailCache.shared.image(for: bytes) } else { nil as UIImage? }
            guard !Task.isCancelled else { return }
            thumbnail = image
            loadedFile = source
            previewAvailable(image != nil)
        }
        .frame(width: 72, height: 48)
        .background(.hkField, in: shape)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.hkLine, lineWidth: HarklightDesignSystem.shape(.lineWidth)))
    }
}
