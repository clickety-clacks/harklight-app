import SwiftUI
import UIKit
import AttentionDomain
import HarklightNativeRelay

/// Read the framework's current presentation rather than inferring it from
/// orientation or size class. Hiding an overlaid primary column leaves the
/// split view's automatic layout policy intact when the window changes size.
@MainActor
@Observable
final class InboxSplitPresentation {
    @ObservationIgnored weak var reader: UIViewController?
    private(set) var isOverlay = false

    func update(from reader: UIViewController) {
        self.reader = reader
        guard let split = reader.splitViewController, !split.isCollapsed else {
            if isOverlay { isOverlay = false }
            return
        }
        let overlay = split.displayMode == .oneOverSecondary || split.displayMode == .twoOverSecondary
        if isOverlay != overlay { isOverlay = overlay }
    }

    /// In a three-column split, the system's intermediate display mode
    /// puts the sidebar button in the thread column. If that column has
    /// no content, go straight between Inbox and the full-width message.
    func regularColumns(for navigation: InboxNavigationModel) -> Binding<NavigationSplitViewVisibility> {
        Binding(get: { navigation.columnVisibility }, set: { proposed in
            if navigation.openThread == nil, proposed == .doubleColumn {
                if navigation.columnVisibility == .detailOnly {
                    navigation.columnVisibility = .all
                    self.reader?.splitViewController?.show(.primary)
                } else {
                    navigation.columnVisibility = .detailOnly
                    self.reader?.splitViewController?.hide(.supplementary)
                }
            } else {
                navigation.columnVisibility = proposed
            }
        })
    }

    func dismissOverlay() {
        guard let split = reader?.splitViewController, !split.isCollapsed else { return }
        switch split.displayMode {
        case .oneOverSecondary, .twoOverSecondary:
            split.hide(.primary)
        default:
            break
        }
    }
}

struct InboxSplitPresentationReader: UIViewControllerRepresentable {
    let presentation: InboxSplitPresentation

    func makeUIViewController(context: Context) -> Reader {
        Reader(presentation: presentation)
    }

    func updateUIViewController(_ controller: Reader, context: Context) {}

    final class Reader: UIViewController {
        let presentation: InboxSplitPresentation

        init(presentation: InboxSplitPresentation) {
            self.presentation = presentation
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func loadView() {
            let probe = Probe()
            probe.reader = self
            probe.backgroundColor = .clear
            probe.isAccessibilityElement = UIDiagnostics.shared.enabled
            probe.accessibilityIdentifier = "inbox-split-presentation"
            probe.accessibilityLabel = "Inbox split presentation"
            view = probe
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            updatePresentation()

        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            updatePresentation()
        }

        private func updatePresentation() {
            // Layout can occur during a SwiftUI update. Publish the UIKit mode
            // after that update, using the current hierarchy.
            Task { @MainActor [weak self] in
                guard let self, view.window != nil else { return }
                presentation.update(from: self)
            }
        }
    }

    final class Probe: UIView {
        weak var reader: UIViewController?

        override var accessibilityValue: String? {
            get {
                guard let split = reader?.splitViewController else { return "presentation=unknown" }
                if split.isCollapsed { return "presentation=compact" }
                switch split.displayMode {
                case .oneOverSecondary, .twoOverSecondary: return "presentation=overlay"
                case .oneBesideSecondary, .twoBesideSecondary: return "presentation=sideBySide"
                case .secondaryOnly: return "presentation=detailOnly"
                default: return "presentation=other"
                }
            }
            set {}
        }
    }
}

extension HarklightMessageType {
    /// The design type of a message from its wire type and kind, as the app
    /// and the web page share it. An untyped legacy message is an fyi when it
    /// carries the Seen descriptor and a request otherwise.
    init(declaredType: MessageTypeValue?, kind: MessageKindValue?, hasSeenDescriptor: Bool) {
        let type = MessageMetadataPresentation(declaredType: declaredType, kind: kind,
                                               hasSeenDescriptor: hasSeenDescriptor).resolvedType
        switch (type, kind) {
        case (.request, .blocker): self = .error
        case (.request, _): self = .request
        case (.fyi, .blocker): self = .warning
        case (.fyi, .success): self = .done
        case (.fyi, nil), (.progress, nil): self = .info
        case (.progress, .blocker): self = .warning
        case (.progress, .success): self = .done
        }
    }
}

enum InboxPriorityDisplay: String, Equatable {
    case alarm
    case urgent = "now"
    case high
    case low

    var title: LocalizedStringResource {
        switch self {
        case .alarm: "Alarm"
        case .urgent: "Urgent"
        case .high: "High priority"
        case .low: "Low priority"
        }
    }

    static func forEntry(score: Double?, priority: InboxMessagePriority?, isAlarm: Bool = false) -> Self? {
        if isAlarm { return .alarm }
        if let score, score.isFinite, (0.0...1.0).contains(score) {
            return forScore(score)
        }
        return priority.flatMap { Self(rawValue: $0.rawValue) }
    }

    static func forScore(_ score: Double?) -> Self? {
        guard let score, score.isFinite, (0.0...1.0).contains(score) else { return nil }
        return switch score {
        case ..<0.25: .low
        case ..<0.70: nil
        case ..<0.90: .high
        default: .urgent
        }
    }
}

/// Window bounds describe the available app window without shrinking when the
/// keyboard appears. Read this view's window, never a global screen or window.
struct WorkspaceWindowReader: UIViewRepresentable {
    let changed: (CGSize) -> Void
    func makeUIView(context: Context) -> WindowMeasurementView {
        let view = WindowMeasurementView()
        view.changed = changed
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: WindowMeasurementView, context: Context) {
        view.changed = changed
    }
}

final class WindowMeasurementView: UIView {
    var changed: ((CGSize) -> Void)?
    private var lastSize: CGSize = .zero
    override func didMoveToWindow() { super.didMoveToWindow(); measure() }
    override func layoutSubviews() { super.layoutSubviews(); measure() }
    private func measure() {
        guard let size = window?.bounds.size, size != lastSize else { return }
        lastSize = size
        Task { @MainActor [weak self] in
            self?.changed?(size)
            #if DEBUG
            if let window = self?.window { WorkspaceFoldFixture.windowDidMeasure(window) }
            #endif
        }
    }
}

struct HarklightBrand: View {
    var large = false
    var compactHeader = false

