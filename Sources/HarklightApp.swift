import Observation
import SwiftUI
import UIKit

@main
@MainActor
struct HarklightApp: App {
    @UIApplicationDelegateAdaptor(DevelopmentPushRegistration.self) private var pushRegistration
    @Environment(\.scenePhase) private var scenePhase
    @State private var launch: NativeAppLaunch
    @State private var samples = SampleLibrary()
    @State private var releaseNotes: ReleaseNotesPresentation

    private var diagnosticsFixtureLaunch: NativeAppLaunch? {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--harklight-test-settings-diagnostics") {
            return launch
        }
        #endif
        return nil
    }

    init() {
        HarklightTypography.configureNavigationTitles()
        #if DEBUG
        ReviewPromptTestProbe.shared.resetIfEnabled()
        #endif
        let arguments = ProcessInfo.processInfo.arguments
        let launch = NativeAppLaunch(arguments: arguments)
        _launch = State(initialValue: launch)
        let isReleaseNotesUITest = ProcessInfo.processInfo.environment["HARKLIGHT_RELEASE_NOTES_UI_TEST"] == "1"
        #if DEBUG
        let isReferenceOrFixtureRun = !isReleaseNotesUITest && (arguments.contains("--reset-attention-fixture") ||
            arguments.contains("--attention-fixture") || arguments.contains("--harklight-test-fyi-list") ||
            arguments.contains("--harklight-tier-reference"))
        #else
        let isReferenceOrFixtureRun = false
        #endif
        let defaults: UserDefaults
        let releaseNotesTestSuite = ProcessInfo.processInfo.environment["HARKLIGHT_RELEASE_NOTES_UI_TEST_SUITE"]
        if isReleaseNotesUITest,
           let uiTestDefaults = UserDefaults(suiteName: releaseNotesTestSuite ?? "HarklightReleaseNotesUITests") {
            if releaseNotesTestSuite == nil {
                uiTestDefaults.removePersistentDomain(forName: "HarklightReleaseNotesUITests")
            }
            defaults = uiTestDefaults
        } else {
            defaults = .standard
        }
        let currentBuildIdentifier = isReferenceOrFixtureRun
            ? nil
            : HarklightReleaseNotes.currentBuildIdentifier()
        _releaseNotes = State(initialValue: ReleaseNotesPresentation(
            currentBuildIdentifier: currentBuildIdentifier,
            hasPriorAppState: isReleaseNotesUITest
                ? ProcessInfo.processInfo.environment["HARKLIGHT_RELEASE_NOTES_UI_TEST_FRESH_INSTALL"] != "1"
                : launch.hasPriorAppState,
            entries: HarklightReleaseNotes.numberedEntries(
                currentBuildIdentifier: currentBuildIdentifier),
            defaults: defaults))
    }


    /// UI acceptance screenshots can exercise both values consumed by SwiftUI
    /// without changing the simulator's system accessibility setting.
    private var acceptanceReduceMotionOverride: Bool? {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--harklight-test-reduce-motion-on") { return true }
        if arguments.contains("--harklight-test-reduce-motion-off") { return false }
        #endif
        return nil
    }

    #if DEBUG
    private var messageKindAcceptanceColorScheme: ColorScheme? {
        guard ProcessInfo.processInfo.arguments.contains("--harklight-message-kind-acceptance") else { return nil }
        switch ProcessInfo.processInfo.environment["HARKLIGHT_MESSAGE_KIND_TEST_APPEARANCE"] {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }
    #endif

    private var showsTierReference: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("--harklight-tier-reference")
        #else
        return false
        #endif
    }

    private var loadsSampleMessages: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("--harklight-samples")
        #else
        return false
        #endif
    }

    private var listMotionFixture: AnyView? {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--harklight-test-list-motion") {
            return AnyView(InboxListMotionTestFixture())
        }
        #endif
        return nil
    }

    var body: some Scene {
        WindowGroup {
            @Bindable var releaseNotes = self.releaseNotes
            Group {
                if let listMotionFixture {
                    listMotionFixture
                } else if showsTierReference {
                    InboxTierReferenceScreen()
                } else {
                    AppRouteContent(launch: launch, samples: samples,
                                    diagnosticsFixtureLaunch: diagnosticsFixtureLaunch)
                }
            }
            // Every screen sits on the design's page and takes its amber accent,
            // including loading, empty and recovery states that have no drawing.
            .background { Rectangle().fill(.hkBackground).ignoresSafeArea() }
            .modifier(HarklightAccentTint())
            .modifier(AcceptanceReduceMotionOverride(isEnabled: acceptanceReduceMotionOverride))
            #if DEBUG
            .preferredColorScheme(messageKindAcceptanceColorScheme)
            #endif
            .modifier(WorkspaceViewportTestChrome())
            .task {
                if loadsSampleMessages { samples.populate() }
            }
            .task(id: launch.accountOpenRetryID) {
                guard launch.accountOpenRetryID != nil else { return }
                await launch.retryAccountOpening()
            }
            .task {
                await launch.restoreInstallation()
                await launch.handleNotification()
            }
            .background {
                InboxIconBadgeSync(launch: launch, samples: samples,
                                   loadsSampleMessages: loadsSampleMessages)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
                Task { await launch.retryStoredInstallationIfNeeded() }
            }
            .onChange(of: launch.notificationRouter.pendingV2Tap) { _, payload in
                if payload != nil { Task { await launch.handleNotification() } }
            }
            .modifier(HostedSignInLinkHandler(launch: launch))
            .onOpenURL { url in
                guard NativeMessageDeepLink.recognizes(url) || (url.scheme == "harklight" && url.host == "join") else {
                    return
                }
                Task { await launch.receiveInvitation(url) }
            }
#if DEBUG && targetEnvironment(simulator)
            .overlay {
                if SignupBrowserFixtureTransport.canaryEnabled {
                    SignupBrowserFixtureCanary()
                }
            }
#endif
            .task(id: scenePhase) {
                NativeRelayLifecycle.shared.v2FocusScenePhaseChanged(scenePhase)
                NativeRelayLifecycle.shared.sceneActivityChanged(isActive: scenePhase == .active)
                launch.guidedJoin.invalidateApprovalObservation()
                guard scenePhase == .active else { return }
                var isActivationRefresh = true
                while !Task.isCancelled {
                    await launch.retryStoredInstallationIfNeeded()
                    if isActivationRefresh {
                        await launch.refreshForForegroundActivation()
                        isActivationRefresh = false
                    } else if NativeRelayLifecycle.shared.shouldPollV2PausedAccount {
                        await launch.refreshLive()
                    }
                    await launch.guidedJoin.retryAutomaticallyIfNeeded()
                    try? await Task.sleep(for: .seconds(15))
                }
            }
            .sheet(isPresented: $releaseNotes.isShowingCurrentRelease) {
                if !releaseNotes.notesToShow.isEmpty {
                    ReleaseNotesSheet(notes: releaseNotes.notesToShow,
                                      hiddenCount: releaseNotes.hiddenHighlightCount)
                        .harklightSheetSurface()
                }
            }
            .environment(launch)
        }
    }


}

