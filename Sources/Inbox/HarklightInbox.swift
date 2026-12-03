import SwiftUI
import UIKit
import AttentionDomain
import HarklightNativeRelay

/// One ordinary inbox for admitted requests and additive local examples.
/// Source-bound selections retain the correct domain/view-model action owner.
@MainActor
struct HarklightInbox<RequestDetail: View, SettingsContent: View>: View {
    let requests: [InboxRequestRow]
    /// The store build that produced `requests` (`inboxRowsBuild`), when the
    /// rows come from a store. It keys work derived from the rows.
    var requestsBuild: UInt64? = nil
    var showsBasicOrderMarker = false
    let samples: SampleLibrary
    let selectRequest: (RequestKey) -> Void
    var markSeenRequest: (RequestKey, UInt64) -> Void = { _, _ in }
    var markNoCommentRequest: (RequestKey, UInt64) -> Void = { _, _ in }
    var clearRetractedRequest: (RequestKey) -> Void = { _ in }
    @ViewBuilder let requestDetail: (RequestKey, InboxCardContext) -> RequestDetail
    @ViewBuilder let settingsContent: () -> SettingsContent
    var warnings: [String] = []
    var isRefreshing = false
    var conversationStore: LivePresentationStore? = nil
    var diagnostics: NativeClientDiagnosticJournal? = nil
    var fetchOlderInboxPage: (() async -> Bool)? = nil
    var refreshInbox: (@MainActor () async -> Void)? = nil
    var retryNotification: (@MainActor () async -> Void)? = nil
    var cancelPendingNotification: () -> Void = {}
    var showsLocalExamples = false
    var notificationNavigation: NativeInboxNavigation? = nil
    var notificationRouteDidApply: (UInt64) -> Void = { _ in }
    var notificationChatRouteDidOpen: (UInt64) -> Void = { _ in }
    var userOpenedMessage: () -> Void = {}
    var testNotificationRouter: NativeNotificationRouter? = nil
    var testOpenForegroundChatIndicator: (() -> Void)? = nil
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var appliedNotificationNavigation: NativeInboxNavigation?
    @State private var notificationRetryID: UUID?
    @State private var selection: InboxSelection?
    @State private var retainedCardNavigationIDs: [InboxSelection]?
    @State private var preferredCompactColumn: NavigationSplitViewColumn = .sidebar
    @State private var splitPresentation = InboxSplitPresentation()
    @State private var relatedMessageNavigationPath: [RelatedMessageTarget] = []
    @State private var rememberedTabDetails: [InboxWorkspaceTab: TabDetail] = [:]
    @State private var restoringTabPath = false
    @State private var settings = false
    @AppStorage(MessageTextSize.preferenceKey) private var messageTextSize = MessageTextSize.standard
    @State private var fyiDigest = FYIDigest()
    // A plain reference: keeping a result must not invalidate the view.
    @State private var cardNavigationMemo = CardNavigationMemo()
    @State private var fyiSeenActionError: String?
    @AppStorage("harklight.fyi-list-account") private var restoredFYIAccount: Data?
    @AppStorage("harklight.fyi-list-replied") private var restoredFYIWasReplied = false
    @State private var checkedFYIRestoration = false
    @State private var inboxOrder = InboxOrder.priority
    private var selectedTab: InboxMessageTab { workspaceTab.messageTab }
    @State private var workspaceTab: InboxWorkspaceTab = .inbox
    @State private var search = ""
    @State private var searchPresented = false
    @FocusState private var searchFieldFocused: Bool
    @State private var testNotificationNavigation: NativeInboxNavigation?
    @State private var listTabOnMessageEntry: InboxMessageTab?
    @State private var lastViewedSelection: InboxSelection?
    @State private var navigatedBetweenMessages = false
    @State private var lastViewedRestore = LastViewedRestoreSession()
    @State private var replyChatRoute: ReplyChatRoute?
    @State private var replyChatRouteSerial = ReplyChatRoute.serialBase
    @State private var inlineChatScrollTarget: ConversationScrollTarget?
    @State private var dismissedNotificationSerial: UInt64?
    @State private var dismissedInlineChatRequests: Set<RequestKey> = []
    @State private var windowSize: CGSize?

    private var rows: [InboxItem] {
        showsLocalExamples ? samples.inboxItems(appendingTo: requests) : requests.map { .request($0) }
    }

    private var activeFYIsOnly: Bool { conversationStore?.isReadOnly != true }
    private func fyis(for tab: InboxWorkspaceTab) -> [InboxRequestRow] {
        FYIDigest.rows(requests, in: tab.messageTab, activeFYIsOnly: activeFYIsOnly)
    }

    private func visibleFYIs(for tab: InboxWorkspaceTab) -> [InboxRequestRow] {
        fyis(for: tab).filter { tab != .inbox || !$0.hidesDuringInboxSubmission }
    }

    private var visibleWarnings: [String] {
        let messages = warnings + [samples.loadError].compactMap { $0 }
        guard let route = activeNotificationNavigation,
              dismissedNotificationSerial == route.serial else { return messages }
        return messages.filter {
            !InboxNotificationPendingPresentation.isNotificationStatusMessage($0)
        }
    }

    private var staleAnswerPresentation: Binding<Bool> {
        Binding(
            get: { conversationStore?.staleAnswerDialog != nil },
            set: { isPresented in
                if !isPresented { conversationStore?.dismissStaleAnswerDialog() }
            }
        )
    }

    /// The list's search field filters the list in place, so detail position
    /// and next/previous follow the same results.
    private var activeSearch: String { search }

    private var usesFreeOrder: Bool {
        InboxFreeOrder.isSupported(version: conversationStore?.presentation.inboxFreeOrderVersion,
                                   items: conversationStore?.presentation.inboxViewListItems)
    }

    private var cardNavigationIDs: [InboxSelection] {
        let query = activeSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let order: InboxOrder = workspaceTab == .inbox && query.isEmpty
            ? inboxOrder : .priority
        return cardNavigationIDs(for: workspaceTab, query: query, order: order)
    }