    private var width: HarklightShape {
        if large { return .brandEmptyDetailWidth }
        return compactHeader ? .brandCompactHeaderWidth : .brandHeaderWidth
    }

    var body: some View {
        VStack(spacing: HarklightDesignSystem.shape(.brandPromptGap)) {
            Image("HarklightLockup")
                .resizable()
                .scaledToFit()
                .frame(width: HarklightDesignSystem.shape(width))
                .accessibilityLabel("Harklight")

            if large {
                Text("Select a message").harklightType(.rowBody).foregroundStyle(.hkSecondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

enum InboxSelection: Hashable, Codable {
    case request(RequestKey)
    case sample(String)
    case fyis
    case progress
    case notificationPending(UInt64)
}

/// When opening a member from the thread list, one stack holds the
/// thread, its message and any related cards. The split detail column
/// uses only the related destinations.
enum InboxRoute: Hashable {
    case thread(InboxThreadID)
    case detail(InboxSelection)
    case related(RelatedMessageTarget)
}

enum RelatedMessageTarget: Hashable, Codable {
    case fyi(RequestKey)
    case progressBar(RequestKey)
    case supersedes(RequestKey)
    case supersedesLookup(RequestKey, ExactText)
    case replacement(RequestKey)
}

struct SupersedesLookupView<Detail: View>: View {
    private enum Phase {
        case loading, found(RequestKey), unavailable, failed
    }

    let load: () async throws -> RequestKey?
    @ViewBuilder let detail: (RequestKey) -> Detail
    @State private var state = Phase.loading
    @State private var attempt = 0

    var body: some View {
        Group {
            switch state {
            case .loading:
                ProgressView("Loading message")
            case let .found(key):
                detail(key)
            case .unavailable:
                ContentUnavailableView("Message not available", systemImage: "questionmark.folder")
            case .failed:
                ContentUnavailableView {
                    Label("Couldn’t load message", systemImage: "exclamationmark.circle")
                } actions: {
                    Button("Retry") { attempt += 1 }
                }
            }
        }
        .task(id: attempt) {
            state = .loading
            do {
                let key = try await load()
                try Task.checkCancellation()
                state = key.map(Phase.found) ?? .unavailable
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                state = .failed
            }
        }
    }
}

enum InboxMessageTab: String, Hashable {
    case inbox
    case replied
}

/// Inbox and Replied are two views of the same messages, so they switch in
/// the list column's own toolbar rather than as app-level tabs.
struct InboxMailboxPicker: View {
    @Binding var selection: InboxWorkspaceTab
    /// Icons leave room for Search where the bar is narrow beside an open message.
    var iconOnly = false

    var body: some View {
        Picker("Mailbox", selection: $selection) {
            if iconOnly {
                Label("Inbox", systemImage: "tray").labelStyle(.iconOnly)
                    .tag(InboxWorkspaceTab.inbox)
                Label("Replied", systemImage: "arrowshape.turn.up.left").labelStyle(.iconOnly)
                    .tag(InboxWorkspaceTab.replied)
            } else {
                Text("Inbox").tag(InboxWorkspaceTab.inbox)
                Text("Replied").tag(InboxWorkspaceTab.replied)
            }
        }
        .pickerStyle(.segmented)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier(iconOnly ? "inbox-mailbox-picker-icons" : "inbox-mailbox-picker")
    }
}

enum InboxWorkspaceTab: Hashable, Codable {
    case inbox
    case replied

    var messageTab: InboxMessageTab {
        switch self {
        case .inbox: .inbox
        case .replied: .replied
        }
    }
}

@MainActor
enum InboxListProjection {
    static func filteredRows(_ rows: [InboxItem], in tab: InboxWorkspaceTab,
                             search: String) -> [InboxItem] {
        let messageTab = tab.messageTab
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let inTab = rows.filter {
            $0.usesNormalMessageList &&
                $0.belongsToMessageTab(messageTab)
        }
        guard !query.isEmpty else { return inTab }
        return inTab.filter { $0.matchesSearch(query) }
    }
}

@MainActor
struct InboxNotificationDestination: Equatable {
    let selection: InboxSelection?
    let selectedTab: InboxMessageTab
    let workspaceTab: InboxWorkspaceTab
    let search = ""

    init(route: NativeInboxNavigation, rows: [InboxItem], usesFreeOrder: Bool = false) {
        guard let key = route.request else {
            selection = route.isPending ? .notificationPending(route.serial) : nil
            selectedTab = .inbox
            workspaceTab = .inbox
            return
        }

        let selection = InboxSelection.request(key)
        let item = rows.first(where: { $0.id == selection })
        let usesRepliedRegardlessOfOrder: Bool = if case let .request(row)? = item {
            row.progressTab == .replied || row.isRepliedFYI || row.isSharedAnswerSettled
        } else { false }
        let isReplied = usesRepliedRegardlessOfOrder || (!usesFreeOrder && item?.belongsToReplied == true)
        let messageTab: InboxMessageTab = isReplied ? .replied : .inbox
        self.selection = selection
        selectedTab = messageTab
        workspaceTab = isReplied ? .replied : .inbox
    }
}

struct InboxNotificationPendingPresentation: Equatable {
    enum Target: Equatable {
        case message
        case chat
    }

    enum State: Equatable {
        case opening
        case checkingAgain
        case invalid
        case accountUnavailable
        case messageUnavailable
        case retracted
    }

    enum ListRowState: Equatable {
        case opening(Target)
        case checkingAgain
        case invalid
        case accountUnavailable
        case messageUnavailable
        case retracted

        var showsProgress: Bool {
            switch self {
            case .opening, .checkingAgain: true
            case .invalid, .accountUnavailable, .messageUnavailable, .retracted: false
            }
        }

        var title: LocalizedStringResource {
            switch self {
            case .opening(.message): "Opening message"
            case .opening(.chat): "Opening chat"
            case .checkingAgain: "Checking notification again"
            case .invalid: "Message link unavailable"
            case .accountUnavailable: "Account unavailable"
            case .messageUnavailable: "Message unavailable"
            case .retracted: "Message retracted"
            }
        }

        var symbolName: String? {
            switch self {
            case .opening, .checkingAgain: nil
            case .invalid: "bell.slash"
            case .accountUnavailable: "person.crop.circle.badge.questionmark"
            case .messageUnavailable: "clock"
            case .retracted: "arrow.uturn.backward"
            }
        }
    }

    let serial: UInt64
    let locator: NativeNotificationLocator?
    let target: Target
    let state: State

    init(route: NativeInboxNavigation, intent: NativeNotificationIntent?,
         statusMessage: String?) {
        let matchingIntent = intent.flatMap { $0.serial == route.serial ? $0 : nil }
        serial = route.serial
        locator = matchingIntent?.locator
        target = (matchingIntent?.locator?.target == "chat" || route.opensChat) ? .chat : .message
        if route.isPushed && route.isPending {
            state = statusMessage == "This notification's message has not loaded yet."
                ? .messageUnavailable : .opening
        } else {
            state = Self.presentationState(for: statusMessage,
                                           hasMatchingIntent: matchingIntent != nil,
                                           hasLocator: matchingIntent?.locator != nil)
        }
    }

    var listRowState: ListRowState {
        switch state {
        case .opening: .opening(target)
        case .checkingAgain: .checkingAgain
        case .invalid: .invalid
        case .accountUnavailable: .accountUnavailable
        case .messageUnavailable: .messageUnavailable
        case .retracted: .retracted
        }
    }

    static func isNotificationStatusMessage(_ message: String) -> Bool {
        switch message {
        case "Checking this notification.",
             "Could not verify notification. Checking again while open.",
             "Could not check this notification's account.",
             "This notification's message has not loaded yet.",
             "This message link couldn't be opened.",
             "The sender retracted this message.",
             "Looking for this message.":
            true
        default:
            false
        }
    }

    private static func presentationState(for message: String?,
                                          hasMatchingIntent: Bool,
                                          hasLocator: Bool) -> State {
        guard hasMatchingIntent, hasLocator else { return .invalid }
        switch message {
        case "Could not verify notification. Checking again while open.":
            return .checkingAgain
        case "Could not check this notification's account.":
            return .accountUnavailable
        case "This notification's message has not loaded yet.":
            return .messageUnavailable
        case "This message link couldn't be opened.":
            return .invalid
        case "The sender retracted this message.":
            return .retracted
        default:
            return .opening
        }
    }
}

enum InboxNotificationNavigationPolicy {
    static func dismissalSerial(from previous: InboxSelection?, to next: InboxSelection?,
                                route: NativeInboxNavigation? = nil) -> UInt64? {
        guard previous != next else { return nil }
        if case let .notificationPending(serial)? = previous { return serial }
        return route?.showsMessageOnly == true ? route?.serial : nil
    }

    static func excludesInlineChat(for selection: InboxSelection?,
                                   route: NativeInboxNavigation?) -> Bool {
        guard case let .request(key)? = selection, let route, route.request == key else {
            return false
        }
        return route.chatTargetFallsBackToMessage || route.showsMessageOnly
    }

    static func shouldApply(_ route: NativeInboxNavigation,
                            afterDismissedSerial dismissedSerial: UInt64?) -> Bool {
        dismissedSerial != route.serial
    }
}

struct InboxNotificationPendingDetail: View {
    let presentation: InboxNotificationPendingPresentation
    let canRefreshInbox: Bool
    let onRefreshInbox: () -> Void
    let onReturnToInbox: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            InboxNotificationPendingStatusContent(presentation: presentation)
            if presentation.state == .messageUnavailable, canRefreshInbox {
                Button("Refresh inbox", action: onRefreshInbox)
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("notification-pending-refresh")
            }
            Button("Back to inbox", action: onReturnToInbox)
                .buttonStyle(.bordered)
                .accessibilityIdentifier("notification-pending-back")
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("notification-pending-detail")
    }
}

struct InboxNotificationPendingListRow: View {
    let state: InboxNotificationPendingPresentation.ListRowState

    var body: some View {
        HStack(spacing: 12) {
            if state.showsProgress {
                ProgressView()
                    .controlSize(.small)
            } else if let symbolName = state.symbolName {
                Image(systemName: symbolName)
                    .foregroundStyle(.hkSecondary)
                    .accessibilityHidden(true)
            }
            Text(state.title)
        }
    }
}

private struct InboxNotificationPendingStatusContent: View {
    let presentation: InboxNotificationPendingPresentation

    @ViewBuilder
    var body: some View {
        switch presentation.state {
        case .opening:
            ProgressView()
                .controlSize(.large)
            targetTitle
            Text("Verifying this notification before showing its destination.")
                .foregroundStyle(.hkSecondary)
                .multilineTextAlignment(.center)
        case .checkingAgain:
            ProgressView()
                .controlSize(.large)
            targetTitle
            Text("Harklight is checking this notification again.")
                .foregroundStyle(.hkSecondary)
                .multilineTextAlignment(.center)
        case .invalid:
            Image(systemName: "bell.slash")
                .font(.largeTitle)
                .foregroundStyle(.hkSecondary)
            Text("This message link couldn't be opened.")
                .font(.title2)
                .accessibilityIdentifier("notification-pending-title")
            Text("Return to your inbox to continue.")
                .foregroundStyle(.hkSecondary)
                .multilineTextAlignment(.center)
        case .accountUnavailable:
            Image(systemName: "person.crop.circle.badge.questionmark")
                .font(.largeTitle)
                .foregroundStyle(.hkSecondary)
            Text("Could not check this notification's account.")
                .font(.title2)
                .accessibilityIdentifier("notification-pending-title")
            Text("Return to your inbox and try again.")
                .foregroundStyle(.hkSecondary)
                .multilineTextAlignment(.center)
        case .messageUnavailable:
            Image(systemName: "clock")
                .font(.largeTitle)
                .foregroundStyle(.hkSecondary)
            Text("This notification's message has not loaded yet.")
                .font(.title2)
                .accessibilityIdentifier("notification-pending-title")
            Text("Refresh the inbox or return to it.")
                .foregroundStyle(.hkSecondary)
                .multilineTextAlignment(.center)
        case .retracted:
            Image(systemName: "arrow.uturn.backward")
                .font(.largeTitle)
                .foregroundStyle(.hkSecondary)
            Text("The sender retracted this message.")
                .font(.title2)
                .accessibilityIdentifier("notification-pending-title")
            Text("Return to your inbox to continue.")
                .foregroundStyle(.hkSecondary)
                .multilineTextAlignment(.center)
        }
    }

    @ViewBuilder
    private var targetTitle: some View {
        switch presentation.target {
        case .message:
            Text("Opening message")
                .font(.title2)
                .accessibilityIdentifier("notification-pending-title")
        case .chat:
            Text("Opening chat")
                .font(.title2)
                .accessibilityIdentifier("notification-pending-title")
        }
    }
}

struct InboxListRowScrollTarget: Hashable {
    let tab: InboxWorkspaceTab
    let selection: InboxSelection
    var placement: InboxListRowPlacement = .normal

    var displayID: InboxNormalListDisplayEntry.ID {
        if placement == .normalReplyItem, case let .request(key) = selection {
            return .reply(key)
        }
        return .message(selection)
    }
}

/// State that belongs to the mailbox, even when SwiftUI rebuilds the
/// sidebar on a change between two- and three-column splits.
@MainActor
@Observable
final class InboxSidebarState {
    var isProgressExpanded = false
    var isRetractedExpanded = false
    var shownHistory = InboxNormalListProjection.historyPageSize

    @ObservationIgnored var scrollAnchors: [InboxWorkspaceTab: InboxNormalListDisplayEntry.ID] = [:]
}

struct InboxSortScrollState {
    struct Context: Equatable {
        let selection: InboxSelection?
        let search: String
        let tab: InboxWorkspaceTab
        let order: InboxOrder?
    }

    struct Request: Equatable {
        let target: InboxListRowScrollTarget
        let context: Context
        private let identity = UUID()

        init(target: InboxListRowScrollTarget, context: Context) {
            self.target = target
            self.context = context
        }
    }

    private(set) var pending: Request?

    mutating func start(_ target: InboxListRowScrollTarget, in context: Context) {
        pending = Request(target: target, context: context)
    }

    mutating func cancel() {
        pending = nil
    }

    mutating func contextDidChange(to context: Context) {
        if pending?.context != context {
            cancel()
        }
    }

    func accepts(_ request: Request, in context: Context) -> Bool {
        pending == request && request.context == context
    }
}

enum InboxListRowPlacement: Hashable {
    case normal
    case normalReplyItem
}

/// A tapped reply item: open the parent's chat with the item's earliest
/// unseen reply in view. Serials share the notification chat route's field
/// in InboxCardContext, so they start above any notification serial.
struct ReplyChatRoute: Equatable {
    static let serialBase: UInt64 = 1 << 32

    let serial: UInt64
    let key: RequestKey
    let targetTurnID: ExactText?
    let targetConversationSequence: UInt64?
}

enum InboxResponseReceiptStatus: Equatable {
    case pendingOrAccepted
    case failed
}

/// The view-side state of something the person just sent from a message.
struct InboxRowSubmissionProgress: Equatable {
    enum State: Equatable {
        /// Sent or still sending, with no agent reply or server result yet.
        case awaiting
        /// Did not go through, or the outcome is unknown; Retry applies. The
        /// detail is a reason in plain words, shown only when there is one;
        /// otherwise the row shows the error mark alone.
        case notSent(detail: String?)
    }

    let state: State
}

enum MessageSeenAction: Equatable {
    case seenFlag
    case answer
}

enum InboxRowAction: Hashable {
    case seen
    case retrySeen
    case dismissProgress
}

/// Decides the next step of returning the list to the last viewed message
/// after leaving the detail. Each call reflects the list as it is now; the
/// list calls again whenever its rows or search change until the plan
/// finishes.
enum LastViewedRestorePlan {
    @MainActor
    static func targetIsListed(_ target: InboxSelection?,
                               in entries: [InboxNormalListDisplayEntry]) -> Bool {
        guard let target else { return false }
        return entries.contains { entry in
            switch entry {
            case let .message(message): message.id == target
            case let .reply(reply): target == .request(reply.key)
            case .heading: false
            }
        }
    }

    @MainActor
    static func renderedScrollTarget(_ target: InboxSelection?, in tab: InboxWorkspaceTab,
                                     entries: [InboxNormalListDisplayEntry]) -> InboxListRowScrollTarget? {
        guard let target else { return nil }
        for entry in entries {
            switch entry {
            case let .message(item) where item.id == target:
                return .init(tab: tab, selection: target)
            case let .reply(reply) where target == .request(reply.key):
                return .init(tab: tab, selection: target, placement: .normalReplyItem)
            default: continue
            }
        }
        return nil
    }

    enum Step: Equatable {
        /// Nothing more to do; stop restoring.
        case finish
        /// The target is not listed yet; try again on the next list change.
        case wait
        /// The target is a progress row; expand Progress and scroll to it.
        case revealProgress
        /// The target is listed only as a Chat reply item.
        case scrollToReplyItem
        /// Search hides the target; clear search and try again.
        case clearSearch
        /// The target left the list because its answer is still sending. Keep
        /// the restore armed: if the send fails the row returns and the next
        /// list change scrolls to it.
        case waitForAnswer
        /// Scroll to the target message or reply row.
        case scrollToRow(asReplyItem: Bool)
    }

    static func next(hasLastViewed: Bool,
                     replyTargetRequested: Bool,
                     replyEntryListed: Bool,
                     otherReplyTargetPending: Bool,
                     inRows: Bool,
                     inProgress: Bool,
                     inTabRows: Bool,
                     searchIsEmpty: Bool,
                     answerInFlight: Bool = false,
                     waitedForAnswer: Bool = false) -> Step {
        guard hasLastViewed else { return .finish }
        if replyTargetRequested, !replyEntryListed { return .wait }
        guard inRows || replyTargetRequested else {
            if otherReplyTargetPending { return .wait }
            // Search cannot reveal a row that is missing from all rows, so
            // only wait for a sending answer.
            return answerInFlight && searchIsEmpty ? .waitForAnswer : .finish
        }
        if inProgress { return .revealProgress }
        guard inTabRows else {
            if replyTargetRequested { return .scrollToReplyItem }
            return absentStep(searchIsEmpty: searchIsEmpty, answerInFlight: answerInFlight,
                              waitedForAnswer: waitedForAnswer)
        }
        return .scrollToRow(asReplyItem: replyTargetRequested)
    }

    /// The target is not in this tab's list.
    /// - While waiting for an answer, typing in search ends the restore: it
    ///   never clears what the user types (B5).
    /// - Otherwise search may be cleared once to reveal the row.
    /// - With search empty, wait only while the answer is still sending; a
    ///   failed send brings the row back. Anything else means the message
    ///   left this tab for good (for example the answer was accepted).
    private static func absentStep(searchIsEmpty: Bool, answerInFlight: Bool,
                                   waitedForAnswer: Bool) -> Step {
        guard searchIsEmpty else { return waitedForAnswer ? .finish : .clearSearch }
        return answerInFlight ? .waitForAnswer : .finish
    }
}

/// The message on screen, saved so a relaunch reopens it for the same account.
/// A list with no message open is not saved.
struct SavedOpenMessage: Codable, Equatable {
    let profile: ProfileIdentity
    let selection: InboxSelection
    let path: [RelatedMessageTarget]
    let tab: InboxWorkspaceTab
}

/// A return to the list belongs to the tab that requested it. Replacement
/// navigation ends that return; coming back to the old tab cannot revive it.
struct LastViewedRestoreSession {
    private var tab: InboxWorkspaceTab?

    func isActive(in tab: InboxWorkspaceTab) -> Bool { self.tab == tab }
    mutating func begin(in tab: InboxWorkspaceTab) { self.tab = tab }
    mutating func cancel() { tab = nil }
    mutating func changeTab(to tab: InboxWorkspaceTab) {
        if self.tab != tab { cancel() }
    }
}

/// Fresh inputs and effects for one synchronous navigation. The model never
/// retains this context, so routes and sample selection are read at the same
/// point in the transition as they were in the view.
@MainActor
struct InboxNavigationContext {
    var clearPassiveContent: (RequestKey) -> Void
    var isPassive: (RequestKey) -> Bool
    var contentWasTouched: (RequestKey) -> Void
    var recordOwnOpen: () -> Void
    var cancelPendingNotification: () -> Void
    var userOpenedMessage: () -> Void
    var visibleNotificationNavigation: () -> NativeInboxNavigation?
    var recordDiagnostic: (String) -> Void
    var flushPendingDraft: (RequestKey) -> Void
    var rememberFYIRestoration: (InboxSelection?) -> Void
    var navigateMessage: (RequestKey?, RequestKey?) -> Void
    var selectedSampleID: () -> String?
    var selectRequest: (RequestKey) -> Void
    /// The person, a notification or an agent opened a message's own view.
    var messageOpened: (RequestKey, MessageOpenContext) -> Void
    var selectSample: (String?, String?) -> Void
    var currentItem: (InboxSelection) -> InboxItem?
    var usesThreadStack: Bool
    var inlineChat: Bool
}

/// Queries stay lazy so the view's current values are read at the same point
/// as their original tab and notification transitions.
@MainActor
struct InboxTabNavigationContext {
    var navigation: InboxNavigationContext
    var isCompact: () -> Bool
    var activeFYIsOnly: () -> Bool
    var isSelectionAvailable: (InboxSelection, InboxWorkspaceTab) -> Bool
    var containsFYI: (RequestKey, InboxWorkspaceTab) -> Bool
    var detailRequest: (InboxSelection?, [RelatedMessageTarget]) -> RequestKey?
    var clearFYISeenError: () -> Void
    var reportVisibleDetailFocus: () -> Void
}

@MainActor
struct InboxNotificationNavigationContext {
    var navigation: InboxNavigationContext
    var dismissSettings: () -> Void
    var destination: (NativeInboxNavigation) -> InboxNotificationDestination
    var routeDidApply: (UInt64) -> Void
}

/// Inbox selection and return state. Initialization performs no external work;
/// navigation runs synchronously with a context supplied by the current view.
@MainActor
@Observable
final class InboxNavigationModel {
    var appliedNotificationNavigation: NativeInboxNavigation?
    private(set) var selection: InboxSelection? {
        didSet {
            if selection != oldValue {
                ShakeDiagnostics.record("nav.selection \(UIDiagnostics.describe(oldValue))->\(UIDiagnostics.describe(selection))")
            }
        }
    }
    var retainedCardNavigationIDs: [InboxSelection]?
    var preferredCompactColumn: NavigationSplitViewColumn = .sidebar {
        didSet {
            if preferredCompactColumn != oldValue {
                ShakeDiagnostics.record("nav.compactColumn \(preferredCompactColumn == .detail ? "detail" : preferredCompactColumn == .sidebar ? "sidebar" : "content")")
            }
        }
    }
    // With nothing selected, Inbox starts visible beside the empty detail.
    var columnVisibility: NavigationSplitViewVisibility = .all {
        didSet {
            if columnVisibility != oldValue {
                ShakeDiagnostics.record("nav.columns \(Self.describe(columnVisibility))")
            }
        }
    }

    let sidebarState = InboxSidebarState()
    private(set) var openThread: InboxThreadID? {
        didSet {
            if openThread != oldValue { ShakeDiagnostics.record("nav.openThread \(ShakeDiagnostics.describe(openThread))") }
        }
    }
    // Native Back clears the detail selection while leaving the thread visible.
    private(set) var threadCurrentMessage: InboxSelection? {
        didSet {
            if threadCurrentMessage != oldValue {
                ShakeDiagnostics.record("nav.threadCurrent \(UIDiagnostics.describe(threadCurrentMessage))")
            }
        }
    }
    var relatedMessageNavigationPath: [RelatedMessageTarget] = [] {
        didSet {
            if relatedMessageNavigationPath != oldValue {
                ShakeDiagnostics.record("nav.detailPath \(ShakeDiagnostics.describe(relatedMessageNavigationPath))")
            }
        }
    }
    var rememberedTabDetails: [InboxWorkspaceTab: TabDetail] = [:]
    var restoringTabPath = false
    var workspaceTab: InboxWorkspaceTab = .inbox
    var search = ""
    var searchPresented = false
    var testNotificationNavigation: NativeInboxNavigation?
    var listTabOnMessageEntry: InboxMessageTab?
    var lastViewedSelection: InboxSelection?
    var navigatedBetweenMessages = false
    var lastViewedRestore = LastViewedRestoreSession()
    var pendingRestoredPath: [RelatedMessageTarget] = []
    var replyChatRoute: ReplyChatRoute?
    var replyChatRouteSerial = ReplyChatRoute.serialBase
    var inlineChatScrollTarget: ConversationScrollTarget?
    var dismissedNotificationSerial: UInt64?
    var dismissedInlineChatRequests: Set<RequestKey> = []

    private var selectedTab: InboxMessageTab { workspaceTab.messageTab }

    static func describe(_ visibility: NavigationSplitViewVisibility) -> String {
        switch visibility {
        case .all: "all"
        case .doubleColumn: "doubleColumn"
        case .detailOnly: "detailOnly"
        default: "automatic"
        }
    }

    /// The navigation state for the shake diagnostics snapshot.
    var diagnosticLines: [String] {
        [
            "selection=\(UIDiagnostics.describe(selection)) tab=\(workspaceTab) compactColumn=\(preferredCompactColumn == .detail ? "detail" : preferredCompactColumn == .sidebar ? "sidebar" : "content")",
            "openThread=\(ShakeDiagnostics.describe(openThread)) threadCurrent=\(UIDiagnostics.describe(threadCurrentMessage))",
            "detailPath=\(ShakeDiagnostics.describe(relatedMessageNavigationPath))",
            "columns=\(Self.describe(columnVisibility))",
        ]
    }

    struct TabDetail {
        let selection: InboxSelection
        let path: [RelatedMessageTarget]
    }

    // Where the compact message was opened determines which stack owns it.
    // Thread membership itself can change while the message is on screen.
    private enum CompactMessage {
        case splitDetail, sidebarMember, sidebarStandalone
    }

    private var compactMessage = CompactMessage.splitDetail
    var openedFromThread: Bool { compactMessage != .splitDetail }

    /// SwiftUI can mount the detail before a selection observer runs. Resolve
    /// the thread and choose the columns synchronously with the selection.
    private func present(_ next: InboxSelection?, context: InboxNavigationContext) {
        if let next {
            let thread: InboxThreadID? = if case let .request(row)? = context.currentItem(next) {
                row.threadID
            } else { nil }
            // The wide layout keeps Inbox beside the message. In narrower
            // windows let the native split choose how to reveal a thread.
            if !context.usesThreadStack, !context.inlineChat, openThread == nil, thread != nil {
                columnVisibility = .automatic
            }
            // Paging replaces the message on the stack where it opened.
            let usesSidebar = selection == nil ? openThread != nil : openedFromThread
            if usesSidebar {
                compactMessage = thread == nil ? .sidebarStandalone : .sidebarMember
            }
            showThread(thread, current: next)
        } else {
            compactMessage = .splitDetail
            if !context.usesThreadStack { showThread(nil, current: nil) }
        }
        selection = next
        preferredCompactColumn = next == nil || openedFromThread ? .sidebar : .detail
    }

    func showThread(_ thread: InboxThreadID?, current: InboxSelection?) {
        if thread == nil, columnVisibility == .doubleColumn { columnVisibility = .detailOnly }
        openThread = thread
        threadCurrentMessage = thread == nil ? nil : current
    }

    enum Stack {
        case compactSidebar, wideSidebar, detail
    }

    func path(for stack: Stack) -> [InboxRoute] {
        var path: [InboxRoute] = []
        if stack != .detail {
            // Prepending a newly learned thread would replace the paged
            // message. Keep its path stable until Back reveals that thread.
            if let openThread, stack != .compactSidebar || compactMessage != .sidebarStandalone {
                path.append(.thread(openThread))
            }
            guard stack == .compactSidebar, openedFromThread, let selection else { return path }
            path.append(.detail(selection))
        }
        return path + relatedMessageNavigationPath.map(InboxRoute.related)
    }

    /// Back on a wide phone pops the thread without closing the message.
    /// In compact width Back can leave just the thread, or return to Inbox.
    func updatePath(_ path: [InboxRoute], for stack: Stack, context: InboxNavigationContext) {
        switch (stack, path.last) {
        case (.wideSidebar, nil):
            showThread(nil, current: nil)
        case (.compactSidebar, nil) where compactMessage == .sidebarStandalone && openThread != nil:
            // Back replaces the only path entry with the newly learned
            // thread. A second push animation would expose Inbox in between.
            var back = Transaction()
            back.disablesAnimations = true
            withTransaction(back) {
                navigate(from: selection, to: nil, context: context)
            }
        case (.compactSidebar, nil):
            showThread(nil, current: nil)
            navigate(from: selection, to: nil, context: context)
        case (.compactSidebar, .thread?):
            navigate(from: selection, to: nil, context: context)
        default:
            relatedMessageNavigationPath = path.compactMap {
                if case let .related(target) = $0 { return target }
                return nil
            }
        }
    }

    func navigate(from previous: InboxSelection?, to next: InboxSelection?,
                  openedFrom openContext: MessageOpenContext = .other,
                  context: InboxNavigationContext) {
        pendingRestoredPath = []
        let nextRequest: RequestKey? = if case let .request(key)? = next { key } else { nil }
        if case let .request(previousKey)? = previous, nextRequest != previousKey {
            context.clearPassiveContent(previousKey)
        }
        var openedPassivePush = false
        if case let .request(key)? = next {
            openedPassivePush = context.isPassive(key)
            context.contentWasTouched(key)
            context.recordOwnOpen()
        }
        guard previous != next else {
            // A thread or comment can point back to the same root while
            // a related message is on top. Reveal it without a second open.
            relatedMessageNavigationPath.removeAll()
            present(next, context: context)
            return
        }
        if case .notificationPending = previous { context.cancelPendingNotification() }
        retainedCardNavigationIDs = nil
        if let nextRequest { context.messageOpened(nextRequest, openContext) }
        if nextRequest != nil, !openedPassivePush { context.userOpenedMessage() }
        if let serial = InboxNotificationNavigationPolicy.dismissalSerial(
            from: previous, to: next, route: context.visibleNotificationNavigation()) {
            dismissedNotificationSerial = serial
        }
        context.recordDiagnostic("inbox.navigate \(UIDiagnostics.describe(previous))->\(UIDiagnostics.describe(next))")
        if case let .request(key) = previous { context.flushPendingDraft(key) }
        if next != nil {
            lastViewedRestore.cancel()
            if previous == nil {
                listTabOnMessageEntry = selectedTab
                navigatedBetweenMessages = false
            } else {
                navigatedBetweenMessages = true
            }
        }
        relatedMessageNavigationPath.removeAll()
        present(next, context: context)
        context.rememberFYIRestoration(previous)
        // Keep departure cleanup bound to the explicit identity transition;
        // split-view adaptation changes columns without leaving this message.
        selectionDidChange(from: previous, to: next, context: context)
        if previous != nil, next == nil {
            restoreLastViewedListPosition(context: context)
        }
    }

    private func selectionDidChange(from previous: InboxSelection?, to next: InboxSelection?,
                                    context: InboxNavigationContext) {
        let oldRequest: RequestKey? = if case let .request(key) = previous { key } else { nil }
        let newRequest: RequestKey? = if case let .request(key) = next { key } else { nil }
        context.navigateMessage(oldRequest, newRequest)

        if let route = replyChatRoute, newRequest != route.key { replyChatRoute = nil }
        if inlineChatScrollTarget?.request != newRequest { inlineChatScrollTarget = nil }

        let oldSampleID: String? = if case let .sample(id) = previous { id }
            else if previous == nil { context.selectedSampleID() }
            else { nil }
        let newSampleID: String? = if case let .sample(id) = next { id } else { nil }

        if let next { lastViewedSelection = next }
        if let newRequest {
            context.selectRequest(newRequest)
        }
        context.selectSample(newSampleID, oldSampleID)
    }

    private func restoreLastViewedListPosition(context: InboxNavigationContext) {
        let lastViewedItem = lastViewedSelection.flatMap(context.currentItem)
        guard navigatedBetweenMessages else {
            listTabOnMessageEntry = nil
            lastViewedRestore.cancel()
            context.recordDiagnostic("inbox.restorePosition entryTab tab=\(selectedTab.rawValue)")
            return
        }
        navigatedBetweenMessages = false
        listTabOnMessageEntry = nil
        guard let lastViewedSelection, let lastViewedItem else {
            lastViewedRestore.cancel()
            context.recordDiagnostic("inbox.restorePosition missing last=\(UIDiagnostics.describe(lastViewedSelection))")
            return
        }
        lastViewedRestore.begin(in: workspaceTab)
        context.recordDiagnostic("inbox.restorePosition lastViewed=\(UIDiagnostics.describe(lastViewedSelection)) tab=\(selectedTab.rawValue)")
    }

    func switchBrowsingTab(to tab: InboxWorkspaceTab, context: InboxTabNavigationContext) {
        guard workspaceTab != tab else { return }
        pendingRestoredPath = []
        lastViewedRestore.changeTab(to: tab)
        let previous = selection
        let oldPath = relatedMessageNavigationPath
        rememberedTabDetails[workspaceTab] = previous.flatMap { item in
            if case .notificationPending = item { return nil }
            return TabDetail(selection: item, path: oldPath)
        }
        let stored = rememberedTabDetails[tab]
        let next: InboxSelection?
        var nextPath: [RelatedMessageTarget] = []
        if !context.isCompact(), previous == .fyis, oldPath.isEmpty, context.activeFYIsOnly() {
            next = .fyis
        } else if let stored, context.isSelectionAvailable(stored.selection, tab) {
            next = stored.selection
            if case let .fyi(key)? = stored.path.first {
                if context.containsFYI(key, tab) { nextPath = stored.path }
            } else {
                nextPath = stored.path
            }
        } else {
            next = nil
        }

        let oldKey = context.detailRequest(previous, oldPath)
        let newKey = context.detailRequest(next, nextPath)
        if let oldKey, oldKey != newKey { context.navigation.flushPendingDraft(oldKey) }
        context.navigation.navigateMessage(oldKey, newKey)
        if let newKey { context.navigation.selectRequest(newKey) }
        workspaceTab = tab
        present(next, context: context.navigation)
        restoringTabPath = oldPath != nextPath
        relatedMessageNavigationPath = nextPath
        context.clearFYISeenError()
        replyChatRoute = nil
        inlineChatScrollTarget = nil
        context.navigation.rememberFYIRestoration(previous)
        context.reportVisibleDetailFocus()
    }

    func openReplyItem(parent: RequestKey,
                       targetTurnID: ExactText?,
                       targetConversationSequence: UInt64?,
                       context: InboxNavigationContext) {
        replyChatRouteSerial &+= 1
        replyChatRoute = ReplyChatRoute(serial: replyChatRouteSerial, key: parent,
                                        targetTurnID: targetTurnID,
                                        targetConversationSequence: targetConversationSequence)
        navigate(from: selection, to: .request(parent), context: context)
    }

    /// Reopens the message that was open when the app was last closed. This is
    /// not a new open by the person, so it records no own open: a pushed page
    /// or link that arrives with or after the relaunch still replaces it.
    func restoreOpenMessage(_ saved: SavedOpenMessage, showing key: RequestKey,
                            in tab: InboxWorkspaceTab, context: InboxNavigationContext) {
        workspaceTab = tab
        listTabOnMessageEntry = selectedTab
        navigatedBetweenMessages = false
        present(saved.selection, context: context)
        selectionDidChange(from: nil, to: saved.selection, context: context)
        guard !saved.path.isEmpty else { return }
        // A card opened inside a list or a related message: show it as a tab
        // switch restores a path, without counting it as a new open.
        let root: RequestKey? = if case let .request(rootKey) = saved.selection { rootKey } else { nil }
        if root != key {
            context.navigateMessage(root, key)
            context.selectRequest(key)
        }
        pendingRestoredPath = saved.path
    }

    /// Installs a restored card after the restored selection has settled.
    func installPendingRestoredPath() {
        guard !pendingRestoredPath.isEmpty else { return }
        restoringTabPath = true
        relatedMessageNavigationPath = pendingRestoredPath
        pendingRestoredPath = []
    }

    func applyNotification(_ route: NativeInboxNavigation?, opensSidebarThread: Bool = false,
                           context: InboxNotificationNavigationContext) {
        guard let route,
              InboxNotificationNavigationPolicy.shouldApply(
                route, afterDismissedSerial: dismissedNotificationSerial) else { return }
        // Retain presentation only for this Inbox lifetime. The launch
        // model releases its one-shot route after this view applies it.
        lastViewedRestore.cancel()
        pendingRestoredPath = []
        appliedNotificationNavigation = route
        if dismissedNotificationSerial != route.serial { dismissedNotificationSerial = nil }
        context.dismissSettings()
        retainedCardNavigationIDs = nil
        // Notification routing changes presentation only. Keep it out
        // of ordinary navigation cleanup so a tap cannot mutate the domain.
        let destination = context.destination(route)
        if workspaceTab != destination.workspaceTab {
            if let selection, case .notificationPending = selection {
                rememberedTabDetails[workspaceTab] = nil
            } else if let selection {
                rememberedTabDetails[workspaceTab] = TabDetail(selection: selection,
                    path: relatedMessageNavigationPath)
            }
        }
        let previous = selection
        relatedMessageNavigationPath.removeAll()
        workspaceTab = destination.workspaceTab
        search = destination.search
        // A routed message closes list search, as leaving the old
        // Search tab did, so the list returns unfiltered.
        if destination.search.isEmpty { searchPresented = false }
        // Show Thread highlights a row without opening the message over it.
        present(opensSidebarThread ? nil : destination.selection, context: context.navigation)
        context.navigation.rememberFYIRestoration(previous)
        if let key = route.request, !opensSidebarThread {
            lastViewedSelection = .request(key)
            context.navigation.selectRequest(key)
            context.navigation.messageOpened(key, route.openedFrom)
        }
        context.routeDidApply(route.serial)
    }

    func workspaceTabDidChange(_ newTab: InboxWorkspaceTab, activeRoute: () -> NativeInboxNavigation?,
                               context: InboxNavigationContext) {
        lastViewedRestore.changeTab(to: newTab)
        retainedCardNavigationIDs = nil
        guard newTab != .inbox,
              let route = activeRoute(), route.isPending,
              case let .notificationPending(serial)? = selection,
              serial == route.serial else { return }
        dismissPendingNotification(context: context)
    }

    func searchDidChange(_ newSearch: String, activeRoute: () -> NativeInboxNavigation?,
                               context: InboxNavigationContext) {
        retainedCardNavigationIDs = nil
        guard !newSearch.isEmpty,
              let route = activeRoute(), route.isPending,
              case let .notificationPending(serial)? = selection,
              serial == route.serial else { return }
        dismissPendingNotification(context: context)
    }

    func relatedPathDidChange(from oldPath: [RelatedMessageTarget],
                              to newPath: [RelatedMessageTarget],
                             context: InboxNavigationContext, reportFocus: () -> Void) {
        if restoringTabPath {
            restoringTabPath = false
            reportFocus()
            return
        }
        let oldFYI: RequestKey? = if case let .fyi(key)? = oldPath.first { key } else { nil }
        let newFYI: RequestKey? = if case let .fyi(key)? = newPath.first { key } else { nil }
        if oldFYI != newFYI {
            if selection == .fyis {
                context.navigateMessage(oldFYI, newFYI)
            } else if let oldFYI {
                context.flushPendingDraft(oldFYI)
            }
            if let newFYI {
                context.userOpenedMessage()
                context.selectRequest(newFYI)
            }
        }
        if case .supersedesLookup? = newPath.last { return }
        if newPath.count > oldPath.count {
            context.recordOwnOpen()
            switch newPath.last {
            case let .supersedes(key)?, let .replacement(key)?: context.messageOpened(key, .other)
            // The FYI list and the Progress page report their own places, and
            // a lookup reports once it finds the message.
            case .fyi?, .progressBar?, .supersedesLookup?, nil: break
            }
        }
        reportFocus()
    }

    func dismissInlineChat(for key: RequestKey) {
        dismissedInlineChatRequests.insert(key)
        if inlineChatScrollTarget?.request == key { inlineChatScrollTarget = nil }
    }

    func reopenInlineChat(for key: RequestKey, context: InboxNavigationContext) {
        if let route = context.visibleNotificationNavigation(), route.request == key, route.showsMessageOnly {
            dismissedNotificationSerial = route.serial
        }
        dismissedInlineChatRequests.remove(key)
    }

    private func dismissPendingNotification(context: InboxNavigationContext) {
        guard let selection, case .notificationPending = selection else { return }
        navigate(from: selection, to: nil, context: context)
    }

    func notificationChatDidOpen(_ route: NativeInboxNavigation, key: RequestKey,
                                 target: ConversationScrollTarget?, inlineChat: Bool,
                                 didOpen: (UInt64) -> Void) {
        if inlineChat { inlineChatScrollTarget = target }
        dismissedInlineChatRequests.remove(key)
        if testNotificationNavigation?.serial == route.serial {
            testNotificationNavigation?.opensChat = false
        }
        if appliedNotificationNavigation?.serial == route.serial {
            appliedNotificationNavigation?.opensChat = false
        }
        didOpen(route.serial)
    }

    func replyChatDidOpen(_ route: ReplyChatRoute, key: RequestKey,
                         target: ConversationScrollTarget?, inlineChat: Bool) {
        guard replyChatRoute?.serial == route.serial else { return }
        if inlineChat { inlineChatScrollTarget = target }
        dismissedInlineChatRequests.remove(key)
        replyChatRoute = nil
    }

}