/// Keeps the app icon badge in step with the Inbox. It is its own view so
/// that only it re-runs when the Inbox rows change, not the whole app body.
private struct InboxIconBadgeSync: View {
    let launch: NativeAppLaunch
    let samples: SampleLibrary
    let loadsSampleMessages: Bool

    /// The account Inbox drives the icon badge even while an archive is open;
    /// a whole-app local example badges its own inbox. No inbox means no badge.
    private var count: Int {
        if let store = launch.inboxPresentation {
            return InboxBadge.count(requests: store.inboxRows, samples: samples,
                                    showsLocalExamples: loadsSampleMessages && !store.isReadOnly)
        }
        if case let .fixture(fixture) = launch.state, let store = fixture.presentationStore {
            return InboxBadge.count(requests: store.inboxRows, samples: samples,
                                    showsLocalExamples: loadsSampleMessages && !store.isReadOnly)
        }
        return 0
    }

    var body: some View {
        let badge = count
        Color.clear
            .accessibilityHidden(true)
            .task(id: badge) {
                await NativeIconBadge.system.apply(badge)
            }
    }
}

private struct AcceptanceReduceMotionOverride: ViewModifier {
    let isEnabled: Bool?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let isEnabled {
            content.environment(\.harklightReduceMotionOverride, isEnabled)
        } else {
            content
        }
    }
}

