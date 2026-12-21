import AttentionDomain
import HarklightNativeRelay
import Observation
import SwiftUI
import UIKit

@MainActor
struct LiveContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    let store: LivePresentationStore
    let samples: SampleLibrary
    let launch: NativeAppLaunch?
    let archiveDeparture: NativeAccountDeparture?
    let fixtureStore: PrototypeStore?
    var testNotificationNavigation: NativeInboxNavigation? = nil
    var testNotificationRouter: NativeNotificationRouter? = nil
    var testNotificationChatRouteDidOpen: ((UInt64) -> Void)? = nil
    @State private var replyEditorFocused = false
#if DEBUG
    @State private var didApplyPresentationTestFixture = false
#endif

    init(store: LivePresentationStore,
         samples: SampleLibrary,
         launch: NativeAppLaunch? = nil,
         archiveDeparture: NativeAccountDeparture? = nil,
         fixtureStore: PrototypeStore? = nil,
         testNotificationNavigation: NativeInboxNavigation? = nil,
         testNotificationRouter: NativeNotificationRouter? = nil,
         testNotificationChatRouteDidOpen: ((UInt64) -> Void)? = nil) {
        self.store = store
        self.samples = samples
        self.launch = launch
        self.archiveDeparture = archiveDeparture
        self.fixtureStore = fixtureStore
        self.testNotificationNavigation = testNotificationNavigation
        self.testNotificationRouter = testNotificationRouter
        self.testNotificationChatRouteDidOpen = testNotificationChatRouteDidOpen
    }

#if DEBUG
    private var recoveryStatusFixture: String? {
        ProcessInfo.processInfo.arguments.contains("--harklight-test-recovery-status")
            ? "Could not verify notification. Checking again while open." : nil
    }
#else
    private var recoveryStatusFixture: String? { nil }
