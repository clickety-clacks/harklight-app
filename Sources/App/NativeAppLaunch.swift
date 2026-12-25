import AttentionDomain
import HarklightNativeRelay
import Foundation
import CryptoKit
import Observation
import SafariServices
import Security
import UIKit
import UserNotifications

#if DEBUG && targetEnvironment(simulator)
@MainActor
private final class NativeCompanySignInReceipt {
    let origin: URL
    let result: NativeSignInAPI.Result
    var initiatingGeneration: UUID?

    init(origin: URL, result: NativeSignInAPI.Result) {
        self.origin = origin
        self.result = result
    }
}

private enum NativeCompanySignInReceiptContext {
    @TaskLocal static var receipt: NativeCompanySignInReceipt?
}
#endif

struct NativeFirstAgentScope: Equatable {
    let context: ProfileContext
    let attempt: UUID
}

/// Material supplied only after an enrollment owner has verified the server's
/// approved person/device record. This consumer never infers it from a push or
/// from the bundled fictional fixture.
struct NativeInstallationMaterial {
    let context: ProfileContext
    let deviceURL: URL
    let keychainIdentity: SecIdentity
    let trustedRootDER: Data
}

/// In-memory presentation identity for one failed foreground attempt. The
/// profile identity keeps a dismissal from leaking across accounts; the
/// attempt ID lets a later failure surface normally.
struct NativeForegroundConnectFailureKey: Equatable, Hashable {
    let profileAuthority: String
    let personID: String
    let deviceID: String
    let attemptID: UUID

    init?(record: NativeEnrollmentRecord, progress: NativeForegroundConnectProgress) {
        guard progress.outcome == .incomplete || progress.outcome == .timedOut,
              let attemptID = progress.attemptID,
              let personID = record.personID else { return nil }
        profileAuthority = record.profileAuthority
        self.personID = personID
        deviceID = record.deviceID
        self.attemptID = attemptID
    }
}

/// The root destination is decided once in the launch model.
enum AppRoute: Equatable {
    case restoring, signIn, enrolment, inbox, archive, recovery

    struct Input {
        enum State: Equatable { case enrollmentRequired, reenrolmentRequired, fixture, live, disconnected }
        var state: State
        var isRestoring = false
        var isOpeningAccount = false
        var accountOpenFailed = false
        var waitingForStoredAccount = false
        var hasSelectedArchive = false
        var showsEnrollment = false
        var hasJoinProgress = false
        var hasDisconnectedArchive = false
        var hasInbox = false
        var fixtureCanOpen = false
    }

    static func resolve(_ input: Input) -> AppRoute {
        if input.isOpeningAccount && !input.hasInbox { return .restoring }
        if input.isRestoring && !input.hasInbox && !input.hasSelectedArchive &&
            !input.hasDisconnectedArchive && !input.hasJoinProgress { return .restoring }
        if input.waitingForStoredAccount && !input.hasInbox { return .restoring }
        if input.accountOpenFailed { return .recovery }
        if input.state == .reenrolmentRequired { return .signIn }
        if input.hasSelectedArchive { return .archive }
        if input.showsEnrollment { return .enrolment }
        if input.hasDisconnectedArchive { return .archive }
        if input.hasInbox { return .inbox }
        switch input.state {
        case .enrollmentRequired, .reenrolmentRequired: return .signIn
        case .fixture: return input.fixtureCanOpen ? .inbox : .recovery
        case .live, .disconnected: return .recovery
        }
    }
}

@MainActor
@Observable
final class NativeAppLaunch {
    enum State {
        case enrollmentRequired
        case reenrolmentRequired(NativeEnrollmentRecord)
        case fixture(PrototypeStore)
        case live(LivePresentationStore)
        case disconnected(LivePresentationStore?)
    }

    /// Whether the join flow currently owns the root screen.
    var showsEnrollment: Bool {
        guidedJoin.isShowing &&
            (activeEnrollmentRecord != nil || guidedJoin.screen != .welcome)
    }

    private(set) var accountOpenRetryID: UUID?
    private(set) var route: AppRoute = .restoring
    private(set) var isOpeningAccount = false { didSet { updateRoute() } }
    private(set) var accountOpenFailed = false { didSet { updateRoute() } }
    private(set) var state: State { didSet { updateRoute() } }
    private(set) var enrollmentMessage: String?
    private(set) var revokedRecoveryText: [ExactText] = []
    @ObservationIgnored private var stagedRevokedText: [ExactText] = []
    private(set) var foregroundConnectProgress: NativeForegroundConnectProgress?
    private(set) var foregroundConnectDiagnostic: NativeForegroundConnectDiagnostic?
    @ObservationIgnored private var migratingSession = false
    @ObservationIgnored private var signingOutSession = false
    @ObservationIgnored private var deletingLocalAccount = false
    private(set) var activeEnrollmentRecord: NativeEnrollmentRecord? { didSet { updateRoute() } }
    /// Changes when an account is named, so views reading saved accounts refresh.
    private(set) var accountNamesRevision = 0
    private(set) var disconnectedAccount: NativeAccountDeparture? { didSet { updateRoute() } }
    private(set) var disconnectedArchive: LivePresentationStore? { didSet { updateRoute() } }
#if DEBUG
    /// A seeded failed-submission UI-test launch. It has no installation, so it
    /// skips installation restore and relay refresh: no keychain, enrollment,
    /// departure or connection is read or started.
    @ObservationIgnored private var isIsolatedRelayTestSeed = false
#endif
    private(set) var archivedAccountDepartures: [NativeAccountDeparture] = []
    private(set) var unconfirmedAccountDepartures: [NativeAccountDeparture] = []
    private(set) var disconnectRemovalMessages: [String: String] = [:]
    private(set) var selectedArchivedAccount: NativeAccountDeparture? { didSet { updateRoute() } }
    private(set) var selectedArchivedPresentation: LivePresentationStore? { didSet { updateRoute() } }
    private(set) var archiveCatalogWarning: String?
    private(set) var isShowingDisconnectedArchive = false { didSet { updateRoute() } }
    private(set) var disconnectMessage: String?
    private var disconnectRemovalBusyIDs: Set<String> = []
    let hasPriorAppState: Bool
    let guidedJoin: NativeGuidedJoinCoordinator
    let diagnostics: NativeClientDiagnosticJournal
    /// Durable, redacted failure records that no component can clear.
    private let legacyErrorLog: ErrorLogStore
    private let legacyErrorLogModel: ErrorLogModel
    private var v2ErrorLog: (store: ErrorLogStore, model: ErrorLogModel)?
    var errorLog: ErrorLogStore { v2ErrorLog?.store ?? legacyErrorLog }
    var errorLogModel: ErrorLogModel { v2ErrorLog?.model ?? legacyErrorLogModel }
    let notificationRouter: NativeNotificationRouter
    @ObservationIgnored private var notificationNavigationSerial: UInt64 = 0
    private(set) var notificationNavigation: NativeInboxNavigation?
    private(set) var notificationNavigationMessage: String?
    private(set) var pushedViewUnavailableMessage: String?
    @ObservationIgnored private weak var pushedSafariSheet: PushedSafariSheet?
    private enum PushedSafariAction {
        case open(URL)
        case dismiss(CheckedContinuation<Bool, Never>)
    }
    @ObservationIgnored private var pendingPushedSafariAction: PushedSafariAction?
    @ObservationIgnored private var pushedSafariIsTransitioning = false
    @ObservationIgnored private var notificationSynchronized = false
    @ObservationIgnored private var handledNotificationSerial: UInt64?
    @ObservationIgnored private var pendingMessageDeepLinkIssuedKey: RequestKey?
    @ObservationIgnored private var pendingMessageDeepLink: NativeMessageDeepLink?
    @ObservationIgnored private var pendingMessageDeepLinkProfile: ProfileIdentity?
    @ObservationIgnored private var isSwitchingForMessageLink = false
    @ObservationIgnored private var pendingNotificationRetry: (id: UUID, payload: JSONValue, lifecycle: NativeRelayLifecycle)?
    private(set) var didFinishRestoring = false { didSet { updateRoute() } }
    @ObservationIgnored private var foregroundActivationPushCheckPending = false
    @ObservationIgnored private let refreshOperation: @MainActor (Bool) async -> NativeRelayRefreshResult

    private var dismissedForegroundConnectFailure: NativeForegroundConnectFailureKey?

    @ObservationIgnored private let enrollment: NativeEnrollmentStore
    @ObservationIgnored private let guidedJoinStore: NativeGuidedJoinStore
    @ObservationIgnored private let notifications = NativeNotificationPermission.system
    @ObservationIgnored private var didRestore = false
    /// The saved account is intact, but its Keychain credential or local
    /// store cannot be read yet, as happens while the phone is locked.
    private(set) var waitingForStoredAccount = false { didSet { updateRoute() } }
    /// Whether the restore attempt in progress found the account unreadable.
    @ObservationIgnored private var storedAccountIsUnreadable = false
    @ObservationIgnored private var activationGeneration = UUID()
    private var handledFirstAgentAccounts: Set<ProfileIdentity> = []
    @ObservationIgnored private var pendingFirstAgentActions: [ProfileIdentity: NativeFirstAgentAction] = [:]
    @ObservationIgnored private var firstAgentWritesInFlight: Set<UUID> = []
    @ObservationIgnored private let archivedPersistence: @MainActor () throws -> any PendingActionPersistence
    @ObservationIgnored private let accountPersistence: @Sendable () throws -> any PendingActionPersistence
    @ObservationIgnored private let departureLifecycle: NativeRelayLifecycle
    /// Opens the connection used to sign in at a server, with an optional session bearer.
    @ObservationIgnored private let signInTransport: (_ origin: URL, _ bearer: String?) throws -> any ClientAPITransport

    init(arguments: [String] = ProcessInfo.processInfo.arguments,
         enrollmentStore: NativeEnrollmentStore? = nil,
         joinStore suppliedJoinStore: NativeGuidedJoinStore? = nil,
         initialState: State? = nil,
         initialEnrollmentRecord: NativeEnrollmentRecord? = nil,
         initialArchivedDepartures: [NativeAccountDeparture] = [],
         notificationRouter: NativeNotificationRouter = .shared,
         refreshOperation: @escaping @MainActor (Bool) async -> NativeRelayRefreshResult = { checkBlockedPush in
             await NativeRelayLifecycle.shared.refreshResultFromTrustedRelay(
                checkBlockedPush: checkBlockedPush)
         },
         errorLog suppliedErrorLog: ErrorLogStore? = nil,
         departureLifecycle: NativeRelayLifecycle = .shared,
         accountPersistence: @escaping @Sendable () throws -> any PendingActionPersistence = {
             try FilePendingActionPersistence.applicationSupport()
         },
         archivedPersistence: @escaping @MainActor () throws -> any PendingActionPersistence = {
             try FilePendingActionPersistence.applicationSupport()
         },
         signInTransport: @escaping (URL, String?) throws -> any ClientAPITransport = {
             try HTTPSClientAPITransport(origin: $0, bearer: $1)
         }) {
        #if DEBUG
        let failureSeed = SubmissionFailureTestSeed.requestedKind(in: arguments)
        let fyiSeed = arguments.contains("--harklight-test-fyi-list")
        let fixture = failureSeed != nil || fyiSeed ||
            arguments.contains("--reset-attention-fixture") || arguments.contains("--attention-fixture")
        #else
        let fixture = false
        #endif
        #if DEBUG
        let signInTestNamespace = arguments.contains("--harklight-test-real-sign-in")
            ? ProcessInfo.processInfo.environment["HARKLIGHT_SIGN_IN_TEST_NAMESPACE"] : nil
        #else
        let signInTestNamespace: String? = nil
        #endif
        let enrollment = enrollmentStore ?? signInTestNamespace.map { NativeEnrollmentStore(service: $0) }
            ?? NativeEnrollmentStore()
        let joinStore = suppliedJoinStore ?? signInTestNamespace.map { NativeGuidedJoinStore(namespace: $0) }
            ?? NativeGuidedJoinStore()
        self.enrollment = enrollment
        self.archivedPersistence = archivedPersistence
        #if DEBUG
        self.accountPersistence = arguments.contains("--harklight-test-unreadable-store-at-launch")
            ? Self.unreadableAtLaunch(accountPersistence) : accountPersistence
        #else
        self.accountPersistence = accountPersistence
        #endif
        self.departureLifecycle = departureLifecycle
        self.signInTransport = signInTransport
        guidedJoinStore = joinStore
        hasPriorAppState = fixture ? false : NativeInstallationHistory.hasPriorAppState(
            enrollment: enrollment, guidedJoin: joinStore)
        let diagnostics = NativeClientDiagnosticJournal()
        self.diagnostics = diagnostics
        let errorLog = suppliedErrorLog ?? ErrorLogStore(
            fileURL: ErrorLogStore.defaultFileURL(), build: Self.errorLogBuild())
        legacyErrorLog = errorLog
        legacyErrorLogModel = ErrorLogModel(store: errorLog)
        self.notificationRouter = notificationRouter
        self.refreshOperation = refreshOperation
        didFinishRestoring = initialState != nil || fixture
        activeEnrollmentRecord = initialEnrollmentRecord
        archivedAccountDepartures = initialArchivedDepartures
        unconfirmedAccountDepartures = fixture ? [] : ((try? joinStore.unconfirmedDepartures()) ?? [])
        let savedDeparture = fixture ? nil : (try? joinStore.departure())
        let standaloneDeparture = savedDeparture.flatMap {
            $0.replacement == nil && ($0.removed || $0.v2SignOut != true) ? $0 : nil
        }
        disconnectedAccount = standaloneDeparture
        guidedJoin = NativeGuidedJoinCoordinator(store: joinStore,
                                                 deviceName: UIDevice.current.name,
                                                 isShowing: !fixture && standaloneDeparture == nil,
                                                 diagnostics: diagnostics)
        if let initialState {
            state = initialState
        } else if fixture {
            #if DEBUG
            if let failureSeed, let seeded = try? SubmissionFailureTestSeed.makeStore(failureSeed) {
                state = .live(seeded)
                isIsolatedRelayTestSeed = true
                switch failureSeed {
                case .seenAvailable, .seenPending, .seenConfirmed, .seenFailed:
                    if let row = seeded.inboxRows.first(where: { $0.key.messageID == ExactText("status-seen-01") }) {
                        notificationNavigation = NativeInboxNavigation(serial: 1, request: row.key,
                                                                       showsMessageOnly: true)
                    }
                default: break
                }
            } else if fyiSeed, let scenario = arguments.lazy.compactMap(InboxSortTestScenario.init(rawValue:)).first,
                      let seeded = try? Self.makeInboxSortReviewTestStore(scenario) {
                state = .live(seeded)
                isIsolatedRelayTestSeed = true
            } else if fyiSeed, let seeded = try? Self.makeFYITestStore(
                includeProgress: arguments.contains("--harklight-test-fyi-finished-progress") ||
                    arguments.contains("--harklight-test-fyi-ended-progress") ||
                    arguments.contains("--harklight-test-fyi-running-progress"),
                progressPercent: arguments.contains("--harklight-test-fyi-running-progress") ? 40 : 100,
                progressTerminal: arguments.contains("--harklight-test-fyi-ended-progress")
                    ? #"{"state":"expired","at_ms":1700000003000}"# : "",
                messageKindFixture: arguments.contains("--harklight-test-fyi-message-kinds")
                    ? (arguments.contains("--harklight-test-fyi-progress-success") ? .success : .blocker)
                    : nil,
                gardenSeen: arguments.contains("--harklight-test-fyi-garden-seen") ||
                    arguments.contains("--harklight-test-fyi-plain-seen"),
                museumSeen: arguments.contains("--harklight-test-fyi-plain-seen"),
                includeBulk: arguments.contains("--harklight-test-fyi-bulk"),
                repliedFixture: arguments.contains("--harklight-test-fyi-tab-switch"),
                includeBulkReplied: arguments.contains("--harklight-test-fyi-bulk-replied"),
                includeInboxSortRows: arguments.contains("--harklight-test-inbox-sort"),
                typingLoad: arguments.contains("--harklight-test-typing-load"),
                digestCompression: arguments.contains("--harklight-test-digest-compression"),
                acknowledgesFYIs: arguments.contains("--harklight-test-fyi-acknowledgement") ||
                    arguments.contains("--harklight-test-fyi-threads"),
                threadGroups: arguments.contains("--harklight-test-fyi-threads")) {
                if arguments.contains("--harklight-test-reset-digest-compression") {
                    UserDefaults.standard.removeObject(forKey: FYIList.compressionPreferenceKey)
                }
                seeded.rejectFYIOpenInUITest = arguments.contains("--harklight-test-fyi-seen-refusal")
                state = .live(seeded)
                isIsolatedRelayTestSeed = true
            } else {
                state = .fixture(PrototypeStore.loadFromBundle())
            }
            #else
            state = .fixture(PrototypeStore.loadFromBundle())
            #endif
        } else if let standaloneDeparture {
            state = .disconnected(nil)
        } else {
            state = .enrollmentRequired
        }
        guidedJoin.departureRecordsDidChange = { [weak self] in
            self?.refreshArchivedAccounts()
        }
        guidedJoin.canKeepCurrentConnection = { [weak self] record in
            guard let self, case let .live(presentation) = self.state,
                  !presentation.isReadOnly, !presentation.isLocalExample,
                  let active = self.activeEnrollmentRecord,
                  active.sameNotificationProfile(as: record), active.deviceURL == record.deviceURL,
                  (try? self.guidedJoinStore.hasConfirmedRemoval(for: record)) == false else { return false }
            let lifecycle = NativeRelayLifecycle.shared
            let context = presentation.notificationContext
            return lifecycle.isActive(for: context) && !lifecycle.isPreparingV2SignOut(for: context)
        }
        guidedJoin.connectApproved = { [weak self] record in
            guard let self else { return false }
            guard let selected = try self.enrollment.load(), selected.sameNotificationProfile(as: record) else {
                throw NativeJoinError.superseded
            }
            let material = try self.enrollment.material(from: record)
            self.activeEnrollmentRecord = record
            try await self.activate(material)
            let epoch = self.activationGeneration
            let checkBlockedPush = self.takeForegroundActivationPushCheck()
            let (connect, refresh) = await NativeRelayLifecycle.shared.confirmForegroundProgress(
                for: material.context, checkBlockedPush: checkBlockedPush) { [weak self] progress in
                guard let self else { return }
                self.recordForegroundConnectProgress(
                    progress,
                    operationSnapshot: NativeRelayLifecycle.shared.foregroundOperationDiagnostics(for: material.context))
                if case let .live(presentation) = self.state {
                    presentation.connectionWarning = progress.outcome == .confirmed ? nil : progress.userFacingMessage
                }
            }
            guard self.activationGeneration == epoch else {
                if let attemptID = connect.attemptID,
                   self.foregroundConnectProgress?.attemptID == attemptID {
                    var invalidated = connect
                    invalidated.markGenerationInvalidated()
                    let operationSnapshot = self.foregroundConnectDiagnostic?.operationSnapshot ?? .unavailable
                    self.foregroundConnectProgress = invalidated
                    self.foregroundConnectDiagnostic = NativeForegroundConnectDiagnostic(
                        progress: invalidated, operationSnapshot: operationSnapshot)
                }
                self.diagnostics.record([
                    NativeClientDiagnosticEvent(area: .connection, phase: .foregroundGenerationValidation,
                        transition: .cancelled, causeCode: "foreground_generation_invalidated",
                        terminalReason: NativeDiagnosticTerminalReason.generationInvalidated,
                        attemptID: connect.attemptID, transportAttemptID: connect.transportAttemptID),
                    NativeClientDiagnosticEvent(area: .connection, phase: .foregroundCompletion,
                        transition: .cancelled, causeCode: "foreground_generation_invalidated",
                        terminalReason: NativeDiagnosticTerminalReason.generationInvalidated,
                        attemptID: connect.attemptID, transportAttemptID: connect.transportAttemptID)
                ])
                return false
            }
            let reached = connect.outcome == .confirmed
            if reached { try self.enrollment.markForegroundRelayConfirmed(for: record.deviceID) }
            if case let .live(presentation) = self.state,
               refresh.map({ NativeRelayLifecycle.shared.didRecover($0, for: material.context) }) != true {
                presentation.connectionWarning = reached ? nil : connect.userFacingMessage
            }
            return reached
        }
        guidedJoin.notificationChoice = { [weak self] enabled in
            await self?.chooseNotifications(enabled)
        }
        guidedJoin.didFailToReopenApprovedAccount = { [weak self] in
            self?.waitForStoredAccount()
        }
        guidedJoinStore.prepareV2Removal = { [weak self] record in
            guard let self else { throw NativeJoinError.superseded }
            try await self.prepareV2Removal(record)
        }
        guidedJoinStore.didConfirmV2Removal = { [weak self] record in
            guard let self, let current = self.activeEnrollmentRecord,
                  current.deviceID == record.deviceID, current.profileAuthority == record.profileAuthority,
                  NativeAuthorityBinding.samePerson(current.personID, record.personID) else {
                return
            }
            await self.departureLifecycle.deactivate()
            if self.activeEnrollmentRecord?.sameNotificationProfile(as: current) == true {
                self.closeV2ErrorLog()
            }
        }
        guidedJoin.didKeepCurrentAccount = { [weak self] record in
            guard let self else { return }
            guard case let .live(presentation) = self.state,
                  !presentation.isReadOnly, !presentation.isLocalExample,
                  self.activeEnrollmentRecord?.sameNotificationProfile(as: record) == true else { return }
            if try self.guidedJoinStore.hasConfirmedRemoval(for: record) { return }
            try await self.resumeAfterUnconfirmedV2Removal(record, presentation: presentation)
            await self.refreshLive()
        }
        guidedJoin.didRemoveCurrentAccount = { [weak self] in
            guard let self else { return }
            self.activationGeneration = UUID()
            if case let .live(previous) = self.state {
                previous.stopObserving()
            }
            self.state = .enrollmentRequired
            self.activeEnrollmentRecord = nil
            await NativeRelayLifecycle.shared.deactivate()
            self.clearForegroundConnectionDetails()
            // Replacement removal commits the old account into the archive
            // catalog before this callback. Refresh now so Settings can expose
            // it in this process without waiting for another launch.
            self.refreshArchivedAccounts()
        }
        guidedJoin.routingDidChange = { [weak self] in self?.updateRoute() }
        updateRoute()
    }

