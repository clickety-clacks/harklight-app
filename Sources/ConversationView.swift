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
    @Environment(\.verticalSizeClass) private var verticalSizeClass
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

    private func dismissChat() {
        guard !showsSavedHistoryOnly else { return }
        if let onDismissChat {
            onDismissChat()
        } else {
            dismiss()
        }
    }

    /// A Chat sheet closes on a drag from its top 96 points. A side panel
    /// reaches the window top under the message's navigation bar, so its zone
    /// is measured from where its visible content starts.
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
                if !showsSavedHistoryOnly && !thread.isComposerOpen {
                    ConversationRetainedTextRecovery(store: store, key: key)
                    // A closed chat offers no composer, so its never-sent discussion
                    // stays readable here instead (chat messaging spec R4).
                    if let unsent = closedChatUnsentDraft {
                        ReadOnlyConversationDraftView(
                            draft: unsent,
                            note: "This chat is closed. Its saved discussion cannot be edited or sent."
                        ) { file in
                            fileError = nil
                            inspectedFile = file
                            inspectedFileRevision = revision
                        }
                            .padding(verticalSizeClass == .compact ? 4 : 12)
                    }
                }
                if !showsSavedHistoryOnly && thread.isComposerOpen {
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
                    } else if store.isReadOnly {
                        if case .saved = draft.disposition {
                            ReadOnlyConversationDraftView(draft: draft) { file in
                                fileError = nil
                                inspectedFile = file
                                inspectedFileRevision = revision
                            }
                                .padding(verticalSizeClass == .compact ? 4 : 12)
                        }
                    } else {
                        ConversationComposer(store: store, key: key, revision: revision,
                            inspect: { file, fileRevision in
                                fileError = nil
                                inspectedFile = file
                                inspectedFileRevision = fileRevision
                            }, onContentTouch: { activatePassivePushContent() })
                            .padding(verticalSizeClass == .compact ? 4 : 12)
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
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .global).minY + proxy.safeAreaInsets.top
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
        .sheet(item: $inspectedFile) { file in
            NavigationStack {
                Form {
                    LabeledContent("File", value: file.name.rawValue)
                    LabeledContent("Original bytes", value: String(file.byteCount))
                    Text("SHA-256").font(.headline)
                    Text(file.sha256.rawValue).font(.caption.monospaced()).textSelection(.enabled)
                    if !store.isLocalExample {
                        Button(openingFile ? "Opening…" : (store.isReadOnly ? "Open saved file" : "Open file")) {
                            openingFile = true
                            fileError = nil
                            fileOpenRequest = UUID()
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
        guard permitsArrival, previous.turns.count != current.turns.count, let newest = current.turns.last else {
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
    let revision: UInt64
    let thread: ConversationThread
    let pendingSubmissions: [ConversationPendingSubmission]
    let request: PresentedRequest?
    let sender: String
    let local: Bool
    let terminalLabel: String?
    let hasNotAcceptedCardForRetainedAnswer: Bool
    let initialScrollTarget: ConversationScrollTarget?
    let historyLoaded: Bool
    let dynamicTypeSize: DynamicTypeSize
    let messageTextSize: MessageTextSize
    let inspect: (ConversationFile, UInt64) -> Void
    @State private var visibleAgentReplyTurnIDs = Set<ExactText>()
    @State private var focusTurnTracker = NativeFocusVisibleTurnTracker()
    @State private var focusScrollSampling = NativeFocusScrollSampling()
    @State private var scrollPosition = ScrollPosition(idType: ExactText.self)
    @State private var showsScrollToBottom = false
    @State private var timestampDay = Date.now
    @ScaledMetric(relativeTo: .body) private var jumpLabelSize: CGFloat = 30
    @State private var openingPosition = ConversationOpeningPosition()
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

        init(_ geometry: ScrollGeometry) {
            // The arrow's additional clearance is scrollable space, not history.
            let bottom = geometry.contentSize.height + 16
            let canScroll = bottom + geometry.contentInsets.top > geometry.containerSize.height
            let gap = bottom - geometry.contentOffset.y - geometry.containerSize.height
            if !canScroll || gap <= 44 {
                self = .near
            } else if gap >= 150 {
                self = .away
            } else {
                self = .between
            }
        }
    }

    private var canReportItemFocus: Bool {
        !store.isReadOnly && (!isFYIDetail || NativeFocusSelection.canReportFYIItem(in: store))
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        // Read cursors change as replies cross the visibility threshold, but
        // they do not change any content rendered by this transcript subtree.
        lhs.store === rhs.store &&
        lhs.key == rhs.key &&
        lhs.revision == rhs.revision &&
        lhs.thread.currentRevision == rhs.thread.currentRevision &&
        lhs.thread.revisions == rhs.thread.revisions &&
        lhs.thread.turns == rhs.thread.turns &&
        lhs.pendingSubmissions == rhs.pendingSubmissions &&
        lhs.thread.facts == rhs.thread.facts &&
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
        lhs.initialScrollTarget == rhs.initialScrollTarget &&
        lhs.historyLoaded == rhs.historyLoaded &&
        lhs.dynamicTypeSize == rhs.dynamicTypeSize &&
        lhs.messageTextSize == rhs.messageTextSize
        // `inspect` writes through the same ConversationPanel @State slots;
        // closure identity changes on body re-evaluation but its target does not.
    }

    var body: some View {
        history.overlay(alignment: .bottomTrailing) {
            if showsScrollToBottom {
                Button {
                    openingPosition.movedByUser()
                    activatePassivePushContent()
                    withAnimation(.easeInOut(duration: 0.35)) {
                        scrollPosition.scrollTo(edge: .bottom)
                    }
                } label: {
                    Image(systemName: "arrow.down")
                        .font(.body.weight(.semibold))
                        .frame(minWidth: max(30, jumpLabelSize), minHeight: max(30, jumpLabelSize))
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.regular)
                .accessibilityLabel("Scroll to bottom")
                .padding(.trailing, 16)
                .padding(.bottom, 6)
            }
        }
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
        let textByTurnID = Dictionary(
            thread.turns.map { ($0.id, $0.text.rawValue) },
            uniquingKeysWith: { first, _ in first })
        let replyTargetIDs = ConversationSentChatStatusPresentation.replyTargets(in: thread)
        let turnIDs = Set(thread.turns.map(\.id))
        let timestamps = InboxFriendlyDate.DetailFormatter(now: timestampDay,
                                                           calendar: timestampCalendar, locale: locale)
        let visibleHistory = ConversationOpeningPosition.History(turns: thread.turns, loaded: historyLoaded)

        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if let earlier = store.historicalAnswerDraft(for: key, revision: revision),
                       !hasNotAcceptedCardForRetainedAnswer {
                        DisclosureGroup(thread.isRetracted ? "Saved answer draft · request retracted" : "Earlier answer draft · not delivered") {
                            HistoricalAnswerDraftView(request: earlier, store: store, retracted: thread.isRetracted)
                        }.accessibilityIdentifier("conversation-earlier-answer")
                    }
                    ForEach(thread.turns) { turn in
                        ConversationTurnView(turn: turn, facts: thread.facts[turn.id] ?? ConversationTurnFacts(),
                            timestamps: timestamps,
                            sender: sender, local: local,
                            personFeed: thread.chatNeverCloses == true,
                            handoffCaptions: thread.handoffCaptions == true,
                            availability: thread.latestReportedAvailabilityObservation,
                            hasReply: replyTargetIDs.contains(turn.id),
                            replyContext: turn.inReplyTo.flatMap { textByTurnID[$0] },
                            retracted: thread.isRetracted && thread.terminalTurn == turn.id,
                            inspect: inspect)
                            .id(turn.id)
                            .background {
                                if focusScrollSampling.shouldMeasureTurnFrames {
                                    GeometryReader { geometry in
                                        Color.clear.preference(
                                            key: FocusVisibleGeometryKey.self,
                                            value: FocusVisibleGeometry(
                                                frames: [turn.id.rawValue: geometry.frame(in: .global)]))
                                    }
                                }
                            }
                            .onScrollVisibilityChange(threshold: 0.5) { isVisible in
                                guard turn.isIncomingReply else { return }
                                if isVisible {
                                    visibleAgentReplyTurnIDs.insert(turn.id)
                                    NativePushedViewCoordinator.shared.performReadIfContentIsActive(for: key) {
                                        store.markConversationRead(key, through: turn.id)
                                    }
                                } else {
                                    visibleAgentReplyTurnIDs.remove(turn.id)
                                }
                            }
                    }
                    ForEach(pendingSubmissions) { pending in
                        ConversationPendingSubmissionView(submission: pending, timestamps: timestamps,
                            isClosed: !thread.isComposerOpen,
                            retryEnabled: pending.isQueued
                                ? store.canRetryQueuedChatMessage(pending.id, for: key)
                                : store.canSendDiscussion(for: key) && !store.isSendingDiscussion(for: key, revision: pending.revision),
                            editEnabled: store.canEditDiscussionDraft(for: key),
                            retry: {
                                if pending.isQueued { store.retryQueuedChatMessage(pending.id, for: key) }
                                else { store.sendDiscussion(for: key, revision: pending.revision) }
                            },
                            edit: {
                                if pending.isQueued { store.editQueuedChatMessage(pending.id, for: key) }
                                else { store.editRejectedDiscussion(for: key, revision: pending.revision) }
                            },
                            cancelUpload: { await store.cancelQueuedAttachmentReply(pending.id, for: key) },
                            checkAgain: { await store.checkAcceptedDiscussion(for: key) },
                            inspect: { file in inspect(file, pending.revision) })
                        .id(pending.id)
                    }
                    if let terminalLabel {
                        Label(terminalLabel, systemImage: "checkmark.circle")
                            .font(.caption)
                            .frame(maxWidth: .infinity)
                            .accessibilityIdentifier("conversation-terminal-status")
                            .id(ConversationHistoryAnchor.terminalStatus)
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal)
            }
            // Room under the sheet's grabber, inside the history so a drag from
            // its top still reaches the chat's dismissal gesture.
            .contentMargins(.top, 20, for: .scrollContent)
            // Regular glass adds 14 points around the label. Reserve room
            // inside the scroll content for the arrow and its bottom padding.
            .contentMargins(.bottom, showsScrollToBottom ? 36 + max(30, jumpLabelSize) : 16,
                            for: .scrollContent)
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
                if proximity == .away && !showsScrollToBottom {
                    showsScrollToBottom = true
                } else if proximity == .near && showsScrollToBottom {
                    showsScrollToBottom = false
                }
            }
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
                geometry.visibleRect.maxY >= geometry.contentSize.height - 24
            } action: { _, isAtNewestTurn in
                focusTurnTracker.updateIsAtNewestTurn(isAtNewestTurn)
            }
            .onScrollPhaseChange { _, phase in
                focusScrollSampling.phaseChanged(isIdle: phase == .idle)
                if canReportItemFocus, phase != .idle {
                    NativeFocusReporter.shared.conversationScrollBegan(
                        senderID: key.senderID.rawValue,
                        messageID: key.messageID.rawValue)
                }
                if phase == .interacting {
                    openingPosition.movedByUser()
                    activatePassivePushContent()
                }
                if phase == .idle { saveViewingPosition(in: turnIDs) }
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
                    scrollPosition.scrollTo(edge: .bottom)
                    return
                }
                guard openingPosition.permitsArrivalScroll(afterLoadedHistory: historyLoaded) else { return }
                scrollForArrival(ids.last, proxy: proxy)
            }
            .onChange(of: initialScrollTarget, initial: true) { _, target in
                let matchingTarget = target.flatMap { $0.request == key ? $0 : nil }
                let saved = viewingPosition.turnID
                openingPosition.begin(target: matchingTarget, saved: saved)
                applyPosition(openingPosition.resolve(in: visibleHistory, fallback: saved), proxy: proxy)
            }
            .onChange(of: visibleHistory) { previous, current in
                applyPosition(openingPosition.historyChanged(from: previous, to: current,
                    fallback: viewingPosition.turnID, localExample: local), proxy: proxy)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { saveViewingPosition(in: turnIDs) }
            }
            .onDisappear {
                saveViewingPosition(in: turnIDs)
            }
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
        case .target(let turn): proxy.scrollTo(turn, anchor: .center)
        case .restore(let turn): proxy.scrollTo(turn, anchor: .top)
        case .initialNewest, .ownSend:
            // A bound edge survives the lazy layout (including a rotation rebuild);
            // an immediate proxy jump can precede it.
            scrollPosition.scrollTo(edge: .bottom)
        case .newest(let turn): scrollForArrival(turn, proxy: proxy)
        case nil: break
        }
    }

    private func saveViewingPosition(in turnIDs: Set<ExactText>) {
        guard !openingPosition.hasPendingPosition,
              let visibleTurnID = scrollPosition.viewID(type: ExactText.self) ??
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

@MainActor
private struct ConversationRetainedTextRecovery: View {
    let store: LivePresentationStore
    let key: RequestKey

    var body: some View {
        let retained = store.retainedConversationText(for: key)
        ForEach(retained.keys.sorted(), id: \.self) { revision in
            if let text = retained[revision] {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Unsent text · Revision \(revision)", systemImage: "doc.text")
                        .font(.caption).foregroundStyle(.hkSecondary)
                    Text(text.rawValue)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                    HStack {
                        Button("Copy") { store.copyRetainedConversationText(for: key, revision: revision) }
                            .accessibilityIdentifier("conversation-retained-copy-\(revision)")
                        Button("Dismiss") { store.dismissRetainedConversationText(for: key, revision: revision) }
                            .accessibilityIdentifier("conversation-retained-dismiss-\(revision)")
                    }
                }
                .padding()
                .accessibilityIdentifier("conversation-retained-text-\(revision)")
            }
        }
    }
}