#endif

    private var showsSampleMessages: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("--harklight-samples")
        #else
        return false
        #endif
    }

    private var inboxRefreshAction: (@MainActor () async -> Void)? {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--harklight-test-list-refresh") {
            return { await refreshListForTesting() }
        }
        #endif
        guard let launch, !store.isReadOnly, !store.isLocalExample else { return nil }
        return { await launch.refreshLive() }
    }

    #if DEBUG
    private func refreshListForTesting() async {
        store.beginRefresh()
        defer { store.endRefresh() }
        try? await Task.sleep(for: .seconds(4))
        store.connectionWarning = "The approved server could not be reached."
    }
    #endif

    var connectionWarning: String? {
        if !store.isReadOnly, !store.v2AccountPaused,
           let progress = launch?.foregroundConnectProgress, progress.outcome != .confirmed {
            return progress.userFacingMessage
        }
        return store.connectionWarning
    }

    var presentsConnectionFailure: Bool {
        guard !store.isReadOnly, !store.v2AccountPaused,
              let launch, launch.foregroundConnectDiagnostic != nil,
              let key = launch.foregroundConnectFailureKey else { return false }
        return launch.shouldPresentForegroundConnectFailure(key)
    }

    private var notificationRetryAction: (@MainActor () async -> Void)? {
        guard let launch else { return nil }
        return { await launch.retryPendingNotification() }
    }

    var body: some View {
        let failureKey = launch?.foregroundConnectFailureKey
        let diagnostic = launch?.foregroundConnectDiagnostic
        let failureAlertPresented = Binding<Bool>(
            get: { presentsConnectionFailure && !replyEditorFocused },
            set: { isPresented in
                guard !isPresented, let launch, let failureKey else { return }
                launch.dismissForegroundConnectFailure(failureKey)
            })
        if store.companyMessagesHidden {
            CompanyAccountLockedContent(store: store, launch: launch, archiveDeparture: archiveDeparture)
        } else if let loadError = fixtureStore?.loadError {
            ContentUnavailableView(loadError, systemImage: "exclamationmark.triangle")
        } else {
            HarklightInbox(
                requests: store.inboxRows,
                requestsBuild: store.inboxRowsBuild,
                showsBasicOrderMarker: store.presentation.showsBasicOrderMarker,
                samples: samples, selectRequest: { store.selectRequest($0) },
                markSeenRequest: { key, revision in markSeen(key, requestRevision: revision) },
                markNoCommentRequest: { key, revision in
                    store.submitNoCommentFromUser(key, requestRevision: revision)
                },
                requestDetail: { key, context in
                    if let request = store.request(for: key) {
                        let row = store.inboxRow(for: key)
                        let showsLegacyProgressSeen = !store.usesAcknowledgement
                        Group {
                            if store.progressInboxEnabled, request.usesProgressControls,
                               let progress = request.messageProgress,
                               !request.isResolved, row?.isRetracted != true {
                                ProgressMessageDetail(request: request, progress: progress, store: store,
                                    context: context,
                                    itemID: store.isLocalExample ? nil : key.messageID,
                                    // A seen item carries no mark: only sending and failed show.
                                    seenMark: showsLegacyProgressSeen && row?.seenSubmissionMark != .sent
                                        ? row?.seenSubmissionMark : nil,
                                    onSeen: showsLegacyProgressSeen && row?.progressSeenAction != nil
                                        ? { store.markProgressSeen(key, requestRevision: request.requestRevision) }
                                        : nil,
                                    onRetrySeen: showsLegacyProgressSeen && row?.canRetrySeen == true
                                        ? { _ = store.retrySeen(key, requestRevision: request.requestRevision) }
                                        : nil,
                                    onDismiss: row?.canDismissProgress == true
                                        ? { store.dismissProgressFromUser(key, revision: request.requestRevision) } : nil,
                                    progressUpdatedAt: row?.progressUpdatedAt,
                                    progressNextUpdateDueAt: row?.progressNextUpdateDueAt)
                            } else {
                                LiveRequestDetail(request: request, store: store, context: context,
                                    fixtureStore: fixtureStore)
                            }
                        }
                        .task(id: key) {
                            guard !context.isSupersedesTarget, row?.canMarkViewed == true else { return }
                            store.markViewed(key, requestRevision: request.requestRevision)
                        }
                    } else {
                        ContentUnavailableView("Request unavailable", systemImage: "questionmark.folder")
                    }
                },
                settingsContent: LiveInboxSettings(store: store, launch: launch,
                                                      archiveDeparture: archiveDeparture,
                                                      connectionStatus: connectionWarning),
                warnings: [launch?.notificationNavigationMessage, connectionWarning,
                           store.observationError, store.notificationWarning,
                           store.pushRegistrationWarning, store.unresolvedSendWarning, store.importanceMarkWarning,
                           launch?.archiveCatalogWarning,
                           launch?.disconnectedAccount?.removed == true ? nil : launch?.disconnectMessage,
                           fixtureStore?.persistenceError,
                           recoveryStatusFixture]
                    .compactMap { $0 },
                isRefreshing: store.isRefreshing,
                conversationStore: store,
                diagnostics: launch?.diagnostics,
                refreshInbox: inboxRefreshAction,
                retryNotification: notificationRetryAction,
                cancelPendingNotification: { launch?.cancelPendingNotification() },
                showsLocalExamples: showsSampleMessages && !store.isReadOnly,
                notificationNavigation: testNotificationNavigation ??
                    (store.isReadOnly ? nil : launch?.notificationNavigation),
                notificationRouteDidApply: { serial in
                    launch?.notificationRouteWasApplied(serial: serial)
                },
                notificationChatRouteDidOpen: { serial in
                    if let testNotificationChatRouteDidOpen {
                        testNotificationChatRouteDidOpen(serial)
                    } else {
                        launch?.notificationChatRouteWasOpened(serial: serial)
                    }
                },
                userOpenedMessage: { launch?.userOpenedMessage() },
                testNotificationRouter: testNotificationRouter,
                firstAgentLaunch: store.isReadOnly || store.isLocalExample ? nil : launch)
            #if DEBUG
            .overlay(alignment: .top) {
                if let refresh = store.refreshCompletedThreadFixture {
                    Button("Refresh thread fixture") {
                        do {
                            try refresh()
                            store.refreshCompletedThreadFixture = nil
                        } catch {
                            store.connectionWarning = "The thread fixture could not refresh."
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("replied-thread-fixture-refresh")
                }
            }
            #endif
            .environment(\.errorLogModel, launch?.errorLogModel)
            .alert("Connection needs attention", isPresented: failureAlertPresented,
                   presenting: diagnostic) { diagnostic in
                Button("Copy details") {
                    UIPasteboard.general.string = diagnostic.shareText
                    if let launch, let failureKey {
                        launch.dismissForegroundConnectFailure(failureKey)
                    }
                }
                Button("Dismiss", role: .cancel) {
                    if let launch, let failureKey {
                        launch.dismissForegroundConnectFailure(failureKey)
                    }
                }
            } message: { diagnostic in
                Text(diagnostic.progress.userFacingMessage)
            }
            .alert("Couldn't show message", isPresented: Binding(
                get: { !store.isReadOnly && launch?.pushedViewUnavailableMessage != nil },
                set: { if !$0 { launch?.dismissPushedViewUnavailableMessage() } }
            )) {
                Button("OK", role: .cancel) { launch?.dismissPushedViewUnavailableMessage() }
            } message: {
                Text(launch?.pushedViewUnavailableMessage ?? "")
            }
            .onChange(of: store.presentation.revision) { _, _ in
                fixtureStore?.refreshFromDurableStore()
            }
            .onChange(of: store.isReadOnly, initial: true) { _, readOnly in
                NativeFocusReporter.shared.setReportsVisiblePresentation(!readOnly)
                if !readOnly, let launch {
                    NativePushedViewCoordinator.shared.setApplyHandler { show in
                        await launch.applyPushedView(show)
                    }
                } else {
                    NativePushedViewCoordinator.shared.setApplyHandler(nil)
                }
            }
            .onChange(of: scenePhase) { _, phase in
                NativeFocusReporter.shared.scenePhaseChanged(phase)
                NativePushedViewCoordinator.shared.scenePhaseChanged(phase)
                if phase == .active {
                    refreshRetractionVisibilityForSceneActivation()
                    store.refreshChatClosing()
                }
                if phase == .background { store.flushPendingDrafts() }
            }
            .onPreferenceChange(ReplyEditorFocusKey.self) { isFocused in
                replyEditorFocused = isFocused
                NativePushedViewCoordinator.shared.replyEditorFocusChanged(isFocused)
            }
            .onAppear {
                NativeFocusReporter.shared.scenePhaseChanged(scenePhase)
                NativePushedViewCoordinator.shared.scenePhaseChanged(scenePhase)
                applyPresentationTestFixtureIfNeeded()
            }
            .onDisappear {
                NativePushedViewCoordinator.shared.setApplyHandler(nil)
            }
            .task(id: store.nextRetractionExpiry) {
                await store.waitForNextRetractionExpiry()
            }
            .task(id: store.nextChatCloseDeadline) {
                await store.waitForNextChatClose()
            }
        }
    }

    private func refreshRetractionVisibilityForSceneActivation() {
        store.refreshRetractionVisibility()
    }

#if DEBUG
    private func applyPresentationTestFixtureIfNeeded() {
        guard !didApplyPresentationTestFixture else { return }
        didApplyPresentationTestFixture = true
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--harklight-test-settings-diagnostics"), let launch {
            if arguments.contains("--harklight-test-recovered-refresh") {
                launch.errorLog.report(ErrorLogReport(concern: .snapshot, connectionRole: .request,
                    operation: "me", phase: "read", reason: .from(error: URLError(.notConnectedToInternet)),
                    retryable: true))
                launch.errorLog.resolve(concern: .snapshot, operation: "me")
            } else if arguments.contains("--harklight-test-profile-failure") {
                launch.errorLog.report(ErrorLogReport(concern: .snapshot, connectionRole: .request,
                    operation: "me", phase: "read", reason: .serverReason(APIErrorToken.internalError.rawValue),
                    retryable: false, httpStatus: 500))
            } else if arguments.contains("--harklight-test-live-reconnecting") {
                // The fixture log is saved across launches; start from no live-connection failure.
                for operation in ErrorLogDisplay.liveConnectionOperations {
                    launch.errorLog.resolve(concern: .sync, operation: operation)
                }
                // A push for another saved account is logged but is not a live-updates failure.
                launch.errorLog.report(ErrorLogReport(concern: .sync, connectionRole: .request,
                    operation: "push_wake", phase: "match", reason: .app("push_identity_mismatch"),
                    initiator: .unknown, retryable: false))
                if !arguments.contains("--harklight-test-push-mismatch-only") {
                    for _ in 0..<2 {
                        launch.errorLog.report(ErrorLogReport(concern: .sync, connectionRole: .stream,
                            operation: "change_feed", phase: "stream",
                            reason: .from(error: URLError(.networkConnectionLost)),
                            initiator: .osNetwork, retryable: true))
                    }
                }
            } else {
                launch.errorLog.report(ErrorLogReport(concern: .sync, connectionRole: .stream,
                    operation: "catch_up", phase: "batch",
                    reason: .serverReason(APIErrorToken.internalError.rawValue),
                    initiator: .unknown, retryable: false, httpStatus: 500))
            }
            launch.errorLogModel.refresh()
        }
        if arguments.contains("--harklight-test-refreshing") {
            store.beginRefresh()
        }
        if arguments.contains("--harklight-test-connection-warning") {
            store.connectionWarning = "The approved server could not be reached."
        }
        if arguments.contains("--harklight-test-stale-answer"),
           let current = store.presentation.requests.first {
            store.staleAnswerDialog = StaleAnswerDialog(
                operationID: UUID(), requestKey: current.key,
                submittedRevision: current.requestRevision,
                currentRevision: current.requestRevision + 1,
                title: "Updated request: \(current.title?.rawValue ?? "Message")",
                body: "The sender updated this request. Review the new details before answering.")
        }
    }
#else
    private func applyPresentationTestFixtureIfNeeded() {}
#endif

    private func markSeen(_ key: RequestKey, requestRevision: UInt64) {
        if let fixtureStore {
            guard fixtureStore.sendSelectedAnswer(for: key,
                                                   explicitCompatibilityAction: ExactText("seen")) else { return }
            try? store.refreshFromDurableStore()
        } else {
            store.submitFromUser(key, explicitCompatibilityAction: ExactText("seen"),
                                 requestRevision: requestRevision)
        }
    }
}