    private func updateRoute() {
        let kind: AppRoute.Input.State
        var fixtureCanOpen = false
        switch state {
        case .enrollmentRequired: kind = .enrollmentRequired
        case .reenrolmentRequired: kind = .reenrolmentRequired
        case let .fixture(store):
            kind = .fixture
            fixtureCanOpen = store.presentationStore != nil
        case .live: kind = .live
        case .disconnected: kind = .disconnected
        }
        route = AppRoute.resolve(.init(state: kind,
            isRestoring: !didFinishRestoring,
            isOpeningAccount: isOpeningAccount && guidedJoin.screen == .welcome,
            accountOpenFailed: accountOpenFailed && kind == .enrollmentRequired && guidedJoin.screen == .welcome,
            waitingForStoredAccount: waitingForStoredAccount,
            hasSelectedArchive: selectedArchivedPresentation != nil && selectedArchivedAccount != nil,
            showsEnrollment: showsEnrollment,
            hasJoinProgress: guidedJoin.isShowing && guidedJoin.screen != .welcome,
            hasDisconnectedArchive: canOpenDisconnectedArchive && isShowingDisconnectedArchive && disconnectedArchive != nil,
            hasInbox: inboxPresentation != nil,
            fixtureCanOpen: fixtureCanOpen))
    }

    func restoreInstallation() async {
        guard !didRestore else { return }
        didRestore = true
        await restoreStoredInstallation()
        didFinishRestoring = true
        await resolveMessageDeepLink(synchronized: notificationSynchronized)
    }

    private func restoreStoredInstallation() async {
        if case .fixture = state { return }
#if DEBUG
        if isIsolatedRelayTestSeed { return }
#endif
        try? guidedJoinStore.resumeArchivedDepartureCleanup()
        // A retry keeps waiting until it has opened the account or found it
        // still unreadable, so opening it never shows sign-in in between.
        storedAccountIsUnreadable = false
        defer { waitingForStoredAccount = storedAccountIsUnreadable }
        let storedRecord: NativeEnrollmentRecord?
        do { storedRecord = try enrollment.load() }
        catch NativeEnrollmentError.credentialUnavailable {
            waitForStoredAccount()
            return
        } catch {
            // Retain the existing handling for missing or invalid saved data.
            storedRecord = nil
        }
        let canOpen: Bool
        do { canOpen = try storedRecord.map(canOpenStoredCredential) ?? true }
        catch NativeEnrollmentError.credentialUnavailable {
            activeEnrollmentRecord = storedRecord
            state = .enrollmentRequired
            waitForStoredAccount()
            return
        } catch { canOpen = false }
        if let record = storedRecord, !canOpen {
            accountOpenFailed = false
            refreshArchivedAccounts()
            let archived = NativeAccountDeparture(record: record, replacement: nil, removed: true)
            let source = archivedAccountDepartures.first { $0.archiveID == archived.archiveID } ?? archived
            revokedRecoveryText = (try? recoveredUnsentText(for: source)) ?? source.stagedRevokedText ?? []
            activeEnrollmentRecord = nil
            state = .reenrolmentRequired(record)
            return
        }
        accountOpenFailed = false
        refreshArchivedAccounts()
        if let departure = try? guidedJoinStore.departure(),
           departure.replacement == nil, departure.removed || departure.v2SignOut != true {
            if departure.removed {
                try? guidedJoinStore.finishConfirmedDeparture(departure)
                if let selected = try? enrollment.load(), selected.v2Revoked != true,
                   selected.accountIdentity != departure.record.accountIdentity {
                    refreshArchivedAccounts()
                    guidedJoin.returnToDisconnectedAccount()
                    do { try await switchToSelectedAccount(selected) }
                    catch {
                        diagnostics.record(area: .connection, phase: .approvedConnection, transition: .failed,
                                           error: error)
                    }
                    await guidedJoin.restorePendingAddition()
                    return
                }
            }
            disconnectedAccount = departure
            let attempt = try? guidedJoinStore.loadAttempt()
            let active = try? enrollment.load()
            let hasNewRegistration =
                (attempt.map { $0.deviceID != departure.record.deviceID } ?? false) ||
                (active.map { $0.isApproved && $0.deviceID != departure.record.deviceID } ?? false)
            if hasNewRegistration {
                if let archive = try? makeDisconnectedPresentation(for: departure) {
                    archive.enterReadOnlyMode()
                    disconnectedArchive = archive
                    state = .disconnected(archive)
                }
                disconnectMessage = nil
                activeEnrollmentRecord = active.flatMap {
                    $0.isApproved && $0.deviceID != departure.record.deviceID ? $0 : nil
                }
                guidedJoin.restoreAfterStandaloneRemoval()
                await guidedJoin.restore()
                return
            }
            if departure.removed {
                disconnectedAccount = try? guidedJoinStore.departure() ?? departure
            }
            let archive = try? makeDisconnectedPresentation(for: departure)
            archive?.enterReadOnlyMode()
            disconnectedArchive = archive
            isShowingDisconnectedArchive = archive != nil
            if case let .live(previous) = state { previous.stopObserving() }
            activeEnrollmentRecord = nil
            state = .disconnected(archive)
            disconnectMessage = disconnectedStatusMessage(for: departure, presentation: archive)
            guidedJoin.holdForDisconnectedAccount(departure)
            await NativeRelayLifecycle.shared.deactivate()
            return
        }
        if let record = try? enrollment.load(), case .active = record.sessionMigration {
            do { try await connectSignedInSession(record) }
            catch {
                diagnostics.record(area: .connection, phase: .approvedConnection, transition: .failed, error: error)
                if case AttentionStoreError.persistence = error { waitForStoredAccount() }
            }
            await guidedJoin.restorePendingAddition()
            return
        }
        await guidedJoin.restore()
        await guidedJoin.restorePendingAddition()
    }

    /// Keychain data and the local store can be unreadable until the phone is
    /// unlocked. Keep restoration retryable instead of offering a new sign-in.
    private func waitForStoredAccount() {
        storedAccountIsUnreadable = true
        waitingForStoredAccount = true
        accountOpenFailed = false
    }

    func disconnectCurrentAccount() async {
        guard !deletingLocalAccount, case .live = state,
              let record = try? enrollment.load(), record.isApproved,
              !isDisconnectBusy(for: NativeAccountDeparture(
                record: record, replacement: nil, removed: false)) else { return }
        if case .active = record.sessionMigration {
            await signOutSession(record)
            return
        }
        disconnectMessage = nil
        do {
            try guidedJoin.prepareStandaloneRemoval(record)
            await retryDisconnectRemoval()
        } catch {
            disconnectMessage = "Harklight could not save the removal request. Nothing was sent; this account is still connected. Try again."
        }
    }

    func retryDisconnectRemoval(for requestedDeparture: NativeAccountDeparture? = nil) async {
        guard let departure = requestedDeparture ?? disconnectedAccount,
              !isDisconnectBusy(for: departure),
              canRetryUnconfirmedDisconnectRemoval(for: departure) else { return }
        let isConnectedToAnotherAccount: Bool
        let liveV2Presentation: LivePresentationStore?
        if case .live = state {
            isConnectedToAnotherAccount = activeEnrollmentRecord?.deviceID != departure.record.deviceID
        } else {
            isConnectedToAnotherAccount = false
        }
        if departure.v2SignOut == true, departure.replacement == nil,
           !isConnectedToAnotherAccount, case let .live(presentation) = state {
            liveV2Presentation = presentation
        } else {
            liveV2Presentation = nil
        }
        let isCurrentReplacementFlow = departure.replacement != nil &&
            guidedJoin.screen == .replacementConfirmation &&
            guidedJoin.currentAccount?.deviceID == departure.record.deviceID &&
            guidedJoin.invitation == departure.replacement
        disconnectRemovalBusyIDs.insert(departure.archiveID)
        defer { disconnectRemovalBusyIDs.remove(departure.archiveID) }
        disconnectMessage = nil
        if !isConnectedToAnotherAccount, case .disconnected = state {
            await NativeRelayLifecycle.shared.deactivate()
        }
        do {
            if isCurrentReplacementFlow {
                await guidedJoin.confirmReplacement()
            } else {
                try await guidedJoin.removeStandaloneAccount(departure)
            }
            refreshArchivedAccounts()
            if let liveV2Presentation, let confirmed = disconnectedAccount, confirmed.removed {
                await presentConfirmedV2Disconnect(confirmed, presentation: liveV2Presentation)
            }
            let confirmed = !unconfirmedAccountDepartures.contains { $0.archiveID == departure.archiveID }
            let account = departure.record.savedAccountName ?? "this account"
            let result = confirmed
                ? "The server confirmed removal for \(account)."
                : "The server did not confirm removal for \(account). You can retry."
            disconnectRemovalMessages[departure.archiveID] = result
            if !isConnectedToAnotherAccount && disconnectedAccount?.archiveID == departure.archiveID {
                disconnectMessage = disconnectedStatusMessage(for: disconnectedAccount ?? departure,
                                                             presentation: disconnectedStore)
            }
        } catch {
            refreshArchivedAccounts()
            if let liveV2Presentation {
                if let confirmed = disconnectedAccount, confirmed.removed {
                    await presentConfirmedV2Disconnect(confirmed, presentation: liveV2Presentation)
                    disconnectMessage = "The server confirmed removal. Local cleanup will retry when Harklight next opens."
                    return
                }
                if (try? guidedJoinStore.hasConfirmedRemoval(for: departure.record)) != true {
                    try? await resumeAfterUnconfirmedV2Removal(departure.record, presentation: liveV2Presentation)
                }
            }
            let account = departure.record.savedAccountName ?? "this account"
            let result = "The server did not confirm removal for \(account). You can retry."
            disconnectRemovalMessages[departure.archiveID] = result
            if !isConnectedToAnotherAccount && disconnectedAccount?.archiveID == departure.archiveID {
                disconnectedAccount = (try? guidedJoinStore.departure()) ?? departure
                disconnectMessage = disconnectedStatusMessage(for: disconnectedAccount ?? departure,
                                                             presentation: disconnectedStore)
            }
        }
    }

    private func presentConfirmedV2Disconnect(_ departure: NativeAccountDeparture,
                                              presentation: LivePresentationStore) async {
        guard activeEnrollmentRecord?.deviceID == departure.record.deviceID,
              case let .live(current) = state, current === presentation else { return }
        disconnectedArchive = presentation
        isShowingDisconnectedArchive = true
        presentation.enterReadOnlyMode()
        state = .disconnected(presentation)
        activeEnrollmentRecord = nil
        activationGeneration = UUID()
        guidedJoin.holdForDisconnectedAccount(departure)
        clearForegroundConnectionDetails()
        if let next = try? enrollment.load(), next.v2Revoked != true,
           next.accountIdentity != departure.record.accountIdentity {
            guidedJoin.returnToDisconnectedAccount()
            do { try await switchToSelectedAccount(next) }
            catch {
                diagnostics.record(area: .connection, phase: .approvedConnection, transition: .failed, error: error)
            }
        }
    }

    var canRetryUnconfirmedDisconnectRemoval: Bool {
        unconfirmedAccountDepartures.contains { canRetryUnconfirmedDisconnectRemoval(for: $0) }
    }

    func canRetryUnconfirmedDisconnectRemoval(for departure: NativeAccountDeparture) -> Bool {
        !departure.removed && unconfirmedAccountDepartures.contains { $0.archiveID == departure.archiveID }
    }

    var unconfirmedDisconnectWarning: String? {
        if let departure = disconnectedAccount,
           let warning = unconfirmedDisconnectWarning(for: departure) {
            return warning
        }
        return unconfirmedAccountDepartures.first.flatMap(unconfirmedDisconnectWarning(for:))
    }

    func unconfirmedDisconnectWarning(for departure: NativeAccountDeparture) -> String? {
        guard !departure.removed else { return nil }
        let account = departure.record.savedAccountName ?? "this account"
        let server = departure.record.serverDisplayName ?? departure.record.host
        return "The server, \(server), may still list this phone as registered for \(account). You can continue with another invitation and retry this removal later. Saved messages, drafts and pending answers stay with this account and will not be shown or sent through another account."
    }

    func disconnectRemovalMessage(for departure: NativeAccountDeparture) -> String? {
        disconnectRemovalMessages[departure.archiveID]
    }