@MainActor
private struct ReadOnlyConversationDraftView: View {
    let draft: ConversationDraft
    var note: LocalizedStringResource = "This account is disconnected. Its saved discussion cannot be edited or sent."
    let inspect: (ConversationFile) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(ConversationDraftPresentationText.readOnlyHeading, systemImage: "lock")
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
        .padding(.horizontal)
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

    static func rows(in thread: ConversationThread) -> [Self] {
        let replayedOperations = Set(thread.turns.compactMap(\.operationID))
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
                        submittedAt: draft.submittedAt)
        }
    }
}

private struct ConversationPendingSubmissionView: View {
    let submission: ConversationPendingSubmission
    let timestamps: InboxFriendlyDate.DetailFormatter
    let isClosed: Bool
    let retryEnabled: Bool
    let editEnabled: Bool
    let retry: () -> Void
    let edit: () -> Void
    let cancelUpload: () async -> Void
    let checkAgain: () async -> Void
    let inspect: (ConversationFile) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ConversationMessageHeading(
                sender: String(localized: "You", locale: timestamps.locale),
                time: submission.submittedAt.map(timestamps.label(for:)),
                revision: nil)
            if !submission.text.rawValue.isEmpty {
                Text(submission.text.rawValue)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            ForEach(submission.files) { file in
                Button { inspect(file) } label: {
                    Label(file.name.rawValue, systemImage: "paperclip")
                }
                .buttonStyle(.plain)
            }
            if submission.isQueued, case .acceptedPendingReplay = submission.disposition {
                Text("Confirming delivery").font(.caption).foregroundStyle(.hkSecondary)
                Button("Check again") { Task { await checkAgain() } }
                    .accessibilityIdentifier("conversation-pending-check-again")
            } else {
                ConversationDraftStatus(disposition: submission.disposition)
            }
            if submission.isQueued, !submission.files.isEmpty, !isClosed, editEnabled,
               case .submitting = submission.disposition {
                Button("Cancel upload") { Task { await cancelUpload() } }
                    .accessibilityIdentifier("conversation-pending-cancel-upload")
            }
            if submission.isQueued, case .outcomeUnknown = submission.disposition {
                ErrorLogContextBanner(surface: .item(clientOperationID: submission.id))
                Button("Retry", action: retry)
                    .disabled(!retryEnabled || isClosed)
                    .accessibilityIdentifier("conversation-pending-retry")
            }
            if case let .rejected(reason) = submission.disposition, !isClosed {
                HStack {
                    Button("Retry", action: retry)
                        .disabled(!retryEnabled || ["closed", "already_closed", "not_found", "unknown_message"].contains(reason.rawValue))
                        .accessibilityIdentifier("conversation-pending-retry")
                    Button("Edit", action: edit)
                        .disabled(!editEnabled)
                        .accessibilityIdentifier("conversation-pending-edit")
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conversation-pending-" + submission.id.uuidString.lowercased())
    }
}

enum ConversationDraftPresentationText {
    static let readOnlyHeading: LocalizedStringResource = "Saved discussion draft"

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
/// Connection state shown on the send button itself, so Chat needs no
/// separate status line.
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
        default: break
        }
        if case .notListening? = availability?.state { return .waitingForListener }
        return .ready
    }