/// Uses the existing account Settings/switching surface while the workspace is hidden.
@MainActor
private struct CompanyAccountLockedContent: View {
    let store: LivePresentationStore
    let launch: NativeAppLaunch?
    let archiveDeparture: NativeAccountDeparture?
    @State private var showingSettings = false

    var body: some View {
        NavigationStack {
            ContentUnavailableView {
                Label("This company account is locked", systemImage: "lock")
                    .accessibilityIdentifier("company-account-locked")
            } description: {
                VStack(spacing: 12) {
                    Text("Saved messages are hidden on this device. Their local copy is kept.")
                    CompanySignInHelp(contact: store.companySignInContact)
                }
            }
            .toolbar {
                Button("Settings", systemImage: "gear") { showingSettings = true }
                    .accessibilityIdentifier("company-account-locked-settings")
            }
            .sheet(isPresented: $showingSettings) {
                LiveInboxSettings(store: store, launch: launch, archiveDeparture: archiveDeparture,
                                  connectionStatus: nil)
            }
        }
    }
}

private struct CompanySignInHelp: View {
    let contact: APICompanySignInContact

    var body: some View {
        VStack(spacing: 4) {
            if contact.isEmpty {
                Text("For sign-in help, contact your company's sign-in administrator.")
                    .accessibilityIdentifier("company-sign-in-help-fallback")
            } else {
                if let name = contact.name {
                    Text("For sign-in help, contact \(name).")
                        .accessibilityIdentifier("company-sign-in-help-name")
                } else {
                    Text("For sign-in help, contact:")
                }
                if let email = contact.email {
                    if let url = URL(string: "mailto:" + email) {
                        Link(email, destination: url)
                            .accessibilityIdentifier("company-sign-in-help-email")
                    } else {
                        Text(email).accessibilityIdentifier("company-sign-in-help-email")
                    }
                }
            }
        }
    }
}