    func isDisconnectBusy(for departure: NativeAccountDeparture) -> Bool {
        let replacementIsBeingRemoved = guidedJoin.busy &&
            guidedJoin.screen == .replacementConfirmation &&
            guidedJoin.currentAccount?.deviceID == departure.record.deviceID
        return disconnectRemovalBusyIDs.contains(departure.archiveID) || replacementIsBeingRemoved
    }

    func beginReconnect() {
        guard let departure = disconnectedAccount, departure.removed,
              !isDisconnectBusy(for: departure) else { return }
        guidedJoin.beginReconnect()
    }

    func cancelReconnect() {
        guard case .disconnected = state,
              disconnectedAccount.map({ !isDisconnectBusy(for: $0) }) ?? true else { return }
        guidedJoin.returnToDisconnectedAccount()
    }

    func receiveInvitation(_ url: URL) async {
        guard !deletingLocalAccount else { return }
        if NativeMessageDeepLink.recognizes(url) {
            notificationRouter.consumed()
            guard let deepLink = NativeMessageDeepLink(url: url) else {
                pendingMessageDeepLink = nil
                notificationNavigationMessage = "This message link couldn't be opened."
                return
            }
            NativePushedViewCoordinator.shared.recordOwnOpen()
            await receiveMessageDeepLink(deepLink)
            return
        }
        if case .reenrolmentRequired = state {
            guard (try? NativeJoinInvitation.decode(url)) != nil, beginV2Reenrolment() else { return }
        }
        if case .disconnected = state,
           let departure = disconnectedAccount,
           departure.replacement == nil {
            guidedJoin.beginReconnect()
        }
        notificationNavigation = nil
        pendingMessageDeepLink = nil
        cancelPendingNotification()
        await guidedJoin.receive(url)
    }

    private func receiveMessageDeepLink(_ deepLink: NativeMessageDeepLink) async {
        pendingMessageDeepLinkIssuedKey = nil
        pendingMessageDeepLinkProfile = nil
        cancelPendingNotification()
        notificationNavigation = nil
        pendingMessageDeepLink = deepLink
        notificationSynchronized = false
        await resolveMessageDeepLink(synchronized: false)
        if pendingMessageDeepLink == deepLink, pendingMessageDeepLinkIssuedKey != nil {
            notificationNavigationMessage = "Looking for this message."
            await refreshLive()
        }
    }

    private func prepareMessageLinkAccount(_ link: NativeMessageDeepLink) async -> Bool {
        if pendingMessageDeepLinkProfile != nil { return true }
        switch link.recipient(accounts: signedInAccounts, snapshot: NativeRelayLifecycle.cachedNotificationSnapshot) {
        case .current:
            return true
        case .missing:
            pendingMessageDeepLink = nil
            notificationNavigationMessage = "This link is for a Harklight account that isn't on this device."
        case .unverified:
            pendingMessageDeepLink = nil
            notificationNavigationMessage = "Harklight couldn't verify which account this link belongs to."
        case .ambiguous:
            pendingMessageDeepLink = nil
            notificationNavigationMessage = "This link could match more than one Harklight account."
        case let .account(account):
            let identity = account.accountIdentity
            if case let .live(presentation) = state,
               presentation.notificationContext.identity == identity {
                pendingMessageDeepLinkProfile = identity
                return true
            }
            isSwitchingForMessageLink = true
            do {
                try await switchAccount(to: account)
            } catch {
                if pendingMessageDeepLink == link {
                    pendingMessageDeepLink = nil
                    notificationNavigationMessage = "Could not open the account for this link."
                }
            }
            isSwitchingForMessageLink = false
            guard pendingMessageDeepLink == link else {
                await resolveMessageDeepLink(synchronized: false)
                return false
            }
            pendingMessageDeepLinkProfile = identity
            return true
        }
        return false
    }

    private func messageKey(for deepLink: NativeMessageDeepLink,
                            in presentation: LivePresentationStore) -> RequestKey {
        RequestKey(accountScope: presentation.notificationContext.identity.personID,
                   senderID: ExactText(deepLink.senderID),
                   messageID: ExactText(deepLink.messageID))
    }