    /// Plain-language explanation shown when the red send button is tapped.
    static func unavailableReason(for availability: ConversationAvailabilityObservation?) -> String {
        if case .gone? = availability?.state {
            return "This chat has ended, so nobody can receive new messages in it. Your draft is kept."
        }
        return "The agent can't receive chat messages right now. Your draft is kept. Retry checks again and sends it if someone can receive it."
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
    var unavailableReason: String = ConversationSendButtonState.unavailableReason(for: nil)
    var retry: () -> Void = {}
    let action: () -> Void
    @State private var explainingUnavailable = false

    var body: some View {
        Button {
            if state == .unavailable { explainingUnavailable = true } else { action() }
        } label: {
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
            .frame(width: 30, height: 30)
            .contentShape(Circle())
        }
        .buttonStyle(.glassProminent).buttonBorderShape(.circle).controlSize(.regular)
        .tint(state == .unavailable ? HarklightColor(token: .coral) : HarklightColor(token: .accentFill))
        .accessibilityLabel(accessibilityLabel)
        .accessibilityIdentifier("sample-chat-send")
        .accessibilityValue(Text(verbatim: accessibilityState))
        .disabled(state != .unavailable && (isSendingDiscussion || !allowsDiscussion ||
                  (!frozen && session.stagedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !hasFiles)))
        .alert("Nobody can receive this chat", isPresented: $explainingUnavailable) {
            Button("Retry") { retry() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(unavailableReason)
        }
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
        case .connecting: return "Reconnecting. Your message will send when the connection is back."
        case .waitingForListener: return "Nothing is listening right now. Your message will wait."
        case .unavailable: return "Nobody can receive this chat."
        }
    }
}

private struct ConversationUnsentPromptsView: View {
    let store: LivePresentationStore
    let prompts: [UnsentConversationPrompt]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let recent = prompts.filter { $0.timestamp != nil }.prefix(5)
        let other = prompts.dropFirst(recent.count)
        NavigationStack {
            List {
                ForEach(Array(recent), id: \.self, content: promptRow)
                if !other.isEmpty {
                    Section("Other unsent prompts") {
                        ForEach(Array(other), id: \.self, content: promptRow)
                    }
                }
            }
            .navigationTitle("Unsent prompts")
            .toolbar { Button("Done") { dismiss() } }
        }
    }