@MainActor
private struct DisconnectedAccountRecoveryView: View {
    let launch: NativeAppLaunch

    var body: some View {
        ContentUnavailableView {
            Label("Saved messages are unavailable", systemImage: "exclamationmark.triangle")
        } description: {
            Text(launch.disconnectMessage ?? "The disconnected account’s local messages could not be opened. The original account identity is retained.")
        } actions: {
            if launch.disconnectedAccount?.removed == true {
                Button("Connect with an invitation") { launch.beginReconnect() }
                    .buttonStyle(.borderedProminent)
                    .tint(HarklightColor(token: .inverse))
            }
            if !launch.unconfirmedAccountDepartures.isEmpty {
                ForEach(launch.unconfirmedAccountDepartures, id: \.archiveID) { departure in
                    UnconfirmedAccountRemovalNotice(launch: launch, departure: departure)
                }
            } else if launch.disconnectedAccount?.removed != true {
                Button("Retry removal") { Task { await launch.retryDisconnectRemoval() } }
                    .buttonStyle(.borderedProminent)
                    .tint(HarklightColor(token: .inverse))
                    .disabled(launch.disconnectedAccount.map { launch.isDisconnectBusy(for: $0) } ?? false)
            }
        }
    }
}

@MainActor
private struct AccountOpenRecoveryView: View {
    let launch: NativeAppLaunch

    var body: some View {
        ContentUnavailableView {
            Label("Your account could not be opened", systemImage: "exclamationmark.triangle")
        } description: {
            Text("Your signed-in account is still saved on this device. Try opening it again.")
        } actions: {
            Button("Try again") { launch.requestAccountOpeningRetry() }
                .buttonStyle(.borderedProminent)
        }
    }
}

@MainActor
private struct AppRouteContent: View {
    let launch: NativeAppLaunch
    let samples: SampleLibrary
    let diagnosticsFixtureLaunch: NativeAppLaunch?

    var body: some View {
        content.alert("Could not open link or notification", isPresented: Binding(
            get: { launch.route != .inbox && launch.route != .archive && launch.route != .restoring &&
                launch.notificationNavigationMessage != nil },
            set: { if !$0 { launch.dismissNotificationNavigationMessage() } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(launch.notificationNavigationMessage ?? "")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch launch.route {
        case .restoring:
            VStack(spacing: 16) {
                ProgressView(launch.waitingForStoredAccount ? "Reconnecting…" : "Opening Harklight…")
                if launch.waitingForStoredAccount {
                    Button("Retry") { launch.requestAccountOpeningRetry() }
                }
            }
        case .signIn:
            NativeSharedSignInView(launch: launch)
        case .enrolment:
            NativeEnrollmentView(launch: launch)
        case .archive:
            if let store = launch.selectedArchivedPresentation ?? launch.disconnectedArchive {
                LiveContentView(store: store, samples: samples, launch: launch,
                                archiveDeparture: launch.displayedArchiveDeparture)
            }
        case .inbox:
            if let store = launch.inboxPresentation {
                if NativeRelayLifecycle.shared.requiresAppUpdate(for: store.notificationContext),
                   let account = launch.activeEnrollmentRecord {
                    AccountAppUpdateScreen(accountName: account.accountTitle(among: launch.signedInAccounts),
                                           store: store, launch: launch)
                } else {
                    LiveContentView(store: store, samples: samples, launch: launch,
                                    archiveDeparture: launch.displayedArchiveDeparture)
                }
            } else if case let .fixture(store) = launch.state,
                      let presentation = store.presentationStore {
                LiveContentView(store: presentation, samples: samples,
                                launch: diagnosticsFixtureLaunch, fixtureStore: store)
            }
        case .recovery:
            if case let .fixture(store) = launch.state {
                ContentUnavailableView(
                    store.loadError ?? "The local example could not be opened.",
                    systemImage: "exclamationmark.triangle")
            } else if launch.accountOpenFailed {
                AccountOpenRecoveryView(launch: launch)
            } else {
                DisconnectedAccountRecoveryView(launch: launch)
            }
        }
    }
}