    func applyPushedView(_ show: ViewShowFrame) async {
        guard case let .live(presentation) = state, !presentation.isReadOnly, !presentation.isLocalExample,
              selectedArchivedPresentation == nil, !isShowingDisconnectedArchive,
              NativeRelayLifecycle.shared.isActive(for: presentation.notificationContext) else { return }
        notificationRouter.consumed()
        pushedViewUnavailableMessage = nil
        if let url = show.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            if pendingMessageDeepLink?.isPushed == true { pendingMessageDeepLink = nil }
            updatePushedSafari(.open(url))
            return
        }
        if pushedSafariSheet != nil || pushedSafariIsTransitioning {
            let browserDismissed = await withCheckedContinuation { continuation in
                updatePushedSafari(.dismiss(continuation))
            }
            guard browserDismissed, case let .live(current) = state, current === presentation,
                  !current.isReadOnly, selectedArchivedPresentation == nil,
                  !isShowingDisconnectedArchive else { return }
        }
        if let url = show.url {
            if pendingMessageDeepLink?.isPushed == true { pendingMessageDeepLink = nil }
            await UIApplication.shared.open(url)
            return
        }
        if let unavailable = show.unavailable {
            pendingMessageDeepLink = nil
            switch unavailable {
            case .notSent: pushedViewUnavailableMessage = "This message is no longer available in this inbox."
            case .notHere: pushedViewUnavailableMessage = "This message hasn't arrived yet."
            case .retracted: pushedViewUnavailableMessage = "The sender retracted this message."
            }
            return
        }
        guard let senderID = show.senderID, let messageID = show.messageID else { return }
        let deepLink = NativeMessageDeepLink(
            senderID: senderID,
            messageID: messageID,
            opensChat: show.target == .chat, opensThread: show.target == .thread, isPushed: true)
        if presentation.isRetracted(messageKey(for: deepLink, in: presentation)) {
            pendingMessageDeepLink = nil
            pushedViewUnavailableMessage = "The sender retracted this message."
            return
        }
        await receiveMessageDeepLink(deepLink)
    }

    private func updatePushedSafari(_ action: PushedSafariAction) {
        if case let .dismiss(continuation) = pendingPushedSafariAction {
            continuation.resume(returning: false)
        }
        pendingPushedSafariAction = action
        refreshPushedSafari()
    }

    private func refreshPushedSafari() {
        guard !pushedSafariIsTransitioning, let action = pendingPushedSafariAction else { return }
        pendingPushedSafariAction = nil
        if let sheet = pushedSafariSheet, let presenter = sheet.presentingViewController {
            switch action {
            case let .open(url):
                sheet.show(url)
            case let .dismiss(continuation):
                pushedSafariSheet = nil
                pushedSafariIsTransitioning = true
                presenter.dismiss(animated: true) { [weak self] in
                    continuation.resume(returning: self.map { $0.pendingPushedSafariAction == nil } ?? false)
                    self?.finishPushedSafariTransition()
                }
            }
        } else if case let .dismiss(continuation) = action {
            continuation.resume(returning: true)
        } else if case let .open(url) = action {
            guard var presenter = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive })?.keyWindow?.rootViewController else { return }
            while let presented = presenter.presentedViewController { presenter = presented }
            let sheet = PushedSafariSheet()
            sheet.modalPresentationStyle = .pageSheet
            sheet.sheetPresentationController?.prefersGrabberVisible = true
            pushedSafariSheet = sheet
            pushedSafariIsTransitioning = true
            presenter.present(sheet, animated: true) { [weak self] in
                sheet.show(url)
                self?.finishPushedSafariTransition()
            }
        }
    }

    private func finishPushedSafariTransition() {
        pushedSafariIsTransitioning = false
        refreshPushedSafari()
    }

    func dismissPushedViewUnavailableMessage() {
        pushedViewUnavailableMessage = nil
    }

    func userOpenedMessage() {
        pendingNotificationRetry = nil
        pendingMessageDeepLink = nil
        notificationNavigationMessage = nil
    }

    private func navigateToMessage(_ key: RequestKey, in presentation: LivePresentationStore,
                                   from deepLink: NativeMessageDeepLink) {
        pendingMessageDeepLinkIssuedKey = key
        let serial = nextNotificationNavigationSerial(atLeast: (notificationRouter.intent?.serial ?? 0) &+ 1)
        // A one-way notice never opens Chat; its link shows the message.
        // Other Chat links stay open through presentation (the popover
        // acknowledges once its content appears).
        let processNotice = deepLink.opensChat && presentation.request(for: key)?.isProcessNotice == true
        let opensChat = deepLink.opensChat && !processNotice
        let chatTargetFallsBackToMessage = processNotice
        notificationNavigation = NativeInboxNavigation(serial: serial, request: key,
                                                        opensChat: opensChat,
                                                        chatTargetFallsBackToMessage: chatTargetFallsBackToMessage,
                                                        isPushed: deepLink.isPushed,
                                                        showsMessageOnly: deepLink.isPushed && !opensChat,
                                                        opensThread: deepLink.opensThread,
                                                        openedFrom: deepLink.isPushed ? .agent : .other)
        if presentation.request(for: key) != nil {
            presentation.selectRequest(key)
        } else {
            // Clear the prior selection when this link is opened. Repeating
            // this during refresh would also clear the user's action warning.
            presentation.selectRequest(nil)
        }
    }

    var canReturnToDisconnectedAccount: Bool {
        if case .disconnected = state { return disconnectedAccount?.removed == true }
        return false
    }

    var canOpenDisconnectedArchive: Bool {
        disconnectedArchive != nil && disconnectedAccount?.removed == true && activeEnrollmentRecord != nil
    }

    /// All confirmed account archives, including the current disconnected
    /// profile until it is superseded by a later removal.
    var availableDisconnectedAccounts: [NativeAccountDeparture] {
        var values = archivedAccountDepartures
        if let disconnectedAccount, disconnectedAccount.removed,
           !values.contains(where: { $0.archiveID == disconnectedAccount.archiveID }) {
            values.append(NativeAccountDeparture(record: disconnectedAccount.record,
                                                 replacement: nil, removed: true))
        }
        return values
    }

    var enrollmentRecoveryArchives: [NativeAccountDeparture] {
        archivedAccountDepartures.filter(\.hasV2TextRecovery)
    }

    var displayedArchiveDeparture: NativeAccountDeparture? {
        if let selectedArchivedAccount { return selectedArchivedAccount }
        if isShowingDisconnectedArchive { return disconnectedAccount }
        if case .disconnected = state { return disconnectedAccount }
        return nil
    }

    var inboxPresentation: LivePresentationStore? {
        switch state {
        case let .live(presentation): presentation
        case let .disconnected(presentation): presentation
        default: nil
        }
    }

    func showDisconnectedArchive() {
        guard canOpenDisconnectedArchive else { return }
        cancelPendingNotification()
        selectedArchivedAccount = nil
        selectedArchivedPresentation = nil
        isShowingDisconnectedArchive = true
    }

    func showArchivedAccount(_ departure: NativeAccountDeparture) {
        guard departure.removed,
              availableDisconnectedAccounts.contains(where: { $0.archiveID == departure.archiveID }) else { return }
        do {
            let presentation = try makeDisconnectedPresentation(for: departure)
            presentation.enterReadOnlyMode()
            notificationNavigation = nil
            pendingMessageDeepLink = nil
            cancelPendingNotification()
            selectedArchivedAccount = departure
            selectedArchivedPresentation = presentation
            isShowingDisconnectedArchive = false
        } catch {
            disconnectMessage = "The saved messages for this account could not be opened. Its original account identity remains on this phone."
        }
    }

    func leaveSelectedArchive() {
        selectedArchivedAccount = nil
        selectedArchivedPresentation = nil
        isShowingDisconnectedArchive = activeEnrollmentRecord == nil && disconnectedArchive != nil
    }

    private func refreshArchivedAccounts() {
        do {
            archivedAccountDepartures = try guidedJoinStore.archivedDepartures()
            unconfirmedAccountDepartures = try guidedJoinStore.unconfirmedDepartures()
            for departure in unconfirmedAccountDepartures {
                disconnectRemovalMessages.removeValue(forKey: departure.archiveID)
            }
            if let current = try guidedJoinStore.departure() {
                disconnectedAccount = current
            } else if case .disconnected = state {
                // Keep the read-only profile visible after a confirmed removal.
            } else {
                disconnectedAccount = nil
            }
            archiveCatalogWarning = nil
        } catch {
            archiveCatalogWarning = "Some saved account removal details could not be loaded. Their saved files have not been deleted."
        }
    }

    func showCurrentAccount() {
        guard activeEnrollmentRecord != nil else { return }
        notificationNavigation = nil
        pendingMessageDeepLink = nil
        cancelPendingNotification()
        selectedArchivedAccount = nil
        selectedArchivedPresentation = nil
        isShowingDisconnectedArchive = false
    }

    private func makeDisconnectedPresentation(for departure: NativeAccountDeparture) throws -> LivePresentationStore {
        let (store, context) = try reopenArchivedStore(for: departure.record)
        let directory = try NativeRelayLifecycle.v2Directory(for: context.identity)
        if let me = ClientAPIv2Connection.savedMe(in: directory) {
            let model = ServerModelV2Store(fileURL: directory.appendingPathComponent("server-model-v2.json"))
            let presentation = ServerModelV2Presentation(savedMe: me)
            let cached = try presentation.cachedState(model.snapshot, identity: context.identity)
            try store.restoreCachedServerState(cached, context: context)
        }
        return try LivePresentationStore(disconnectedStore: store, context: context,
                                        replyItemAreaDefaults: .standard)
    }

    private func reopenArchivedStore(for record: NativeEnrollmentRecord) throws -> (ClientRepository, ProfileContext) {
        guard let personID = record.personID else { throw NativeEnrollmentError.invalidIdentity }
        let context = ProfileContext(identity: ProfileIdentity(
            trustedRelayAuthority: ExactText(record.profileAuthority),
            personID: ExactText(personID),
            deviceID: ExactText(record.deviceID)), transportMode: .relay)
        let persistence = try archivedPersistence()
        let store = try ClientRepository(context: context, persistence: persistence)
        return (store, context)
    }

    func recoveredUnsentText(for archive: NativeAccountDeparture) throws -> [ExactText] {
        let (store, context) = try reopenArchivedStore(for: archive.record)
        let saved = try store.unsentText(context: context)
        return Set(saved + (archive.stagedRevokedText ?? [])).sorted { $0.rawValue < $1.rawValue }
    }

    func signedOutRecoveryProfiles() throws -> [NativeAccountDeparture] {
        if case let .reenrolmentRequired(record) = state {
            let current = NativeAccountDeparture(record: record, replacement: nil, removed: true)
            return [try guidedJoinStore.archivedDepartures().first { $0.archiveID == current.archiveID } ?? current]
        }
        return try guidedJoinStore.archivedDepartures().filter { $0.removed && $0.hasV2TextRecovery }
    }

    func signedOutQueueText(for profile: NativeAccountDeparture) throws -> [ExactText] {
        guard let archive = try signedOutRecoveryProfiles().first(where: { $0.archiveID == profile.archiveID }) else {
            throw NativeJoinError.superseded
        }
        var values = try recoveredUnsentText(for: archive)
        let (_, context) = try reopenArchivedStore(for: archive.record)
        let directory = try NativeRelayLifecycle.v2Directory(for: context.identity)
        let outbox = FileOutboxPersistence(url: directory.appendingPathComponent("outbox-v2.json"))
        values.append(contentsOf: try outbox.load().compactMap(Self.signedOutWriteText))
        var seen = Set<ExactText>()
        return values.filter { seen.insert($0).inserted }
    }

    static func signedOutWriteText(_ entry: OutboxEntry) -> ExactText? {
        guard entry.failure?.token != "accepted_reconcile" else { return nil }
        let fields = entry.write.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        if entry.operation == "reply", let text = fields?["text"] as? String, !text.isEmpty {
            return ExactText(text)
        }
        if entry.operation == "answer" {
            if let comment = fields?["comment"] as? String, !comment.isEmpty { return ExactText(comment) }
            return ExactText("Unsent answer")
        }
        if entry.operation == "reply" { return ExactText("Unsent reply") }
        return nil
    }

    private var disconnectedStore: LivePresentationStore? {
        if case let .disconnected(presentation) = state { return presentation }
        return nil
    }

    private func disconnectedStatusMessage(for departure: NativeAccountDeparture,
                                           presentation: LivePresentationStore?) -> String {
        let account = departure.record.savedAccountName ?? "this account"
        let server = departure.record.serverDisplayName ?? departure.record.host
        if departure.removed {
            return "This phone is disconnected from \(account) on \(server). Saved messages, drafts and receipts remain read-only on this phone. Other devices and server history are unchanged."
        }
        let pendingAnswers = presentation?.presentation.requests.filter { $0.lifecycleStatus == .pending }.count ?? 0
        let pending = pendingAnswers > 0
            ? " Pending answers are no longer retrying; some may already have reached the server."
            : ""
        return "This phone is disconnected locally from \(account) on \(server). The previous server may still list this phone as registered. Its original identity and saved messages, drafts and receipts are kept for retry.\(pending)"
    }

    /// Opens the signed-in account’s local store and connects it to the Client API v2 projection.
    func activate(_ installation: NativeInstallationMaterial, lifecycle: NativeRelayLifecycle = .shared) async throws {
        try await activate(context: installation.context, legacyMaterial: installation, lifecycle: lifecycle) {
            if case let .active(origin, proof) = self.activeEnrollmentRecord?.sessionMigration {
                return try HTTPSClientAPITransport(origin: origin, bearer: proof.bearer)
            }
            return try HTTPSClientAPITransport(baseURL: installation.deviceURL,
                clientIdentity: TrustedKeychainIdentity(installation.keychainIdentity),
                trustedRootDER: installation.trustedRootDER)
        }
    }

    private func activate(context: ProfileContext, legacyMaterial: NativeInstallationMaterial? = nil,
                          lifecycle: NativeRelayLifecycle,
                          makeTransport: () throws -> HTTPSClientAPITransport) async throws {
        guard context.transportMode == .relay else {
            throw AttentionStoreError.fixtureOnlyOperation
        }
        accountOpenFailed = false
        isOpeningAccount = true
        defer {
            if case .enrollmentRequired = state, activeEnrollmentRecord != nil {
                accountOpenFailed = true
            }
            isOpeningAccount = false
        }
        let generation = UUID()
#if DEBUG && targetEnvironment(simulator)
        let companyReceipt = NativeCompanySignInReceiptContext.receipt
        if companyReceipt?.initiatingGeneration == nil {
            companyReceipt?.initiatingGeneration = generation
        }
#endif
        activationGeneration = generation
        pendingNotificationRetry = nil
        notificationNavigation = nil
        notificationSynchronized = false
        disconnectMessage = nil
        if case let .live(previous) = state {
            if !previous.isReadOnly { previous.flushPendingDrafts() }
            if previous.notificationContext.identity != context.identity {
                if !isSwitchingForMessageLink { pendingMessageDeepLink = nil }
                notificationNavigationMessage = nil
                pushedViewUnavailableMessage = nil
                notificationRouter.resetAccountNavigation()
            }
            previous.stopObserving()
        }
        state = .enrollmentRequired
        await lifecycle.deactivate()
        guard activationGeneration == generation else { return }
        closeV2ErrorLog()
        if let record = activeEnrollmentRecord,
           case let .activating(origin, proof, signature) = record.sessionMigration {
            try await Self.resumeInterruptedActivation(
                activate: { try await self.finishSessionMigration(record, origin: origin, proof: proof, signature: signature) },
                replace: {
                    guard let legacyMaterial,
                          let replacement = try await self.startSessionMigration(record, material: legacyMaterial,
                                                                                generation: generation) else { return false }
                    try await self.continueSessionMigration(replacement, material: legacyMaterial, generation: generation)
                    return true
                },
                legacyStillAuthorized: {
                    guard let legacyMaterial else { return false }
                    return (try? await self.legacyMigrationPrincipal(legacyMaterial)) != nil
                })
            guard activationGeneration == generation else { return }
        }
        let makePersistence = accountPersistence
        let directory = try NativeRelayLifecycle.v2Directory(for: context.identity)
        let (store, fileStorage, initialModel) = try await Task.detached(priority: .userInitiated) {
            let persistence = try makePersistence()
            let fileStorage = try ConversationFileStorage(identity: context.identity)
            let store = try ClientRepository(context: context, persistence: persistence,
                                                 conversationFileReferences: fileStorage)
            try store.migratePendingItemActionsToClientAPI(context: context)
            // Only read the model here. Connection setup still owns model writes and publication.
            let model = ClientAPIv2Connection.loadModel(in: directory)
            return (store, fileStorage, model)
        }.value
        guard activationGeneration == generation else { return }
        diagnostics.recordPendingActionsRecoveries(store.pendingActionsRecoveries)
        let activation = try await LivePresentationStore.makeForActivation(
            store: store, context: context, diagnostics: diagnostics,
            replyItemAreaDefaults: .standard, conversationFiles: fileStorage)
        guard activationGeneration == generation else { return }
        let presentation = activation.presentation
        let log = ErrorLogStore(fileURL: directory.appendingPathComponent("error-log-v2.json"),
                                build: Self.errorLogBuild())
        let accountLabel = activeEnrollmentRecord?.errorLogAccountLabel(among: signedInAccounts)
            ?? context.identity.trustedRelayAuthority.rawValue
        v2ErrorLog = (log, ErrorLogModel(store: log, accountLabel: accountLabel))
        lifecycle.errorLog = errorLog
        observeV2Connection(lifecycle)
        do {
            try lifecycle.activate(store: store, context: context,
                transport: makeTransport(), directory: directory, initialModel: initialModel,
                legacyReceiptCutoff: activeEnrollmentRecord?.receiptCutoffBeforeOpeningOutbox,
                diagnostics: diagnostics)
        } catch {
            if activationGeneration != generation { return }
            diagnostics.record(area: .connection, phase: .approvedConnection, transition: .failed,
                               error: error)
            throw error
        }
        guard activationGeneration == generation else { return }
        presentation.notificationProjectionDidChange = { [weak self] in
            Task { [weak self] in
                guard let self else { return }
                await self.resolveMessageDeepLink(synchronized: self.notificationSynchronized)
            }
        }
        presentation.confirmedRelayRefresh = { [weak self, weak presentation] in
            guard let self, let presentation,
                  case let .live(current) = self.state, current === presentation,
                  self.foregroundConnectProgress?.outcome != .confirmed else { return }
            self.clearForegroundConnectionDetails()
        }
        presentation.chatMessageQueued = { message in
            Task { await lifecycle.sendV2QueuedReply(message, expected: context) }
        }
        presentation.startObserving()
#if DEBUG && targetEnvironment(simulator)
        let companyReceiptWasCancelled = Task.isCancelled
#endif
        state = .live(presentation)
#if DEBUG && targetEnvironment(simulator)
        // This synchronous publication belongs to this activation generation.
        // A later normal sign-in-view dismissal cannot erase its successful outcome.
        if let receipt = companyReceipt, !companyReceiptWasCancelled, !Task.isCancelled,
           receipt.initiatingGeneration == generation, activationGeneration == generation,
           receipt.result.method == .company, SignupBrowserFixtureTransport.signupEnabled,
           let active = activeEnrollmentRecord,
           active.isSameAccount(origin: receipt.origin, personID: receipt.result.personID),
           active.deviceID == receipt.result.deviceID,
           case let .live(current) = state, current === presentation,
           !current.isReadOnly, !current.isLocalExample,
           current.notificationContext.identity == context.identity,
           context.identity.personID == ExactText(receipt.result.personID),
           context.identity.deviceID == ExactText(receipt.result.deviceID),
           lifecycle.isActive(for: context) {
            SignupBrowserFixtureTransport.shared.recordCompanyRedemption(receipt.result)
        }
#endif
        if let access = lifecycle.v2AccountAccess {
            applyV2AccountAccess(access, for: context)
            guard activationGeneration == generation else { return }
        }
        isShowingDisconnectedArchive = false
        // A URL can arrive while restoration is still opening the local store.
        // A cached target is ready as soon as that store becomes active.
        await resolveMessageDeepLink(synchronized: false)
        Task { [weak self] in
            guard let self else { return }
            await notifications.resume { self.activationGeneration == generation }
        }
        // A person can leave the notification permission prompt unanswered.
        // Start the Inbox refresh immediately so foreground requests
        // still appear; the later token callback schedules its own pass.
        Task { await refreshLive() }
    }

    private func chooseNotifications(_ enabled: Bool) async {
        guard case let .live(presentation) = state else { return }
        let record: NativeEnrollmentRecord?
        do { record = try enrollment.load() }
        catch {
            diagnostics.record(area: .localStore, phase: .projectionRefresh,
                               transition: NativeDiagnosticCauseCode.failureTransition(for: error), error: error)
            return
        }
        guard let record, record.isApproved else { return }
        let epoch = activationGeneration
        diagnostics.record(area: .notifications, phase: .pushRegistration, transition: .began)
        do {
            try enrollment.markNotificationExplanationSeen(for: record.deviceID)
            let allowed = try await notifications.choose(enabled) { self.activationGeneration == epoch }
            guard activationGeneration == epoch else { return }
            Task { await NativeRelayLifecycle.shared.refreshAfterPushAddressStored() }
            if allowed {
                presentation.notificationWarning = nil
                diagnostics.record(area: .notifications, phase: .pushRegistration, transition: .completed)
            } else {
                presentation.notificationWarning = "Notifications are off. You will see new requests when you open Harklight. Turn them on in Settings."
                diagnostics.record(area: .notifications, phase: .pushRegistration, transition: .unresolved,
                                   causeCode: "notification_permission_not_granted")
            }
        } catch {
            diagnostics.record(area: .notifications, phase: .pushRegistration,
                               transition: NativeDiagnosticCauseCode.failureTransition(for: error),
                               error: error)
            if activationGeneration == epoch {
                presentation.notificationWarning = "Notification permission could not be checked. Foreground requests still work."
            }
        }
    }

    func deactivate() async {
        activationGeneration = UUID()
        foregroundActivationPushCheckPending = false
        if case let .live(previous) = state { previous.stopObserving() }
        state = .enrollmentRequired
        await NativeRelayLifecycle.shared.deactivate()
        closeV2ErrorLog()
        clearForegroundConnectionDetails()
    }

    private func closeV2ErrorLog() {
        v2ErrorLog?.store.close()
        v2ErrorLog = nil
    }

    private func prepareV2Removal(_ record: NativeEnrollmentRecord) async throws {
        let current = activeEnrollmentRecord?.sameNotificationProfile(as: record) == true
        let staged: [ExactText]
        if current, case let .live(presentation) = state {
            staged = presentation.prepareRevokedTextRecovery().staged
        } else {
            staged = []
        }
        try guidedJoinStore.markV2Departure(record, stagedText: staged)
        await departureLifecycle.prepareV2SignOut(for: record)
    }

    private func resumeAfterUnconfirmedV2Removal(_ record: NativeEnrollmentRecord,
                                                 presentation: LivePresentationStore) async throws {
        let lifecycle = departureLifecycle
        let context = presentation.notificationContext
        guard activeEnrollmentRecord?.sameNotificationProfile(as: record) == true,
              lifecycle.isPreparingV2SignOut(for: context) else { return }
        let installation = try enrollment.material(from: record)
        let generation = activationGeneration
        await lifecycle.deactivate()
        guard activationGeneration == generation,
              activeEnrollmentRecord?.sameNotificationProfile(as: record) == true,
              case let .live(current) = state, current === presentation else { return }
        let directory = try NativeRelayLifecycle.v2Directory(for: context.identity)
        let initialModel = await Task.detached(priority: .userInitiated) {
            ClientAPIv2Connection.loadModel(in: directory)
        }.value
        guard activationGeneration == generation,
              activeEnrollmentRecord?.sameNotificationProfile(as: record) == true,
              case let .live(latest) = state, latest === presentation else { return }
        observeV2Connection(lifecycle)
        try lifecycle.activate(store: presentation.attentionStore, context: context,
                                     deviceURL: installation.deviceURL, clientIdentity: installation.keychainIdentity,
                                     trustedRootDER: installation.trustedRootDER, directory: directory,
                                     initialModel: initialModel,
                                     legacyReceiptCutoff: record.receiptCutoffBeforeOpeningOutbox)
        if let access = lifecycle.v2AccountAccess {
            applyV2AccountAccess(access, for: context)
        }
    }

    func observeV2Connection(_ lifecycle: NativeRelayLifecycle) {
        lifecycle.onV2AccountAccessChanged = { [weak self] access, context in
            self?.applyV2AccountAccess(access, for: context)
        }
        lifecycle.onV2FeedOpened = { [weak self] context, attempt in
            self?.applyV2FeedOpening(for: context, attempt: attempt)
        }
    }

    private func applyV2FeedOpening(for context: ProfileContext, attempt: UUID) {
        guard case let .live(presentation) = state, !presentation.isReadOnly,
              presentation.notificationContext == context, !presentation.v2AccountPaused else { return }
        presentation.reportHeldOpen()
        let scope = NativeFirstAgentScope(context: context, attempt: attempt)
        if firstAgentScope == scope, pendingFirstAgentAction(for: scope.context.identity) != nil {
            Task { await sendPendingFirstAgentAction(for: scope) }
        }
        let resolvedBy = attempt.uuidString.lowercased()
        let isTransportFailure: (ErrorLogRecord) -> Bool = {
            $0.retryable && ErrorLogReason.isConnectivityFailure(domain: $0.domain, code: $0.code)
        }
        errorLog.resolve(concern: .sync, operation: ChangeFeedSync.catchUpOperation, resolvedBy: resolvedBy) {
            $0.phase == "batch" && isTransportFailure($0)
        }
        errorLog.resolve(concern: .sync, operation: ErrorLogForegroundConnectBridge.operation, resolvedBy: resolvedBy) { record in
            record.retryable && (record.code == "relay_context_unconfirmed" || isTransportFailure(record))
        }
        guard foregroundConnectProgress == nil || foregroundConnectProgress?.transportAttemptID == attempt,
              !errorLog.records.contains(where: {
                  $0.concern == .sync && $0.operation == ErrorLogForegroundConnectBridge.operation &&
                      $0.correlation.attemptID == foregroundConnectProgress?.attemptID && !$0.isResolved
              }) else { return }
        presentation.connectionWarning = nil
        clearForegroundConnectionDetails()
    }

    private func clearForegroundConnectionDetails() {
        foregroundConnectProgress = nil
        foregroundConnectDiagnostic = nil
        dismissedForegroundConnectFailure = nil
    }

    var foregroundConnectFailureKey: NativeForegroundConnectFailureKey? {
        guard let activeEnrollmentRecord, let foregroundConnectProgress else { return nil }
        return NativeForegroundConnectFailureKey(record: activeEnrollmentRecord,
                                                  progress: foregroundConnectProgress)
    }

    func shouldPresentForegroundConnectFailure(_ key: NativeForegroundConnectFailureKey) -> Bool {
        dismissedForegroundConnectFailure != key
    }

    func dismissForegroundConnectFailure(_ key: NativeForegroundConnectFailureKey) {
        guard foregroundConnectFailureKey == key else { return }
        dismissedForegroundConnectFailure = key
    }

    func reopenForegroundConnectFailure(_ key: NativeForegroundConnectFailureKey) {
        guard foregroundConnectFailureKey == key,
              dismissedForegroundConnectFailure == key else { return }
        dismissedForegroundConnectFailure = nil
    }

    private static func errorLogBuild() -> ErrorLogBuild {
        func bundleValue(_ key: String) -> String {
            Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "unavailable"
        }
        return ErrorLogBuild(version: bundleValue("CFBundleShortVersionString"),
                             build: bundleValue("CFBundleVersion"),
                             commit: NativeDiagnosticSourceProvenance.current.commit)
    }

    func recordForegroundConnectProgress(_ progress: NativeForegroundConnectProgress,
                                         operationSnapshot: NativeForegroundOperationSnapshot) {
        ErrorLogForegroundConnectBridge.record(progress, in: errorLog)
        foregroundConnectProgress = progress
        foregroundConnectDiagnostic = NativeForegroundConnectDiagnostic(
            progress: progress, operationSnapshot: operationSnapshot)
    }

    func refreshForForegroundActivation() async {
        foregroundActivationPushCheckPending = true
        await refreshLive()
    }

    func applyV2AccountAccess(_ access: ClientAPIAccessState, for context: ProfileContext) {
        guard case let .live(presentation) = state, presentation.notificationContext == context else { return }
        presentation.v2AccountPaused = access == .paused
        guard access == .revoked, let record = activeEnrollmentRecord,
              record.matchesNotificationIdentity(context.identity) else { return }
        let recovery = presentation.prepareRevokedTextRecovery()
        revokedRecoveryText = recovery.all
        stagedRevokedText = recovery.staged
        do {
            try enrollment.markV2Revoked(record)
            try guidedJoinStore.archiveRevokedInstallation(record, stagedText: stagedRevokedText)
            refreshArchivedAccounts()
        } catch {
            diagnostics.record(area: .localStore, phase: .accountRemoval, transition: .failed, error: error)
        }
        activationGeneration = UUID()
        presentation.enterReadOnlyMode()
        clearForegroundConnectionDetails()
        notificationRouter.consumed()
        pendingMessageDeepLink = nil
        activeEnrollmentRecord = nil
        state = .reenrolmentRequired(record)
        Task {
            let lifecycle = NativeRelayLifecycle.shared
            if lifecycle.isActive(for: context), lifecycle.v2AccountAccess == .revoked {
                await lifecycle.deactivate()
            }
        }
    }

    @discardableResult
    func beginV2Reenrolment() -> Bool {
        guard case let .reenrolmentRequired(record) = state, !guidedJoin.busy else { return false }
        do {
            try enrollment.markV2Revoked(record)
            try guidedJoinStore.archiveRevokedInstallation(record, stagedText: stagedRevokedText, clearActive: true)
            refreshArchivedAccounts()
            stagedRevokedText = []
            enrollmentMessage = nil
            state = .enrollmentRequired
            guidedJoin.beginReconnect()
            return true
        } catch {
            enrollmentMessage = "The app could not clear this device's saved enrolment. Try again."
            return false
        }
    }

    var hasDeviceSession: Bool {
        if case .active = activeEnrollmentRecord?.sessionMigration { return true }
        return false
    }

    private static let firstAgentPath = "/v2/onboarding/first-agent"

    private var hostedAgentSetupAccount: NativeAgentSetupAccount? {
        guard let record = activeEnrollmentRecord,
              case let .active(origin, _) = record.sessionMigration,
              record.isApproved else { return nil }
        let account = NativeAgentSetupAccount(title: record.accountTitle(among: signedInAccounts), origin: origin)
        return account.isHosted ? account : nil
    }

    var firstAgentScope: NativeFirstAgentScope? {
        guard case let .live(presentation) = state, !presentation.isReadOnly, !presentation.v2AccountPaused,
              hostedAgentSetupAccount != nil,
              let record = activeEnrollmentRecord,
              record.matchesNotificationIdentity(presentation.notificationContext.identity),
              let attempt = departureLifecycle.firstAgentTransportAttempt(for: presentation.notificationContext)
        else { return nil }
        return NativeFirstAgentScope(context: presentation.notificationContext, attempt: attempt)
    }

    func firstAgentOffer(for scope: NativeFirstAgentScope) async -> Bool {
        let identity = scope.context.identity
        guard firstAgentScope == scope else { return false }
        if pendingFirstAgentAction(for: identity) != nil {
            handledFirstAgentAccounts.insert(identity)
            await sendPendingFirstAgentAction(for: scope)
            return false
        }
        guard !handledFirstAgentAccounts.contains(identity),
              let response = await departureLifecycle.sendFirstAgentRequest(
                .get(Self.firstAgentPath), expected: scope.context, attempt: scope.attempt),
              response.status == 200, firstAgentScope == scope,
              !handledFirstAgentAccounts.contains(identity),
              let json = try? JSONValue.parse(response.body) else { return false }
        return json.uniqueValue(named: "eligible") == .bool(true)
    }

    func recordFirstAgentAction(_ action: NativeFirstAgentAction, for scope: NativeFirstAgentScope) {
        let identity = scope.context.identity
        guard firstAgentScope == scope, handledFirstAgentAccounts.insert(identity).inserted else { return }
        pendingFirstAgentActions[identity] = action
        try? enrollment.updatePendingFirstAgentAction(for: identity, from: nil, to: action)
        Task { await sendPendingFirstAgentAction(for: scope) }
    }

    private func pendingFirstAgentAction(for identity: ProfileIdentity) -> NativeFirstAgentAction? {
        if let action = pendingFirstAgentActions[identity] { return action }
        guard let record = try? enrollment.load(), record.matchesNotificationIdentity(identity) else { return nil }
        return record.pendingFirstAgentAction
    }

    private func sendPendingFirstAgentAction(for scope: NativeFirstAgentScope) async {
        let identity = scope.context.identity
        guard firstAgentScope == scope, let action = pendingFirstAgentAction(for: identity),
              let body = try? JSONEncoder().encode(["action": action]),
              firstAgentWritesInFlight.insert(scope.attempt).inserted else { return }
        defer { firstAgentWritesInFlight.remove(scope.attempt) }
        guard let response = await departureLifecycle.sendFirstAgentRequest(
            APIRequest(method: .post, path: Self.firstAgentPath, body: body),
            expected: scope.context, attempt: scope.attempt),
            response.status == 204, response.body.isEmpty, firstAgentScope == scope else { return }
        handledFirstAgentAccounts.insert(identity)
        pendingFirstAgentActions.removeValue(forKey: identity)
        try? enrollment.updatePendingFirstAgentAction(for: identity, from: action, to: nil)
    }

    func firstAgentSetupAccount(for scope: NativeFirstAgentScope) -> NativeAgentSetupAccount? {
        guard firstAgentScope == scope else { return nil }
        return hostedAgentSetupAccount
    }

    func signedInDevices() async throws -> [NativeSignInAPI.Device] {
        let transport = try sessionTransport()
        defer { transport.close() }
        return try await NativeSignInAPI(transport: transport).devices()
    }

    func removeSignedInDevice(_ id: String) async throws {
        let transport = try sessionTransport()
        defer { transport.close() }
        try await NativeSignInAPI(transport: transport).removeDevice(id)
    }

    private func sessionTransport() throws -> HTTPSClientAPITransport {
        guard case let .active(origin, proof) = activeEnrollmentRecord?.sessionMigration else {
            throw NativeEnrollmentError.invalidIdentity
        }
        return try HTTPSClientAPITransport(origin: origin, bearer: proof.bearer)
    }

    private func signOutSession(_ record: NativeEnrollmentRecord) async {
        guard !signingOutSession, case let .live(presentation) = state else { return }
        signingOutSession = true
        defer { signingOutSession = false }
        disconnectMessage = nil
        do {
            let transport = try sessionTransport()
            defer { transport.close() }
            await NativeRelayLifecycle.shared.prepareV2SignOut(for: record)
            do { try await NativeSignInAPI(transport: transport).signOut() }
            catch let error as APIError where error.status == 401 {}
            guard activeEnrollmentRecord?.sameNotificationProfile(as: record) == true else { return }
            let recovery = presentation.prepareRevokedTextRecovery()
            try enrollment.markV2Revoked(record)
            try guidedJoinStore.archiveRevokedInstallation(record, stagedText: recovery.staged, clearActive: true, v2SignOut: true)
            await NativeRelayLifecycle.shared.deactivate()
            presentation.enterReadOnlyMode()
            activeEnrollmentRecord = nil
            activationGeneration = UUID()
            refreshArchivedAccounts()
            state = .enrollmentRequired
            if let next = try enrollment.load(), next.v2Revoked != true {
                do { try await switchToSelectedAccount(next) }
                catch {
                    diagnostics.record(area: .connection, phase: .approvedConnection, transition: .failed,
                                       error: error)
                }
            }
        } catch {
            if (try? enrollment.load()?.v2Revoked) != true {
                try? await connectSignedInSession(record)
            }
            disconnectMessage = "Sign-out could not be confirmed. Try again."
        }
    }

    var signedInAccounts: [NativeEnrollmentRecord] {
        _ = accountNamesRevision
        return (try? enrollment.accounts().filter { $0.isApproved && $0.v2Revoked != true }) ?? []
    }

    /// The open account, while its name waits for the person to confirm it.
    var accountAwaitingName: NativeEnrollmentRecord? {
        guard case let .live(presentation) = state, !presentation.isReadOnly, !presentation.isLocalExample,
              let record = activeEnrollmentRecord, record.accountNamePending == true else { return nil }
        return record
    }

    func nameAccount(_ record: NativeEnrollmentRecord, _ name: String) throws {
        guard let identity = record.accountIdentity else { throw NativeEnrollmentError.invalidIdentity }
        try enrollment.setAccountName(name, for: identity)
        accountNamesRevision += 1
        if activeEnrollmentRecord?.accountIdentity == identity,
           let named = try enrollment.accounts().first(where: { $0.accountIdentity == identity }) {
            activeEnrollmentRecord = named
            v2ErrorLog?.model.accountLabel = named.errorLogAccountLabel(among: signedInAccounts)
        }
    }

    private func canOpenStoredCredential(_ record: NativeEnrollmentRecord) throws -> Bool {
        guard record.isApproved, record.v2Revoked != true else { return false }
        switch record.sessionMigration {
        case .active, .activating: return true
        default:
            do {
                _ = try enrollment.material(from: record)
                return true
            } catch NativeEnrollmentError.credentialUnavailable {
                throw NativeEnrollmentError.credentialUnavailable
            } catch { return false }
        }
    }

    func switchAccount(to record: NativeEnrollmentRecord, lifecycle: NativeRelayLifecycle = .shared) async throws {
        guard !deletingLocalAccount, !signingOutSession, disconnectRemovalBusyIDs.isEmpty else { throw NativeJoinError.superseded }
        guard let identity = record.accountIdentity else { throw NativeEnrollmentError.invalidIdentity }
        if activeEnrollmentRecord?.accountIdentity == identity, case .live = state { return }
        guard let selected = signedInAccounts.first(where: { $0.accountIdentity == identity }) else {
            throw NativeJoinError.superseded
        }
        try persistDraftsBeforeChangingAccounts()
        try await switchToSelectedAccount(selected, lifecycle: lifecycle)
    }

    /// Stops push for a signed-in account before discarding its local credentials,
    /// then removes the selected row and its local archives.
    func deleteLocalAccount(_ account: NativeEnrollmentRecord?, archives: [NativeAccountDeparture]) async throws {
        guard !deletingLocalAccount, !signingOutSession, !isOpeningAccount, !guidedJoin.busy,
              disconnectRemovalBusyIDs.isEmpty else { throw NativeJoinError.superseded }

        let connected: NativeEnrollmentRecord?
        if let account {
            let saved = try enrollment.accounts().first {
                $0.accountIdentity == account.accountIdentity && $0.host == account.host &&
                    $0.trustedRootDER == account.trustedRootDER && $0.v2Revoked != true
            }
            guard let saved else { throw NativeJoinError.superseded }
            connected = saved
        } else {
            connected = nil
        }
        var storedArchives = try guidedJoinStore.archivedDepartures()
        if let current = try guidedJoinStore.departure(), current.removed,
           !storedArchives.contains(where: { $0.archiveID == current.archiveID }) {
            storedArchives.append(current)
        }
        let savedArchives = try archives.map { archive in
            guard let current = storedArchives.first(where: {
                $0.archiveID == archive.archiveID && $0.record.accountIdentity == archive.record.accountIdentity &&
                    $0.record.host == archive.record.host && $0.record.trustedRootDER == archive.record.trustedRootDER
            }) else { throw NativeJoinError.superseded }
            return current
        }
        let records = [connected].compactMap { $0 } + savedArchives.map(\.record)
        guard !records.isEmpty else { throw NativeJoinError.superseded }

        let deletingActive = connected.map { $0.accountIdentity == activeEnrollmentRecord?.accountIdentity } == true
        let archiveIDs = Set(savedArchives.map(\.archiveID))
        let deletingDisplayedArchive = displayedArchiveDeparture.map { archiveIDs.contains($0.archiveID) } == true
        let storedAccounts = try enrollment.accounts()
        let revokedTargets = storedAccounts.filter { stored in
            stored.v2Revoked == true && savedArchives.contains { archive in
                stored.accountIdentity == archive.record.accountIdentity && stored.host == archive.record.host &&
                    stored.trustedRootDER == archive.record.trustedRootDER
            }
        }
        let enrollmentTargets = [connected].compactMap { $0 } + revokedTargets
        let remainingRecords = storedAccounts.filter { stored in
            !enrollmentTargets.contains { $0.accountIdentity == stored.accountIdentity }
        } + storedArchives.filter { !archiveIDs.contains($0.archiveID) }.map(\.record)

        deletingLocalAccount = true
        defer { deletingLocalAccount = false }
        if let connected, case let .active(origin, proof) = connected.sessionMigration,
           let removal = try enrollment.updateV2PushRegistration(for: connected, { $0.prepareRemoval() }) {
            await departureLifecycle.drainPushRegistrationForLocalRemoval(connected)
            let transport = try signInTransport(origin, proof.bearer)
            defer { transport.close() }
            let result = try await ClientAPIPush(transport: transport).remove(idempotencyKey: removal)
            try enrollment.updateV2PushRegistration(for: connected) {
                $0.confirmRemoval(removal, serverRevision: result.revision)
            }
        }
        if deletingActive {
            activationGeneration = UUID()
            cancelPendingNotification()
            pendingMessageDeepLink = nil
            inboxPresentation?.prepareForLocalAccountDeletion()
            await departureLifecycle.deactivate()
        }

        do {
            for record in records {
                if let identity = record.accountIdentity,
                   !remainingRecords.contains(where: { $0.accountIdentity == identity }) {
                    try archivedPersistence().remove(identity: identity)
                    try NativeRelayLifecycle.clearV2Storage(for: record, keepingSavedMessages: false)
                    let directory = try ConversationFileStorage(identity: identity).directory
                    do { try FileManager.default.removeItem(at: directory) }
                    catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {}
                }
                if !record.identityLabel.isEmpty,
                   !remainingRecords.contains(where: { $0.identityLabel == record.identityLabel }) {
                    try enrollment.retireDeviceIdentity(record)
                }
                try guidedJoinStore.removeLocalAccountHistory(record)
            }
            for target in enrollmentTargets { try enrollment.removeLocalRecord(target) }
        } catch {
            refreshArchivedAccounts()
            if deletingActive, let connected {
                try? await switchToSelectedAccount(connected)
            }
            throw error
        }

        if deletingDisplayedArchive {
            selectedArchivedAccount = nil
            selectedArchivedPresentation = nil
            isShowingDisconnectedArchive = false
            disconnectedArchive = nil
        }
        if let departure = disconnectedAccount, archiveIDs.contains(departure.archiveID) {
            disconnectedAccount = nil
        }
        refreshArchivedAccounts()
        guard deletingActive || (deletingDisplayedArchive && activeEnrollmentRecord == nil) else { return }

        activeEnrollmentRecord = nil
        state = .enrollmentRequired
        guidedJoin.signedInSessionDidConnect()
        if let next = try enrollment.load(), next.v2Revoked != true {
            do { try await switchToSelectedAccount(next) }
            catch {
                activeEnrollmentRecord = next
                accountOpenFailed = true
            }
        }
    }

    private func persistDraftsBeforeChangingAccounts() throws {
        if case let .live(presentation) = state, !presentation.isReadOnly,
           !presentation.flushPendingDrafts() {
            throw NativeEnrollmentError.identityStorage
        }
    }

    private func switchToSelectedAccount(_ selected: NativeEnrollmentRecord,
                                        lifecycle: NativeRelayLifecycle = .shared) async throws {
        guard let identity = selected.accountIdentity else { throw NativeEnrollmentError.invalidIdentity }
        let material: NativeInstallationMaterial?
        if case .active = selected.sessionMigration {
            material = nil
        } else {
            material = try enrollment.material(from: selected)
        }
        try enrollment.selectAccount(identity)
        selectedArchivedAccount = nil
        selectedArchivedPresentation = nil
        if let material {
            activeEnrollmentRecord = selected
            try await activate(material, lifecycle: lifecycle)
        } else {
            try await connectSignedInSession(selected, lifecycle: lifecycle)
        }
    }

    /// The saved entry for the person signing in at this server: a connected
    /// account, else one they signed out of that still carries their name for it.
    private func earlierEntry(origin: URL, personID: String) -> NativeEnrollmentRecord? {
        if let connected = signedInAccounts.first(where: { $0.isSameAccount(origin: origin, personID: personID) }) {
            return connected
        }
        let departed = [disconnectedAccount].compactMap { $0 } + unconfirmedAccountDepartures + archivedAccountDepartures
        return departed.map(\.record).last { $0.accountName != nil && $0.isSameAccount(origin: origin, personID: personID) }
    }

    func acceptHostedSignIn(origin: URL, session: NativeSignInAPI.HostedSession) async throws {
        guard !deletingLocalAccount, !signingOutSession, disconnectRemovalBusyIDs.isEmpty else { throw NativeJoinError.superseded }
        try persistDraftsBeforeChangingAccounts()
        let earlierEntry = earlierEntry(origin: origin, personID: session.result.personID)
        try await replaceEarlierEntries(origin: origin, result: session.result, proof: session.proof,
                                        provedDeviceID: nil)
        if session.result.oldDevice != .attached {
            try await restoreAuthorizedOutboxes(origin: origin, result: session.result,
                proof: session.proof, provedDeviceID: nil)
        }
        let record = try enrollment.retainSignedInSession(origin: origin, proof: session.proof,
            result: session.result, label: UIDevice.current.name, attachedLegacy: nil, addingAccount: true,
            earlierEntry: earlierEntry, departedAccounts: availableDisconnectedAccounts.map(\.record))
        try enrollment.clearPendingSignIn()
        selectedArchivedAccount = nil
        selectedArchivedPresentation = nil
        try await connectSignedInSession(record)
    }

    func hostedSignInMethods(origin: URL) async throws -> [NativeSignInMethod] {
        let transport = try signInTransport(origin, nil)
        defer { transport.close() }
        return try await NativeSignInAPI(transport: transport).methods()
    }

    func beginSharedSignIn(origin: URL, rememberMethod: Bool, allowsLegacyRecovery: Bool,
                           addingAccount: Bool = false, persist: Bool = true,
                           email: String? = nil) async throws -> NativePendingSignIn {
        try Task.checkCancellation()
        guard !deletingLocalAccount else { throw NativeJoinError.superseded }
        let transport = try signInTransport(origin, nil)
        defer { transport.close() }
        let transaction = try await NativeSignInAPI(transport: transport).begin()
        try Task.checkCancellation()
        let pending = NativePendingSignIn(origin: origin, transaction: transaction,
                                          rememberMethod: rememberMethod, allowsLegacyRecovery: allowsLegacyRecovery,
                                          redemption: nil, addingAccount: addingAccount, email: email)
        if persist { try enrollment.savePendingSignIn(pending) }
        return pending
    }

    func saveSharedSignIn(_ pending: NativePendingSignIn) throws {
        try enrollment.savePendingSignIn(pending)
    }

    func finishSharedSignIn(_ expected: NativePendingSignIn, code: String? = nil) async throws {
        try Task.checkCancellation()
        guard !deletingLocalAccount, var pending = try enrollment.pendingSignIn(), pending.origin == expected.origin,
              pending.transaction.reference == expected.transaction.reference,
              pending.transaction.verifier == expected.transaction.verifier else {
            throw NativeJoinError.superseded
        }
        let transport = try signInTransport(pending.origin, nil)
        defer { transport.close() }
        let api = NativeSignInAPI(transport: transport)
        if let code {
            try await api.verifyOwnerCode(code, transaction: pending.transaction.reference)
            try Task.checkCancellation()
        }
        let label = UIDevice.current.name
        let legacy = pending.allowsLegacyRecovery ? try recoveryRecord(origin: pending.origin) : nil
        if pending.redemption == nil {
            let proof = try NativeSessionProof()
            let oldProof = legacy.flatMap { record in
                try? enrollment.lateProof(for: record, message: proof.signInMessage(reference: pending.transaction.reference))
            }
            pending.redemption = try NativeSessionRedemption(credential: .transaction(
                reference: pending.transaction.reference, verifier: pending.transaction.verifier),
                label: label, proof: proof, oldProof: oldProof)
            try enrollment.savePendingSignIn(pending)
        }
        guard let redemption = pending.redemption else { throw NativeEnrollmentError.invalidIdentity }
        let result = try await api.redeem(redemption)
        try Task.checkCancellation()
        if pending.addingAccount == true { try persistDraftsBeforeChangingAccounts() }
        let earlierEntry = earlierEntry(origin: pending.origin, personID: result.personID)
        try await replaceEarlierEntries(origin: pending.origin, result: result, proof: redemption.proof,
                                        provedDeviceID: legacy?.deviceID)
        if result.oldDevice != .attached {
            try await restoreAuthorizedOutboxes(origin: pending.origin, result: result, proof: redemption.proof,
                                                  provedDeviceID: legacy?.deviceID)
        }
        let record = try enrollment.retainSignedInSession(origin: pending.origin, proof: redemption.proof,
                                                           result: result, label: label, attachedLegacy: legacy,
                                                           addingAccount: pending.addingAccount == true,
                                                           earlierEntry: earlierEntry,
                                                           departedAccounts: availableDisconnectedAccounts.map(\.record),
                                                           fallbackEmail: pending.email)
        if let prior = archivedAccountDepartures.last(where: { $0.record.signedInOrigin == pending.origin }),
           !NativeAuthorityBinding.samePerson(prior.record.personID, result.personID) {
            UserDefaults.standard.removeObject(forKey: Self.methodPreferenceKey(pending.origin))
        }
        if pending.rememberMethod, let method = result.method {
            UserDefaults.standard.set(method.rawValue, forKey: Self.methodPreferenceKey(pending.origin))
        }
        try enrollment.clearPendingSignIn()
#if DEBUG && targetEnvironment(simulator)
        if result.method == .company, SignupBrowserFixtureTransport.signupEnabled {
            try Task.checkCancellation()
            let receipt = NativeCompanySignInReceipt(origin: pending.origin, result: result)
            // The accepted Debug activation owns its outcome; replacing the sign-in
            // view during normal navigation must not cancel this receipt's task.
            let activation = Task { @MainActor in
                try await NativeCompanySignInReceiptContext.$receipt.withValue(receipt) {
                    try await connectSignedInSession(record)
                }
            }
            try await activation.value
        } else {
            try await connectSignedInSession(record)
        }
#else
        try await connectSignedInSession(record)
#endif
    }

    /// Signing in again as a saved account leaves one entry for that person.
    /// When the server gives this sign-in a new device, each earlier entry
    /// for the same person at this server is removed on the server, so it
    /// gets no more notifications, and is kept as a signed-out account. Its
    /// unsent replies then move to the new sign-in and its drafts stay
    /// readable, as they do for a revoked account. An earlier device the
    /// server already reports as removed is only signed out here.
    private func replaceEarlierEntries(origin: URL, result: NativeSignInAPI.Result,
                                       proof: NativeSessionProof, provedDeviceID: String?) async throws {
        let removedOnServer = result.oldDevice == .removed ? provedDeviceID : nil
        let earlier = signedInAccounts.filter {
            $0.deviceID != result.deviceID && $0.isSameAccount(origin: origin, personID: result.personID)
        }
        guard !earlier.isEmpty else { return }
        try persistDraftsBeforeChangingAccounts()
        // An open earlier entry stops before its device is removed, so the
        // removal is not also handled as that account being revoked.
        var replacedPresentation: LivePresentationStore?
        var staged: [ExactText] = []
        if case let .live(presentation) = state, let active = activeEnrollmentRecord,
           earlier.contains(where: { $0.sameNotificationProfile(as: active) }) {
            staged = presentation.prepareRevokedTextRecovery().staged
            replacedPresentation = presentation
            activationGeneration = UUID()
            await NativeRelayLifecycle.shared.deactivate()
        }
        let transport = try signInTransport(origin, proof.bearer)
        defer { transport.close() }
        let api = NativeSignInAPI(transport: transport)
        for record in earlier where record.deviceID != removedOnServer {
            do { try await api.removeDevice(record.deviceID) }
            catch let error as APIError where error.status == 404 {}
        }
        let selected = try enrollment.load()
        for record in earlier {
            guard let identity = record.accountIdentity else { continue }
            let isOpen = activeEnrollmentRecord?.sameNotificationProfile(as: record) == true
            // Archiving works on the selected entry.
            try enrollment.selectAccount(identity)
            try enrollment.markV2Revoked(record)
            try guidedJoinStore.archiveRevokedInstallation(record, stagedText: isOpen ? staged : [],
                                                           clearActive: true)
        }
        // Another account that was selected stays selected until the new
        // sign-in is saved, so a later failure still reopens it.
        if let selected, selected.v2Revoked != true, let identity = selected.accountIdentity,
           !earlier.contains(where: { $0.accountIdentity == identity }) {
            try enrollment.selectAccount(identity)
        }
        refreshArchivedAccounts()
        guard let replacedPresentation else { return }
        replacedPresentation.enterReadOnlyMode()
        activeEnrollmentRecord = nil
        state = .enrollmentRequired
    }

    private func restoreAuthorizedOutboxes(origin: URL, result: NativeSignInAPI.Result,
                                           proof: NativeSessionProof, provedDeviceID: String?) async throws {
        let candidates = archivedAccountDepartures.filter {
            $0.record.v2Revoked == true && $0.v2SignOut != true &&
                NativeAuthorityBinding.samePerson($0.record.personID, result.personID)
        }
        guard !candidates.isEmpty else { return }
        let transport = try signInTransport(origin, proof.bearer)
        defer { transport.close() }
        let api = NativeSignInAPI(transport: transport)
        let destination = ProfileIdentity(trustedRelayAuthority: ExactText(origin.absoluteString),
                                           personID: ExactText(result.personID), deviceID: ExactText(result.deviceID))
        for candidate in candidates {
            let record = candidate.record
            let authorized: Bool
            if let savedOrigin = record.signedInOrigin {
                authorized = savedOrigin == origin
            } else if result.oldDevice == .removed, provedDeviceID == record.deviceID {
                authorized = true
            } else {
                authorized = try await api.isKnown(deviceID: record.deviceID)
            }
            guard authorized else { continue }
            let source = ProfileIdentity(trustedRelayAuthority: ExactText(record.profileAuthority),
                                          personID: ExactText(result.personID), deviceID: ExactText(record.deviceID))
            try NativeRelayLifecycle.transferOutbox(from: source, to: destination,
                                                    legacyReceiptCutoff: record.signedInOrigin == nil
                                                        ? Date().addingTimeInterval(-30 * 24 * 60 * 60) : nil)
        }
    }

    private func recoveryRecord(origin: URL) throws -> NativeEnrollmentRecord? {
        let current = try enrollment.load()
        let candidates = [current].compactMap { $0 } + archivedAccountDepartures.map(\.record)
        return candidates.first { !$0.identityLabel.isEmpty && $0.matchesRecoveryOrigin(origin) }
    }

    func hasInterruptedSignIn(origin: URL, addingAccount: Bool) -> Bool {
        (try? interruptedSignIn(origin: origin, addingAccount: addingAccount)) != nil
    }

    private func interruptedSignIn(origin: URL, addingAccount: Bool) throws -> NativePendingSignIn? {
        guard let pending = try enrollment.pendingSignIn(), pending.origin == origin,
              (pending.addingAccount == true) == addingAccount,
              pending.redemption != nil else { return nil }
        return pending
    }

    func retrySharedSignIn(origin: URL, addingAccount: Bool) async throws -> Bool {
        guard let pending = try interruptedSignIn(origin: origin, addingAccount: addingAccount) else { return false }
        do {
            try await finishSharedSignIn(pending)
            return true
        } catch let error as APIError where error.status == 401 {
            try enrollment.clearPendingSignIn()
            return false
        }
    }

    static func methodPreferenceKey(_ origin: URL) -> String {
        "harklight-last-sign-in-method:" + origin.absoluteString
    }

    func requestAccountOpeningRetry() { accountOpenRetryID = UUID() }

    func retryStoredInstallationIfNeeded() async {
        guard waitingForStoredAccount, !isOpeningAccount else { return }
        isOpeningAccount = true
        defer { isOpeningAccount = false }
        await restoreStoredInstallation()
        await resolveMessageDeepLink(synchronized: notificationSynchronized)
    }

    func retryAccountOpening() async {
        if waitingForStoredAccount {
            await retryStoredInstallationIfNeeded()
            return
        }
        guard !isOpeningAccount, let record = activeEnrollmentRecord else { return }
        do { try await switchToSelectedAccount(record) }
        catch {
            diagnostics.record(area: .connection, phase: .approvedConnection,
                               transition: .failed, error: error)
        }
    }

    func connectSignedInSession(_ record: NativeEnrollmentRecord,
                                lifecycle: NativeRelayLifecycle = .shared) async throws {
        guard let personID = record.personID,
              case let .active(origin, proof) = record.sessionMigration else {
            throw NativeEnrollmentError.invalidIdentity
        }
        let context = ProfileContext(identity: ProfileIdentity(
            trustedRelayAuthority: ExactText(record.profileAuthority), personID: ExactText(personID),
            deviceID: ExactText(record.deviceID)), transportMode: .relay)
        activeEnrollmentRecord = record
        try await activate(context: context, lifecycle: lifecycle) {
            try HTTPSClientAPITransport(origin: origin, bearer: proof.bearer)
        }
        guidedJoin.signedInSessionDidConnect()
    }

    private func migrateSessionIfAvailable() async throws {
        guard !migratingSession, let record = try enrollment.load(), record.isApproved,
              record.sameNotificationProfile(as: activeEnrollmentRecord ?? record),
              activeEnrollmentRecord != nil else { return }
        if case .active = record.sessionMigration { return }
        migratingSession = true
        defer { migratingSession = false }
        let generation = activationGeneration
        let material = try enrollment.material(from: record)
        var current = record

        if current.sessionMigration == nil {
            guard let started = try await startSessionMigration(current, material: material, generation: generation) else {
                return
            }
            current = started
        }
        do {
            try await continueSessionMigration(current, material: material, generation: generation)
        } catch let error as APIError where error.status == 401 {
            // Replacement is available only while the original mTLS device is still authorized.
            guard let latest = try enrollment.load(),
                  latest.sameNotificationProfile(as: record),
                  let replaced = try await startSessionMigration(latest, material: material, generation: generation) else {
                throw error
            }
            try await continueSessionMigration(replaced, material: material, generation: generation)
        }
    }

    static func resumeInterruptedActivation(activate: () async throws -> Void,
                                            replace: () async throws -> Bool,
                                            legacyStillAuthorized: () async -> Bool) async throws {
        do { try await activate() }
        catch let error as APIError where error.status == 401 {
            guard try await replace() else { throw error }
        } catch where Task.isCancelled { throw CancellationError() }
        catch {
            guard await legacyStillAuthorized() else { throw error }
        }
    }

    private func legacyMigrationPrincipal(_ material: NativeInstallationMaterial) async throws -> APIPushPrincipal? {
        let transport = try HTTPSClientAPITransport(baseURL: material.deviceURL,
            clientIdentity: TrustedKeychainIdentity(material.keychainIdentity), trustedRootDER: material.trustedRootDER)
        defer { transport.close() }
        let principal = try await NativeSignInAPI(transport: transport).migrationPrincipal()
        guard let principal else { return nil }
        guard principal.personID == material.context.identity.personID,
              principal.deviceID == material.context.identity.deviceID else {
            throw NativeEnrollmentError.wrongApprovedDevice
        }
        return principal
    }

    private func startSessionMigration(_ record: NativeEnrollmentRecord, material: NativeInstallationMaterial,
                                       generation: UUID) async throws -> NativeEnrollmentRecord? {
        let legacy = try HTTPSClientAPITransport(baseURL: material.deviceURL,
            clientIdentity: TrustedKeychainIdentity(material.keychainIdentity), trustedRootDER: material.trustedRootDER)
        defer { legacy.close() }
        let api = NativeSignInAPI(transport: legacy)
        guard let principal = try await api.migrationPrincipal() else { return nil }
        guard principal.personID == material.context.identity.personID,
              principal.deviceID == material.context.identity.deviceID else {
            throw NativeEnrollmentError.wrongApprovedDevice
        }
        let grant = try await api.migrationGrant()
        let pending = try NativeSessionRedemption(credential: .migration(token: grant.token),
            label: record.deviceLabel ?? UIDevice.current.name, proof: NativeSessionProof())
        return try persistMigration(.redeeming(origin: grant.origin, pending: pending, principal: principal),
                                    for: record, generation: generation)
    }

    private func continueSessionMigration(_ record: NativeEnrollmentRecord, material: NativeInstallationMaterial,
                                          generation: UUID) async throws {
        var current = record
        let lifecycle = NativeRelayLifecycle.shared
        if case let .redeeming(origin, pending, principal) = current.sessionMigration {
            let transport = try HTTPSClientAPITransport(origin: origin)
            defer { transport.close() }
            let result = try await NativeSignInAPI(transport: transport).redeem(pending)
            guard NativeAuthorityBinding.samePerson(result.personID, current.personID),
                  ExactText(result.deviceID) == ExactText(current.deviceID) else {
                throw NativeEnrollmentError.wrongApprovedDevice
            }
            current = try persistMigration(.keyAttached(origin: origin, pending: pending, principal: principal),
                                           for: current, generation: generation)
        }
        if case let .keyAttached(origin, pending, principal) = current.sessionMigration {
            let proof = pending.proof
            let transport = try HTTPSClientAPITransport(origin: origin, bearer: proof.bearer)
            defer { transport.close() }
            try await NativeSignInAPI(transport: transport).verifyMigrationPrincipal(principal)
            try await readPendingMigrationFeed(transport, cursor: lifecycle.migrationCursor)
            let signature = try proof.activationSignature()
            current = try persistMigration(.activating(origin: origin, proof: proof, signature: signature),
                                           for: current, generation: generation)
        }
        if case let .activating(origin, proof, signature) = current.sessionMigration {
            guard activationGeneration == generation else { return }
            await lifecycle.deactivate()
            guard activationGeneration == generation else { return }
            try await finishSessionMigration(current, origin: origin, proof: proof, signature: signature)
            guard activationGeneration == generation else { return }
            try await activate(material)
        }
    }

    private func readPendingMigrationFeed(_ transport: HTTPSClientAPITransport, cursor: Rev?) async throws {
        if let cursor {
            do {
                _ = try await transport.changeBatch(after: cursor)
                return
            } catch let error as APIError where error.status == 410 {
                // Recover a baseline without publishing into the live legacy model.
            }
        }
        let writer = ServerModelSyncWriter(store: ServerModelV2Store(fileURL: nil),
                                           transport: transport, errors: NoopErrorLog())
        let baseline = try await writer.rebaseline()
        _ = try await transport.changeBatch(after: baseline)
    }

    private func finishSessionMigration(_ record: NativeEnrollmentRecord, origin: URL,
                                        proof: NativeSessionProof, signature: String) async throws {
        let generation = activationGeneration
        let transport = try HTTPSClientAPITransport(origin: origin, bearer: proof.bearer)
        defer { transport.close() }
        try await NativeSignInAPI(transport: transport).completeMigration(signature: signature)
        _ = try persistMigration(.active(origin: origin, proof: proof), for: record, generation: generation)
    }

    private func persistMigration(_ phase: NativeSessionMigration, for record: NativeEnrollmentRecord,
                                  generation: UUID) throws -> NativeEnrollmentRecord {
        guard activationGeneration == generation else { throw NativeJoinError.superseded }
        try enrollment.saveSessionMigration(phase, for: record)
        guard let saved = try enrollment.load() else { throw NativeEnrollmentError.invalidIdentity }
        activeEnrollmentRecord = saved
        return saved
    }

    func refreshLive() async {
#if DEBUG
        if isIsolatedRelayTestSeed { return }
#endif
        guard case let .live(presentation) = state, !presentation.isLocalExample else { return }
        presentation.beginRefresh()
        defer { presentation.endRefresh() }
        let checkBlockedPush = takeForegroundActivationPushCheck()
        notificationSynchronized = false
        let result = await refreshOperation(checkBlockedPush)
        guard case let .live(current) = state, current === presentation else { return }
        presentation.applyRefreshResult(result)
        if let scope = firstAgentScope, pendingFirstAgentAction(for: scope.context.identity) != nil {
            Task { await sendPendingFirstAgentAction(for: scope) }
        }
        notificationSynchronized = result.relayConfirmed && result.confirmedContext == presentation.notificationContext
        await resolveMessageDeepLink(synchronized: notificationSynchronized)
        do { try await migrateSessionIfAvailable() }
        catch {
            diagnostics.record(area: .connection, phase: .approvedConnection, transition: .failed, error: error)
        }
    }

    private func resolveMessageDeepLink(synchronized: Bool) async {
        guard didFinishRestoring, !isSwitchingForMessageLink,
              let deepLink = pendingMessageDeepLink,
              await prepareMessageLinkAccount(deepLink),
              pendingMessageDeepLink == deepLink,
              case let .live(presentation) = state,
              !presentation.isReadOnly, !presentation.isLocalExample,
              pendingMessageDeepLinkProfile.map({ $0 == presentation.notificationContext.identity }) ?? true
        else { return }
        selectedArchivedAccount = nil
        selectedArchivedPresentation = nil
        isShowingDisconnectedArchive = false
        let key = messageKey(for: deepLink, in: presentation)
        if presentation.isRetracted(key) {
            navigateToMessage(key, in: presentation, from: deepLink)
            pendingMessageDeepLink = nil
            notificationNavigationMessage = "The sender retracted this message."
        } else if presentation.request(for: key) != nil {
            navigateToMessage(key, in: presentation, from: deepLink)
            notificationNavigationMessage = nil
            pendingMessageDeepLink = nil
        } else {
            if pendingMessageDeepLinkIssuedKey != key {
                navigateToMessage(key, in: presentation, from: deepLink)
            }
            notificationNavigationMessage = synchronized
                ? "This message was never sent to this Harklight inbox."
                : "This message hasn't arrived yet. Harklight will keep checking while it's open."
        }
    }

    private func takeForegroundActivationPushCheck() -> Bool {
        let shouldCheck = foregroundActivationPushCheckPending
        foregroundActivationPushCheckPending = false
        return shouldCheck
    }

    private func nextNotificationNavigationSerial(atLeast serial: UInt64) -> UInt64 {
        notificationNavigationSerial = max(notificationNavigationSerial &+ 1, serial)
        return notificationNavigationSerial
    }

    func notificationRouteWasApplied(serial: UInt64) {
        guard notificationNavigation?.serial == serial else { return }
        notificationNavigation = nil
    }

    func notificationChatRouteWasOpened(serial: UInt64) {
        guard let route = notificationNavigation, route.serial == serial, route.opensChat,
              route.request != nil else { return }
        var consumed = route
        consumed.opensChat = false
        notificationNavigation = consumed
    }

    func handleNotification(lifecycle: NativeRelayLifecycle = .shared) async {
        guard didFinishRestoring, let payload = notificationRouter.pendingV2Tap else { return }
        notificationRouter.pendingV2Tap = nil
        await openNotification(payload, lifecycle: lifecycle)
    }

    func dismissNotificationNavigationMessage() {
        notificationNavigationMessage = nil
    }

    func cancelPendingNotification() {
        pendingNotificationRetry = nil
        notificationNavigationMessage = nil
    }

    func retryPendingNotification() async {
        guard let pending = pendingNotificationRetry else { return }
        await openNotification(pending.payload, lifecycle: pending.lifecycle)
    }

    private func openNotification(_ payload: JSONValue, lifecycle: NativeRelayLifecycle) async {
        let recipient = await lifecycle.pushRecipient(payload)
        switch recipient {
        case .missing:
            notificationNavigationMessage = "This notification is for a Harklight account that isn't on this device."
            return
        case .ambiguous:
            notificationNavigationMessage = "This notification could match more than one Harklight account."
            return
        case let .account(account):
            do { try await switchAccount(to: account, lifecycle: lifecycle) }
            catch {
                notificationNavigationMessage = "Could not open the account for this notification."
                return
            }
            await lifecycle.readMissingPushIdentity()
        case .unresolved:
            break
        }
        guard let destination = await lifecycle.v2DestinationForPush(payload, synchronize: false),
              case let .live(presentation) = state,
              !presentation.isReadOnly, !presentation.isLocalExample,
              lifecycle.isActive(for: presentation.notificationContext),
              destination.locator.map({
                  $0.request.accountScope == presentation.notificationContext.identity.personID &&
                  $0.deviceID == presentation.notificationContext.identity.deviceID
              }) ?? true else { return }
        do {
            try presentation.refreshFromDurableStore()
        } catch {
            notificationNavigationMessage = "Could not load this notification."
            return
        }
        let attempt = UUID()
        pendingNotificationRetry = destination.isPending ? (attempt, payload, lifecycle) : nil
        publishNotificationDestination(destination, in: presentation)
        // The destination is visible before this potentially slow network work.
        _ = await lifecycle.refreshV2ForPush(payload)
        guard case let .live(current) = state, current === presentation,
              lifecycle.isActive(for: presentation.notificationContext) else { return }
        try? presentation.refreshFromDurableStore()
        guard destination.isPending, pendingNotificationRetry?.id == attempt else { return }
        let resolved = await lifecycle.v2DestinationForPush(payload, synchronize: false)
        guard pendingNotificationRetry?.id == attempt,
              case let .live(current) = state, current === presentation,
              lifecycle.isActive(for: presentation.notificationContext) else { return }
        if let resolved, !resolved.isPending {
            pendingNotificationRetry = nil
            publishNotificationDestination(resolved, in: presentation)
        } else {
            notificationNavigationMessage = "This notification's message has not loaded yet."
        }
    }

    private func publishNotificationDestination(_ destination: NativePushDestination,
                                                in presentation: LivePresentationStore) {
        let locator = destination.locator
        notificationRouter.receive(locator: locator)
        guard let intent = notificationRouter.intent else { return }
        handledNotificationSerial = intent.serial
        pendingMessageDeepLink = nil
        selectedArchivedAccount = nil
        selectedArchivedPresentation = nil
        isShowingDisconnectedArchive = false
        presentation.selectRequest(locator?.request)
        // URL and notification intents share the workspace's navigation serial.
        let serial = nextNotificationNavigationSerial(atLeast: intent.serial)
        notificationNavigation = NativeInboxNavigation(serial: serial, request: locator?.request,
            opensChat: destination.opensChat, chatEntryID: locator?.entryID,
            isPushed: destination.isPending, opensInbox: destination.opensInbox)
        notificationNavigationMessage = nil
        notificationRouter.consumed()
    }
    func retryForegroundConnection() async {
        guard case .live = state, let record = activeEnrollmentRecord else { return }
        if guidedJoin.currentAccount?.sameNotificationProfile(as: record) == true,
           !hasDeviceSession {
            await guidedJoin.retryApprovedConnection()
        } else {
            await refreshLive()
        }
    }
}