    private func promptRow(_ prompt: UnsentConversationPrompt) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(store.request(for: prompt.binding.request)?.title?.rawValue ?? "Chat")
                .font(.headline)
            if let timestamp = prompt.timestamp {
                Text(timestamp, format: .dateTime.month().day().hour().minute())
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(prompt.text.rawValue).textSelection(.enabled)
            Button("Copy") { UIPasteboard.general.string = prompt.text.rawValue }
                .buttonStyle(.borderless)
        }
    }
}

@MainActor
private struct ConversationComposer: View {
    let store: LivePresentationStore
    let key: RequestKey
    let revision: UInt64
    let inspect: (ConversationFile, UInt64) -> Void
    let onContentTouch: () -> Void
    @State private var pickingFiles = false
    @State private var pickingPhotos = false
    @State private var takingPhoto = false
    @State private var pickerImportGeneration: UInt64?
    @State private var photoSelection: [PhotosPickerItem] = []
    @State private var textSession = ConversationComposerTextSession()
    @State private var retryTask: Task<Void, Never>?
    @State private var unsentPrompts: [UnsentConversationPrompt] = []
    @State private var showsUnsentPrompts = false
    @Environment(\.scenePhase) private var scenePhase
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
        if !frozen && !draft.files.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach(draft.files) { file in
                        VStack(alignment: .leading, spacing: 4) {
                            Button { inspect(file, revision) } label: {
                                ConversationAttachmentThumbnail(file: file, local: store.isLocalExample)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(file.name.rawValue)
                            .overlay(alignment: .topTrailing) {
                                Button("Remove", systemImage: "xmark.circle.fill") {
                                    guard persistStagedText() else { return }
                                    store.updateConversation(for: key, revision: revision,
                                        files: draft.files.filter { $0.id != file.id })
                                }
                                .labelStyle(.iconOnly)
                                .font(.title3)
                                .foregroundStyle(.hkSecondary, .hkPanel)
                                .offset(x: 8, y: -8)
                                .disabled(frozen)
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
        // Each regular glass button adds 7 points around its label, for a 44-point target.
        HStack(alignment: .bottom, spacing: 10) {
            Menu {
                if !unsentPrompts.isEmpty {
                    Button("Unsent prompts", systemImage: "text.bubble") {
                        refreshUnsentPrompts()
                        showsUnsentPrompts = !unsentPrompts.isEmpty
                    }
                    .accessibilityIdentifier("chat-unsent-prompts")
                }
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
                    .frame(width: 30, height: 30)
                    .contentShape(Circle())
            }
                .menuIndicator(.hidden)
                .buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.regular)
                .accessibilityLabel(store.isLocalExample ? "Add sample attachment" : "Add attachment")
                .accessibilityIdentifier("sample-chat-add-attachment")
                .disabled((frozen || !allowsDraftEditing) && unsentPrompts.isEmpty)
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
            .accessibilityElement(children: .contain).accessibilityIdentifier("sample-chat-input-surface")
            ConversationComposerSendButton(session: textSession,
                isLocalExample: store.isLocalExample, frozen: frozen,
                isSendingDiscussion: store.isSendingDiscussion(for: key, revision: revision),
                allowsDiscussion: allowsDiscussion,
                hasFiles: !draft.files.isEmpty,
                state: store.isLocalExample ? .ready : .state(
                    connectionWarning: store.connectionWarning,
                    availability: store.discussionAvailability(for: key)),
                unavailableReason: ConversationSendButtonState.unavailableReason(
                    for: store.discussionAvailability(for: key)),
                retry: retryUnavailableSend,
                action: sendStagedText)
        }
        }
        .sheet(isPresented: $showsUnsentPrompts) {
            ConversationUnsentPromptsView(store: store, prompts: unsentPrompts)
                .harklightSheetSurface()
        }
        .onChange(of: store.notificationContext.identity) {
            showsUnsentPrompts = false
            refreshUnsentPrompts()
        }
        .onChange(of: ConversationBinding(request: key, revision: revision), initial: true) { _, binding in
            refreshUnsentPrompts()
            if let stagedBinding = textSession.stagedBinding, stagedBinding != binding {
                store.endConversationImports(for: stagedBinding.request, revision: stagedBinding.revision)
                _ = persistStagedText()
            }
            textSession.textSaveTask?.cancel()
            textSession.stagedBinding = binding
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

    private func refreshUnsentPrompts() {
        unsentPrompts = store.unsentConversationPrompts()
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
        retryTask = Task { @MainActor in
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
        store.sendDiscussion(for: binding.request, revision: binding.revision, onQueued: {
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

private struct ConversationDraftStatus: View {
    let disposition: ConversationDraft.Disposition
    @ViewBuilder var body: some View {
        if let status = ConversationDraftPresentationText.status(for: disposition) {
            switch status {
            case .submitting:
                Text("Sending").font(.caption).foregroundStyle(.hkSecondary)
            case .outcomeUnknown:
                Text("Pending · your message is saved").font(.caption).foregroundStyle(.hkSecondary)
            case .acceptedPendingReplay:
                Text("Delivered").font(.caption).foregroundStyle(.hkSecondary)
            case let .rejected(reason):
                Text("Not sent").font(.caption).foregroundStyle(.hkSecondary)
                Text(ConversationDraftPresentationText.rejectionMessage(reason)).font(.caption).foregroundStyle(.hkSecondary)
            }
        }
    }
}

enum ConversationSentChatStatusPresentation {
    enum Delivery: Equatable {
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
        // Server delivery and agent handoff are separate facts in the person feed.
        if personFeed, turn.author == .person, turn.kind == .discussion {
            let receiptEvidence = facts.personDelivery
            let receiptNotExpected = receiptEvidence?.receiptExpected == false
            if !receiptNotExpected && (!handoffCaptions || facts.handoffCaptionRefreshPending == true) {
                return delivery(for: facts, availability: availability, hasReply: hasReply,
                                nowMilliseconds: nowMilliseconds)
            }
            if hasReply || receiptEvidence?.agentSeen == true || receiptEvidence?.agentActed == true {
                return .deliveredAck
            }
            if case let .handed(_, rerouted, _, agent)? = facts.deliveryAck2 {
                return rerouted ? (agent.flatMap { $0.rawValue.isEmpty ? nil : .deliveredTo($0.rawValue) } ?? .deliveredAck) : .deliveredAck
            }
            if case let .notHanded(_, reason, _, _)? = facts.deliveryAck2 {
                if let availability {
                    switch availability.state {
                    case .unsupported, .gone: return .noOneWillGetThis
                    default: break
                    }
                }
                return .notDelivered(reason.rawValue)
            }
            if receiptEvidence?.ack2Expected == false && receiptEvidence?.listenerReceived == true {
                return .deliveredAck
            }
            if !receiptNotExpected && receiptEvidence?.legacyCaption == true && facts.delivered { return .delivered }
            if let availability {
                switch availability.state {
                case .gone, .unsupported: return .noOneWillGetThis
                default: break
                }
            }
            if receiptNotExpected { return .noCaption }
            if facts.delivered { return .sending }
            var legacyFacts = facts
            legacyFacts.actedBy = nil
            return delivery(for: legacyFacts, availability: availability, hasReply: hasReply,
                            nowMilliseconds: nowMilliseconds)
        }
        guard usesDeliveryAckPresentation(turn: turn, facts: facts) else {
            return delivery(for: facts, availability: availability, hasReply: hasReply,
                            nowMilliseconds: nowMilliseconds)
        }

        // Existing Seen, acted and reply facts outrank every delivery-ack state.
        if facts.delivered || facts.actedBy != nil || hasReply { return .deliveredAck }

        if case let .handed(_, rerouted, _, agent)? = facts.deliveryAck2 {
            return rerouted ? (agent.map { .deliveredTo($0.rawValue) } ?? .deliveredAck) : .deliveredAck
        }
        if case .listenerReceived(_, false, _, _)? = facts.deliveryAck1 { return .deliveredAck }

        if let availability {
            switch availability.state {
            case .unsupported, .gone:
                return .noOneWillGetThis
            case .listening, .notListening:
                break
            }
        }

        if case let .notHanded(_, reason, _, _)? = facts.deliveryAck2 {
            return .notDelivered(reason.rawValue)
        }
        if case .listenerReceived(_, true, _, _)? = facts.deliveryAck1 { return .sending }
        if case .notListening? = availability?.state { return .noListenerPickedThisUp }
        return .sending
    }

    static func replyTargets(in thread: ConversationThread) -> Set<ExactText> {
        Set(thread.turns.compactMap { turn -> ExactText? in
            guard turn.author != .person, turn.kind == nil || turn.kind == .reply,
                  let target = turn.inReplyTo else { return nil }
            if thread.chatNeverCloses == true &&
                (thread.handoffCaptions == true || thread.facts[target]?.personDelivery?.receiptExpected == false) {
                guard turn.author == .origin || turn.author == .agent,
                      turn.contentRedacted != true else { return nil }
            }
            return target
        })
    }

    static func failureCaption(_ reason: String) -> String {
        reason.isEmpty ? "Not delivered" : "Not delivered: " + reason
    }

    static func usesDeliveryAckPresentation(turn: ConversationTurn,
                                            facts: ConversationTurnFacts) -> Bool {
        turn.author == .person && turn.kind == .discussion &&
            (turn.deliveryAcks == true || facts.deliveryAck1 != nil || facts.deliveryAck2 != nil)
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
            deliveryStatus
        }
        .harklightType(.delivered)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("conversation-sent-chat-status")
    }

    private var deliveryStatus: some View {
        deliveryLabel(ConversationSentChatStatusPresentation.delivery(
            for: turn, facts: facts, availability: availability, hasReply: hasReply,
            conversationAgentName: conversationAgentName,
            nowMilliseconds: Self.milliseconds(.now), personFeed: personFeed, handoffCaptions: handoffCaptions))
    }

    @ViewBuilder
    private func deliveryLabel(_ delivery: ConversationSentChatStatusPresentation.Delivery) -> some View {
        switch delivery {
        case .noCaption:
            EmptyView()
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
            Text("Waiting for \(agent)")
                .foregroundStyle(.hkSecondary)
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
        HStack(spacing: 6) {
            Image(systemName: "checkmark")
                .harklightScaledSystemFont(size: 10, weight: .semibold, relativeTo: .caption)
                .accessibilityHidden(true)
            text
        }
        .foregroundStyle(.hkLabel)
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
    private var isOwnTurn: Bool { turn.isOwnTurn }
    private var timestamp: Date? {
        if let milliseconds = turn.createdAtMilliseconds {
            return Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
        }
        // Older local turns can have a submission time but no Server timestamp.
        guard let submittedAt = facts.submittedAt, submittedAt > .distantPast else { return nil }
        return submittedAt
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HarklightDesignSystem.shape(.card))
        VStack(alignment: .leading, spacing: 6) {
            ConversationMessageHeading(
                sender: authorLabel,
                time: timestamp.map(timestamps.label(for:)),
                revision: turn.binding.revision != 1 ? turn.binding.revision : nil)
            if let replyContext {
                Text(MessageMarkdown.attributed(replyContext, prefixedBy: "Replying to: "))
                    .harklightMessageFont(.caption2, relativeTo: .caption2, weight: .regular)
                    .lineLimit(2).foregroundStyle(.hkSecondary)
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
                    Text(MessageMarkdown.attributed(turn.text.rawValue))
                        .harklightType(.chatTurn, scalesWithMessageText: true)
                        .foregroundStyle(.hkText)
                        .textSelection(.enabled)
                }
            }
            ForEach(turn.kind == .unrecognized ? [] : turn.files) { file in
                Button { inspect(file, turn.binding.revision) } label: { Label(file.name.rawValue, systemImage: "doc") }.font(.caption)
                if isOwnTurn, let status = facts.fileStatusLine(file.id) {
                    Text((local ? "Example · " : "") + status).font(.caption2).foregroundStyle(.hkSecondary)
                }
            }
            if isOwnTurn {
                ConversationSentChatStatus(turn: turn, facts: facts, availability: availability,
                    hasReply: hasReply, conversationAgentName: sender, local: local, personFeed: personFeed, handoffCaptions: handoffCaptions)
            }
        }
        .accessibilityIdentifier("conversation-turn-" + turn.id.rawValue)
        .padding(.horizontal, isOwnTurn ? 12 : 12)
        .padding(.vertical, isOwnTurn ? 12 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if isOwnTurn {
                shape.fill(.hkRaised)
                shape.strokeBorder(.hkLine, lineWidth: HarklightDesignSystem.shape(.lineWidth))
            }
        }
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

    @State private var thumbnail: UIImage?
    @State private var loadedBytes: Data?

    private var inlineBytes: Data? {
        if case let .inline(bytes) = file.content { return bytes }
        return nil
    }

    private var fileLabel: String {
        let ext = (file.name.rawValue as NSString).pathExtension
        return ext.isEmpty ? String(localized: "File") : ext.uppercased()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HarklightDesignSystem.shape(.small))
        Group {
            if loadedBytes == inlineBytes, let image = thumbnail {
                Image(uiImage: image).resizable().scaledToFill()
            } else if local && (file.name.rawValue.hasPrefix("Photo") || file.name.rawValue.hasPrefix("Camera")) {
                SamplePicture(name: "harbor")
            } else {
                Text(verbatim: fileLabel)
                    .font(.caption)
                    .foregroundStyle(.hkSecondary)
            }
        }
        .task(id: inlineBytes) {
            let bytes = inlineBytes
            let image = if let bytes { await ConversationThumbnailCache.shared.image(for: bytes) } else { nil as UIImage? }
            guard !Task.isCancelled else { return }
            thumbnail = image
            loadedBytes = bytes
        }
        .frame(width: 72, height: 48)
        .background(.hkField, in: shape)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.hkLine, lineWidth: HarklightDesignSystem.shape(.lineWidth)))
    }
}