    /// Card order for next/previous. It is derived from every row, and the
    /// body asks for it several times per evaluation, so results are kept
    /// until the rows or the list settings change.
    private func cardNavigationIDs(for tab: InboxWorkspaceTab, query: String,
                                   order: InboxOrder = .priority) -> [InboxSelection] {
        guard let requestsBuild, !showsLocalExamples else {
            return computeCardNavigationIDs(for: tab, query: query, order: order)
        }
        let key = CardNavigationMemo.Key(rowsBuild: requestsBuild, activeFYIsOnly: activeFYIsOnly,
            tab: tab, query: query, order: order,
            serverItems: conversationStore?.presentation.inboxViewListItems,
            freeOrderVersion: conversationStore?.presentation.inboxFreeOrderVersion)
        if let kept = cardNavigationMemo.ids(for: key) { return kept }
        let ids = computeCardNavigationIDs(for: tab, query: query, order: order)
        cardNavigationMemo.keep(ids, for: key)
        return ids
    }

    private func computeCardNavigationIDs(for tab: InboxWorkspaceTab, query: String,
                                          order: InboxOrder) -> [InboxSelection] {
        let visibleRows = rows.filter { item in
            guard query.isEmpty, case let .request(row) = item, !row.isRetracted else { return true }
            return activeFYIsOnly ? !row.isBundledFYI(in: tab.messageTab) :
                (tab != .inbox || !row.isFYI)
        }
        let entries = InboxNormalListProjection.entries(rows: visibleRows,
            serverItems: conversationStore?.presentation.inboxViewListItems,
            freeOrderVersion: conversationStore?.presentation.inboxFreeOrderVersion,
            in: tab, search: query, order: order)
        let sections = tab == .inbox ? InboxNormalListProjection.inboxSections(entries) : (mixed: entries, retracted: [])
        let mixedIDs = sections.mixed.flatMap { entry -> [InboxSelection] in
            guard case let .message(message) = entry else { return [] }
            return message.members.map(\.id)
        }
        return mixedIDs + sections.retracted.map(\.id)
    }

    private var activeNotificationNavigation: NativeInboxNavigation? {
        notificationNavigation ?? testNotificationNavigation ?? appliedNotificationNavigation
    }
    private var visibleNotificationNavigation: NativeInboxNavigation? {
        guard let route = activeNotificationNavigation,
              InboxNotificationNavigationPolicy.shouldApply(
                route, afterDismissedSerial: dismissedNotificationSerial) else { return nil }
        return route
    }
    private var activeNotificationIntent: NativeNotificationIntent? {
        guard let route = activeNotificationNavigation else { return nil }
        let intent = (testNotificationRouter ?? NativeNotificationRouter.shared).intent
        return intent?.serial == route.serial ? intent : nil
    }
    private func notificationPendingPresentation(for serial: UInt64) -> InboxNotificationPendingPresentation? {
        guard let route = activeNotificationNavigation, route.serial == serial,
              route.isPending, visibleNotificationNavigation != nil else { return nil }
        let statusMessage = visibleWarnings.first {
            InboxNotificationPendingPresentation.isNotificationStatusMessage($0)
        }
        return InboxNotificationPendingPresentation(route: route, intent: activeNotificationIntent,
                                                    statusMessage: statusMessage)
    }
    private var notificationPendingListPresentation: InboxNotificationPendingPresentation? {
        guard let route = visibleNotificationNavigation, route.isPending else { return nil }
        return notificationPendingPresentation(for: route.serial)
    }
    private var exposesNotificationTestAction: Bool {
        ProcessInfo.processInfo.arguments.contains("--harklight-test-notification-navigation")
    }