/// C's admitted presentation is the only live view feed. Its revision stream
/// reflects replay visibility and durable edits without a second H journal.

#if DEBUG
extension NativeAppLaunch {
    /// UI-test seam: the saved account's local store cannot be read for the
    /// first seconds of this launch, as happens while the phone is locked.
    static func unreadableAtLaunch(
        _ open: @escaping @Sendable () throws -> any PendingActionPersistence
    ) -> @Sendable () throws -> any PendingActionPersistence {
        let readableAt = ProcessInfo.processInfo.systemUptime + 10
        return {
            if ProcessInfo.processInfo.systemUptime < readableAt {
                throw AttentionStoreError.persistence("The local store is unreadable in this test.")
            }
            return try open()
        }
    }

    static func makeFYITestStore(includeProgress: Bool = false, progressPercent: Int? = nil,
                                 progressSeen: Bool = false, progressTerminal: String = "",
                                 messageKindFixture: MessageKindValue? = nil,
                                 gardenSeen: Bool = false, museumSeen: Bool = false,
                                 includeBulk: Bool = false, repliedFixture: Bool = false,
                                 includeBulkReplied: Bool = false,
                                 includeInboxSortRows: Bool = false,
                                 typingLoad: Bool = false,
                                 digestCompression: Bool = false,
                                 acknowledgesFYIs: Bool = false,
                                 threadGroups: Bool = false) throws -> LivePresentationStore {
        // Typing load: the bulk Inbox, one open Chat with a long history, and
        // the saved-actions file on disk, so typing exercises real saves.
        let includeBulk = includeBulk || typingLoad
        // Measure the large list opening from Inbox, free of the other fixture's restored selection.
        let fixtureID = includeInboxSortRows ? "inbox-order-fixture" : (repliedFixture ? "fyi-tab-fixture" : "fyi-fixture")
        let personID = includeBulk || includeBulkReplied || !progressTerminal.isEmpty || messageKindFixture != nil
            ? ExactText(UUID().uuidString) : ExactText(fixtureID)
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("fixture.invalid"),
            personID: personID, deviceID: ExactText("fixture-device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let model = ServerModelV2Store(fileURL: nil)
        let gardenKind = messageKindFixture == nil ? "" : #""message_kind":"success","#
        let museumKind = messageKindFixture == nil ? "" : #""message_kind":"blocker","#
        // The wire action remains Seen. The negotiated API presents it as Acknowledge.
        let acknowledgement = acknowledgesFYIs ? #""answer_ui":{"schema":"attention-client.actions/1","actions":[{"id":"seen","label":"Seen","kind":"value","value":{"acknowledgment":"seen"}}]},"# : ""
        let gardenBody = "The community garden reopened after repairs." + (digestCompression
            ? " [Garden guide](https://example.org)." + String(repeating: " Volunteers will help visitors find the new beds and share tips for the growing season.", count: 12)
            : "")
        let museumBody = digestCompression
            ? #"Five reference lines Second Third Fourth Fifth"#
            : "The museum is open late on Fridays. Visit the sculpture gallery before 8 p.m. and pick up a free map in the foyer. Details at https://example.org."
        // Two title-only neighbors make any change in the first survivor's
        // native cell height visible as a change in the distance between them.
        let museumBodyField = acknowledgesFYIs ? "" : #","body":"\#(museumBody)""#
        let libraryNeighbor = acknowledgesFYIs ? #"""
            ,{"item_id":"fyi-library","rev":2,"sender":"fixture:community",
              "request_revision":1,"created_at_ms":1700000002000,"seen":false,
              "message":{"message_type":"fyi","title":"Library schedule"},
              "files":[],"chat":{"started":false},"rank":{"key":"c","score":0.3,"section":"current"}}
            """# : ""
        // Separate pages with opaque server and legacy-shaped identifiers. The
        // sender label in the payload does not determine the stored request key.
        var pages = [
            #"""
            {"rev":1,"counts":{"unresolved":1},"items":[
                {"item_id":"legacy/fyi-garden","rev":1,"sender":"app:fixture/community",
                 "request_revision":1,"created_at_ms":1700000000000,"seen":\#(gardenSeen),
                 "message":{"message_type":"fyi",\#(gardenKind)\#(acknowledgement)"title":"Community garden",
                            "body":"\#(gardenBody)"},
                 "files":[],"chat":{"started":false},"rank":{"key":"a","score":0.9,"section":"current"}}
            ]}
            """#,
            #"""
            {"rev":2,"counts":{"unresolved":\#(acknowledgesFYIs ? 3 : 2)},"items":[
                {"item_id":"i-204","rev":2,"sender":"fixture:community",
                 "request_revision":1,"created_at_ms":1700000001000,"seen":\#(museumSeen),
                 "message":{"message_type":"fyi",\#(museumKind)"title":"Museum hours"\#(museumBodyField)},
                 "files":[],"chat":{"started":false},"rank":{"key":"b","score":0.5,"section":"current"}}
                \#(libraryNeighbor)
            ]}
            """#
        ]
        if threadGroups {
            pages = [fyiThreadGroupsTestPage]
        }
        if includeProgress {
            pages.append(fyiProgressTestPage(progressPercent: progressPercent, progressSeen: progressSeen,
                                             progressTerminal: progressTerminal,
                                             kind: messageKindFixture, revision: 3))
        }
        if includeInboxSortRows {
            pages.append(#"""
            {"rev":3,"counts":{"unresolved":4},"items":[
                {"item_id":"sort-higher","rev":3,"sender":"fixture:sort","request_revision":1,
                 "created_at_ms":1700000000000,"seen":false,
                 "message":{"title":"Older priority message","created_at":1700345600000},
                 "files":[],"chat":{"started":false},"rank":{"key":"c","score":0.9,"section":"current"}},
                {"item_id":"sort-newer","rev":3,"sender":"fixture:sort","request_revision":1,
                 "created_at_ms":1700172800000,"seen":false,
                 "message":{"title":"Newest posted message","created_at":1700086400000},
                 "files":[],"chat":{"started":false},"rank":{"key":"d","score":0.2,"section":"current"}},
                {"item_id":"sort-answered","rev":3,"sender":"fixture:sort","request_revision":1,
                 "created_at_ms":1700000008000,"seen":true,
                 "message":{"title":"Replied sort example"},
                 "terminal":{"state":"answered","at_ms":1700000008001,"answer":{"kind":"reply","text":"Confirmed"}},
                 "files":[],"chat":{"started":false},"rank":{"key":"e","score":0.1,"section":"resolved"}}
            ]}
            """#)
        }
        for page in pages {
            try model.apply(APIInboxPage(json: JSONValue.parse(Data(page.utf8))))
        }
        let dropped = #"{"item_id":"gone","rev":4,"sender":"unrelated:fixture","request_revision":1,"seen":false,"message":{"message_type":"fyi","title":"Removed FYI"},"files":[],"chat":{"started":false},"rank":{"key":"d","score":0.8,"section":"current"}}"#
        let olderPage = try APIInboxPage(json: JSONValue.parse(Data(#"{"rev":4,"counts":{"unresolved":3},"items":[\#(dropped)]}"#.utf8)))
        try model.apply(olderPage)
        try model.apply([ServerModelV2Store.Change(rev: 5, kind: "item_removed",
            data: Data(#"{"item_id":"gone"}"#.utf8))], cursor: 5)
        try model.apply(olderPage)
        if includeBulkReplied {
            let active = fyiBulkTestChanges(indices: 0..<135, firstRevision: 6, openCount: 135)
            let seen = fyiBulkTestChanges(indices: 135..<1035, firstRevision: 141, openCount: 0, allSeen: true)
            try model.apply(active + seen, cursor: 1040)
        } else if includeBulk {
            try model.apply(fyiBulkTestChanges(indices: 0..<840, firstRevision: 6, openCount: 135), cursor: 845)
        }
        if typingLoad {
            try model.apply([ServerModelV2Store.Change(rev: 900, kind: "item", data: Data(#"""
                {"item_id":"typing-chat","rev":900,"sender":"fixture:studio","request_revision":1,
                 "created_at_ms":1700000009000,"seen":true,
                 "message":{"title":"Long chat","body":"A conversation with a long history."},
                 "files":[],"chat":{"available":true,"started":true},
                 "rank":{"key":"0","score":1,"section":"current"}}
                """#.utf8))], cursor: 900)
            let entries = (1...300).map { index in
                #"""
                {"entry_id":"e-\#(index)","item_id":"typing-chat","rev":\#(900 + index),"position":\#(index),
                 "kind":"reply","author":"\#(index.isMultiple(of: 2) ? "origin" : "person")",
                 "at_ms":\#(1700000009000 + index * 1000),"request_revision":1,
                 "text":"Message \#(index) in a long conversation, long enough to wrap onto a second line.","files":[]}
                """#
            }.joined(separator: ",")
            try model.apply(APIEntriesPage(json: JSONValue.parse(Data(
                ("{\"rev\":1200,\"entries\":[" + entries + "],\"older\":false}").utf8))),
                of: ExactText("typing-chat"))
        }
        let cached = ServerModelV2Projection.cachedState(model.snapshot, identity: identity)
        let persistence: any PendingActionPersistence = typingLoad
            ? FilePendingActionPersistence(directoryURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("harklight-typing-load-\(UUID().uuidString)", isDirectory: true))
            : MemoryPendingActionPersistence()
        let repo = try ClientRepository(context: context, persistence: persistence)
        try repo.restoreCachedServerState(cached, context: context)
        let store = try LivePresentationStore(store: repo, context: context)
        store.usesAcknowledgementInUITest = acknowledgesFYIs
        store.marksViewedLocallyInUITest = ProcessInfo.processInfo.arguments.contains("--harklight-test-viewed-on-open")
        return store
    }

    /// Two threads of two FYIs each and one lone FYI, all from one sender.
    /// West trail has High priority; Island ferry's Urgent FYI is already
    /// seen, so the newer Island ferry FYI and the lone FYI tie at Normal.
    private static let fyiThreadGroupsTestPage: String = {
        func item(_ id: String, _ title: String, _ body: String, minute: UInt64, thread: String?,
                  level: String, seen: Bool, rank: String, kind: String? = nil) -> String {
            let threadField = thread.map { #","thread":"\#($0)""# } ?? ""
            let kindField = kind.map { #""message_kind":"\#($0)","# } ?? ""
            return #"""
            {"item_id":"\#(id)","rev":1,"sender":"fixture:park","request_revision":1,
             "created_at_ms":\#(1_700_000_000_000 + minute * 60_000),"acknowledged":false,"seen":\#(seen),
             "message":{"message_type":"fyi",\#(kindField)"title":"\#(title)","body":"\#(body)",
                        "answer_ui":{"schema":"attention-client.actions/1","actions":[
                            {"id":"seen","label":"Seen","kind":"value","value":{"acknowledgment":"seen"}}]}},
             "files":[],"chat":{"started":false},
             "rank":{"key":"\#(rank)","level":"\#(level)","section":"current"}\#(threadField)}
            """#
        }
        let items = [
            item("fyi-ferry-restored", "Ferry service restored", "The noon sailing will leave from Pier 2.",
                 minute: 68, thread: "Island ferry service", level: "normal", seen: false, rank: "a", kind: "success"),
            item("fyi-detour-map", "Detour map ready", "The new map shows the route around the bridge.",
                 minute: 57, thread: "West trail detour", level: "normal", seen: false, rank: "b"),
            item("fyi-ferry-canceled", "Morning ferry canceled", "High winds stopped the morning crossing.",
                 minute: 32, thread: "Island ferry service", level: "now", seen: true, rank: "c"),
            item("fyi-footbridge", "Footbridge closed", "Use the west trail until the bridge reopens.",
                 minute: 25, thread: "West trail detour", level: "high", seen: false, rank: "d"),
            item("fyi-field-guide", "Field guide printed", "Copies are at the visitor center.",
                 minute: 0, thread: nil, level: "normal", seen: false, rank: "e", kind: "success")
        ]
        return #"{"rev":1,"counts":{"unresolved":5},"items":["# + items.joined(separator: ",") + "]}"
    }()

    static func fyiBulkTestChanges(indices: Range<Int>, firstRevision: Int,
                                   openCount: Int, allSeen: Bool = false) -> [ServerModelV2Store.Change] {
        func item(_ index: Int, revision: Int, ended: Bool) -> String {
            let type = index.isMultiple(of: 2) ? #""message_type":"fyi","# : ""
            let terminal: String
            if !ended { terminal = "" }
            else if !allSeen && index.isMultiple(of: 7) { terminal = #","terminal":{"state":"superseded","at_ms":1700000003000}"# }
            else if !allSeen && index.isMultiple(of: 11) { terminal = #","terminal":{"state":"retracted","at_ms":1700000003000}"# }
            else if !allSeen && index.isMultiple(of: 13) { terminal = #","terminal":{"state":"expired","at_ms":1700000003000}"# }
            else { terminal = #","terminal":{"state":"answered","at_ms":1700000003000,"answer":{"kind":"seen"}}"# }
            return #"""
            {"item_id":"fyi-\#(index)","rev":\#(revision),"sender":"fixture:community",
             "request_revision":1,"created_at_ms":\#(1700000003000 + index),"seen":false,"message":{\#(type)"title":"Bulletin \#(index)",
             "answer_ui":{"schema":"attention-client.actions/1","actions":[
                 {"id":"seen","label":"Seen","kind":"value","value":{"acknowledgment":"seen"}}]}},
             "files":[],"chat":{"started":false},"rank":{"key":"\#(index)","section":"current"}\#(terminal)}
            """#
        }

        return indices.enumerated().map { offset, index in
            let revision = firstRevision + offset
            return ServerModelV2Store.Change(rev: UInt64(revision), kind: "item",
                data: Data(item(index, revision: revision, ended: index >= openCount).utf8))
        }
    }

    static func makeThreadShowTestStore() throws -> LivePresentationStore {
        try makeInboxSortReviewTestStore(.thread)
    }

    private enum InboxSortTestScenario: String {
        case thread = "--harklight-test-inbox-sort-thread"
        case completedThread = "--harklight-test-completed-thread"
        case threadNavigation = "--harklight-test-thread-navigation"
        case threadRowStyling = "--harklight-test-thread-row-styling"
        case reply = "--harklight-test-inbox-sort-reply"
        case dates = "--harklight-test-inbox-sort-dates"
        case mixedRetractions = "--harklight-test-inbox-sort-retractions"
    }

    private static func makeInboxSortReviewTestStore(_ scenario: InboxSortTestScenario) throws -> LivePresentationStore {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("fixture.invalid"),
            personID: ExactText(scenario == .threadNavigation ? "thread-navigation" : "inbox-sort-review"),
            deviceID: ExactText("fixture-device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let threadNameOverride = ProcessInfo.processInfo.arguments
            .first { $0.hasPrefix("--harklight-test-thread-name=") }
            .map { String($0.dropFirst("--harklight-test-thread-name=".count)) }
        let syntheticThread = ExactText(threadNameOverride ?? (scenario == .threadNavigation ? "Workshop plans" : "sort-review-thread"))
        typealias Fixture = (id: String, title: String, time: UInt64, thread: ExactText?)
        var fixtures: [Fixture]
        switch scenario {
        case .completedThread:
            let completed = ExactText(threadNameOverride ?? "Thread view test")
            let mixed = ExactText("Mixed workshop thread")
            fixtures = [
                ("done-followup", "Thread view test — follow-up", 1_700_000_004_000, completed),
                ("done-color", "Thread view test — choose a color", 1_700_000_003_000, completed),
                ("done-second", "Thread view test — second note", 1_700_000_002_000, completed),
                ("done-first", "Thread view test — first note", 1_700_000_001_000, completed),
                ("done-mixed-open", "Workshop question", 1_700_000_000_900, mixed),
                ("done-mixed-answered", "Workshop answer", 1_700_000_000_800, mixed),
                ("done-standalone", "Standalone answer", 1_700_000_000_700, nil)
            ]
        case .threadNavigation:
            fixtures = [
                ("thread-open", "Workshop update", 1_700_000_003_000, syntheticThread),
                ("thread-next", "Workshop agenda", 1_700_000_002_500, syntheticThread),
                ("standalone", "Visitor hours", 1_700_000_002_000, nil),
                ("thread-seen", "Workshop reminder", 1_700_000_001_000, syntheticThread),
                ("thread-answered", "Workshop confirmation", 1_700_000_000_000, syntheticThread)
            ]
        case .threadRowStyling:
            let workshop = ExactText("Workshop previews")
            fixtures = [
                ("style-request", "Confirm the schedule", 1_700_000_006_000, workshop),
                ("style-note", "Workshop setup", 1_700_000_005_000, workshop),
                ("style-confirmation", "Room reserved", 1_700_000_004_000, workshop)
            ]
        case .thread:
            fixtures = (1...18).map { index in
                let batchTime: UInt64 = index <= 10 ? 1_700_000_003_000 : 1_700_000_000_000
                return ("filler-\(index)", "Inbox message \(index)", batchTime + UInt64(index), nil)
            }
            fixtures.append(("thread-first", "First in thread", 1_700_000_001_000, syntheticThread))
            fixtures += (1...12).map { index in
                ("thread-\(index)", "Thread message \(index)", 1_700_000_001_000 + UInt64(index), syntheticThread)
            }
            fixtures.append(("thread-selected", "Selected thread message", 1_700_000_002_000, syntheticThread))
        case .reply:
            fixtures = [
                ("reply-parent", "Cached reply parent", 1_700_000_000_000, nil),
                ("dated-message", "Dated Inbox message", 1_700_172_800_000, nil)
            ]
        case .dates:
            fixtures = [("reply-parent", "Shared date fixture", 1_700_000_000_000, nil)]
        case .mixedRetractions:
            fixtures = [
                ("reply-parent", "Mixed Inbox reply parent", 1_700_000_000_000, nil),
                ("withdrawn-old", "Earlier withdrawn message", 1_700_086_400_000, nil),
                ("dated-message", "Dated Inbox message", 1_700_172_800_000, nil),
                ("withdrawn-new", "Later withdrawn message", 1_700_259_200_000, nil)
            ]
        }

        let model = ServerModelV2Store(fileURL: nil)
        let authored = scenario == .dates ? #","created_at":1700345600000"# : ""
        let retractedAt = UInt64(Date.now.timeIntervalSince1970 * 1_000)
        let items = try fixtures.enumerated().map { index, fixture in
            let ask: String
            switch fixture.id {
            case "done-first", "done-second":
                ask = #","ask":"Show me a few related messages.""#
            case "done-color", "done-followup":
                ask = #","ask":"Show me a choice and a follow-up.""#
            case "thread-open", "thread-next", "thread-answered":
                ask = #","ask":"Plan the workshop.""#
            case "style-request", "style-note":
                ask = #","ask":"Prepare for the workshop.""#
            case "style-confirmation":
                ask = #","ask":"Reserve the room.""#
            default:
                ask = ""
            }
            let isFYI = ["done-first", "done-second", "done-followup"].contains(fixture.id)
            let type = isFYI || fixture.id == "style-note" ? #""message_type":"fyi","# : ""
            let body: String
            switch fixture.id {
            case "style-request": body = #","body":"Can we start at ten? The visiting speakers arrive at nine.""#
            case "style-note": body = #","body":"The handouts are printed and the projector is ready.""#
            case "style-confirmation": body = #","body":"The room is reserved for the morning workshop.""#
            default: body = ""
            }
            let state: String
            switch fixture.id {
            case _ where fixture.id.hasPrefix("withdrawn-"):
                state = #","terminal":{"state":"retracted","at_ms":\#(retractedAt)}"#
            case _ where isFYI:
                state = #","terminal":{"state":"answered","at_ms":1700000005000,"answer":{"kind":"seen"}}"#
            case "done-color":
                state = #","terminal":{"state":"answered","at_ms":1700000005000,"answer":{"kind":"choice","id":"blue","label":"Blue"}}"#
            case "done-mixed-answered", "done-standalone":
                state = #","terminal":{"state":"answered","at_ms":1700000005000,"answer":{"kind":"reply","text":"Confirmed"}}"#
            case "thread-seen":
                state = #","terminal":{"state":"answered","at_ms":1700000004000,"answer":{"kind":"seen"}}"#
            case "thread-answered", "style-confirmation", _ where scenario == .dates:
                state = #","terminal":{"state":"answered","at_ms":1700345600001,"answer":{"kind":"reply","text":"Confirmed"}}"#
            default:
                state = ""
            }
            return try APIItem(json: JSONValue.parse(Data(#"""
            {"item_id":"\#(fixture.id)","rev":1,"sender":"fixture:sort","request_revision":1,
             "created_at_ms":\#(fixture.time),"seen":\#(isFYI),"message":{\#(type)"title":"\#(fixture.title)"\#(authored)\#(ask)\#(body)},
             "files":[],"chat":{"started":false},"rank":{"key":"\#(100 + index)","section":"current"}\#(state)}
            """#.utf8)))
        }
        try model.rebaseline(items: items, counts: APICounts(unresolved: fixtures.count), position: 1)

        let replyID = ExactText("cached-reply")
        let includesReply = scenario != .thread && scenario != .threadNavigation &&
            scenario != .threadRowStyling && scenario != .completedThread
        if includesReply {
            let page = try APIEntriesPage(json: JSONValue.parse(Data(#"""
            {"rev":1,"older":false,"entries":[
                {"entry_id":"cached-reply","item_id":"reply-parent","rev":1,"position":1,"kind":"reply",
                 "author":"origin","request_revision":1,"text":"A cached reply","files":[]}
            ]}
            """#.utf8)))
            try model.apply(page, of: ExactText("reply-parent"))
        }
        let cached = ServerModelV2Projection.cachedState(model.snapshot, identity: identity)
        let marksViewed = ProcessInfo.processInfo.arguments.contains("--harklight-test-viewed-on-open")
        let entries = fixtures.map { fixture in
            let key = ServerModelV2Projection.key(for: ExactText(fixture.id),
                sender: ExactText("fixture:sort"), identity: identity)
            return InboxViewEntry(key: key, thread: fixture.thread, itemCreatedAtMilliseconds: fixture.time,
                                  itemSeen: ["done-first", "done-second", "done-followup"].contains(fixture.id) ? true : nil,
                                  itemViewed: marksViewed ? false : nil)
        }
        let section: InboxFreeSection? = scenario == .dates ? .init(state: .history, group: .common) : nil
        var references = entries.map { InboxViewListItem(kind: .message, key: $0.key, freeSection: section) }
        var conversations = cached.conversations
        if includesReply, let parent = entries.first?.key {
            conversations[parent]?.facts[replyID] =
                ConversationTurnFacts(localLiveArrivalAtMilliseconds: 1_700_432_000_000)
            let reply = InboxViewListItem(kind: .reply, key: parent, conversationSequence: 1,
                openAtConversationSequence: 1, unseenCount: 1,
                freeSection: scenario == .dates ? .init(state: .active, group: .common) : nil,
                postedAtMilliseconds: scenario == .dates ? 1_700_172_800_000 : nil)
            if scenario == .dates {
                references.insert(reply, at: 0)
            } else {
                references.append(reply)
            }
        }
        if scenario == .mixedRetractions {
            // Server priority places one ordinary row on either side of the reply.
            references = [references[1], references[2], references[4], references[3], references[0]]
        }
        let view = InboxView(revision: ExactText("sort-review"), entries: entries, listItems: references,
                             freeOrderVersion: scenario == .dates ? 1 : nil)
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        func restore(currentKeys: Set<RequestKey>?) throws {
            try repository.restoreCachedServerState(CachedAttentionServerState(identity: identity,
                requests: cached.requests, remoteStates: cached.remoteStates, cursor: 1, conversationCursor: 1,
                conversations: conversations, inboxView: view, currentRequestKeys: currentKeys), context: context)
        }

        let testsCachedOutcomes = scenario == .completedThread &&
            ProcessInfo.processInfo.arguments.contains("--harklight-test-cached-thread-outcomes")
        if testsCachedOutcomes {
            // This acknowledged FYI is still in local history but absent from
            // the current bounded Inbox snapshot until the fixture refreshes.
            let keys = cached.currentRequestKeys ?? Set(cached.requests.keys)
            try restore(currentKeys: Set(keys.filter { $0.messageID != ExactText("done-first") }))
        } else {
            try restore(currentKeys: cached.currentRequestKeys)
        }
        let presentation = try LivePresentationStore(store: repository, context: context)
        presentation.marksViewedLocallyInUITest = marksViewed
        if testsCachedOutcomes {
            presentation.refreshCompletedThreadFixture = { [weak presentation] in
                try restore(currentKeys: cached.currentRequestKeys)
                try presentation?.refreshFromDurableStore()
            }
        }
        return presentation
    }

    static func fyiProgressTestPage(progressPercent: Int?, progressSeen: Bool,
                                                 progressTerminal: String = "", kind: MessageKindValue? = nil,
                                                 revision: Int,
                                                 requestRevision: Int? = nil,
                                                 title: String = "Progress with a Seen response",
                                                 wireType: MessageTypeValue = .progress) -> String {
        let progress = progressPercent.map {
            #"{"percent":\#($0),"updated_at":"2026-11-24T00:00:00Z","stage":"","segments":[{"stage":"","width":\#($0)}]}"#
        } ?? #"{"percent":100}"#
        let terminal = progressTerminal.isEmpty ? "" : #","terminal":\#(progressTerminal)"#
        let kindField = kind.map { #""message_kind":"\#($0.rawValue)","# } ?? ""
        return #"""
        {"rev":\#(revision),"counts":{"unresolved":3},"items":[
            {"item_id":"progress-fyi","rev":\#(revision),"sender":"fixture:community",
             "request_revision":\#(requestRevision ?? revision),"created_at_ms":1700000002000,"seen":\#(progressSeen),
             "message":{"message_type":"\#(wireType.rawValue)",\#(kindField)"title":"\#(title)",
                        "progress":\#(progress),
                        "answer_ui":{"schema":"attention-client.actions/1","actions":[
                            {"id":"seen","label":"Seen","kind":"value","value":{"acknowledgment":"seen"}}]}},
             "files":[],"chat":{"started":false},"rank":{"key":"c","score":0.5,"section":"current"}\#(terminal)}
        ]}
        """#
    }
}
#endif

/// The outer page sheet stays on screen when Focus replaces its Safari page.
/// Each Safari controller is presented inside that sheet's presentation context.
private final class PushedSafariSheet: UIViewController, @preconcurrency SFSafariViewControllerDelegate {
    private let browserContext = UIViewController()
    private var pendingURL: URL?
    private var isChangingPage = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        // Keep the native grabber's touch area outside Safari's modal context
        // so the sheet can still handle its system swipe-to-dismiss gesture.
        browserContext.definesPresentationContext = true
        addChild(browserContext)
        let browserView = browserContext.view!
        browserView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(browserView)
        NSLayoutConstraint.activate([
            browserView.topAnchor.constraint(equalTo: view.topAnchor, constant: 20),
            browserView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            browserView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            browserView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        browserContext.didMove(toParent: self)
    }

    func show(_ url: URL) {
        pendingURL = url
        applyPendingPage()
    }

    private func applyPendingPage() {
        guard !isChangingPage, let url = pendingURL, !isBeingDismissed else { return }
        isChangingPage = true
        if let safari = browserContext.presentedViewController {
            // Safari takes its URL at initialization. The sheet remains presented
            // while we replace the modal controller whose context is this sheet.
            safari.dismiss(animated: false) { [weak self] in self?.finishedChangingPage() }
        } else {
            pendingURL = nil
            let safari = SFSafariViewController(url: url)
            safari.delegate = self
            safari.transitioningDelegate = nil
            safari.modalPresentationStyle = .overCurrentContext
            browserContext.present(safari, animated: false) { [weak self] in self?.finishedChangingPage() }
        }
    }

    private func finishedChangingPage() {
        isChangingPage = false
        applyPendingPage()
    }

    func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
        presentingViewController?.dismiss(animated: true)
    }
}
