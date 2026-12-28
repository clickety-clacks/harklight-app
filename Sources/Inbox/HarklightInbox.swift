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
    @ViewBuilder let requestDetail: (RequestKey, InboxCardContext) -> RequestDetail
    let settingsContent: SettingsContent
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
    var firstAgentLaunch: NativeAppLaunch? = nil
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var navigation = InboxNavigationModel()
    @State private var notificationRetryID: UUID?
    @State private var splitPresentation = InboxSplitPresentation()
    @State private var settings = false
    @State private var firstAgentOffer: NativeFirstAgentScope?
    @State private var firstAgentSheet: NativeFirstAgentScope?
    @State private var showingFirstAgentSetup = false
    @AppStorage(MessageTextSize.preferenceKey) private var messageTextSize = MessageTextSize.standard
    @State private var fyiDigest = FYIDigest()
    // A plain reference: keeping a result must not invalidate the view.
    @State private var listModel = InboxListModel()
    @State private var fyiSeenActionError: String?
    @AppStorage("harklight.fyi-list-account") private var restoredFYIAccount: Data?
    @AppStorage("harklight.fyi-list-replied") private var restoredFYIWasReplied = false
    @State private var checkedFYIRestoration = false
    /// The message on screen with its account, saved like the FYI-list restore
    /// so a relaunch reopens it, including after the app is swiped away.
    /// Going back to a list clears it.
    @AppStorage("harklight.open-message") private var openMessage: Data?
    @State private var checkedOpenMessageRestoration = false
    @State private var inboxOrder = InboxOrder.priority
    private var selectedTab: InboxMessageTab { workspaceTab.messageTab }
    @State private var windowSize: CGSize?

    private var navigationContext: InboxNavigationContext {
        let pushes = NativePushedViewCoordinator.shared
        return InboxNavigationContext(
            clearPassiveContent: { pushes.clearPassiveContent($0) },
            isPassive: { pushes.isPassive($0) },
            contentWasTouched: { pushes.contentWasTouched($0) },
            recordOwnOpen: { pushes.recordOwnOpen() },
            cancelPendingNotification: cancelPendingNotification,
            userOpenedMessage: userOpenedMessage,
            visibleNotificationNavigation: { visibleNotificationNavigation },
            recordDiagnostic: { UIDiagnostics.shared.record($0) },
            flushPendingDraft: { conversationStore?.flushPendingDraft(for: $0) },
            rememberFYIRestoration: { rememberFYIRestoration(from: $0) },
            navigateMessage: { conversationStore?.navigateMessage(from: $0, to: $1) },
            selectedSampleID: { samples.selectedID },
            selectRequest: selectRequest,
            messageOpened: { conversationStore?.messageOpened($0, from: $1) },
            selectSample: { samples.select($0, departingFrom: $1) },
            currentItem: { currentItem(for: $0) })
    }

    private var canShowFirstAgentPrompt: Bool {
        firstAgentSheet == nil && firstAgentOffer != nil && firstAgentOffer == firstAgentLaunch?.firstAgentScope &&
            scenePhase == .active && workspaceTab == .inbox && selection == nil &&
            !settings && !searchPresented && activeNotificationNavigation == nil &&
            firstAgentLaunch?.accountAwaitingName == nil
    }

    /// An added account opens with its default name offered for the person to keep or change.
    private var accountNamePresented: Binding<Bool> {
        Binding(get: {
            firstAgentLaunch?.accountAwaitingName != nil && firstAgentSheet == nil && !settings
        }, set: { presented in
            guard !presented, let launch = firstAgentLaunch, let record = launch.accountAwaitingName else { return }
            try? launch.nameAccount(record, record.savedAccountName ?? NativeAccountName.fallback)
        })
    }

    private func dismissFirstAgentSheet() {
        if let scope = firstAgentSheet, !showingFirstAgentSetup {
            firstAgentLaunch?.recordFirstAgentAction(.dismissed, for: scope)
        }
        firstAgentOffer = nil
        firstAgentSheet = nil
        showingFirstAgentSetup = false
    }

    private var firstAgentSheetPresented: Binding<Bool> {
        Binding(get: {
            firstAgentSheet != nil && firstAgentSheet == firstAgentLaunch?.firstAgentScope
        }, set: { presented in
            if !presented { dismissFirstAgentSheet() }
        })
    }

    @ViewBuilder
    private var firstAgentSheetContent: some View {
        if let scope = firstAgentSheet, let launch = firstAgentLaunch,
           let account = launch.firstAgentSetupAccount(for: scope) {
            NavigationStack {
                if showingFirstAgentSetup {
                    NativeAgentSetupView(account: account, done: dismissFirstAgentSheet)
                } else {
                    NativeFirstAgentPrompt(connect: {
                        launch.recordFirstAgentAction(.opened, for: scope)
                        firstAgentOffer = nil
                        showingFirstAgentSetup = true
                    }, deferSetup: dismissFirstAgentSheet)
                }
            }
        }
    }

    private var tabNavigationContext: InboxTabNavigationContext {
        InboxTabNavigationContext(navigation: navigationContext,
            isCompact: { horizontalSizeClass == .compact },
            activeFYIsOnly: { activeFYIsOnly },
            isSelectionAvailable: { isSelection($0, availableIn: $1) },
            containsFYI: { key, tab in fyis(for: tab).contains(where: { $0.key == key }) },
            detailRequest: { detailRequest(selection: $0, path: $1) },
            clearFYISeenError: { fyiSeenActionError = nil },
            reportVisibleDetailFocus: reportVisibleDetailFocus)
    }

    private var notificationNavigationContext: InboxNotificationNavigationContext {
        InboxNotificationNavigationContext(navigation: navigationContext,
            dismissSettings: { settings = false },
            destination: { InboxNotificationDestination(route: $0, rows: rows, usesFreeOrder: usesFreeOrder) },
            routeDidApply: notificationRouteDidApply)
    }

    private func navigate(from previous: InboxSelection?, to next: InboxSelection?,
                          openedFrom openContext: MessageOpenContext = .other) {
        navigation.navigate(from: previous, to: next, openedFrom: openContext, context: navigationContext)
    }

    // Forward the state read by the view; synchronous transitions belong to the model.
    private var appliedNotificationNavigation: NativeInboxNavigation? {
        get { navigation.appliedNotificationNavigation }
        nonmutating set { navigation.appliedNotificationNavigation = newValue }
    }
    private var selection: InboxSelection? {
        get { navigation.selection }
        nonmutating set { navigation.selection = newValue }
    }
    private var retainedCardNavigationIDs: [InboxSelection]? {
        get { navigation.retainedCardNavigationIDs }
        nonmutating set { navigation.retainedCardNavigationIDs = newValue }
    }
    private var preferredCompactColumn: NavigationSplitViewColumn {
        get { navigation.preferredCompactColumn }
        nonmutating set { navigation.preferredCompactColumn = newValue }
    }
    private var relatedMessageNavigationPath: [RelatedMessageTarget] {
        get { navigation.relatedMessageNavigationPath }
        nonmutating set { navigation.relatedMessageNavigationPath = newValue }
    }
    private var rememberedTabDetails: [InboxWorkspaceTab: TabDetail] {
        get { navigation.rememberedTabDetails }
        nonmutating set { navigation.rememberedTabDetails = newValue }
    }
    private var restoringTabPath: Bool {
        get { navigation.restoringTabPath }
        nonmutating set { navigation.restoringTabPath = newValue }
    }
    private var workspaceTab: InboxWorkspaceTab {
        get { navigation.workspaceTab }
        nonmutating set { navigation.workspaceTab = newValue }
    }
    private var search: String {
        get { navigation.search }
        nonmutating set { navigation.search = newValue }
    }
    private var searchPresented: Bool {
        get { navigation.searchPresented }
        nonmutating set { navigation.searchPresented = newValue }
    }
    private var testNotificationNavigation: NativeInboxNavigation? {
        get { navigation.testNotificationNavigation }
        nonmutating set { navigation.testNotificationNavigation = newValue }
    }
    private var listTabOnMessageEntry: InboxMessageTab? {
        get { navigation.listTabOnMessageEntry }
        nonmutating set { navigation.listTabOnMessageEntry = newValue }
    }
    private var lastViewedSelection: InboxSelection? {
        get { navigation.lastViewedSelection }
        nonmutating set { navigation.lastViewedSelection = newValue }
    }
    private var navigatedBetweenMessages: Bool {
        get { navigation.navigatedBetweenMessages }
        nonmutating set { navigation.navigatedBetweenMessages = newValue }
    }
    private var lastViewedRestore: LastViewedRestoreSession {
        get { navigation.lastViewedRestore }
        nonmutating set { navigation.lastViewedRestore = newValue }
    }
    private var replyChatRoute: ReplyChatRoute? {
        get { navigation.replyChatRoute }
        nonmutating set { navigation.replyChatRoute = newValue }
    }
    private var replyChatRouteSerial: UInt64 {
        get { navigation.replyChatRouteSerial }
        nonmutating set { navigation.replyChatRouteSerial = newValue }
    }
    private var inlineChatScrollTarget: ConversationScrollTarget? {
        get { navigation.inlineChatScrollTarget }
        nonmutating set { navigation.inlineChatScrollTarget = newValue }
    }
    private var dismissedNotificationSerial: UInt64? {
        get { navigation.dismissedNotificationSerial }
        nonmutating set { navigation.dismissedNotificationSerial = newValue }
    }
    private var dismissedInlineChatRequests: Set<RequestKey> {
        get { navigation.dismissedInlineChatRequests }
        nonmutating set { navigation.dismissedInlineChatRequests = newValue }
    }

    private var rows: [InboxItem] {
        showsLocalExamples ? samples.inboxItems(appendingTo: requests) :
            listModel.items(requests, build: requestsBuild)
    }

    private var activeFYIsOnly: Bool { conversationStore?.isReadOnly != true }
    private func fyiProjection(for tab: InboxWorkspaceTab) -> FYIListProjected {
        listModel.fyiProjection(rows: requests, key: .init(rowsBuild: requestsBuild,
            tab: tab.messageTab, activeFYIsOnly: activeFYIsOnly),
            completedThreads: tab == .replied ? conversationStore?.completedInboxThreads : nil)
    }

    private func fyis(for tab: InboxWorkspaceTab) -> [InboxRequestRow] {
        fyiProjection(for: tab).items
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
        cardNavigationIDs(for: workspaceTab, query: cardQuery, order: cardOrder)
    }

    private var cardQuery: String { activeSearch.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var cardOrder: InboxOrder { workspaceTab == .inbox && cardQuery.isEmpty ? inboxOrder : .priority }

    /// A message's place among the list's messages, or among the cards that
    /// next and previous step through. Reads the store's current rows: the
    /// list can call its selection binding from an earlier body, whose own
    /// `requests` lack messages that arrived since.
    private func listPlace(of key: RequestKey, in cards: [InboxSelection]? = nil) -> MessageOpenContext {
        let current = conversationStore?.inboxRows ?? requests
        let ids = cards ?? cardNavigationIDs(for: workspaceTab, query: cardQuery, order: cardOrder,
            rows: conversationStore.map { _ in current.map(InboxItem.request) } ?? rows,
            rowsBuild: conversationStore?.inboxRowsBuild ?? requestsBuild)
        let rowsByKey = Dictionary(current.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        return .inList(key, ids.compactMap { id in
            if case let .request(key) = id { rowsByKey[key] } else { nil }
        }, order: cardOrder)
    }

    /// Card order for next/previous. It is derived from every row, and the
    /// body asks for it several times per evaluation, so results are kept
    /// until the rows or the list settings change.
    private func cardNavigationIDs(for tab: InboxWorkspaceTab, query: String,
                                   order: InboxOrder = .priority) -> [InboxSelection] {
        cardNavigationIDs(for: tab, query: query, order: order, rows: rows, rowsBuild: requestsBuild)
    }

    private func cardNavigationIDs(for tab: InboxWorkspaceTab, query: String, order: InboxOrder,
                                   rows: @autoclosure () -> [InboxItem], rowsBuild: UInt64?) -> [InboxSelection] {
        let key = InboxListModel.CardKey(rowsBuild: showsLocalExamples ? nil : rowsBuild,
            activeFYIsOnly: activeFYIsOnly, tab: tab, query: query, order: order,
            serverItems: conversationStore?.presentation.inboxViewListItems,
            freeOrderVersion: conversationStore?.presentation.inboxFreeOrderVersion)
        let completedThreads = tab == .replied && query.isEmpty ? conversationStore?.completedInboxThreads : nil
        return listModel.cardNavigationIDs(rows: rows(), key: key, completedThreads: completedThreads)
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

    private func navigate(to next: InboxSelection?, openedFrom openContext: MessageOpenContext = .other) {
        navigate(from: selection, to: next, openedFrom: openContext)
    }

    private func dismissInlineChat(for key: RequestKey) {
        withAnimation(.easeInOut(duration: 0.22)) {
            navigation.dismissInlineChat(for: key)
        }
    }

    private func reopenInlineChat(for key: RequestKey) {
        withAnimation(.easeInOut(duration: 0.22)) {
            navigation.reopenInlineChat(for: key, context: navigationContext)
        }
    }

    private func dismissPendingNotification() {
        guard let selection, case .notificationPending = selection else { return }
        navigate(to: nil)
    }

    private func activatePassivePushContent(for key: RequestKey) {
        NativePushedViewCoordinator.shared.contentWasTouched(key)
    }

    /// Opens a reply group's parent with its relevant reply in view.
    private func openReplyItem(parent: RequestKey,
                               targetTurnID: ExactText?,
                               targetConversationSequence: UInt64?) {
        navigation.openReplyItem(parent: parent, targetTurnID: targetTurnID,
                                 targetConversationSequence: targetConversationSequence,
                                 context: navigationContext)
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
        case .fyis, .progress, .notificationPending:
            return
        }
    }

    private var displayedUnseenMessages: [InboxRequestRow] {
        let displayed = Set(cardNavigationIDs)
        return requests.filter {
            $0.canMarkViewed && !$0.isFYI && !$0.isProgress && displayed.contains(.request($0.key))
        }
    }

    private func markRowsSeen(_ rows: [InboxRequestRow]) {
        conversationStore?.markViewed(rows.map { ($0.key, $0.requestRevision) })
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
        case .fyis, .progress, .notificationPending:
            return
        }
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

    private typealias TabDetail = InboxNavigationModel.TabDetail

    private func switchBrowsingTab(to tab: InboxWorkspaceTab) {
        navigation.switchBrowsingTab(to: tab, context: tabNavigationContext)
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
        case let .fyi(key)?, let .progressBar(key)?, let .supersedes(key)?, let .replacement(key)?: return key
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

    /// The saved message outlives a UI test's launch, so test launches start from
    /// their own fixture unless a journey asks to restore.
    private static var restoresOpenMessage: Bool {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("--harklight-test-restore-open-message") ||
            !arguments.contains { $0.hasPrefix("--") }
        #else
        return true
        #endif
    }

    /// The message on screen for this account: an Inbox message, or a card
    /// opened inside the FYI list, the Progress page or a related message.
    private var visibleOpenMessage: SavedOpenMessage? {
        guard let profile = fyiRestorationAccount, let selection else { return nil }
        switch selection {
        case .request: break
        case .fyis, .progress: if relatedMessageNavigationPath.isEmpty { return nil }
        case .sample, .notificationPending: return nil
        }
        return SavedOpenMessage(profile: profile, selection: selection,
                                path: relatedMessageNavigationPath, tab: workspaceTab)
    }

    /// Saves what is on screen; a list clears it. Read-only archives leave the
    /// account's saved message alone.
    private func rememberOpenMessage() {
        guard fyiRestorationAccount != nil else { return }
        openMessage = visibleOpenMessage.flatMap { try? JSONEncoder().encode($0) }
    }

    /// Whether a saved step would show its message rather than a "not
    /// available" screen, by the same rules as `navigationDestination`.
    private func shows(_ target: RelatedMessageTarget) -> Bool {
        guard let store = conversationStore else { return false }
        switch target {
        case let .fyi(key), let .progressBar(key):
            return store.request(for: key) != nil && !store.isRetracted(key)
        case let .supersedes(key), let .replacement(key):
            return store.request(for: key) != nil
        case let .supersedesLookup(replacement, originalID):
            return store.cachedSupersedesTarget(originalID, relativeTo: replacement)
                .map { store.request(for: $0) != nil } ?? false
        }
    }

    /// Reopens the message saved for this account, if it is still here and no
    /// pushed page or link is being opened.
    private func restoreOpenMessage() -> Bool {
        UIDiagnostics.shared.record("inbox.openMessageRestore saved=\(openMessage != nil) " +
            "route=\(activeNotificationNavigation != nil) enabled=\(Self.restoresOpenMessage)")
        guard Self.restoresOpenMessage, activeNotificationNavigation == nil,
              let profile = fyiRestorationAccount, let openMessage,
              let saved = try? JSONDecoder().decode(SavedOpenMessage.self, from: openMessage),
              saved.profile == profile,
              let key = detailRequest(selection: saved.selection, path: saved.path),
              conversationStore?.request(for: key) != nil,
              saved.path.allSatisfy(shows) else { return false }
        let tab: InboxWorkspaceTab
        if case let .request(root) = saved.selection {
            guard currentItem(for: saved.selection) != nil else { return false }
            tab = InboxNotificationDestination(route: NativeInboxNavigation(serial: 0, request: root),
                                               rows: rows, usesFreeOrder: usesFreeOrder).workspaceTab
        } else {
            tab = saved.tab
        }
        navigation.restoreOpenMessage(saved, showing: key, in: tab, context: navigationContext)
        // The split view resets the detail's path while it settles the new
        // selection, so add the card once that is done, as closeDetailToList
        // waits for its slide. Any navigation before then drops it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [navigation] in
            navigation.installPendingRestoredPath()
        }
        return true
    }

    private func rememberFYIRestoration(from previous: InboxSelection?) {
        if selection == .fyis {
            restoredFYIAccount = fyiRestorationAccount.flatMap { try? JSONEncoder().encode($0) }
            restoredFYIWasReplied = workspaceTab == .replied
        } else if previous == .fyis {
            restoredFYIAccount = nil
        }
    }

    /// Closes the open message after an action. With the list and message
    /// sharing one column, show the list the way Back does: the message stays
    /// drawn, toolbar and all, while it slides away, and the list clears its
    /// selection as the slide ends. Clearing the selection first would swap the
    /// message out mid-slide and leave its toolbar buttons empty.
    private func closeDetailToList() {
        guard splitPresentation.isCollapsed, selection != nil else {
            navigate(to: nil)
            return
        }
        let leaving = selection
        preferredCompactColumn = .sidebar
        // Back clears the list's selection itself; this close has to, once
        // the message is off screen. UIKit doesn't report the end of this
        // slide, which takes about half a second.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [self] in
            if selection == leaving {
                navigation.compactThreadPath.removeAll()
                navigation.compactThreadCurrentMessage = nil
                navigate(to: nil)
            }
        }
    }

    private var navigationSelection: Binding<InboxSelection?> {
        Binding(get: { threadPoppedFromOpenMessage ? nil : selection }, set: { next in
            ShakeDiagnostics.record("tap list \(UIDiagnostics.describe(next)) thread=\(ShakeDiagnostics.describe(threadID(for: next))) "
                + "selection=\(UIDiagnostics.describe(selection)) inStore=\(Self.diagnosticInStore(next, conversationStore))")
            guard next != selection else {
                // Only reachable when Back popped the thread: picking its open
                // message again pushes the thread back, as the first pick did.
                if threadPoppedFromOpenMessage, let thread = threadID(for: next) {
                    splitPresentation.dismissOverlay()
                    navigation.compactThreadPath = [thread]
                    navigation.compactThreadCurrentMessage = next
                }
                return
            }
            if next != nil {
                splitPresentation.dismissOverlay()
            }
            if case let .request(key)? = next {
                navigate(to: next, openedFrom: listPlace(of: key))
            } else {
                navigate(to: next)
            }
        })
    }

    /// On a wide phone the thread sits on the Inbox column's stack, and its
    /// Back leaves the message open. The list then shows no selection, so
    /// picking that message again is a new pick the list reports.
    private var threadPoppedFromOpenMessage: Bool {
        let layout = workspaceLayout
        return layout.horizontalSizeClass != .compact && usesThreadStack(layout)
            && navigation.compactThreadPath.isEmpty && threadID(for: selection) != nil
    }

    private static func diagnosticInStore(_ selection: InboxSelection?, _ store: LivePresentationStore?) -> String {
        guard case let .request(key)? = selection else { return "n/a" }
        guard let store else { return "no-store" }
        return String(store.request(for: key) != nil)
    }

    private func threadID(for selection: InboxSelection?) -> InboxThreadID? {
        guard let selection, case let .request(row)? = currentItem(for: selection) else { return nil }
        return row.threadID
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

    private func fyiDetail(for tab: InboxWorkspaceTab) -> some View {
        let markViewed: (([InboxRequestRow]) -> Void)? =
            conversationStore?.supportsViewedSeen == true ? { markRowsSeen($0) } : nil
        return FYIList(projection: fyiProjection(for: tab),
                       activeFYIsOnly: activeFYIsOnly,
                       isReplied: tab == .replied,
                       actionError: tab == .inbox ? fyiSeenActionError : nil,
                       clearActionError: { fyiSeenActionError = nil },
                       markSeen: markFYISeen, retrySeen: retryFYISeen,
                       markViewed: markViewed,
                       markItemViewed: markViewed == nil ? nil : { row in
                           conversationStore?.setRowSeen(row, seen: true)
                       },
                       markItemUnviewed: conversationStore?.supportsMarkUnseen == true ? { row in
                           conversationStore?.setRowSeen(row, seen: false)
                       } : nil,
                       acknowledges: conversationStore?.usesAcknowledgement == true,
                       setImportanceMark: { conversationStore?.setImportanceMark($1, on: $0, from: $2) }) { key, place in
            guard fyis(for: tab).contains(where: { $0.key == key && !$0.isRetracted }) else { return }
            conversationStore?.messageOpened(key, from: place)
            relatedMessageNavigationPath.append(.fyi(key))
        }
        // Switching lists starts the other digest at its own scroll position.
        .id(tab)
    }

    private var progressDetail: some View {
        let markViewed: (([InboxRequestRow]) -> Void)? =
            conversationStore?.supportsViewedSeen == true ? { markRowsSeen($0) } : nil
        return ProgressPage(bars: progressPageBars, clear: { row in
            conversationStore?.dismissProgressFromUser(row.key, revision: row.requestRevision)
        }, open: { key in
            conversationStore?.messageOpened(key, from: .inList(key, progressPageBars, order: .priority))
            relatedMessageNavigationPath.append(.progressBar(key))
        }, markAllSeen: markViewed)
    }

    @ViewBuilder
    private func detailContent(for item: InboxSelection?, tab: InboxWorkspaceTab, inlineChat: Bool,
                               inlineChatWidth: CGFloat) -> some View {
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
                        inlineChat: inlineChat, hostsInlineChatColumn: true,
                        reopenInlineChat: reopenInlineChat))
                        .onAppear { ShakeDiagnostics.noteRender("detail", "request \(ShakeDiagnostics.describe(key))") }
                        .id(key)
                        .simultaneousGesture(TapGesture().onEnded {
                            activatePassivePushContent(for: key)
                        })
                case let .sample(id)?:
                    if showsLocalExamples,
                       samples.messages.contains(where: { $0.id == id }),
                       let response = samples.responses[id] {
                        SampleCardScreen(response: response,
                            context: cardContext(for: .sample(id), inlineChat: inlineChat,
                                hostsInlineChatColumn: true))
                            .id(id)
                    }
                case .fyis?:
                    fyiDetail(for: tab)
                        .onAppear { ShakeDiagnostics.noteRender("detail", "fyi list") }
                case .progress?:
                    progressDetail
                        .onAppear { ShakeDiagnostics.noteRender("detail", "progress page") }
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
                            .onAppear { ShakeDiagnostics.noteRender("detail", "fallback notification-unavailable") }
                    }
                case nil:
                    HarklightBrand(large: true).frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background { HarklightDesignSystem.palette(for: colorScheme).background.ignoresSafeArea() }
                        .onAppear { ShakeDiagnostics.noteRender("detail", "empty (no selection)") }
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
                        sender: InboxSenderDisplay.label(displayName: request.senderDisplayName?.rawValue,
                                                               senderID: key.senderID.rawValue),
                        title: request.title?.rawValue ?? "",
                        initialScrollTarget: notificationScrollTarget(for: key) ?? replyRouteScrollTarget(for: key)
                            ?? inlineChatScrollTarget.flatMap { $0.request == key ? $0 : nil },
                        onDismissChat: { dismissInlineChat(for: key) },
                        discussionUnavailableReason: request.lifecycleStatus == .superseded
                            ? ConversationPanelText.supersededReadOnlyReason
                            : nil)
                        .frame(width: inlineChatWidth)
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
                    .frame(width: inlineChatWidth)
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
                            .onAppear { ShakeDiagnostics.noteRender("pushed", "fallback \(ShakeDiagnostics.describe(target))") }
                    }
                case let .progressBar(key):
                    if let store = conversationStore, store.request(for: key) != nil, !store.isRetracted(key) {
                        requestDetail(key, cardContext(for: .request(key), inlineChat: false,
                            dismissToList: { relatedMessageNavigationPath.removeAll() }))
                            .id(key)
                    } else {
                        ContentUnavailableView("Message not available", systemImage: "folder")
                            .onAppear { ShakeDiagnostics.noteRender("pushed", "fallback \(ShakeDiagnostics.describe(target))") }
                    }
                case let .supersedes(key):
                    if conversationStore?.request(for: key) != nil {
                        requestDetail(key, .supersedesTarget)
                    } else {
                        ContentUnavailableView("Message not available", systemImage: "questionmark.folder")
                            .onAppear { ShakeDiagnostics.noteRender("pushed", "fallback \(ShakeDiagnostics.describe(target))") }
                    }
                case let .supersedesLookup(replacement, originalID):
                    if let store = conversationStore {
                        SupersedesLookupView(load: {
                            let key = try await store.resolveSupersedesTarget(originalID, relativeTo: replacement)
                            if let key { store.messageOpened(key, from: .other) }
                            return key
                        }) { key in
                            if store.request(for: key) != nil {
                                requestDetail(key, .supersedesTarget)
                                    .id(key)
                                    .onAppear { reportVisibleDetailFocus() }
                            } else {
                                ContentUnavailableView("Message not available", systemImage: "questionmark.folder")
                                    .onAppear { ShakeDiagnostics.noteRender("pushed", "fallback \(ShakeDiagnostics.describe(target))") }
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
                            .onAppear { ShakeDiagnostics.noteRender("pushed", "fallback \(ShakeDiagnostics.describe(target))") }
                    }
                }
            }
            .environment(\.isFYIDetail, item == .fyis)
            .onAppear { ShakeDiagnostics.record("pushed appear \(ShakeDiagnostics.describe(target))") }
            .onDisappear { ShakeDiagnostics.record("pushed disappear \(ShakeDiagnostics.describe(target))") }
        }
    }

    private struct FYIRoutePresentation: Equatable {
        let store: ObjectIdentifier
        let isReadOnly: Bool
    }

    /// The open message and the thread it belongs to, so a thread that
    /// arrives for the message already open can be told from a new pick.
    private struct OpenMessageThread: Equatable {
        let selection: InboxSelection?
        let thread: InboxThreadID?
    }

    private var openMessageThread: OpenMessageThread {
        OpenMessageThread(selection: selection, thread: threadID(for: selection))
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

    /// The Progress page replaces the list's Progress section when its flag is on.
    private var showsProgressPage: Bool {
        guard let conversationStore else { return false }
        return conversationStore.progressInboxEnabled && conversationStore.progressPageEnabled
    }

    private var progressPageBars: [InboxRequestRow] {
        showsProgressPage ? ProgressPageProjection.bars(rows) : []
    }

    private func progressInboxRow(for tab: InboxWorkspaceTab) -> ProgressInboxRow? {
        guard tab == .inbox, showsProgressPage else { return nil }
        return ProgressInboxRow(bars: progressPageBars) { navigationSelection.wrappedValue = .progress }
    }

    private func fyiInboxRow(for tab: InboxWorkspaceTab) -> FYIInboxRow? {
        let projection = fyiProjection(for: tab)
        guard !projection.visibleItems.isEmpty else { return nil }
        let summary = tab == .inbox
            ? fyiDigest.summary(for: fyiDigestScope, visibleKeys: projection.visibleKeys) : nil
        return FYIInboxRow(presentation: projection.digest, summary: summary, showsUnseenBadge: tab == .inbox) {
            navigationSelection.wrappedValue = .fyis
        }
    }

    private func inboxSidebar(for tab: InboxWorkspaceTab, layout: WorkspaceLayout) -> some View {
        // iPad places native Search in the top toolbar, which already reads well.
        // Only phones (Duo unfolded) push it against the overlay edge.
        // A phone with a regular width in portrait (unfolded Duo) shows this
        // column only as an overlay. There Search stays a normal system field
        // without placeholder text, beside icon tabs, inside the panel.
        let isPortraitOverlay = layout.usesPortraitOverlayChrome
        let completedThreads = tab == .replied && search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? conversationStore?.completedInboxThreads : nil
        return InboxList(tab: tab, rows: rows,
              rowsBuild: showsLocalExamples ? nil : requestsBuild,
              warnings: visibleWarnings,
              fyiInboxRow: search.isEmpty ? fyiInboxRow(for: tab) : nil,
              progressInboxRow: search.isEmpty ? progressInboxRow(for: tab) : nil,
              showsProgressPage: showsProgressPage,
              activeFYIsOnly: activeFYIsOnly,
              completedThreads: completedThreads,
              inboxOrder: tab == .inbox ? $inboxOrder : nil,
              showsBasicOrderMarker: showsBasicOrderMarker, isRefreshing: isRefreshing,
              refreshInbox: workspaceRefreshAction,
              conversationStore: conversationStore,
              replyItemAreaStore: conversationStore?.replyItemAreaStore,
              openReplyItem: openReplyItem,
              selected: navigationSelection,
                  workspaceTab: $navigation.workspaceTab,
                  search: $navigation.search,
                  sidebarState: navigation.sidebarState,
                  lastViewedSelection: completedThreads?.group(for: lastViewedSelection)?.selection ?? lastViewedSelection,
                  restoreLastViewed: workspaceTab == tab && lastViewedRestore.isActive(in: tab),
                  didRestoreLastViewed: { lastViewedRestore.cancel() },
                  showSettings: { dismissPendingNotification(); settings = true },
                  markSeen: markSeen,
                  markNoComment: markNoComment,
                  setImportanceMark: { row, mark in
                      conversationStore?.setImportanceMark(mark, on: row,
                          from: listPlace(of: row.key))
                  },
                  fetchOlderInboxPage: fetchOlderInboxPage,
                  notificationNavigation: visibleNotificationNavigation,
                  notificationPendingPresentation: notificationPendingListPresentation,
                  triggerNotification: exposesNotificationTestAction
                      ? { triggerNotificationTestAction() } : nil,
                  showsNotificationTestActionWithRows: notificationChatTestIsEnabled,
                  isRegularSidebar: layout.isRegularSidebar)
        .modifier(InboxSearchChrome(text: searchTextBinding, presented: $navigation.searchPresented,
                                   usesPortraitOverlayChrome: isPortraitOverlay))
        .toolbar {
            ToolbarItem(placement: .bottomBar) {
                InboxMailboxPicker(selection: mailboxSelection, iconOnly: isPortraitOverlay)
            }
            .sharedBackgroundVisibility(.hidden)
            // Sort sits beside the mailbox picker, not in the top bar. With
            // Sort beside Settings, a crowded top bar folded both into one More
            // menu whose Settings entry only held Sort. Settings itself can
            // still fold into the system More overflow where the top bar is
            // narrow (the iPad sidebar, where Search is a top-bar button).
            if tab == .inbox, search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ToolbarSpacer(.fixed, placement: .bottomBar)
                ToolbarItem(placement: .bottomBar) {
                    InboxSortMenu(order: $inboxOrder, title: "Sort Inbox", identifier: "inbox-sort",
                                  usesStackedLabel: true)
                }
            }
            if tab == .inbox, conversationStore?.supportsViewedSeen == true {
                ToolbarItem(placement: .bottomBar) {
                    Button {
                        markRowsSeen(displayedUnseenMessages)
                    } label: {
                        Label("Mark All Seen", systemImage: "eye")
                            .labelStyle(.iconOnly)
                    }
                    .disabled(displayedUnseenMessages.isEmpty)
                    .accessibilityIdentifier("inbox-mark-all-seen")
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
    }

    private func inboxDetail(for tab: InboxWorkspaceTab, inlineChat: Bool,
                             layout: WorkspaceLayout) -> some View {
        NavigationStack(path: $navigation.relatedMessageNavigationPath) {
            detailContent(for: selection, tab: tab, inlineChat: inlineChat,
                          inlineChatWidth: layout.inlineChatWidth)
        }
    }

    private func inboxThread(_ thread: InboxThreadID, currentMessage: InboxSelection?) -> some View {
        let scrollTarget = visibleNotificationNavigation.flatMap { route -> InboxThreadList.ScrollTarget? in
            guard route.opensThread, let key = route.request, currentMessage == .request(key) else { return nil }
            return InboxThreadList.ScrollTarget(serial: route.serial, key: key)
        }
        let timeline = conversationStore?.inboxThreadTimeline(for: thread)
        return InboxThreadList(thread: thread, timeline: timeline,
                               selected: currentMessage, scrollTarget: scrollTarget) { key in
            ShakeDiagnostics.record("tap thread member \(ShakeDiagnostics.describe(key)) "
                + "thread=\(ShakeDiagnostics.describe(thread)) selection=\(UIDiagnostics.describe(selection)) "
                + "inStore=\(conversationStore?.request(for: key) != nil)")
            guard selection != .request(key) else { return }
            if usesThreadStack(workspaceLayout) {
                // Change the thread's current message and the shown column with
                // the selection, in one update. Left to onChange(of: selection),
                // they land a moment later and the split pops the message it just
                // pushed and pushes it again, which can leave a blank screen.
                navigation.compactThreadCurrentMessage = .request(key)
                preferredCompactColumn = .detail
            }
            navigate(to: .request(key))
        }
        .onAppear {
            ShakeDiagnostics.noteRender("thread", "\(ShakeDiagnostics.describe(thread)) "
                + (timeline.map { "entries=\($0.entries.count) messages=\($0.messageCount)" } ?? "timeline=nil"))
        }
        .onDisappear { ShakeDiagnostics.record("thread disappear \(ShakeDiagnostics.describe(thread))") }
    }

    @ViewBuilder
    private func inboxSplitView(for tab: InboxWorkspaceTab, inlineChat: Bool,
                                layout: WorkspaceLayout) -> some View {
        Group {
            if usesThreadStack(layout) {
                // Keep the existing direct sidebar-to-detail route for standalone
                // messages. A thread lives on the sidebar's own Back stack, so it
                // slides in over Inbox and keeps the same two columns.
                NavigationSplitView(columnVisibility: $navigation.standaloneColumnVisibility,
                                    preferredCompactColumn: $navigation.preferredCompactColumn) {
                    NavigationStack(path: $navigation.compactThreadPath) {
                        inboxSidebar(for: tab, layout: layout)
                            .navigationDestination(for: InboxThreadID.self) { thread in
                                inboxThread(thread, currentMessage: navigation.compactThreadCurrentMessage)
                            }
                    }
                } detail: {
                    inboxDetail(for: tab, inlineChat: inlineChat, layout: layout)
                }
            } else {
                regularInboxSplitView(for: tab, inlineChat: inlineChat, layout: layout)
            }
        }
        .scrollBounceBehavior(.always, axes: .vertical)
        .background { splitBackground.ignoresSafeArea() }
    }

    private func usesThreadStack(_ layout: WorkspaceLayout) -> Bool {
        layout.horizontalSizeClass == .compact || !layout.compatibility.showsThreadColumn
    }

    @ViewBuilder
    private func regularInboxSplitView(for tab: InboxWorkspaceTab, inlineChat: Bool,
                                       layout: WorkspaceLayout) -> some View {
        if let thread = navigation.openThread {
            NavigationSplitView(columnVisibility: $navigation.threadColumnVisibility,
                                preferredCompactColumn: $navigation.preferredCompactColumn) {
                // Match the two-column Inbox width; the system may still adjust it.
                inboxSidebar(for: tab, layout: layout)
                    .navigationSplitViewColumnWidth(ideal: 320)
            } content: {
                inboxThread(thread, currentMessage: selection ?? navigation.compactThreadCurrentMessage)
                    .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 400)
            } detail: {
                inboxDetail(for: tab, inlineChat: inlineChat, layout: layout)
            }
            .modifier(InboxSplitStyle())
        } else {
            NavigationSplitView(columnVisibility: $navigation.standaloneColumnVisibility,
                                preferredCompactColumn: $navigation.preferredCompactColumn) {
                inboxSidebar(for: tab, layout: layout)
            } detail: {
                inboxDetail(for: tab, inlineChat: inlineChat, layout: layout)
            }
            .modifier(InboxSplitStyle())
        }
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
                             hostsInlineChatColumn: Bool = false,
                             reopenInlineChat: (() -> Void)? = nil,
                             inFYIList: Bool = false,
                             dismissToList: (() -> Void)? = nil) -> InboxCardContext {
        let ids = inFYIList ? [] : detailCardNavigationIDs
        let index = ids.firstIndex(of: id)
        let hasPrevious = index.map { $0 > 0 } ?? false
        let hasNext = index.map { $0 + 1 < ids.count } ?? false
        let chatTargetFallsBack = InboxNotificationNavigationPolicy.excludesInlineChat(
            for: id, route: visibleNotificationNavigation)
        let messageOnlyRouteSerial = visibleNotificationNavigation.flatMap { route in
            route.showsMessageOnly && route.request.map(InboxSelection.request) == id ? route.serial : nil
        }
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
                self.navigation.notificationChatDidOpen(route, key: key, target: target,
                    inlineChat: inlineChat, didOpen: self.notificationChatRouteDidOpen)
            }
        } else if case let .request(key) = id,
                  let route = replyChatRoute, route.key == key {
            chatRouteSerial = route.serial
            let target = replyRouteScrollTarget(for: key)
            chatScrollTarget = target
            chatRouteDidOpen = { [self] in
                self.navigation.replyChatDidOpen(route, key: key, target: target, inlineChat: inlineChat)
            }
        } else {
            chatRouteSerial = nil
        }
        let dismissProgress: (() -> Void)?
        if case let .request(key) = id, let row = conversationStore?.inboxRow(for: key), row.canDismissProgress {
            dismissProgress = { conversationStore?.dismissProgressFromUser(key, revision: row.requestRevision) }
        } else { dismissProgress = nil }
        let inlineChatVisible: Bool
        // Pushed related messages inherit the workspace layout, but do not
        // host its Chat column. Only the main detail can report it visible.
        if hostsInlineChatColumn, inlineChat, !chatTargetFallsBack, case let .request(key) = id,
           !dismissedInlineChatRequests.contains(key), let conversationStore,
           let request = conversationStore.request(for: key), !request.isProcessNotice,
           !conversationStore.progressInboxEnabled || !request.usesProgressControls {
            inlineChatVisible = true
        } else if hostsInlineChatColumn, inlineChat, case .sample = id {
            inlineChatVisible = true
        } else {
            inlineChatVisible = false
        }
        return InboxCardContext(position: index.map { $0 + 1 },
            total: index == nil ? nil : ids.count,
            hasPrevious: hasPrevious,
            hasNext: hasNext,
            dismissProgress: dismissProgress,
            inlineChat: inlineChat,
            inlineChatVisible: inlineChatVisible,
            reopenInlineChat: reopenInlineChat,
            chatTargetFallsBackToMessage: chatTargetFallsBack,
            messageOnlyRouteSerial: messageOnlyRouteSerial,
            notificationChatRouteSerial: chatRouteSerial,
            notificationChatRouteDidOpen: chatRouteDidOpen,
            chatScrollTarget: chatScrollTarget,
            dismissToList: dismissToList ?? { closeDetailToList() },
            messageType: rows.first(where: { $0.id == id })?.resolvedMessageType ?? .request) { direction in
                let currentIDs = detailCardNavigationIDs
                guard let current = currentIDs.firstIndex(of: id),
                      currentIDs.indices.contains(current + direction) else { return }
                let next = currentIDs[current + direction]
                navigatedBetweenMessages = true
                if case let .request(key) = next {
                    navigate(to: next, openedFrom: listPlace(of: key, in: currentIDs))
                } else {
                    navigate(to: next)
                }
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

    private var workspacePolicyWindowSize: CGSize {
        #if DEBUG
        if let fixture = WorkspaceViewportFixture.current { return fixture.viewport.size }
        #endif
        return windowSize ?? .zero
    }

    private var workspaceLayout: WorkspaceLayout {
        WorkspaceLayout(windowSize: workspacePolicyWindowSize,
                        horizontalSizeClass: horizontalSizeClass,
                        compatibility: .current)
    }

    private var workspaceRefreshAction: (@MainActor () async -> Void)? {
        #if DEBUG
        refreshInbox ?? WorkspaceViewportFixture.current?.refreshAction
        #else
        refreshInbox
        #endif
    }

    private var workspace: some View {
        let layout = workspaceLayout
        let landscape = layout.landscape
        let inlineChat = layout.inlineChat
        // One split view at the root, as Apple's Mail does: the Inbox |
        // Replied switch and search belong to the list column, so they
        // leave with it when only the message shows.
        let split = inboxSplitView(for: workspaceTab, inlineChat: inlineChat,
                                   layout: layout)
        .environment(\.workspaceLayout, layout)
        .tint(HarklightDesignSystem.palette(for: colorScheme).link)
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
            navigation.workspaceTabDidChange(newTab, activeRoute: { activeNotificationNavigation },
                                              context: navigationContext)
        }
        .onChange(of: search) { _, newSearch in
            navigation.searchDidChange(newSearch, activeRoute: { activeNotificationNavigation },
                                              context: navigationContext)
        }
        return split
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
            let thread = route.flatMap { route in
                route.opensThread ? threadID(for: route.request.map(InboxSelection.request)) : nil
            }
            let opensSidebarThread = usesThreadStack(layout) && thread != nil
            navigation.applyNotification(route, opensSidebarThread: opensSidebarThread,
                                         context: notificationNavigationContext)
            guard let route, route.isPushed, let key = route.request else { return }
            if let thread {
                navigation.openThread = thread
                if opensSidebarThread {
                    navigation.compactThreadPath = [thread]
                    navigation.compactThreadCurrentMessage = .request(key)
                    if layout.horizontalSizeClass == .regular,
                       navigation.standaloneColumnVisibility == .detailOnly {
                        navigation.standaloneColumnVisibility = .all
                    }
                    preferredCompactColumn = .sidebar
                } else {
                    navigation.threadColumnVisibility = .all
                }
            } else {
                preferredCompactColumn = .detail
            }
        }
        .onChange(of: selection, initial: true) { _, next in
            if !checkedOpenMessageRestoration {
                checkedOpenMessageRestoration = true
                if next == nil, restoreOpenMessage() { return }
            }
            rememberOpenMessage()
            if let next {
                let thread = threadID(for: next)
                if usesThreadStack(layout) {
                    navigation.compactThreadPath = thread.map { [$0] } ?? []
                    navigation.compactThreadCurrentMessage = thread == nil ? nil : next
                    navigation.openThread = thread
                } else if navigation.openThread != thread {
                    if thread == nil {
                        navigation.standaloneColumnVisibility = navigation.threadColumnVisibility == .all
                            ? .all : .detailOnly
                    }
                    navigation.openThread = thread
                }
                preferredCompactColumn = .detail
            } else {
                preferredCompactColumn = .sidebar
                navigation.openThread = navigation.compactThreadPath.last
            }
            reportVisibleDetailFocus()
        }
        // A message can join a thread while it is open. Show its thread and
        // keep the message open.
        .onChange(of: openMessageThread) { old, new in
            guard old.selection == new.selection, old.thread == nil,
                  let next = new.selection, let thread = new.thread else { return }
            if usesThreadStack(layout) {
                navigation.compactThreadPath = [thread]
                navigation.compactThreadCurrentMessage = next
            } else {
                // The three columns replace the two; show the thread's, as a
                // thread shown from an agent does.
                navigation.threadColumnVisibility = .all
            }
            navigation.openThread = thread
        }
        .onChange(of: layout.horizontalSizeClass) { _, sizeClass in
            if sizeClass == .compact, selection != nil {
                let thread = threadID(for: selection)
                navigation.compactThreadPath = thread.map { [$0] } ?? []
                navigation.compactThreadCurrentMessage = thread == nil ? nil : selection
            }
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
        // Registered again for each store, so an account switch reports the
        // current account's store. The provider holds the store weakly.
        .onChange(of: conversationStore.map(ObjectIdentifier.init), initial: true) { _, _ in
            ShakeDiagnostics.setSnapshotProvider("navigation") { [navigation, weak store = conversationStore] in
                navigation.diagnosticLines + [
                    "selection inStore=\(Self.diagnosticInStore(navigation.selection, store)) "
                        + "storeRevision=\(store.map { String($0.presentation.revision) } ?? "nil") "
                        + "requests=\(store?.presentation.requests.count ?? -1)",
                ]
            }
        }
        .onChange(of: !ShakeDiagnostics.isActive ? "" :
                    "\(layout.horizontalSizeClass == .compact ? "compact" : "regular") "
                    + "threadStack=\(usesThreadStack(layout)) inlineChat=\(inlineChat) landscape=\(landscape)",
                  initial: true) { _, description in
            ShakeDiagnostics.noteRender("layout", description)
        }
        .uiDiagnostics("inbox-ui-diagnostics", diagnosticSummary(landscape: landscape))
        .background(WorkspaceWindowReader { windowSize = $0 })
        .onChange(of: selection) { _, _ in
            fyiSeenActionError = nil
        }
        .onChange(of: relatedMessageNavigationPath) { oldPath, newPath in
            navigation.relatedPathDidChange(from: oldPath, to: newPath,
                context: navigationContext, reportFocus: reportVisibleDetailFocus)
            rememberOpenMessage()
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
            settingsContent
                .environment(\.openCatalogueMessage, { key in
                    settings = false
                    navigate(to: .request(key))
                })
        }
        .task(id: firstAgentLaunch?.firstAgentScope) {
            firstAgentOffer = nil
            if firstAgentSheet != firstAgentLaunch?.firstAgentScope {
                firstAgentSheet = nil
                showingFirstAgentSetup = false
            }
            guard let launch = firstAgentLaunch, let scope = launch.firstAgentScope,
                  await launch.firstAgentOffer(for: scope), !Task.isCancelled else { return }
            firstAgentOffer = scope
        }
        .onChange(of: canShowFirstAgentPrompt, initial: true) { _, canShow in
            if canShow, firstAgentSheet == nil { firstAgentSheet = firstAgentOffer }
        }
        .sheet(isPresented: firstAgentSheetPresented) {
            firstAgentSheetContent
        }
        .sheet(isPresented: accountNamePresented) {
            if let launch = firstAgentLaunch, let record = launch.accountAwaitingName {
                NavigationStack {
                    NativeAccountNameForm(title: "Name this account",
                                          name: record.savedAccountName ?? NativeAccountName.fallback) { name in
                        try? launch.nameAccount(record, name)
                    }
                }
                .harklightSheetSurface()
            }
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

private struct InboxSplitStyle: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        // Exercise a native overlay even on simulator sizes where the
        // automatic style prefers adjacent columns.
        if UIDiagnostics.shared.enabled &&
            ProcessInfo.processInfo.arguments.contains("--harklight-test-overlay") {
            content.navigationSplitViewStyle(.prominentDetail)
        } else {
            content
        }
    }
}