    private var notificationChatTestIsEnabled: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--harklight-test-notification-chat")
        #else
        false
        #endif
    }

    private func triggerNotificationTestAction() {
        guard exposesNotificationTestAction else { return }
        let prefix = "--harklight-test-notification-item="
        let itemID = ProcessInfo.processInfo.arguments.first { $0.hasPrefix(prefix) }
            .map { ExactText(String($0.dropFirst(prefix.count))) }
        let target = if let itemID {
            requests.first { $0.key.messageID == itemID }
        } else {
            requests.first
        }
        guard let key = target?.key else { return }
        let serial = max(notificationNavigation?.serial ?? 0,
                         testNotificationNavigation?.serial ?? 0) &+ 1
        let entryPrefix = "--harklight-test-notification-entry="
        let entryID = notificationChatTestIsEnabled
            ? ProcessInfo.processInfo.arguments.first { $0.hasPrefix(entryPrefix) }
                .map { ExactText(String($0.dropFirst(entryPrefix.count))) }
            : nil
        testNotificationNavigation = NativeInboxNavigation(serial: serial, request: key,
            opensChat: notificationChatTestIsEnabled, chatEntryID: entryID)
    }

    private func currentItem(for selection: InboxSelection) -> InboxItem? {
        if case let .request(key) = selection,
           let request = conversationStore?.inboxRow(for: key) {
            return .request(request)
        }
        return rows.first { $0.id == selection }
    }

    private func navigate(to next: InboxSelection?) {
        navigate(from: selection, to: next)
    }

    private func dismissInlineChat(for key: RequestKey) {
        withAnimation(.easeInOut(duration: 0.22)) {
            dismissedInlineChatRequests.insert(key)
            if inlineChatScrollTarget?.request == key { inlineChatScrollTarget = nil }
        }
    }

    private func reopenInlineChat(for key: RequestKey) {
        withAnimation(.easeInOut(duration: 0.22)) {
            if let route = visibleNotificationNavigation, route.request == key, route.showsMessageOnly {
                dismissedNotificationSerial = route.serial
            }
            dismissedInlineChatRequests.remove(key)
        }
    }

    private func dismissPendingNotification() {
        guard let selection, case .notificationPending = selection else { return }
        navigate(to: nil)
    }

    private func navigate(from previous: InboxSelection?, to next: InboxSelection?) {
        let nextRequest: RequestKey? = if case let .request(key)? = next { key } else { nil }
        if case let .request(previousKey)? = previous, nextRequest != previousKey {
            NativePushedViewCoordinator.shared.clearPassiveContent(previousKey)
        }
        var openedPassivePush = false
        if case let .request(key)? = next {
            let pushes = NativePushedViewCoordinator.shared
            openedPassivePush = pushes.isPassive(key)
            pushes.contentWasTouched(key)
            pushes.recordOwnOpen()
        }
        guard previous != next else { return }
        if case .notificationPending = previous { cancelPendingNotification() }
        retainedCardNavigationIDs = nil
        if nextRequest != nil, !openedPassivePush { userOpenedMessage() }
        if let serial = InboxNotificationNavigationPolicy.dismissalSerial(
            from: previous, to: next, route: visibleNotificationNavigation) {
            dismissedNotificationSerial = serial
        }
        UIDiagnostics.shared.record("inbox.navigate \(UIDiagnostics.describe(previous))->\(UIDiagnostics.describe(next))")
        if case let .request(key) = previous { conversationStore?.flushPendingDraft(for: key) }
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
        selection = next
        rememberFYIRestoration(from: previous)
        // Keep departure cleanup bound to the explicit identity transition;
        // split-view adaptation changes columns without leaving this message.
        selectionDidChange(from: previous, to: next)
        if previous != nil, next == nil {
            restoreLastViewedListPosition()
        }
    }

    private func selectionDidChange(from previous: InboxSelection?, to next: InboxSelection?) {
        let oldRequest: RequestKey? = if case let .request(key) = previous { key } else { nil }
        let newRequest: RequestKey? = if case let .request(key) = next { key } else { nil }
        conversationStore?.navigateMessage(from: oldRequest, to: newRequest)

        if let route = replyChatRoute, newRequest != route.key { replyChatRoute = nil }
        if inlineChatScrollTarget?.request != newRequest { inlineChatScrollTarget = nil }

        let oldSampleID: String? = if case let .sample(id) = previous { id }
            else if previous == nil { samples.selectedID }
            else { nil }
        let newSampleID: String? = if case let .sample(id) = next { id } else { nil }

        if let next { lastViewedSelection = next }
        if let newRequest {
            selectRequest(newRequest)
        }
        samples.select(newSampleID, departingFrom: oldSampleID)
    }

    private func activatePassivePushContent(for key: RequestKey) {
        NativePushedViewCoordinator.shared.contentWasTouched(key)
    }

    /// Opens a reply group's parent with its relevant reply in view.
    private func openReplyItem(parent: RequestKey,
                               targetTurnID: ExactText?,
                               targetConversationSequence: UInt64?) {
        replyChatRouteSerial &+= 1
        replyChatRoute = ReplyChatRoute(serial: replyChatRouteSerial, key: parent,
                                        targetTurnID: targetTurnID,
                                        targetConversationSequence: targetConversationSequence)
        navigate(to: .request(parent))
    }

    private func notificationScrollTarget(for key: RequestKey) -> ConversationScrollTarget? {
        guard let route = visibleNotificationNavigation, route.opensChat, route.request == key,
              let entryID = route.chatEntryID else { return nil }
        return ConversationScrollTarget(serial: route.serial, request: key,
                                        turnID: entryID, replySequence: nil)
    }

    private func replyRouteScrollTarget(for key: RequestKey) -> ConversationScrollTarget? {
        guard let route = replyChatRoute, route.key == key,
              route.targetTurnID != nil || route.targetConversationSequence != nil else { return nil }
        return ConversationScrollTarget(serial: route.serial, request: key,
                                        turnID: route.targetTurnID, replySequence: route.targetConversationSequence)
    }

    private func markSeen(_ id: InboxSelection) {
        switch id {
        case let .request(key):
            guard let item = rows.first(where: { $0.id == id }),
                  case let .request(row) = item, row.canMarkSeen else { return }
            markSeenRequest(key, row.requestRevision)
        case let .sample(sampleID):
            guard let response = samples.responses[sampleID], response.canMarkSeenLocally else { return }
            response.finishLocally()
        case .fyis, .notificationPending:
            return
        }
    }

    private func markFYISeen(_ row: InboxRequestRow) {
        guard let store = conversationStore else { return }
        if !store.markFYISeen(row.key, requestRevision: row.requestRevision) {
            fyiSeenActionError = store.actionError ?? "Seen could not be saved. Try again."
        }
    }

    private func retryFYISeen(_ row: InboxRequestRow) {
        guard let store = conversationStore else { return }
        fyiSeenActionError = store.retrySeen(row.key, requestRevision: row.requestRevision)
            ? nil : "This FYI changed. Review its latest status before retrying."
    }

    private func markNoComment(_ id: InboxSelection) {
        switch id {
        case let .request(key):
            guard let item = rows.first(where: { $0.id == id }),
                  case let .request(row) = item, row.canNoComment else { return }
            markNoCommentRequest(key, row.requestRevision)
        case let .sample(sampleID):
            guard let response = samples.responses[sampleID], response.canDeclineLocally else { return }
            response.declineLocally()
        case .fyis, .notificationPending:
            return
        }
    }

    private func clearRetracted(_ id: InboxSelection) {
        switch id {
        case let .request(key):
            guard rows.first(where: { $0.id == id })?.isRetracted == true else { return }
            clearRetractedRequest(key)
        case let .sample(sampleID):
            guard let response = samples.responses[sampleID],
                  response.inboxRow?.isRetracted == true else { return }
            response.clearRetractedLocally()
        case .fyis, .notificationPending:
            return
        }
    }

    private func restoreLastViewedListPosition() {
        let lastViewedItem = lastViewedSelection.flatMap(currentItem(for:))
        guard navigatedBetweenMessages else {
            listTabOnMessageEntry = nil
            lastViewedRestore.cancel()
            UIDiagnostics.shared.record("inbox.restorePosition entryTab tab=\(selectedTab.rawValue)")
            return
        }
        navigatedBetweenMessages = false
        listTabOnMessageEntry = nil
        guard let lastViewedSelection, let lastViewedItem else {
            lastViewedRestore.cancel()
            UIDiagnostics.shared.record("inbox.restorePosition missing last=\(UIDiagnostics.describe(lastViewedSelection))")
            return
        }
        lastViewedRestore.begin(in: workspaceTab)
        UIDiagnostics.shared.record("inbox.restorePosition lastViewed=\(UIDiagnostics.describe(lastViewedSelection)) tab=\(selectedTab.rawValue)")
    }

    private func diagnosticSummary(landscape: Bool) -> String {
        let rowSummary = rows.map { row -> String in
            let missingRow: Bool = if case let .example(_, response) = row { response.inboxRow == nil } else { false }
            return row.accessibilityID + ":" + (row.belongsToReplied ? "R" : "I") + (missingRow ? ":empty" : "")
        }
        return [
            "selection=\(UIDiagnostics.describe(selection)) tab=\(selectedTab.rawValue) entryTab=\(listTabOnMessageEntry?.rawValue ?? "nil") lastViewed=\(UIDiagnostics.describe(lastViewedSelection))",
            "betweenMessages=\(navigatedBetweenMessages) restoreOnReturn=\(lastViewedRestore.isActive(in: workspaceTab))",
            "sizeClass=\(horizontalSizeClass.map { "\($0)" } ?? "nil") landscape=\(landscape)",
            "samples.selected=\(samples.selectedID ?? "nil") samples.lastViewed=\(samples.lastViewedID ?? "nil") loadError=\(samples.loadError ?? "nil")",
            "rows=\(rowSummary)",
            UIDiagnostics.shared.eventSummary,
        ].joined(separator: " | ")
    }

    private struct TabDetail {
        let selection: InboxSelection
        let path: [RelatedMessageTarget]
    }

    private func switchBrowsingTab(to tab: InboxWorkspaceTab) {
        guard workspaceTab != tab else { return }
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
        if horizontalSizeClass != .compact, previous == .fyis, oldPath.isEmpty, activeFYIsOnly {
            next = .fyis
        } else if let stored, isSelection(stored.selection, availableIn: tab) {
            next = stored.selection
            if case let .fyi(key)? = stored.path.first {
                if fyis(for: tab).contains(where: { $0.key == key }) { nextPath = stored.path }
            } else {
                nextPath = stored.path
            }
        } else {
            next = nil
        }

        let oldKey = detailRequest(selection: previous, path: oldPath)
        let newKey = detailRequest(selection: next, path: nextPath)
        if let oldKey, oldKey != newKey { conversationStore?.flushPendingDraft(for: oldKey) }
        conversationStore?.navigateMessage(from: oldKey, to: newKey)
        if let newKey { selectRequest(newKey) }
        workspaceTab = tab
        selection = next
        restoringTabPath = oldPath != nextPath
        relatedMessageNavigationPath = nextPath
        fyiSeenActionError = nil
        replyChatRoute = nil
        inlineChatScrollTarget = nil
        preferredCompactColumn = next == nil ? .sidebar : .detail
        rememberFYIRestoration(from: previous)
        reportVisibleDetailFocus()
    }

    private func isSelection(_ item: InboxSelection, availableIn tab: InboxWorkspaceTab) -> Bool {
        if item == .fyis { return tab == .inbox || activeFYIsOnly }
        guard let row = currentItem(for: item) else { return false }
        if case let .request(request) = row {
            if let progressTab = request.progressTab {
                return !request.isSuperseded && tab.messageTab == progressTab
            }
            if request.isActiveFYI { return tab == .inbox }
            if request.isRepliedFYI { return tab == .replied }
        }
        return cardNavigationIDs(for: tab, query: "").contains(item)
    }

    private func detailRequest(selection: InboxSelection?, path: [RelatedMessageTarget]) -> RequestKey? {
        switch path.last {
        case let .fyi(key)?, let .supersedes(key)?, let .replacement(key)?: return key
        case let .supersedesLookup(replacement, originalID)?:
            return conversationStore?.cachedSupersedesTarget(originalID, relativeTo: replacement) ?? replacement
        case nil:
            if case let .request(key)? = selection { return key }
            return nil
        }
    }

    private var visibleDetailFocus: FocusReport? {
        if case let .supersedesLookup(replacement, originalID)? = relatedMessageNavigationPath.last,
           let store = conversationStore, !store.isReadOnly,
           let key = store.cachedSupersedesTarget(originalID, relativeTo: replacement) {
            return NativeFocusSelection.messageReport(for: key)
        }
        return NativeFocusSelection.report(for: selection, path: relatedMessageNavigationPath,
                                    isReadOnly: conversationStore?.isReadOnly == true)
    }

    private func reportVisibleDetailFocus() {
        if let visibleDetailFocus { NativeFocusReporter.shared.selectionChanged(to: visibleDetailFocus) }
    }

    private func rememberFYIRestoration(from previous: InboxSelection?) {
        if selection == .fyis {
            restoredFYIAccount = fyiRestorationAccount.flatMap { try? JSONEncoder().encode($0) }
            restoredFYIWasReplied = workspaceTab == .replied
        } else if previous == .fyis {
            restoredFYIAccount = nil
        }
    }

    private var navigationSelection: Binding<InboxSelection?> {
        Binding(get: { selection }, set: { next in
            guard next != selection else { return }
            if next != nil { splitPresentation.dismissOverlay() }
            navigate(to: next)
        })
    }

    /// The list's Inbox | Replied switch. Switching keeps each list's own
    /// remembered detail (switchBrowsingTab) and starts the other list
    /// unfiltered, as switching tabs did.
    private var mailboxSelection: Binding<InboxWorkspaceTab> {
        Binding(get: { workspaceTab }, set: { tab in
            guard tab != workspaceTab else { return }
            if !search.isEmpty { search = "" }
            switchBrowsingTab(to: tab)
        })
    }

    @ViewBuilder
    private func detailContent(for item: InboxSelection?, tab: InboxWorkspaceTab, inlineChat: Bool,
                               geometry: GeometryProxy) -> some View {
        let pushedChatFallsBackToMessage = InboxNotificationNavigationPolicy.excludesInlineChat(
            for: item, route: visibleNotificationNavigation)
        HStack(spacing: 0) {
            Group {
                switch item {
                case let .request(key)?:
                    let reopenInlineChat: (() -> Void)? = inlineChat &&
                        (!pushedChatFallsBackToMessage || visibleNotificationNavigation?.showsMessageOnly == true) &&
                        conversationStore?.request(for: key) != nil
                        ? { [self] in self.reopenInlineChat(for: key) }
                        : nil
                    requestDetail(key, cardContext(for: .request(key),
                        inlineChat: inlineChat, reopenInlineChat: reopenInlineChat))
                        .id(key)
                        .simultaneousGesture(TapGesture().onEnded {
                            activatePassivePushContent(for: key)
                        })
                case let .sample(id)?:
                    if showsLocalExamples,
                       samples.messages.contains(where: { $0.id == id }),
                       let response = samples.responses[id] {
                        SampleCardScreen(response: response,
                            context: cardContext(for: .sample(id), inlineChat: inlineChat))
                            .id(id)
                    }
                case .fyis?:
                    FYIList(items: fyis(for: tab), visibleItems: visibleFYIs(for: tab),
                            activeFYIsOnly: activeFYIsOnly,
                            isReplied: tab == .replied, actionError: tab == .inbox ? fyiSeenActionError : nil,
                            clearActionError: { fyiSeenActionError = nil },
                            markSeen: markFYISeen, retrySeen: retryFYISeen) { key in
                        guard fyis(for: tab).contains(where: { $0.key == key && !$0.isRetracted }) else { return }
                        relatedMessageNavigationPath.append(.fyi(key))
                    }
                    // Each list's FYIs are their own list, so switching Inbox |
                    // Replied starts the other one fresh rather than reusing
                    // this one's scroll position.
                    .id(tab)
                case let .notificationPending(serial)?:
                    if let presentation = notificationPendingPresentation(for: serial) {
                        InboxNotificationPendingDetail(
                            presentation: presentation,
                            canRefreshInbox: retryNotification != nil || refreshInbox != nil,
                            onRefreshInbox: { notificationRetryID = UUID() },
                            onReturnToInbox: { navigate(to: nil) })
                    } else {
                        ContentUnavailableView("Notification no longer available",
                                               systemImage: "bell.slash")
                    }
                case nil:
                    HarklightBrand(large: true).frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background { HarklightDesignSystem.palette(for: colorScheme).background.ignoresSafeArea() }
                }
            }
            .frame(maxWidth: .infinity)
            if inlineChat, !pushedChatFallsBackToMessage, case let .request(key)? = item,
               !dismissedInlineChatRequests.contains(key), let conversationStore,
               let request = conversationStore.request(for: key), !request.isProcessNotice,
               !conversationStore.progressInboxEnabled || !request.usesProgressControls {
                Group {
                    Rectangle().fill(.hkLine).frame(width: 1).ignoresSafeArea()
                    ConversationPanel(store: conversationStore, key: key,
                        sender: key.senderID.rawValue, title: request.title?.rawValue ?? "",
                        initialScrollTarget: notificationScrollTarget(for: key) ?? replyRouteScrollTarget(for: key)
                            ?? inlineChatScrollTarget.flatMap { $0.request == key ? $0 : nil },
                        onDismissChat: { dismissInlineChat(for: key) },
                        discussionUnavailableReason: request.lifecycleStatus == .superseded
                            ? ConversationPanelText.supersededReadOnlyReason
                            : nil)
                        .frame(width: min(360, geometry.size.width * 0.34))
                        .background {
                            Rectangle()
                                .fill(colorScheme == .dark ? .hkChatBackground : .hkBackground)
                                .ignoresSafeArea()
                        }
                }
                .transition(.move(edge: .trailing))
            }
            if inlineChat, case let .sample(id)? = item,
               let message = samples.messages.first(where: { $0.id == id }),
               let response = samples.responses[id] {
                Rectangle().fill(.hkLine).frame(width: 1).ignoresSafeArea()
                SampleChatView(sender: message.sender, title: message.title, response: response)
                    .frame(width: min(360, geometry.size.width * 0.34))
                    .background {
                        Rectangle()
                            .fill(colorScheme == .dark ? .hkChatBackground : .hkBackground)
                            .ignoresSafeArea()
                    }
            }
        }
        .navigationDestination(for: RelatedMessageTarget.self) { target in
            Group {
                switch target {
                case let .fyi(key):
                    if let store = conversationStore, store.request(for: key) != nil, !store.isRetracted(key) {
                        requestDetail(key, cardContext(for: .request(key), inlineChat: false,
                            inFYIList: true, dismissToList: { relatedMessageNavigationPath.removeAll() }))
                            .id(key)
                    } else {
                        ContentUnavailableView("Message not available", systemImage: "folder")
                    }
                case let .supersedes(key):
                    if conversationStore?.request(for: key) != nil {
                        requestDetail(key, .supersedesTarget)
                    } else {
                        ContentUnavailableView("Message not available", systemImage: "questionmark.folder")
                    }
                case let .supersedesLookup(replacement, originalID):
                    if let store = conversationStore {
                        SupersedesLookupView(load: {
                            try await store.resolveSupersedesTarget(originalID, relativeTo: replacement)
                        }) { key in
                            if store.request(for: key) != nil {
                                requestDetail(key, .supersedesTarget)
                                    .id(key)
                                    .onAppear { reportVisibleDetailFocus() }
                            } else {
                                ContentUnavailableView("Message not available", systemImage: "questionmark.folder")
                            }
                        }
                    }
                case let .replacement(key):
                    if conversationStore?.request(for: key) != nil {
                        requestDetail(key, cardContext(for: .request(key), inlineChat: inlineChat))
                            .id(key)
                    } else {
                        ContentUnavailableView("Replacement not available yet",
                            systemImage: "clock",
                            description: Text("The original message is still available."))
                    }
                }
            }
            .environment(\.isFYIDetail, item == .fyis)
        }
    }

    private func relatedPathChanged(from oldPath: [RelatedMessageTarget],
                                    to newPath: [RelatedMessageTarget]) {
        let oldFYI: RequestKey? = if case let .fyi(key)? = oldPath.first { key } else { nil }
        let newFYI: RequestKey? = if case let .fyi(key)? = newPath.first { key } else { nil }
        if oldFYI != newFYI {
            if selection == .fyis {
                conversationStore?.navigateMessage(from: oldFYI, to: newFYI)
            } else if let oldFYI {
                conversationStore?.flushPendingDraft(for: oldFYI)
            }
            if let newFYI {
                userOpenedMessage()
                selectRequest(newFYI)
            }
        }
        if case .supersedesLookup? = newPath.last { return }
        if newPath.count > oldPath.count {
            NativePushedViewCoordinator.shared.recordOwnOpen()
        }
        reportVisibleDetailFocus()
    }

    private struct FYIRoutePresentation: Equatable {
        let store: ObjectIdentifier
        let isReadOnly: Bool
    }

    private var fyiRoutePresentation: FYIRoutePresentation? {
        conversationStore.map {
            FYIRoutePresentation(store: ObjectIdentifier($0), isReadOnly: $0.isReadOnly)
        }
    }

    private var fyiRestorationAccount: ProfileIdentity? {
        guard let conversationStore, !conversationStore.isReadOnly else { return nil }
        return conversationStore.notificationContext.identity
    }

    private var fyiDigestScope: FYIDigest.Scope {
        guard let conversationStore, !conversationStore.isReadOnly else { return .unavailable }
        return .inbox(conversationStore.notificationContext)
    }

    private func fyiInboxRow(for tab: InboxWorkspaceTab) -> FYIInboxRow? {
        let items = visibleFYIs(for: tab)
        guard !items.isEmpty else { return nil }
        let summary = tab == .inbox
            ? fyiDigest.summary(for: fyiDigestScope, visibleKeys: Set(items.map(\.key))) : nil
        return FYIInboxRow(items: items, summary: summary, showsUnseenBadge: tab == .inbox) {
            navigationSelection.wrappedValue = .fyis
        }
    }

    /// UI tests apply the unfolded-Duo portrait layout on a regular-width phone
    /// in landscape, because simulators cannot unfold a Duo headlessly.
    private static var duoPortraitLayoutTestOverride: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--harklight-test-duo-portrait-layout")
        #else
        false
        #endif
    }

    @ViewBuilder
    private func inboxSplitView(for tab: InboxWorkspaceTab, inlineChat: Bool,
                                geometry: GeometryProxy) -> some View {
        // iPad places native Search in the top toolbar, which already reads well.
        // Only phones (Duo unfolded) push it against the overlay edge.
        // A phone with a regular width in portrait (unfolded Duo) shows this
        // column only as an overlay. There Search stays a normal system field
        // without placeholder text, beside icon tabs, inside the panel.
        let isPortraitOverlay = UIDevice.current.userInterfaceIdiom == .phone
            && horizontalSizeClass == .regular
            && (geometry.size.height > geometry.size.width || Self.duoPortraitLayoutTestOverride)
        let splitView = NavigationSplitView(preferredCompactColumn: $preferredCompactColumn) {
            InboxList(tab: tab, rows: rows,
                  rowsBuild: showsLocalExamples ? nil : requestsBuild,
                  warnings: visibleWarnings,
                  fyiInboxRow: search.isEmpty ? fyiInboxRow(for: tab) : nil,
                  activeFYIsOnly: activeFYIsOnly,
                  inboxOrder: tab == .inbox ? $inboxOrder : nil,
                  showsBasicOrderMarker: showsBasicOrderMarker, isRefreshing: isRefreshing,
                  refreshInbox: refreshInbox,
                  conversationStore: conversationStore,
                  replyItemAreaStore: conversationStore?.replyItemAreaStore,
                  openReplyItem: openReplyItem,
                  selected: navigationSelection,
                      workspaceTab: $workspaceTab,
                      search: $search,
                      lastViewedSelection: lastViewedSelection,
                      restoreLastViewed: workspaceTab == tab && lastViewedRestore.isActive(in: tab),
                      didRestoreLastViewed: { lastViewedRestore.cancel() },
                      showSettings: { dismissPendingNotification(); settings = true },
                      markSeen: markSeen,
                      markNoComment: markNoComment,
                      clearRetracted: clearRetracted,
                      fetchOlderInboxPage: fetchOlderInboxPage,
                      notificationNavigation: visibleNotificationNavigation,
                      notificationPendingPresentation: notificationPendingListPresentation,
                      triggerNotification: exposesNotificationTestAction
                          ? { triggerNotificationTestAction() } : nil,
                      showsNotificationTestActionWithRows: notificationChatTestIsEnabled,
                      isRegularSidebar: horizontalSizeClass == .regular)
            .searchable(text: searchTextBinding, isPresented: $searchPresented,
                        prompt: isPortraitOverlay ? Text(verbatim: "") : Text("Search messages"))
            .searchToolbarBehavior(isPortraitOverlay ? .automatic : .minimize)
            .searchFocused($searchFieldFocused)
            .toolbar {
                ToolbarItem(placement: .bottomBar) {
                    InboxMailboxPicker(selection: mailboxSelection, iconOnly: isPortraitOverlay)
                }
                .sharedBackgroundVisibility(.hidden)
                // Sort sits beside the mailbox picker, not in the top bar. With
                // Sort beside Settings, a crowded top bar (for example the iPad
                // sidebar, where Search is a top-bar button) folded both into one
                // More menu that hid Settings.
                if tab == .inbox, search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ToolbarSpacer(.fixed, placement: .bottomBar)
                    ToolbarItem(placement: .bottomBar) {
                        InboxSortMenu(order: $inboxOrder, title: "Sort Inbox", identifier: "inbox-sort",
                                      usesStackedLabel: true)
                    }
                }
                if isPortraitOverlay {
                    // Keep Search with the leading controls, which stay
                    // inside the visible overlay panel.
                    ToolbarSpacer(.fixed, placement: .bottomBar)
                    DefaultToolbarItem(kind: .search, placement: .bottomBar)
                    ToolbarSpacer(.flexible, placement: .bottomBar)
                } else {
                    ToolbarSpacer(.flexible, placement: .bottomBar)
                    DefaultToolbarItem(kind: .search, placement: .bottomBar)
                }
            }
            // Tabs and Search float as Liquid Glass over the list, with no bar
            // and no frosted scroll-edge effect behind them.
            .toolbarBackgroundVisibility(.hidden, for: .bottomBar)
            .scrollEdgeEffectHidden(true, for: .bottom)
            .background(alignment: .topLeading) {
                InboxSplitPresentationReader(presentation: splitPresentation)
                    .frame(width: 1, height: 1)
                    .allowsHitTesting(false)
            }
        } detail: {
            NavigationStack(path: $relatedMessageNavigationPath) {
                detailContent(for: selection, tab: tab, inlineChat: inlineChat,
                              geometry: geometry)
            }

        }
        Group {
            // A real framework overlay fixture, including on iPads whose
            // automatic style keeps adjacent columns in portrait.
            if UIDiagnostics.shared.enabled &&
                ProcessInfo.processInfo.arguments.contains("--harklight-test-overlay") {
                splitView.navigationSplitViewStyle(.prominentDetail)
            } else {
                splitView
            }
        }
        .scrollBounceBehavior(.always, axes: .vertical)
        .background { splitBackground.ignoresSafeArea() }
    }

    /// On iPad the open message's type tint runs behind the floating list
    /// panel to the screen edge; with nothing open the page shows.

    private var searchTextBinding: Binding<String> {
        Binding(get: { search }, set: { value in
            search = value
            NativePushedViewCoordinator.shared.noteReplyTextChanged()
        })
    }

    private var splitBackground: Color {
        let palette = HarklightDesignSystem.palette(for: colorScheme)
        guard let selection, let item = rows.first(where: { $0.id == selection }) else {
            return palette.background
        }
        return palette.typeTint(item.resolvedMessageType)
    }

    private var detailCardNavigationIDs: [InboxSelection] {
        guard let retainedCardNavigationIDs else { return cardNavigationIDs }
        let available = Set(rows.map(\.id))
        return retainedCardNavigationIDs.filter { available.contains($0) }
    }

    private func cardContext(for id: InboxSelection, inlineChat: Bool = false,
                             reopenInlineChat: (() -> Void)? = nil,
                             inFYIList: Bool = false,
                             dismissToList: (() -> Void)? = nil) -> InboxCardContext {
        let ids = inFYIList ? [] : detailCardNavigationIDs
        let index = ids.firstIndex(of: id)
        let hasPrevious = index.map { $0 > 0 } ?? false
        let hasNext = index.map { $0 + 1 < ids.count } ?? false
        let chatTargetFallsBack = InboxNotificationNavigationPolicy.excludesInlineChat(
            for: id, route: visibleNotificationNavigation)
        let chatRouteSerial: UInt64?
        var chatScrollTarget: ConversationScrollTarget? = nil
        var chatRouteDidOpen: (() -> Void)? = nil
        if case let .request(key) = id,
           let route = visibleNotificationNavigation,
           route.opensChat, route.request == key {
            chatRouteSerial = route.serial
            let target = notificationScrollTarget(for: key)
            chatScrollTarget = target
            chatRouteDidOpen = { [self] in
                if inlineChat { self.inlineChatScrollTarget = target }
                self.dismissedInlineChatRequests.remove(key)
                if self.testNotificationNavigation?.serial == route.serial {
                    self.testNotificationNavigation?.opensChat = false
                }
                if self.appliedNotificationNavigation?.serial == route.serial {
                    self.appliedNotificationNavigation?.opensChat = false
                }
                self.notificationChatRouteDidOpen(route.serial)
            }
        } else if case let .request(key) = id,
                  let route = replyChatRoute, route.key == key {
            chatRouteSerial = route.serial
            let target = replyRouteScrollTarget(for: key)
            chatScrollTarget = target
            chatRouteDidOpen = { [self] in
                guard self.replyChatRoute?.serial == route.serial else { return }
                if inlineChat { self.inlineChatScrollTarget = target }
                self.dismissedInlineChatRequests.remove(key)
                self.replyChatRoute = nil
            }
        } else {
            chatRouteSerial = nil
        }
        let dismissProgress: (() -> Void)?
        if case let .request(key) = id, let row = conversationStore?.inboxRow(for: key), row.canDismissProgress {
            dismissProgress = { conversationStore?.dismissProgressFromUser(key, revision: row.requestRevision) }
        } else { dismissProgress = nil }
        return InboxCardContext(position: index.map { $0 + 1 },
            total: index == nil ? nil : ids.count,
            hasPrevious: hasPrevious,
            hasNext: hasNext,
            dismissProgress: dismissProgress,
            inlineChat: inlineChat,
            reopenInlineChat: reopenInlineChat,
            chatTargetFallsBackToMessage: chatTargetFallsBack,
            notificationChatRouteSerial: chatRouteSerial,
            notificationChatRouteDidOpen: chatRouteDidOpen,
            chatScrollTarget: chatScrollTarget,
            dismissToList: dismissToList ?? { navigate(to: nil) },
            messageType: rows.first(where: { $0.id == id })?.resolvedMessageType ?? .request) { direction in
                let currentIDs = detailCardNavigationIDs
                guard let current = currentIDs.firstIndex(of: id),
                      currentIDs.indices.contains(current + direction) else { return }
                let next = currentIDs[current + direction]
                navigatedBetweenMessages = true
                navigate(to: next)
            }
    }

    var body: some View {
        let digestRequest = FYIDigest.Request(
            highlights: FYIDigest.highlights(fyis(for: .inbox)),
            unavailability: OnDeviceMessageSummarizer.unavailability,
            active: scenePhase == .active, scope: fyiDigestScope)
        workspace.task(id: digestRequest) {
            await refreshFYIDigest(digestRequest)
        }
    }

    private func refreshFYIDigest(_ digestRequest: FYIDigest.Request) async {
        await fyiDigest.refresh(digestRequest, onFallback: { failure in
            diagnostics?.record(area: .conversation, phase: .projectionRefresh,
                                transition: .failed, causeCode: failure.rawValue)
        })
    }

    private var workspace: some View {
        GeometryReader { geometry in
            let layout = WorkspaceChatLayout(window: windowSize, container: geometry.size,
                                             isPad: UIDevice.current.userInterfaceIdiom == .pad)
            let landscape = layout.landscape
            let inlineChat = layout.inlineChat
            // One split view at the root, as Apple's Mail does: the Inbox |
            // Replied switch and search belong to the list column, so they
            // leave with it when only the message shows.
            let split = inboxSplitView(for: workspaceTab, inlineChat: inlineChat,
                                       geometry: geometry)
            .preference(key: ReplyEditorFocusKey.self, value: searchFieldFocused)
            .onChange(of: searchFieldFocused) { _, focused in
                if focused {
                    NativePushedViewCoordinator.shared.replyEditorFocusChanged(true,
                                                                               resetActivity: true)
                }
            }
            .tint(HarklightDesignSystem.palette(for: colorScheme).amber)
            .onChange(of: cardNavigationIDs) { oldIDs, newIDs in
                // A completed message can stay open after leaving the Inbox.
                // Keep its position and neighbors until another card is selected.
                guard retainedCardNavigationIDs == nil, workspaceTab == .inbox,
                      let selection, oldIDs.contains(selection), !newIDs.contains(selection),
                      currentItem(for: selection)?.belongsToReplied == true else { return }
                retainedCardNavigationIDs = oldIDs
            }
            .onChange(of: inboxOrder) { _, _ in retainedCardNavigationIDs = nil }
            .onChange(of: workspaceTab) { _, newTab in
                lastViewedRestore.changeTab(to: newTab)
                retainedCardNavigationIDs = nil
                guard newTab != .inbox,
                      let route = activeNotificationNavigation, route.isPending,
                      case let .notificationPending(serial)? = selection,
                      serial == route.serial else { return }
                dismissPendingNotification()
            }
            .onChange(of: search) { _, newSearch in
                retainedCardNavigationIDs = nil
                guard !newSearch.isEmpty,
                      let route = activeNotificationNavigation, route.isPending,
                      case let .notificationPending(serial)? = selection,
                      serial == route.serial else { return }
                dismissPendingNotification()
            }
            split
            .task {
                if notificationChatTestIsEnabled,
                   ProcessInfo.processInfo.arguments.contains("--harklight-test-notification-at-launch"),
                   testNotificationNavigation == nil {
                    triggerNotificationTestAction()
                }
            }
            .task(id: notificationRetryID) {
                guard notificationRetryID != nil, let refresh = retryNotification ?? refreshInbox else { return }
                await refresh()
            }
            .onChange(of: activeNotificationNavigation, initial: true) { _, route in
                guard let route,
                      InboxNotificationNavigationPolicy.shouldApply(
                        route, afterDismissedSerial: dismissedNotificationSerial) else { return }
                // Retain presentation only for this Inbox lifetime. The launch
                // model releases its one-shot route after this view applies it.
                lastViewedRestore.cancel()
                appliedNotificationNavigation = route
                if dismissedNotificationSerial != route.serial { dismissedNotificationSerial = nil }
                settings = false
                retainedCardNavigationIDs = nil
                // Notification routing changes presentation only. Keep it out
                // of ordinary navigation cleanup so a tap cannot mutate the domain.
                let destination = InboxNotificationDestination(route: route, rows: rows,
                                                               usesFreeOrder: usesFreeOrder)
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
                selection = destination.selection
                rememberFYIRestoration(from: previous)
                if let key = route.request {
                    lastViewedSelection = .request(key)
                    selectRequest(key)
                }
                notificationRouteDidApply(route.serial)
            }
            .onChange(of: selection, initial: true) { _, next in
                preferredCompactColumn = next == nil ? .sidebar : .detail
                reportVisibleDetailFocus()
            }
            .onChange(of: settings) { _, isPresented in
                if isPresented {
                    guard let visibleDetailFocus else { return }
                    let underlying = NativeFocusReporter.shared.currentFocus ?? visibleDetailFocus
                    NativeFocusReporter.shared.settingsPresented(underlyingFocus: underlying)
                } else {
                    if let visibleDetailFocus {
                        NativeFocusReporter.shared.settingsDismissed(fallback: visibleDetailFocus)
                    }
                }
            }
            .onChange(of: samples.selectedID) { _, id in
                let sampleIDDescription: String = id ?? "nil"
                let selectionDescription: String = UIDiagnostics.describe(selection)
                let diagnostic = "inbox.samplesSelectedChanged " + sampleIDDescription +
                    " selection=" + selectionDescription
                UIDiagnostics.shared.record(diagnostic)
                guard showsLocalExamples, case .sample = selection else { return }
                navigate(to: id.map { .sample($0) })
            }
            .onChange(of: showsLocalExamples) { _, visible in
                if !visible, case .sample = selection {
                    navigate(to: nil)
                }
            }
            .onAppear {
                UIDiagnostics.shared.record("inbox.appear selection=\(UIDiagnostics.describe(selection)) samples.selected=\(samples.selectedID ?? "nil")")
            }
            .uiDiagnostics("inbox-ui-diagnostics", diagnosticSummary(landscape: landscape))
            .background(WorkspaceWindowReader { windowSize = $0 })
        }
        .onChange(of: selection) { _, _ in
            fyiSeenActionError = nil
        }
        .onChange(of: relatedMessageNavigationPath) { oldPath, newPath in
            if restoringTabPath {
                restoringTabPath = false
                reportVisibleDetailFocus()
            } else {
                relatedPathChanged(from: oldPath, to: newPath)
            }
        }
        // Archived presentations share the view and have no persistence key.
        .onChange(of: fyiRoutePresentation) { _, _ in
            retainedCardNavigationIDs = nil
            rememberedTabDetails.removeAll()
            guard selection == .fyis else { return }
            relatedMessageNavigationPath.removeAll()
            navigate(to: nil)
        }
        .onChange(of: fyiRestorationAccount, initial: true) { _, current in
            guard !checkedFYIRestoration else { return }
            checkedFYIRestoration = true
            if let current, let data = restoredFYIAccount,
               current == (try? JSONDecoder().decode(ProfileIdentity.self, from: data)),
               selection == nil, notificationNavigation == nil {
                if restoredFYIWasReplied {
                    switchBrowsingTab(to: .replied)
                }
                navigate(to: .fyis)
            }
        }
        .sheet(isPresented: $settings) {
            settingsContent()
                .environment(\.openCatalogueMessage, { key in
                    settings = false
                    navigate(to: .request(key))
                })
                .foregroundChatNotificationLayer(testRouter: testNotificationRouter,
                                                 testOpen: testOpenForegroundChatIndicator)
        }
        .alert("The message changed", isPresented: staleAnswerPresentation,
               presenting: conversationStore?.staleAnswerDialog) { dialog in
            Button("Review message") {
                conversationStore?.dismissStaleAnswerDialog()
                settings = false
                switchBrowsingTab(to: .inbox)
                search = ""
                searchPresented = false
                navigate(to: .request(dialog.requestKey))
            }
            Button("Dismiss", role: .cancel) {
                conversationStore?.dismissStaleAnswerDialog()
            }
        } message: { dialog in
            Text(dialog.localizedMessage)
        }
        .tint(HarklightDesignSystem.palette(for: colorScheme).text)
        .environment(\.messageTextSize, messageTextSize)
    }
}
