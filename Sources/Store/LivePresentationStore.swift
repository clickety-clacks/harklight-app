import AttentionDomain
import HarklightNativeRelay
import Foundation
import CryptoKit
import Observation
import Security
import UIKit
import UserNotifications

struct StaleAnswerDialog: Identifiable, Equatable, Sendable {
    var id: UUID { operationID }
    let operationID: UUID
    let requestKey: RequestKey
    let submittedRevision: UInt64
    let currentRevision: UInt64
    let title: String
    let body: String

    var latestContent: String { body.isEmpty ? title : "\(title)\n\n\(body)" }

    var message: String {
        "The message changed after you saw version \(submittedRevision). The new version (\(currentRevision)) is shown here:\n\n\(latestContent)\n\nReview it and answer again."
    }

    var localizedMessage: LocalizedStringResource {
        "The message changed after you saw version \(submittedRevision). The new version (\(currentRevision)) is shown here:\n\n\(latestContent)\n\nReview it and answer again."
    }
}

private struct NoReplyRoutingState: Sendable {
    let requestRevision: UInt64
    let isNoReply: Bool
    let route: NativeDiagnosticNoReplyRoute?
}

private struct PreparedNoReplyRoutingChange: Sendable {
    let request: RequestKey
    let revision: UInt64
    let operationID: UUID?
    let route: NativeDiagnosticNoReplyRoute
}

private struct PreparedLivePresentationInitialState: Sendable {
    let port: AttentionDomainPort
    let snapshot: PresentationSnapshot
    let requestsByKey: [RequestKey: PresentedRequest]
    let conversationThreads: [RequestKey: ConversationThread]
    let submissionProgress: [RequestKey: InboxSubmissionProgress]
    let submissionPhases: [RequestKey: SubmissionControlPhase]
    let conversationFiles: ConversationFileStorage?
    let replyLedger: ReplyItemLedger
    let preparedReplyArea: PreparedReplyItemAreaReconciliation
    let failedResponseWarnings: [RequestKey: LivePresentationStore.FailedResponseWarning]
    let staleAnswerDialog: StaleAnswerDialog?
}

private struct VersionedPreparedReplyItemAreaReconciliation: Sendable {
    let value: PreparedReplyItemAreaReconciliation
    let generation: UInt64
}

private struct PreparedLivePresentationUpdate: Sendable {
    let requestsByKey: [RequestKey: PresentedRequest]
    let conversationThreads: [RequestKey: ConversationThread]
    let submissionProgress: [RequestKey: InboxSubmissionProgress]
    let submissionPhases: [RequestKey: SubmissionControlPhase]
    let replyItemArea: VersionedPreparedReplyItemAreaReconciliation?
    let failedResponseWarnings: [RequestKey: LivePresentationStore.FailedResponseWarning]
    let warningGeneration: UInt64
    let noReplyRoutingChanges: [PreparedNoReplyRoutingChange]
    let staleAnswerDialog: StaleAnswerDialog?
    let requestKeys: Set<RequestKey>
    let actionErrorRequest: RequestKey?
    let shouldClearActionError: Bool
}

#if DEBUG
/// Allows local examples to present only availability explicitly seeded by the
/// fixture. This is synthetic UI input, never evidence of a Server snapshot.
struct SyntheticFixtureAvailabilityInput: Sendable {
    enum Report: Equatable, Sendable {
        case notListening
    }

    let reportsByRequest: [RequestKey: Report]
}
#endif

@MainActor
@Observable
final class LivePresentationStore {
    struct FailedResponseWarning: Equatable, Sendable {
        let requestRevision: UInt64
        let failedOperationID: UUID?
        let answerKind: SubmissionAnswerKind
        let submittedInputs: [TypedInputRecord]
        let answerDraft: RequestDraft?
        let detail: LocalizedStringResource
        var retryOperationID: UUID?

        var summary: LocalizedStringResource {
            answerKind == .noComment
                ? "Your No comment response was not delivered."
                : "Your response was not delivered."
        }

        var canRetry: Bool {
            failedOperationID != nil && answerDraft != nil
        }
    }

    struct SkippedMessageWarning: Equatable {
        let eventID: UUID
        let requestRevision: UInt64
        let conversationSequence: UInt64
    }

    enum InboxPageAvailability: Equatable {
        case more
        case exhausted
        case unknown
    }

    private struct DraftBufferKey: Hashable, Sendable {
        let request: RequestKey
        let revision: UInt64
    }

    /// Orders draft saves made away from the main actor with the immediate
    /// ones. A background save writes only while it is still the newest
    /// reservation for its draft, so it can never replace newer text that an
    /// immediate save (send, navigation, attachment change) already wrote.
    ///
    /// Reserving and checking take only a short counter lock, so a typing
    /// pause never waits for a write in progress. The write lock is held by a
    /// background save across its check and write, and by an immediate save
    /// across its write; only an explicit immediate save can wait for it.
    private final class DraftWriteGate<Key: Hashable & Sendable>: @unchecked Sendable {
        private let counter = NSLock()
        private let writing = NSRecursiveLock()
        private var generations: [Key: UInt64] = [:]

        func reserve(_ key: Key) -> UInt64 {
            counter.withLock {
                generations[key, default: 0] &+= 1
                return generations[key, default: 0]
            }
        }

        func isCurrent(_ key: Key, generation: UInt64) -> Bool {
            counter.withLock { generations[key] == generation }
        }

        func invalidateAllAndDrain() {
            counter.withLock { generations.removeAll() }
            writing.withLock {}
        }

        /// An immediate write. Every earlier reservation becomes stale at
        /// once; a background write already in progress finishes first, so
        /// this write lands after it.
        func immediate<T>(_ key: Key, _ write: () throws -> T) rethrows -> T {
            counter.withLock { generations[key, default: 0] &+= 1 }
            writing.lock()
            defer { writing.unlock() }
            return try write()
        }

        /// Runs a background write only if no newer reservation or immediate
        /// write exists. Call off the main actor.
        func writeIfCurrent<T>(_ key: Key, generation: UInt64, _ write: () throws -> T) rethrows -> T? {
            writing.lock()
            defer { writing.unlock() }
            guard isCurrent(key, generation: generation) else { return nil }
            return try write()
        }
    }

    /// Chat text committed without announcing a revision, with that revision.
    private struct QuietConversationText: Sendable {
        let draft: ConversationDraft
        let revision: UInt64
    }

    private enum BackgroundDraftSave<Value: Sendable>: Sendable {
        case saved(Value)
        case superseded
        case failed(String)
    }

    private struct ConversationReadKey: Hashable, Sendable {
        let request: RequestKey
        let turnID: ExactText
    }

    /// An explicit Seen tap can precede publication of its durable pending flag.
    private var explicitSeenFlags: [RequestKey: ExplicitSeenFlag] = [:]
    /// Seen (viewed) marks sent and not yet shown by the feed: the request
    /// revision each was for.
    private var localViewed: [RequestKey: UInt64] = [:]
    #if DEBUG
    var rejectFYIOpenInUITest = false
    var usesAcknowledgementInUITest = false
    /// A fixture whose opened messages become Seen (viewed) on this device.
    var marksViewedLocallyInUITest = false
    @ObservationIgnored var refreshAfterOpenCount = 0
    var refreshCompletedThreadFixture: (@MainActor () throws -> Void)?
    #endif

    private struct ExplicitSeenFlag {
        let requestRevision: UInt64
        let storeRevision: UInt64
    }

    private(set) var submissionProgress: [RequestKey: InboxSubmissionProgress] = [:]
    /// Each message's latest answer, No comment or Seen, for the control that
    /// sent it. A pure projection of the store, refreshed with submissionProgress.
    private(set) var submissionPhases: [RequestKey: SubmissionControlPhase] = [:]
    private(set) var conversationThreads: [RequestKey: ConversationThread] {
        didSet {
            conversationThreadValues = conversationThreads
            for (key, observation) in conversationObservations {
                let thread = conversationThreadValues[key]
                if observation.thread != thread { observation.thread = thread }
            }
        }
    }

    @MainActor
    @Observable
    fileprivate final class ConversationObservation {
        var thread: ConversationThread?
        init(thread: ConversationThread?) { self.thread = thread }
    }

    // Keep the lookup unobserved: only the selected thread's value establishes
    // a dependency. The dictionary shares value storage with conversationThreads.
    @ObservationIgnored private var conversationThreadValues: [RequestKey: ConversationThread] = [:]
    @ObservationIgnored private var conversationObservations: [RequestKey: ConversationObservation] = [:]
    private(set) var priorityLevelsState = PriorityLevelsStoreState.empty
    private(set) var priorityLevelsLocalError: LocalizedStringResource?
    private(set) var priorityLevelsRelayConfirmed = false
    private var pendingConversationTextByBinding: [ConversationBinding: String] = [:]
    @ObservationIgnored private var conversationImportGenerations: [ConversationBinding: UInt64] = [:]
    private var conversationImportNotices: [ConversationBinding: String] = [:]
    private var failedConversationImageImports: Set<ConversationBinding> = []

    func hasFailedImageImport(for key: RequestKey, revision: UInt64) -> Bool {
        failedConversationImageImports.contains(ConversationBinding(request: key, revision: revision))
    }
    struct PreparingConversationImage: Identifiable {
        let id = UUID()
        let name: String
    }
    private var preparingConversationImages: [ConversationBinding: [PreparingConversationImage]] = [:]

    func preparingImages(for key: RequestKey, revision: UInt64) -> [PreparingConversationImage] {
        preparingConversationImages[ConversationBinding(request: key, revision: revision)] ?? []
    }
    private struct ConversationLocalError {
        let text: String
        let editBinding: ConversationBinding?
    }
    private var conversationErrors: [RequestKey: ConversationLocalError] = [:]

    private func setConversationError(_ text: String?, for key: RequestKey,
                                      editBinding: ConversationBinding? = nil) {
        if let text {
            conversationErrors[key] = ConversationLocalError(text: text, editBinding: editBinding)
        } else if conversationErrors[key] != nil {
            conversationErrors.removeValue(forKey: key)
        }
    }

    private struct DiscussionSubmissionNotice {
        let context: ProfileContext
        let operation: UUID
        var text: String?
        var transient = true
    }
    private var discussionSubmissionNotices: [ConversationBinding: DiscussionSubmissionNotice] = [:]

    func conversationError(for key: RequestKey, revision: UInt64) -> String? {
        if let error = conversationErrors[key] { return error.text }
        let binding = ConversationBinding(request: key, revision: revision)
        if let notice = conversationImportNotices[binding],
           !permitsDelivery || NativeRelayLifecycle.shared.isActive(for: profileContext) { return notice }
        guard let notice = discussionSubmissionNotices[binding], notice.context == profileContext else { return nil }
        return notice.text
    }

    private func updateDiscussionNotice(_ text: String?, transient: Bool = true,
        binding: ConversationBinding, operation: UUID, context: ProfileContext) {
        guard context == profileContext, var notice = discussionSubmissionNotices[binding],
              notice.context == context, notice.operation == operation else { return }
        notice.text = text
        notice.transient = transient
        if text == nil { discussionSubmissionNotices.removeValue(forKey: binding) }
        else { discussionSubmissionNotices[binding] = notice }
        // Refresh may already have adopted the receipt before this callback.
        reconcileDiscussionNotices()
    }

    private func reconcileDiscussionNotices() {
        for (binding, notice) in discussionSubmissionNotices {
            guard notice.context == profileContext, notice.transient,
                  let thread = conversationThreads[binding.request] else { continue }
            let draft = thread.drafts[binding.revision]
            let accepted: Bool
            if case let .acceptedPendingReplay(operation, _) = draft?.disposition,
               operation == notice.operation { accepted = true }
            else {
                accepted = thread.turns.contains {
                    $0.binding == binding && $0.operationID == notice.operation &&
                        $0.kind == .discussion && $0.author == .person
                }
            }
            if accepted {
                discussionSubmissionNotices.removeValue(forKey: binding)
            } else if draft?.operationID == notice.operation,
                      case let .rejected(reason) = draft?.disposition {
                var rejected = notice
                rejected.text = ConversationDraftPresentationText.rejectionMessage(reason)
                rejected.transient = false
                discussionSubmissionNotices[binding] = rejected
            }
        }
    }
    @ObservationIgnored private let conversationAvailability: NativeConversationAvailability
    var conversationAvailabilityState: NativeConversationAvailability.State {
        if isLocalExample { return .available }
        guard permitsDelivery, !isReadOnly else { return .unconfirmed }
        return conversationAvailability.state(for: profileContext)
    }
    var canCheckConversationAvailability: Bool { permitsDelivery && !isReadOnly }
    var conversationUnavailableMessage: String? {
        guard permitsDelivery, !isReadOnly else { return nil }
        return conversationAvailability.message(for: profileContext)
    }
    private var sendingDiscussionBindings: Set<ConversationBinding> = []
    /// Sends a durably queued chat message through the active Client API v2 connection.
    @ObservationIgnored var chatMessageQueued: ((ConversationDraft) -> Void)?

    func isSendingDiscussion(for key: RequestKey, revision: UInt64) -> Bool {
        sendingDiscussionBindings.contains(ConversationBinding(request: key, revision: revision))
    }
    private(set) var sendingAnswerIntentIDs: Set<UUID> = []
    private(set) var retryingCleanupRequests: Set<RequestKey> = []
    @ObservationIgnored private let featureFlags: RemoteFeatureFlags
    func messageBodyFiles(for key: RequestKey, revision: UInt64) async throws -> [ConversationFile] {
        guard messageFilesEnabled else { return [] }
        if let turn = conversationThreads[key]?.turns.first(where: {
            $0.kind == .revision && $0.binding.revision == revision && $0.author == .origin
        }) { return turn.files }
        guard permitsDelivery, !isReadOnly else { throw ClientConnectionError.inactive }
        let document = try await NativeRelayLifecycle.shared.messageRevision(item: key.messageID,
                  revision: revision, expected: profileContext)
        return document.files.map { file in
            ConversationFile(id: file.fileID.value, name: file.name, byteCount: file.size,
                sha256: ExactText(file.sha256), content: .v2Download(file.fileID, contentType: file.contentType))
        }
    }

    func storageBillingURL(for key: RequestKey) -> URL? {
        NativeRelayLifecycle.shared.storageBillingURL(for: key.messageID, expected: profileContext)
    }

    var messageFilesEnabled: Bool { featureFlags.isEnabled(.messageFiles) }
    var progressInboxEnabled: Bool { featureFlags.isEnabled(.progressInbox) }
    var progressPageEnabled: Bool { featureFlags.isEnabled(.progressPage) }
    private(set) var presentation: PresentationSnapshot
    // Rows and detail controls repeatedly ask for the same request while rendering.
    // Replace this lookup with each snapshot instead of scanning/copying every request.
    private var requestsByKey: [RequestKey: PresentedRequest]
    private(set) var retractionVisibilityTime = Date()
    /// Advanced when a Chat reaches its closing time, so views that ask
    /// whether Chat is open read it again (the Server sends no change then).
    private(set) var chatCloseTime = Date()
    private(set) var selectedRequestKey: RequestKey?
    private var activeRefreshCount = 0
    var isRefreshing: Bool { activeRefreshCount > 0 }
    var staleAnswerDialog: StaleAnswerDialog?
    private(set) var observationError: String?
    private(set) var actionError: String?
    private var actionErrorRequest: RequestKey?
    var notificationWarning: String?
    private(set) var pushRegistrationWarning: String?
    private var storedConnectionWarning: String?
    var v2AccountPaused = false
    var connectionWarning: String? {
        get {
            if v2AccountPaused { return "This account is paused. Your saved messages are still available." }
            guard NativeRelayLifecycle.shared.refreshFailureMessage(for: profileContext) != nil ||
                    storedConnectionWarning != nil else { return nil }
            return "Waiting for the server. Your pending actions are saved."
        }
        set { storedConnectionWarning = newValue }
    }
    private(set) var failedResponseWarnings: [RequestKey: FailedResponseWarning] = [:]
    /// Why the last Not pressing or Undo tapped in a list was not saved.
    private(set) var importanceMarkWarning: String?
    /// How each message was last opened, for this run of the app.
    private var openContexts: [RequestKey: MessageOpenContext] = [:]
    @ObservationIgnored private var unreportedOpen: (key: RequestKey, context: MessageOpenContext)?
    @ObservationIgnored private var sendingImportanceMarks: Set<RequestKey> = []

    /// Present while any send from this device remains unresolved; nil once
    /// every such send resolves, which also clears the inbox warning indicator.
    var unresolvedSendWarning: String? {
        Self.unresolvedSendWarning(unresolvedSendCount: presentation.requests.filter {
            Self.sendIsUnresolved(lifecycleStatus: $0.lifecycleStatus,
                                  ownOutcome: $0.receiptFacts?.ownOutcome,
                                  answeredFromThisDevice: $0.intentReceipt != nil)
        }.count)
    }

    /// A send is unresolved when this device answered, the request closed,
    /// and the server never confirmed a result for the answer. An in-flight
    /// send (open or pending request) is not unresolved: it carries its own
    /// status line and may still resolve normally. A server-resolved request
    /// (answered or no comment) has its result.
    static func sendIsUnresolved(lifecycleStatus: AppLifecycleStatus,
                                 ownOutcome: OwnOutcome?,
                                 answeredFromThisDevice: Bool) -> Bool {
        guard answeredFromThisDevice, ownOutcome == .unconfirmed else { return false }
        return switch lifecycleStatus {
        case .cleared, .expired, .superseded: true
        case .open, .pending, .answered, .noComment: false
        }
    }

    static func unresolvedSendWarning(unresolvedSendCount: Int) -> String? {
        switch unresolvedSendCount {
        case 0: nil
        case 1: "Submission unconfirmed · saved draft retained"
        default: "\(unresolvedSendCount) submissions unconfirmed · saved drafts retained"
        }
    }

    @ObservationIgnored private let port: AttentionDomainPort
    @ObservationIgnored let attentionStore: ClientRepository
    private let permitsDelivery: Bool
    @ObservationIgnored private let conversationFiles: ConversationFileStorage?
    @ObservationIgnored private let profileContext: ProfileContext
#if DEBUG
    @ObservationIgnored private var syntheticFixtureAvailability: SyntheticFixtureAvailabilityInput?
#endif
    var notificationContext: ProfileContext { profileContext }
    // Delivery permission is independent of connection and catch-up status.
    // The durable intent queue accepts actions while transport is unavailable.
    var canSendToCurrentServer: Bool { permitsDelivery && !isReadOnly }
    func actionUnavailableReason(for key: RequestKey) -> String? {
        guard permitsDelivery, !isReadOnly else { return "This message is read-only." }
        return nil
    }

    private func validateUserAction(for key: RequestKey) -> Bool {
        guard let reason = actionUnavailableReason(for: key) else { return true }
        actionErrorRequest = key
        actionError = reason
        return false
    }

    func canUseCurrentServerState(for key: RequestKey) -> Bool {
        guard profileContext.transportMode == .relay,
              attentionStore.requiresConfirmedServerProjection else {
            return !isReadOnly
        }
        return canSendToCurrentServer && request(for: key)?.inboxStateIsCurrent == true
    }
    func canEditDiscussionDraft(for key: RequestKey) -> Bool {
        _ = chatCloseTime
        guard !isReadOnly, request(for: key)?.isProcessNotice != true,
              let thread = conversationThreads[key] else { return false }
        return thread.isComposerOpen
    }

    /// Only the current authenticated projection can establish listening.
    /// A retained negative report can still explain why nobody can receive.
    func discussionAvailability(for key: RequestKey) -> ConversationAvailabilityObservation? {
        guard let thread = conversationThreads[key] else { return nil }
        return discussionAvailability(in: thread)
    }

    private func discussionAvailability(in thread: ConversationThread) -> ConversationAvailabilityObservation? {
        guard let observation = thread.latestReportedAvailabilityObservation else { return nil }
#if DEBUG
        if profileContext.transportMode == .fixture,
           !permitsDelivery,
           syntheticFixtureAvailability?.reportsByRequest[thread.request] == .notListening {
            if case .notListening = observation.state { return observation }
        }
#endif
        switch observation.state {
        case .gone, .unsupported:
            return observation
        case .listening, .notListening:
            guard NativeRelayLifecycle.shared.hasConfirmedServerSnapshot(for: profileContext),
                  conversationAvailabilityState == .available else { return nil }
            return observation
        }
    }

    func canSendDiscussion(for key: RequestKey) -> Bool {
        _ = chatCloseTime
        guard (canSendToCurrentServer || isLocalExample) && !isReadOnly,
              request(for: key)?.isProcessNotice != true,
              let thread = conversationThreads[key],
              thread.isComposerOpen else { return false }
        return thread.drafts[thread.currentRevision]?.isPermanentlyRefused != true
    }
    @ObservationIgnored var notificationProjectionDidChange: (() -> Void)?
    @ObservationIgnored var confirmedRelayRefresh: (() -> Void)?
    private(set) var isReadOnly: Bool
    @ObservationIgnored private let diagnostics: NativeClientDiagnosticJournal?
    @ObservationIgnored private var observation: Task<Void, Never>?
    // The last revision applied by a full adoption (adopt or a live update).
    // Nil until the first one, so the first observed revision is adopted.
    @ObservationIgnored private var fullyAdoptedRevision: UInt64?

    private func isFullyAdopted(_ revision: UInt64) -> Bool {
        fullyAdoptedRevision.map { revision <= $0 } ?? false
    }
    #if DEBUG
    /// Live-update adoptions applied, for tests.
    @ObservationIgnored private(set) var liveAdoptionCount = 0
    /// Lets tests hold a live update after its preparation, before it applies.
    @ObservationIgnored var liveUpdateWillApply: (@MainActor () async -> Void)?
    #endif
    @ObservationIgnored private var locallyReconciledConversationReadRevisions = Set<UInt64>()
    @ObservationIgnored private var failedResponseWarningGeneration: UInt64 = 0
    private var pendingConversationReadUpdates = Set<ConversationReadKey>()
    @ObservationIgnored private var conversationProjectionRevision: UInt64?
    @ObservationIgnored private let replyAreaStore: ReplyItemAreaStore?
    @ObservationIgnored private var pendingDrafts: [DraftBufferKey: RequestDraft] = [:]
    // Shared Inbox rows (see inboxRows). Readers observe only the version,
    // which changes when the cached rows are dropped.
    private struct InboxRowsCache {
        let rows: [InboxRequestRow]
        /// Each row's position in `rows`, the first when a key repeats.
        let rowIndices: [RequestKey: Int]
        let threads: [InboxThreadID: InboxThreadTimeline]
        let completedThreads: CompletedInboxThreads
        let canDismissProgress: Bool
        let importanceFeedback: Bool
        let validUntil: Date
        let duePhraseFormat: DuePhraseFormat
    }
    /// Due phrases are formatted with the current calendar (including its
    /// time zone) and locale; rows built under other settings are rebuilt.
    private struct DuePhraseFormat: Equatable {
        let calendar: Calendar
        let locale: Locale
        static var current: Self { Self(calendar: .current, locale: .current) }
    }
    @ObservationIgnored private var inboxRowsCache: InboxRowsCache?
    /// Everything one Inbox row is built from, other than the settings in
    /// `InboxRowSettings`. A row whose inputs are unchanged is reused.
    private struct InboxRowInputs: Equatable {
        let request: PresentedRequest
        let thread: ConversationThread?
        let failedResponseWarning: FailedResponseWarning?
        let hasMessageLoadWarning: Bool
        let isCleared: Bool
        let isSendingAnswer: Bool
        let submissionProgress: InboxSubmissionProgress?
        let submissionPhase: SubmissionControlPhase?
        let explicitSeenFlagPending: Bool?
    }
    /// The store-wide settings every row is built under; rows built under
    /// other settings, or before the clock passed a due time or midnight,
    /// are all rebuilt.
    private struct InboxRowSettings: Equatable {
        let canSendToCurrentServer: Bool
        let progressInboxEnabled: Bool
        let isReadOnly: Bool
        let canDismissProgress: Bool
        let importanceFeedback: Bool
        let duePhraseFormat: DuePhraseFormat
    }
    private final class InboxRowMemo {
        let inputs: InboxRowInputs
        let row: InboxRequestRow?
        init(inputs: InboxRowInputs, row: InboxRequestRow?) {
            self.inputs = inputs
            self.row = row
        }
    }
    @ObservationIgnored private var inboxRowMemos: [RequestKey: InboxRowMemo] = [:]
    @ObservationIgnored private var inboxRowMemoSettings: InboxRowSettings?
    @ObservationIgnored private var inboxRowMemoValidUntil = Date.distantPast
    @ObservationIgnored private var inboxRowsCacheGeneration: UInt64 = 0
    private static var lastInboxRowsBuild: UInt64 = 0
    private var inboxRowsVersion: UInt64 = 0
    @ObservationIgnored private var pendingDraftSaveTasks: [DraftBufferKey: Task<Void, Never>] = [:]
    @ObservationIgnored private let replyDraftWrites = DraftWriteGate<DraftBufferKey>()
    @ObservationIgnored private let conversationDraftWrites = DraftWriteGate<ConversationBinding>()
    // Chat text saved after a typing pause. Only Chat reads it, so a save
    // re-renders the composer and not the Inbox; the store commits the text
    // without announcing a revision, and the next adoption carries it.
    private var conversationTextOverrides: [ConversationBinding: QuietConversationText] = [:]
    // Reply drafts saved in the background stay buffered until the observed
    // presentation reaches the revision that contains them.
    @ObservationIgnored private var draftsAwaitingAdoption: [DraftBufferKey: (revision: UInt64, draft: RequestDraft)] = [:]
    // Reply edits remain local until submission, but must outlive a detail view
    // recreated by ordinary navigation in this app session.
    @ObservationIgnored private var replyEditorSessions: [RequestKey: ReplyEditorDraftSession] = [:]
    // Clearing a retracted row is list state on this device only: no frame is
    // sent and the retracted record stays intact in the durable store.
    private(set) var clearedRetractions: Set<RequestKey> = []
    @ObservationIgnored private let clearedRetractionDefaults: UserDefaults
    private static let clearedRetractionsDefaultsKey = "harklight.cleared-retracted-requests"
    private static let retractedRowVisibilityDuration: TimeInterval = 24 * 60 * 60
    @ObservationIgnored private var presentedStaleAnswerOperationIDs = Set<UUID>()

    convenience init(store: ClientRepository, context: ProfileContext,
                     featureFlags: RemoteFeatureFlags = NativeRelayLifecycle.shared.featureFlags,
                     conversationAvailability: NativeConversationAvailability = NativeRelayLifecycle.shared.conversationAvailability,
                     diagnostics: NativeClientDiagnosticJournal? = nil,
                     clearedRetractionDefaults: UserDefaults = .standard,
                     replyItemAreaDefaults: UserDefaults? = nil) throws {
        guard context.transportMode == .relay else { throw AttentionStoreError.fixtureOnlyOperation }
        try self.init(store: store, context: context, permitsDelivery: true, diagnostics: diagnostics,
                      featureFlags: featureFlags,
                      conversationAvailability: conversationAvailability,
                      clearedRetractionDefaults: clearedRetractionDefaults,
                      replyItemAreaDefaults: replyItemAreaDefaults)
    }

    /// Uses the ordinary projection/edit path, but cannot mint an intent or retry transport.
    convenience init(localFixtureStore store: ClientRepository, context: ProfileContext,
                     replyItemAreaDefaults: UserDefaults? = nil) throws {
        guard context.transportMode == .fixture else { throw AttentionStoreError.fixtureOnlyOperation }
        try self.init(store: store, context: context, permitsDelivery: false, isReadOnly: false,
                      diagnostics: nil, replyItemAreaDefaults: replyItemAreaDefaults)
    }

#if DEBUG
    /// Presents a fixture-seeded not-listening report without manufacturing
    /// relay confirmation or enabling delivery.
    convenience init(localFixtureStore store: ClientRepository, context: ProfileContext,
                     syntheticAvailability: SyntheticFixtureAvailabilityInput,
                     replyItemAreaDefaults: UserDefaults? = nil) throws {
        guard context.transportMode == .fixture else { throw AttentionStoreError.fixtureOnlyOperation }
        try self.init(localFixtureStore: store, context: context,
                      replyItemAreaDefaults: replyItemAreaDefaults)
        self.syntheticFixtureAvailability = syntheticAvailability
    }
#endif

    convenience init(disconnectedStore store: ClientRepository, context: ProfileContext,
                     replyItemAreaDefaults: UserDefaults? = nil) throws {
        guard context.transportMode == .relay else { throw AttentionStoreError.fixtureOnlyOperation }
        try self.init(store: store, context: context, permitsDelivery: false, isReadOnly: true,
                      diagnostics: nil, replyItemAreaDefaults: replyItemAreaDefaults)
    }

    static func makeForActivation(
        store: ClientRepository,
        context: ProfileContext,
        featureFlags: RemoteFeatureFlags = NativeRelayLifecycle.shared.featureFlags,
        conversationAvailability: NativeConversationAvailability = NativeRelayLifecycle.shared.conversationAvailability,
        diagnostics: NativeClientDiagnosticJournal? = nil,
        clearedRetractionDefaults: UserDefaults = .standard,
        replyItemAreaDefaults: UserDefaults? = nil,
        conversationFiles suppliedConversationFiles: ConversationFileStorage? = nil
    ) async throws -> (presentation: LivePresentationStore,
                        mainActorWorkMilliseconds: Double,
                        activationPreparationMilliseconds: Double) {
        guard context.transportMode == .relay else { throw AttentionStoreError.fixtureOnlyOperation }
        let activationStartedAt = DispatchTime.now().uptimeNanoseconds
        var mainActorWorkNanoseconds: UInt64 = 0
        var mainActorSegmentStartedAt = DispatchTime.now().uptimeNanoseconds
        let replyLedgerData = replyItemAreaDefaults?.data(forKey: ReplyItemAreaStore.defaultsKey)
        let diagnosticEvents = diagnostics?.events ?? []
        mainActorWorkNanoseconds += DispatchTime.now().uptimeNanoseconds - mainActorSegmentStartedAt
        let initial = try await Task.detached(priority: .userInitiated) {
            let port = AttentionDomainPort(store: store)
            let snapshot = try port.observe(context: port.context)
            let conversationThreads = try port.conversations(context: port.context).threads
            let attentionSnapshot = try store.snapshot(context: context)
            let replyLedger = replyLedgerData.flatMap {
                try? JSONDecoder().decode(ReplyItemLedger.self, from: $0)
            } ?? ReplyItemLedger()
            let replyObservations = Self.replyObservations(
                in: conversationThreads,
                account: context.identity.personID,
                ledger: replyLedger)
            let now = Date()
            let preparedReplyArea = ReplyItemAreaStore.prepareReconciliation(
                ledger: replyLedger, observations: replyObservations.observations,
                accountScopes: [context.identity.personID],
                parentScope: replyObservations.parentScope, now: now)
            let failedResponseWarnings = Self.prepareFailedResponseWarnings(
                previous: [:], requests: snapshot.requests, attentionSnapshot: attentionSnapshot,
                diagnosticEvents: diagnosticEvents)
            let staleAnswerDialog = Self.staleAnswerDialog(in: snapshot, presentedIDs: [])
            let conversationFiles = try suppliedConversationFiles ??
                ConversationFileStorage(identity: context.identity)
            return PreparedLivePresentationInitialState(
                port: port, snapshot: snapshot,
                requestsByKey: Dictionary(uniqueKeysWithValues: snapshot.requests.map { ($0.key, $0) }),
                conversationThreads: conversationThreads,
                submissionProgress: InboxSubmissionProgress.project(
                    snapshot: attentionSnapshot, threads: conversationThreads),
                submissionPhases: SubmissionControlPhase.project(snapshot: attentionSnapshot),
                conversationFiles: conversationFiles,
                replyLedger: replyLedger,
                preparedReplyArea: preparedReplyArea,
                failedResponseWarnings: failedResponseWarnings,
                staleAnswerDialog: staleAnswerDialog)
        }.value

        mainActorSegmentStartedAt = DispatchTime.now().uptimeNanoseconds
        let presentation = try LivePresentationStore(
            store: store, context: context, permitsDelivery: true,
            diagnostics: diagnostics, featureFlags: featureFlags,
            conversationAvailability: conversationAvailability,
            clearedRetractionDefaults: clearedRetractionDefaults,
            replyItemAreaDefaults: replyItemAreaDefaults, preparedInitialState: initial)
        presentation.reportUnprojectable(initial.snapshot)
        mainActorWorkNanoseconds += DispatchTime.now().uptimeNanoseconds - mainActorSegmentStartedAt
        let activationPreparationNanoseconds = DispatchTime.now().uptimeNanoseconds - activationStartedAt
        return (presentation, Double(mainActorWorkNanoseconds) / 1_000_000,
                Double(activationPreparationNanoseconds) / 1_000_000)
    }

    private init(store: ClientRepository, context: ProfileContext,
                 permitsDelivery: Bool, isReadOnly: Bool = false,
                 diagnostics: NativeClientDiagnosticJournal? = nil,
                 featureFlags: RemoteFeatureFlags = NativeRelayLifecycle.shared.featureFlags,
                 conversationAvailability: NativeConversationAvailability = NativeRelayLifecycle.shared.conversationAvailability,
                 clearedRetractionDefaults: UserDefaults = .standard,
                 replyItemAreaDefaults: UserDefaults? = nil,
                 preparedInitialState: PreparedLivePresentationInitialState? = nil) throws {
        self.featureFlags = featureFlags
        self.clearedRetractionDefaults = clearedRetractionDefaults
        let replyStore = replyItemAreaDefaults.map {
            ReplyItemAreaStore(defaults: $0, initialLedger: preparedInitialState?.replyLedger)
        }
        self.replyAreaStore = replyStore
        self.conversationAvailability = conversationAvailability
        self.permitsDelivery = permitsDelivery
        self.profileContext = context
        self.isReadOnly = isReadOnly
        self.diagnostics = diagnostics
        if let preparedInitialState {
            self.failedResponseWarnings = preparedInitialState.failedResponseWarnings
            self.staleAnswerDialog = preparedInitialState.staleAnswerDialog
        }
        let port = preparedInitialState?.port ?? AttentionDomainPort(store: store)
        let snapshot: PresentationSnapshot
        let conversationThreads: [RequestKey: ConversationThread]
        let conversationFiles: ConversationFileStorage?
        if let preparedInitialState {
            snapshot = preparedInitialState.snapshot
            conversationThreads = preparedInitialState.conversationThreads
            conversationFiles = preparedInitialState.conversationFiles
        } else {
            snapshot = try port.observe(context: port.context)
            conversationThreads = try port.conversations(context: port.context).threads
            conversationFiles = context.transportMode == .relay
                ? try ConversationFileStorage(identity: context.identity) : nil
        }
        self.port = port
        self.attentionStore = store
        self.priorityLevelsState = try store.snapshot(context: context).priorityLevels
        self.priorityLevelsRelayConfirmed = NativeRelayLifecycle.shared.hasConfirmedPriorityLevelsRelay(for: context)
        self.presentation = snapshot
        self.requestsByKey = preparedInitialState?.requestsByKey ??
            Dictionary(uniqueKeysWithValues: snapshot.requests.map { ($0.key, $0) })
        self.conversationThreads = conversationThreads
        self.conversationThreadValues = conversationThreads
        if let preparedInitialState {
            self.submissionProgress = preparedInitialState.submissionProgress
            self.submissionPhases = preparedInitialState.submissionPhases
        } else {
            let attentionSnapshot = try store.snapshot(context: context)
            self.submissionProgress = InboxSubmissionProgress.project(snapshot: attentionSnapshot,
                                                                      threads: conversationThreads)
            self.submissionPhases = SubmissionControlPhase.project(snapshot: attentionSnapshot)
        }
        self.conversationProjectionRevision = snapshot.revision
        self.conversationFiles = conversationFiles
        self.selectedRequestKey = nil
        if let preparedInitialState {
            _ = replyStore?.applyPreparedReconciliation(preparedInitialState.preparedReplyArea,
                                                        basedOn: 0)
        } else {
            reconcileReplyItemArea(using: replyStore)
        }
        if let data = clearedRetractionDefaults.data(forKey: Self.clearedRetractionsDefaultsKey),
           let cleared = try? JSONDecoder().decode(Set<RequestKey>.self, from: data) {
            clearedRetractions = cleared
        }
        if preparedInitialState == nil {
            refreshFailedResponseWarnings(for: snapshot.requests)
            presentStaleAnswerIfAvailable(in: snapshot)
        }
    }

    /// Read-only real account archives are offline relay data, not fictional
    /// local examples. Delivery permission and data provenance are separate.
    var isLocalExample: Bool { profileContext.transportMode == .fixture }

    var priorityLevelsDraftRows: [PriorityLevelDraftRow] {
        priorityLevelsState.displayedRows
    }

    var priorityLevelsValidationMessage: LocalizedStringResource? {
        PriorityLevelsTableValidation.message(for: priorityLevelsDraftRows)
    }

    var canSavePriorityLevels: Bool {
        guard NativeRelayLifecycle.shared.featureFlags.isEnabled(.priorityLevelEditing),
              permitsDelivery, !isReadOnly, priorityLevelsRelayConfirmed,
              NativeRelayLifecycle.shared.hasConfirmedPriorityLevelsRelay(for: profileContext),
              priorityLevelsState.pendingSave == nil,
              priorityLevelsState.failureReason != "unknown_type",
              priorityLevelsState.failureReason != "forbidden" else { return false }
        return PriorityLevelsTableValidation.levels(from: priorityLevelsDraftRows) != nil
    }

    func updatePriorityLevelsDraft(_ rows: [PriorityLevelDraftRow]) {
        guard NativeRelayLifecycle.shared.featureFlags.isEnabled(.priorityLevelEditing),
              !isReadOnly, profileContext.transportMode == .relay else { return }
        do {
            try attentionStore.savePriorityLevelsDraft(rows, context: profileContext)
            priorityLevelsLocalError = nil
            refreshPriorityLevelsProjection()
        } catch {
            priorityLevelsLocalError = "This edit could not be saved on this phone. Your previous draft is unchanged."
        }
    }

    func openPriorityLevelsEditor() async {
        guard NativeRelayLifecycle.shared.featureFlags.isEnabled(.priorityLevelEditing),
              permitsDelivery, !isReadOnly, profileContext.transportMode == .relay else { return }
        do {
            try attentionStore.markPriorityLevelsEditorOpened(context: profileContext)
            priorityLevelsLocalError = nil
            refreshPriorityLevelsProjection()
        } catch {
            priorityLevelsLocalError = "Priority levels could not be prepared on this phone."
            return
        }
        refreshPriorityLevelsRelayStatus()
        await NativeRelayLifecycle.shared.refreshPriorityLevels(expected: profileContext)
        refreshPriorityLevelsRelayStatus()
        refreshPriorityLevelsProjection()
    }

    func savePriorityLevels() async {
        refreshPriorityLevelsRelayStatus()
        guard canSavePriorityLevels,
              let table = PriorityLevelsTableValidation.levels(from: priorityLevelsDraftRows) else { return }
        do {
            priorityLevelsLocalError = nil
            try await NativeRelayLifecycle.shared.saveV2PriorityLevels(table, expected: profileContext)
            refreshPriorityLevelsProjection()
        } catch {
            priorityLevelsLocalError = "This save could not be started. Your local edits are unchanged."
            refreshPriorityLevelsProjection()
        }
    }

    func refreshPriorityLevelsRelayStatus() {
        priorityLevelsRelayConfirmed = permitsDelivery && !isReadOnly &&
            NativeRelayLifecycle.shared.hasConfirmedPriorityLevelsRelay(for: profileContext)
    }

    func refreshPriorityLevelsProjection() {
        refreshPriorityLevelsRelayStatus()
        do {
            priorityLevelsState = try attentionStore.snapshot(context: profileContext).priorityLevels
        } catch {
            priorityLevelsLocalError = "Priority levels could not be read from this phone."
        }
    }

    func hasAcceptedUpdate(for key: RequestKey) -> Bool {
        conversationThreads[key]?.acceptedUpdates.isEmpty == false
    }
    func isRetracted(_ key: RequestKey) -> Bool {
        isRetracted(key, thread: conversationThreads[key])
    }

    func isRetracted(_ key: RequestKey, thread: ConversationThread?) -> Bool {
        if thread?.isRetracted == true { return true }
        if request(for: key)?.ownAnswerWasRefusedByRetraction == true { return true }
        if let outcome = request(for: key)?.intentReceipt?.relayOutcome,
           case .refusedByRetraction = outcome { return true }
        return false
    }

    func retractionDate(_ key: RequestKey) -> Date? {
        let thread = conversationThreads[key]
        let timestamp = thread?.retraction?.retractedAtMilliseconds ?? thread?.reportedRetractedAtMilliseconds ?? {
            guard let outcome = request(for: key)?.intentReceipt?.relayOutcome,
                  case let .refusedByRetraction(retractedAtMilliseconds) = outcome else { return nil }
            return retractedAtMilliseconds
        }()
        guard let timestamp else { return nil }
        return Date(timeIntervalSince1970: Double(timestamp) / 1_000)
    }

    private func retractionDate(_ request: PresentedRequest) -> Date? {
        let thread = conversationThreads[request.key]
        let timestamp = thread?.retraction?.retractedAtMilliseconds ?? thread?.reportedRetractedAtMilliseconds ?? {
            guard let outcome = request.intentReceipt?.relayOutcome,
                  case let .refusedByRetraction(retractedAtMilliseconds) = outcome else { return nil }
            return retractedAtMilliseconds
        }()
        guard let timestamp else { return nil }
        return Date(timeIntervalSince1970: Double(timestamp) / 1_000)
    }

    static func retractionExpiryDate(for retractionDate: Date?) -> Date? {
        retractionDate?.addingTimeInterval(retractedRowVisibilityDuration)
    }

    static func isRetractionExpired(retractionDate: Date?, at now: Date) -> Bool {
        guard let expiry = retractionExpiryDate(for: retractionDate) else { return false }
        return now >= expiry
    }

    func refreshRetractionVisibility(at now: Date = Date()) {
        retractionVisibilityTime = now
    }

    /// The next time an open Chat closes on its own clock.
    var nextChatCloseDeadline: Date? {
        let now = chatCloseTime
        return conversationThreads.values.compactMap { thread -> Date? in
            guard thread.chatClosed != true, let closesAt = thread.chatClosesAt,
                  closesAt > now else { return nil }
            return closesAt
        }.min()
    }

    func refreshChatClosing(at now: Date = Date()) {
        chatCloseTime = now
    }

    func waitForNextChatClose() async {
        guard let deadline = nextChatCloseDeadline else { return }
        while !Task.isCancelled {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { break }
            do {
                try await Task.sleep(for: .seconds(remaining))
            } catch {
                return
            }
        }
        guard !Task.isCancelled else { return }
        refreshChatClosing()
    }

    func waitForNextRetractionExpiry() async {
        guard let expiry = nextRetractionExpiry else { return }
        while !Task.isCancelled {
            let remaining = expiry.timeIntervalSince(retractionVisibilityTime)
            guard remaining > 0 else { break }
            do {
                try await Task.sleep(for: .seconds(remaining))
            } catch {
                return
            }
            refreshRetractionVisibility()
        }
        guard !Task.isCancelled else { return }
        refreshRetractionVisibility()
    }


    func retractionLabel(_ key: RequestKey) -> String {
        guard let date = retractionDate(key) else { return "Retracted" }
        return "Retracted · " + date.formatted(date: .abbreviated, time: .shortened)
    }

    func isRetractionCleared(_ key: RequestKey) -> Bool {
        clearedRetractions.contains(key)
    }

    func conversation(for key: RequestKey) -> ConversationThread? {
        _ = chatCloseTime
        return conversationThreads[key]
    }

    /// View-facing lookup; model projections keep using the whole-store lookup.
    func observedConversation(for key: RequestKey) -> ConversationThread? {
        if let observation = conversationObservations[key] { return observation.thread }
        let observation = ConversationObservation(thread: conversationThreadValues[key])
        conversationObservations[key] = observation
        return observation.thread
    }

    /// The detail needs the server's Seen flag, without building an Inbox row
    /// and subscribing to every Chat thread used by that row's other fields.
    func progressSeenAlreadySet(for request: PresentedRequest) -> Bool {
        guard request.messageType == .progress,
              request.informationalSeenStatus == .available else { return false }
        let thread = observedConversation(for: request.key)
        if clearedRetractions.contains(request.key) {
            if thread?.isRetracted == true { return false }
            if let outcome = request.intentReceipt?.relayOutcome,
               case .refusedByRetraction = outcome { return false }
        }
        return request.fyiInboxEntry?.itemSeen == true
    }

    func hasUnreadAgentReply(_ key: RequestKey) -> Bool {
        conversation(for: key)?.hasUnreadAgentReply == true
    }

    private func listChatUnread(_ key: RequestKey) -> Bool? {
        guard let thread = conversation(for: key) else { return nil }
        if thread.sharedUnreadReplies != nil { return thread.hasUnreadAgentReply }
        guard thread.turns.contains(where: { turn in
                  switch turn.kind {
                  case .none, .some(.discussion), .some(.reply):
                      return true // Older chat turns have no kind.
                  case .some(.revision), .some(.result), .some(.terminal), .some(.unrecognized):
                      return false
                  }
              }) else { return nil }
        return thread.hasUnreadAgentReply
    }

    // The saved read position is visible immediately, while the client sends it to the server.
    func markConversationRead(_ key: RequestKey) {
        guard !isReadOnly,
              let latest = conversationThreads[key]?.latestIncomingReply else { return }
        markConversationRead(key, through: latest.id)
    }

    /// Chat calls this when the reply crosses the visible threshold. The durable
    /// position stops at that reply, so later offscreen replies stay unread.
    func markConversationRead(_ key: RequestKey, through turnID: ExactText) {
        guard !isReadOnly,
              conversationThreads[key]?.turns.contains(where: {
                  $0.id == turnID && $0.isIncomingReply
              }) == true else { return }
        let readKey = ConversationReadKey(request: key, turnID: turnID)
        guard pendingConversationReadUpdates.insert(readKey).inserted else { return }
        let port = self.port
        let context = port.context
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let update = try port.markConversationReadAndProject(key, through: turnID,
                                                                     context: context)
                await self?.finishConversationRead(readKey, update: update)
            } catch {
                await self?.finishConversationRead(
                    readKey, errorDescription: String(describing: error))
            }
        }
    }

    private func finishConversationRead(_ readKey: ConversationReadKey,
                                        update: ConversationReadUpdate? = nil,
                                        errorDescription: String? = nil) {
        pendingConversationReadUpdates.remove(readKey)
        guard !isReadOnly else { return }
        guard let update else {
            UIDiagnostics.shared.record(
                "store.markConversationRead \(UIDiagnostics.describe(readKey.request)) error=\(errorDescription ?? "unknown")")
            return
        }
        if let currentRevision = conversationProjectionRevision,
           currentRevision > update.revision { return }

        let canSkipObservedRefresh = update.didCommit &&
            update.previousRevision == presentation.revision &&
            conversationProjectionRevision == update.previousRevision &&
            observation != nil
        if conversationThreads[readKey.request] != update.thread {
            conversationThreads[readKey.request] = update.thread
            reconcileReplyItemArea(for: readKey.request)
        }
        if conversationProjectionRevision == update.previousRevision {
            conversationProjectionRevision = update.revision
        }
        if canSkipObservedRefresh {
            locallyReconciledConversationReadRevisions.insert(update.revision)
        }
        if permitsDelivery, update.pendingPosition != nil {
            let expected = profileContext
            Task {
                await NativeRelayLifecycle.shared.sendPendingConversationReadPositions(expected: expected)
            }
        }
    }

    func historicalAnswerDraft(for key: RequestKey, revision: UInt64) -> PresentedRequest? {
        do { return try port.inspectAnswerDraft(context: port.context, request: key, revision: revision) }
        catch {
            diagnose(.localStore, .draftLoad,
                     NativeDiagnosticCauseCode.failureTransition(for: error), error: error,
                     request: key, revision: revision)
            return nil
        }
    }

    /// A value for leaf thumbnail tasks; cache reads happen off the main actor.
    var conversationThumbnailStorage: ConversationFileStorage? { conversationFiles }

    func prepareConversationPreview(_ file: ConversationFile,
                                    for request: RequestKey? = nil,
                                    revision: UInt64? = nil) async throws -> URL {
        guard let files = conversationFiles else { throw AttentionStoreError.fixtureOnlyOperation }
        do {
            let cached = try await Task.detached(priority: .userInitiated) {
                try files.cachedPreview(for: file)
            }.value
            try Task.checkCancellation()
            if let cached { return cached }
            guard permitsDelivery, !isReadOnly else { throw AttentionStoreError.fixtureOnlyOperation }
            let destination = try await Task.detached(priority: .userInitiated) {
                try files.previewDestination(for: file)
            }.value
            try Task.checkCancellation()
            try await NativeRelayLifecycle.shared.fetchConversationFile(file, to: destination, expected: profileContext)
            return destination
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            diagnose(.fileAccess, .filePreview,
                     NativeDiagnosticCauseCode.failureTransition(for: error), error: error,
                     request: request, revision: revision)
            throw error
        }
    }

    func hasCachedConversationPreview(_ file: ConversationFile) -> Bool {
        guard let conversationFiles else { return false }
        return (try? conversationFiles.cachedPreview(for: file)) != nil
    }

    func reportConversationImportError(_ error: Error, for key: RequestKey, revision: UInt64, generation: UInt64) {
        guard conversationImportIsCurrent(for: key, revision: revision, generation: generation) else { return }
        conversationImportNotices[ConversationBinding(request: key, revision: revision)] = "The selected file could not be opened: " + error.localizedDescription + ". Your saved draft is retained."
        diagnose(.fileAccess, .fileRetention,
                 NativeDiagnosticCauseCode.failureTransition(for: error), error: error,
                 request: key, revision: revision)
    }

    func conversationDraft(for key: RequestKey, revision: UInt64) -> ConversationDraft {
        let binding = ConversationBinding(request: key, revision: revision)
        let adopted = conversationThreads[key]?.drafts[revision]
        // Text saved after a typing pause is shown from here until a later
        // adoption carries it, unless the draft has since moved on (sending).
        if let saved = conversationTextOverrides[binding], adopted.map({ Self.isSavedDraft($0) }) ?? true {
            return saved.draft
        }
        return adopted ?? ConversationDraft(binding: binding)
    }

    private static func isSavedDraft(_ draft: ConversationDraft) -> Bool {
        if case .saved = draft.disposition { return true }
        return false
    }

    /// Drops typing-pause text once Chat state adopted at or after its commit
    /// is shown. That state includes the text, or whatever later consumed it
    /// (a send empties or removes the draft), so it is authoritative.
    private func releaseAdoptedConversationText(at revision: UInt64) {
        guard !conversationTextOverrides.isEmpty else { return }
        for (binding, saved) in conversationTextOverrides where saved.revision <= revision {
            conversationTextOverrides.removeValue(forKey: binding)
        }
    }

    private func clearConversationTextOverride(_ binding: ConversationBinding) {
        if conversationTextOverrides[binding] != nil {
            conversationTextOverrides.removeValue(forKey: binding)
        }
    }

    private func clearConversationTextOverrides(for key: RequestKey) {
        for binding in conversationTextOverrides.keys where binding.request == key {
            conversationTextOverrides.removeValue(forKey: binding)
        }
    }

    func unsavedConversationText(for binding: ConversationBinding) -> String? {
        pendingConversationTextByBinding[binding]
    }

    func retainedConversationText(for key: RequestKey) -> [UInt64: ExactText] {
        // Observe presentation adoption as well as transient failed-save input.
        _ = conversationThreads[key]
        var retained = (try? attentionStore.retainedConversationText(for: key, context: profileContext)) ?? [:]
        for (binding, text) in pendingConversationTextByBinding where binding.request == key {
            retained[binding.revision] = ExactText(text)
        }
        return retained
    }

    func dismissRetainedConversationText(for key: RequestKey, revision: UInt64) {
        let binding = ConversationBinding(request: key, revision: revision)
        do {
            try attentionStore.retainConversationText(nil, for: binding, context: profileContext)
            pendingConversationTextByBinding.removeValue(forKey: binding)
            try refreshFromDurableStore()
            setConversationError(nil, for: key)
        } catch {
            setConversationError("Your unsent text could not be dismissed. It remains available in this chat.", for: key)
            diagnose(.localStore, .draftSave, .failed, error: error, request: key, revision: revision)
        }
    }

    func copyRetainedConversationText(for key: RequestKey, revision: UInt64) {
        guard let text = retainedConversationText(for: key)[revision] else { return }
        UIPasteboard.general.string = text.rawValue
        dismissRetainedConversationText(for: key, revision: revision)
    }

    @discardableResult
    func updateConversation(for key: RequestKey, revision: UInt64, text: String? = nil,
                            files: [ConversationFile]? = nil, appendingFile: ConversationFile? = nil) -> Bool {
        guard !isReadOnly else { return false }
        let writeBinding = ConversationBinding(request: key, revision: revision)
        clearConversationTextOverride(writeBinding)
        do {
            // Read, validate and write under one immediate write, so a pause
            // save still writing lands first and this change builds on it.
            let textOnly = try conversationDraftWrites.immediate(writeBinding) { () throws -> ConversationThread? in
                // Presentation adoption is asynchronous. Validate against the latest
                // committed Server facts before changing the local draft.
                guard var thread = try attentionStore.conversationSnapshot(context: profileContext).threads[key] else {
                    throw ConversationError.missingRequest
                }
                guard thread.isComposerOpen else { throw ConversationError.closed }
                if let text, files == nil, appendingFile == nil {
                    thread.drafts[revision] = try port.updateConversationDraftText(ExactText(text), for: writeBinding,
                                                                                   context: port.context)
                    return thread
                }
                var draft = thread.drafts[revision] ?? ConversationDraft(binding: writeBinding)
                if let text { draft.text = ExactText(text) }
                if let files { draft.files = files }
                if let appendingFile { draft.files.append(appendingFile) }
                draft.disposition = .saved
                try port.saveConversationDraft(draft, context: port.context)
                return nil
            }
            if let thread = textOnly {
                conversationThreads[key] = thread
                pendingConversationTextByBinding.removeValue(forKey: writeBinding)
                discussionSubmissionNotices.removeValue(forKey: writeBinding)
                setConversationError(nil, for: key)
                return true
            }
            discussionSubmissionNotices.removeValue(forKey: writeBinding)
            try refreshFromDurableStore()
            setConversationError(nil, for: key)
            return true
        } catch {
            if let text {
                let binding = ConversationBinding(request: key, revision: revision)
                pendingConversationTextByBinding[binding] = text
                do {
                    try attentionStore.retainConversationText(ExactText(text), for: binding, context: profileContext)
                    setConversationError("Your unsent text is saved in this chat for copying. The earlier draft is unchanged.", for: key)
                } catch {
                    setConversationError("Your latest discussion edit could not be saved. It remains in this session; the earlier saved draft is unchanged.", for: key)
                    diagnose(.localStore, .draftSave, .failed, error: error, request: key, revision: revision)
                }
            } else if appendingFile == nil {
                setConversationError("Your discussion edit could not be saved. The earlier saved draft is unchanged.", for: key)
            }
            diagnose(.localStore, .draftSave, .failed, error: error,
                     request: key, revision: revision)
            do { try refreshFromDurableStore() }
            catch { diagnose(.localStore, .projectionRefresh, .failed, error: error, request: key) }
            return false
        }
    }

    func carryConversationDraftText(_ text: String, from previous: ConversationBinding,
                                    to current: ConversationBinding) -> Bool {
        guard !isReadOnly else { return false }
        do {
            let carried = try conversationDraftWrites.immediate(previous) {
                try conversationDraftWrites.immediate(current) {
                    try attentionStore.carryConversationDraftText(ExactText(text), from: previous,
                                                                  to: current, context: profileContext)
                }
            }
            guard carried else { return false }
            clearConversationTextOverride(previous)
            clearConversationTextOverride(current)
            pendingConversationTextByBinding.removeValue(forKey: previous)
            do { try refreshFromDurableStore() }
            catch { diagnose(.localStore, .projectionRefresh, .failed, error: error, request: current.request) }
            return true
        } catch {
            diagnose(.localStore, .draftSave, .failed, error: error, request: current.request, revision: current.revision)
            return false
        }
    }

    /// Saves typed Chat text after a pause in typing, away from the main actor.
    /// Encoding the saved-actions file and flushing it to disk takes long
    /// enough to stall typing, so only the result is applied here. Returns
    /// whether this text is now saved. A newer immediate save supersedes it
    /// without error; a failure is retried here so the person sees the same
    /// message and keeps the same copy of their text as an immediate save.
    func saveConversationTextInBackground(for key: RequestKey, revision: UInt64, text: String) async -> Bool {
        guard !isReadOnly else { return false }
        let binding = ConversationBinding(request: key, revision: revision)
        let gate = conversationDraftWrites
        let generation = gate.reserve(binding)
        let port = self.port
        let store = attentionStore
        let context = profileContext
        let outcome = await Task.detached(priority: .userInitiated) { () -> BackgroundDraftSave<QuietConversationText> in
            do {
                let saved = try gate.writeIfCurrent(binding, generation: generation) { () throws -> QuietConversationText in
                    // Validate against the latest committed Server facts, as the
                    // immediate save does.
                    guard let thread = try store.conversationSnapshot(context: context).threads[key] else {
                        throw ConversationError.missingRequest
                    }
                    guard thread.isComposerOpen else { throw ConversationError.closed }
                    let draft = try port.updateConversationDraftText(ExactText(text), for: binding,
                                                                     context: port.context,
                                                                     notifyingObservers: false)
                    return QuietConversationText(draft: draft,
                                                 revision: try store.committedRevision(context: context))
                }
                return saved.map { BackgroundDraftSave<QuietConversationText>.saved($0) } ?? .superseded
            } catch {
                return .failed(String(describing: error))
            }
        }.value
        guard !isReadOnly, profileContext == context else { return false }
        switch outcome {
        case let .saved(quiet):
            // A newer save already wrote and applied newer text.
            guard gate.isCurrent(binding, generation: generation) else { return false }
            conversationTextOverrides[binding] = quiet
            // Touch observed state only when it changes, so the save does not
            // re-render views that merely read it.
            if pendingConversationTextByBinding[binding] != nil {
                pendingConversationTextByBinding.removeValue(forKey: binding)
            }
            if discussionSubmissionNotices[binding] != nil {
                discussionSubmissionNotices.removeValue(forKey: binding)
            }
            setConversationError(nil, for: key)
            return true
        case .superseded:
            return false
        case .failed:
            guard gate.isCurrent(binding, generation: generation) else { return false }
            return updateConversation(for: key, revision: revision, text: text)
        }
    }

    /// The ordinary inbox calls this only for explicit selection/back navigation.
    /// Rebuilding a detail or losing transport never calls it.
    func navigateMessage(from previous: RequestKey?, to next: RequestKey?) {
        guard previous != next else { return }
        if let previous { flushPendingDraft(for: previous) }
        selectRequest(next)
    }

    func hasPendingUploadCleanup(for key: RequestKey, revision: UInt64) -> Bool {
        (conversationThreads[key]?.uploadCleanups ?? [:]).values.contains {
            guard $0.binding.revision == revision else { return false }
            if case .acknowledged = $0.outcome { return false }; return true
        }
    }

    func hasAbandonedDiscussion(for key: RequestKey, revision: UInt64) -> Bool {
        let draft = conversationDraft(for: key, revision: revision)
        let operation: UUID
        switch draft.disposition {
        case let .submitting(id), let .outcomeUnknown(id): operation = id
        default: return false
        }
        return conversationThreads[key]?.uploadGroups?[operation]?.cleanupID != nil
    }

    func checkAcceptedDiscussion(for key: RequestKey) async {
        guard permitsDelivery else { return }
        await NativeRelayLifecycle.shared.checkAcceptedV2Reply(key, expected: profileContext)
    }

    func loadDiscussionOnOpen(_ key: RequestKey) async -> Bool {
        guard permitsDelivery else { return true }
        return await NativeRelayLifecycle.shared.loadV2EntriesOnOpen(key, expected: profileContext)
    }

    func refreshCompletedDiscussionLoad(_ key: RequestKey) -> Bool {
        guard NativeRelayLifecycle.shared.hasLoadedV2Entries(key, expected: profileContext) else { return false }
        return (try? refreshFromDurableStore()) != nil
    }

    func refreshDiscussionHistory() async {
        guard permitsDelivery else { return }
        let result = await NativeRelayLifecycle.shared.refreshResultFromTrustedRelay()
        applyRefreshResult(result)
        do { try refreshFromDurableStore() }
        catch { diagnose(.localStore, .projectionRefresh, .failed, error: error) }
    }


    func uploadNeedsReselection(_ file: ConversationFile, for key: RequestKey, revision: UInt64) -> Bool {
        false
    }

    func hasUnreadyUploadReference(for key: RequestKey, revision: UInt64) -> Bool {
        conversationDraft(for: key, revision: revision).files.contains {
            uploadNeedsReselection($0, for: key, revision: revision)
        }
    }

    func uploadHistoryNeedsReconciliation(for key: RequestKey, revision: UInt64) -> Bool {
        hasUnreadyUploadReference(for: key, revision: revision) &&
        (conversationThreads[key]?.uploadCleanups ?? [:]).values.contains {
            guard $0.binding.revision == revision, case let .acknowledged(result) = $0.outcome else { return false }
            return result.state == .committed
        }
    }

    func sendDiscussion(for key: RequestKey, revision: UInt64,
                        onQueued: (() -> Void)? = nil,
                        onResult: ((Bool) -> Void)? = nil) {
        guard !isReadOnly, request(for: key)?.isProcessNotice != true,
              conversationUnavailableMessage == nil else { return }
        do {
            guard canSendToCurrentServer || isLocalExample,
                  let thread = try attentionStore.conversationSnapshot(context: profileContext).threads[key] else {
                throw ConversationError.missingRequest
            }
            guard thread.isComposerOpen,
                  thread.drafts[revision]?.isPermanentlyRefused != true else { throw ConversationError.closed }
            let binding = ConversationBinding(request: key, revision: revision)
            if permitsDelivery || thread.chatNeverCloses == true {
                // Client API v2 (APP-07): each message is its own operation.
                // It is saved with its id, the composer empties and stays
                // enabled, and the message is handed to the outbox; nothing
                // waits for an earlier message to finish.
                // Sending consumes the draft: clear its pause text and fence any
                // pause save still pending so it cannot write the text back.
                clearConversationTextOverride(binding)
                let message = try conversationDraftWrites.immediate(binding) {
                    try attentionStore.queueChatMessage(binding, context: profileContext)
                }
                endConversationImports(for: key, revision: revision)
                if conversationErrors[key]?.editBinding == binding { setConversationError(nil, for: key) }
                try refreshFromDurableStore()
                onQueued?()
                chatMessageQueued?(message)
                return
            }
            clearConversationTextOverride(binding)
            try conversationDraftWrites.immediate(binding) {
                try port.appendFixtureDiscussion(binding, context: port.context)
            }
            endConversationImports(for: key, revision: revision)
            try refreshFromDurableStore()
            onQueued?()
            setConversationError(nil, for: key)
            onResult?(true)
        } catch {
            setConversationError("Not delivered: the discussion could not be submitted. Your draft is retained.", for: key)
            diagnose(.conversation, .discussionSubmission, .failed, error: error,
                     operationID: discussionOperationID(for: key, revision: revision),
                     request: key, revision: revision, receiptState: .unknown)
            do { try refreshFromDurableStore() }
            catch { diagnose(.localStore, .projectionRefresh, .failed, error: error, request: key) }
        }
    }

    /// Client API v2: Retry of a refused queued chat message, by its id.
    func canRetryQueuedChatMessage(_ operation: UUID, for key: RequestKey) -> Bool {
        guard canSendToCurrentServer, !isReadOnly, let thread = conversationThreads[key],
              thread.isComposerOpen,
              let message = thread.queuedMessages?.first(where: { $0.operationID == operation }) else { return false }
        switch message.disposition {
        case .rejected, .outcomeUnknown: return true
        case .submitting: return message.fileUploadStates?.values.contains(.failed) == true
        default: return false
        }
    }

    func retryQueuedChatMessage(_ operation: UUID, for key: RequestKey) {
        guard canRetryQueuedChatMessage(operation, for: key) else { return }
        do {
            let message = try attentionStore.retryQueuedChatMessage(operation, in: key, context: profileContext)
            try refreshFromDurableStore()
            chatMessageQueued?(message)
        } catch {
            setConversationError("Your message could not be sent again. It is still saved.", for: key)
            diagnose(.conversation, .discussionSubmission, .failed, error: error, operationID: operation, request: key)
            do { try refreshFromDurableStore() }
            catch { diagnose(.localStore, .projectionRefresh, .failed, error: error, request: key) }
        }
    }

    /// Client API v2: Edit of a refused queued chat message, by its id. Its
    /// text and files return to the composer.
    func editQueuedChatMessage(_ operation: UUID, for key: RequestKey) {
        guard !isReadOnly else { return }
        do {
            // The message's text returns to the composer: drop pause text and
            // fence pending pause saves for this Chat's current draft.
            clearConversationTextOverrides(for: key)
            let current = ConversationBinding(request: key, revision: conversationThreads[key]?.currentRevision ?? 1)
            try conversationDraftWrites.immediate(current) {
                try attentionStore.editQueuedChatMessage(operation, in: key, messageFilesEnabled: messageFilesEnabled, context: profileContext)
            }
            let context = profileContext
            Task { await NativeRelayLifecycle.shared.v2QueuedReplyWasEdited(operation, expected: context) }
            setConversationError(nil, for: key)
            try refreshFromDurableStore()
        } catch {
            setConversationError("Your message could not be opened for editing. It is still saved.", for: key)
            diagnose(.localStore, .draftSave, .failed, error: error, request: key)
            do { try refreshFromDurableStore() }
            catch { diagnose(.localStore, .projectionRefresh, .failed, error: error, request: key) }
        }
    }

    func cancelQueuedAttachmentReply(_ operation: UUID, for key: RequestKey) async {
        guard !isReadOnly else { return }
        do {
            try await NativeRelayLifecycle.shared.cancelV2QueuedAttachmentReply(operation, for: key,
                                                                                messageFilesEnabled: messageFilesEnabled, expected: profileContext)
            setConversationError(nil, for: key)
            try refreshFromDurableStore()
        } catch ConversationError.pendingSubmission {
            setConversationError("The attachments have been uploaded and the message is already being sent.", for: key)
        } catch {
            setConversationError("Your message could not be moved back into the composer.", for: key)
            diagnose(.conversation, .discussionSubmission, .failed, error: error, operationID: operation, request: key)
        }
    }

    func editRejectedDiscussion(for key: RequestKey, revision: UInt64) {
        guard !isReadOnly else { return }
        do {
            let binding = ConversationBinding(request: key, revision: revision)
            clearConversationTextOverride(binding)
            // Read and write under one immediate write (see updateConversation).
            let edited = try conversationDraftWrites.immediate(binding) { () throws -> (draft: ConversationDraft, rejectedOperation: UUID?)? in
                guard let thread = try attentionStore.conversationSnapshot(context: profileContext).threads[key],
                      thread.isComposerOpen else { throw ConversationError.closed }
                var draft = thread.drafts[revision] ?? ConversationDraft(binding: binding)
                guard case .rejected = draft.disposition else { return nil }
                let rejectedOperation = draft.operationID
                draft.disposition = .saved
                // The repository clears the failed operation's frozen identity.
                // Retry retains that identity; Edit begins a different submission.
                try port.saveConversationDraft(draft, context: port.context)
                return (draft, rejectedOperation)
            }
            guard let (draft, rejectedOperation) = edited else { return }
            if let operation = rejectedOperation,
               let notice = discussionSubmissionNotices[draft.binding],
               notice.context == profileContext, notice.operation == operation {
                discussionSubmissionNotices.removeValue(forKey: draft.binding)
            }
            if conversationErrors[key]?.editBinding == draft.binding { setConversationError(nil, for: key) }
            try refreshFromDurableStore()
        } catch {
            setConversationError("Your message could not be opened for editing. It is still saved.", for: key,
                                 editBinding: ConversationBinding(request: key, revision: revision))
            diagnose(.localStore, .draftSave, .failed, error: error, request: key, revision: revision)
            do { try refreshFromDurableStore() }
            catch { diagnose(.localStore, .projectionRefresh, .failed, error: error, request: key) }
        }
    }

    func addLocalAttachment(_ name: String, for key: RequestKey, revision: UInt64) {
        guard !permitsDelivery, !isReadOnly else { return }
        let bytes = Data(("Fictional local attachment: " + name).utf8)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let file = ConversationFile(id: ExactText(UUID().uuidString.lowercased()), name: ExactText(name),
            byteCount: UInt64(bytes.count), sha256: ExactText(digest), content: .inline(bytes))
        var files = conversationDraft(for: key, revision: revision).files
        files.append(file)
        updateConversation(for: key, revision: revision, files: files)
    }

    func conversationImportGeneration(for key: RequestKey, revision: UInt64) -> UInt64 {
        conversationImportGenerations[ConversationBinding(request: key, revision: revision), default: 0]
    }

    func endConversationImports(for key: RequestKey, revision: UInt64) {
        let binding = ConversationBinding(request: key, revision: revision)
        conversationImportGenerations[binding, default: 0] += 1
        conversationImportNotices.removeValue(forKey: binding)
        failedConversationImageImports.remove(binding)
        preparingConversationImages.removeValue(forKey: binding)
    }

    private func conversationImportIsCurrent(for key: RequestKey, revision: UInt64, generation: UInt64) -> Bool {
        guard !Task.isCancelled, !isReadOnly,
              !permitsDelivery || NativeRelayLifecycle.shared.isActive(for: profileContext),
              generation == conversationImportGeneration(for: key, revision: revision),
              let thread = try? attentionStore.conversationSnapshot(context: profileContext).threads[key] else {
            return false
        }
        return thread.currentRevision == revision && thread.isComposerOpen
    }

    func appendImportedConversationFile(for key: RequestKey, revision: UInt64, generation: UInt64,
                                        retain: () async throws -> ConversationFile) async rethrows -> Bool {
        guard conversationImportIsCurrent(for: key, revision: revision, generation: generation) else { return false }
        let file = try await retain()
        guard conversationImportIsCurrent(for: key, revision: revision, generation: generation) else { return false }
        return updateConversation(for: key, revision: revision, appendingFile: file)
    }

    func importConversationFiles(_ urls: [URL], for key: RequestKey, revision: UInt64, generation: UInt64) async {
        guard permitsDelivery, let conversationFiles else { return }
        var failures: [String] = []
        for url in urls {
            if let failure = await retainConversationFile(url, in: conversationFiles, for: key, revision: revision, generation: generation) {
                failures.append(failure)
            }
        }
        if !failures.isEmpty, conversationImportIsCurrent(for: key, revision: revision, generation: generation) {
            conversationImportNotices[ConversationBinding(request: key, revision: revision)] = failures.joined(separator: "\n")
        }
    }

    private func retainConversationFile(_ url: URL, in conversationFiles: ConversationFileStorage,
                                        for key: RequestKey, revision: UInt64, generation: UInt64) async -> String? {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let saved = try await appendImportedConversationFile(for: key, revision: revision, generation: generation) {
                try await Task.detached { try conversationFiles.retain(url) }.value
            }
            if saved || !conversationImportIsCurrent(for: key, revision: revision, generation: generation) { return nil }
            return "\(url.lastPathComponent) could not be added to the saved draft."
        } catch {
            diagnose(.fileAccess, .fileRetention, .failed, error: error, request: key, revision: revision)
            return "\(url.lastPathComponent): the file could not be retained. Your text and other saved files are retained."
        }
    }

    /// The local example keeps real image bytes in memory; nothing is uploaded.
    private func addLocalImages(_ images: [ConversationImageInput], for key: RequestKey, revision: UInt64, generation: UInt64) async -> [String] {
        guard !isReadOnly else { return [] }
        var failures: [String] = []
        for image in images {
            guard let prepared = try? await Task.detached(operation: {
                try ConversationImageImport.prepare(image.data, baseName: image.baseName, cap: nil)
            }).value else {
                failures.append(ConversationImageImport.message(for: ConversationImageError.unreadable, name: image.baseName))
                continue
            }
            let digest = SHA256.hash(data: prepared.data).map { String(format: "%02x", $0) }.joined()
            let file = ConversationFile(id: ExactText(UUID().uuidString.lowercased()), name: ExactText(prepared.fileName),
                byteCount: UInt64(prepared.data.count), sha256: ExactText(digest), content: .inline(prepared.data))
            guard conversationImportIsCurrent(for: key, revision: revision, generation: generation) else { break }
            if !updateConversation(for: key, revision: revision, appendingFile: file) {
                failures.append("\(prepared.fileName) could not be added to the saved draft.")
            }
        }
        return failures
    }

    /// Imports photos, camera captures and pasted images. Each becomes a JPEG or PNG
    /// in a temporary file, shrunk to the server's per-file limit when that is known,
    /// then goes through the same retention path as a file from Files.
    func importConversationImages(_ images: [ConversationImageInput], for key: RequestKey,
                                  revision: UInt64, unreadableCount: Int = 0, generation: UInt64? = nil) async {
        let generation = generation ?? conversationImportGeneration(for: key, revision: revision)
        guard conversationImportIsCurrent(for: key, revision: revision, generation: generation) else { return }
        let binding = ConversationBinding(request: key, revision: revision)
        failedConversationImageImports.remove(binding)
        conversationImportNotices.removeValue(forKey: binding)
        let preparing = images.map { PreparingConversationImage(name: $0.baseName) }
        let preparingIDs = Set(preparing.map(\.id))
        preparingConversationImages[binding, default: []].append(contentsOf: preparing)
        defer {
            preparingConversationImages[binding]?.removeAll { preparingIDs.contains($0.id) }
            if preparingConversationImages[binding]?.isEmpty == true {
                preparingConversationImages.removeValue(forKey: binding)
            }
        }
        var failures: [String] = []
        if unreadableCount > 0 {
            failures.append(unreadableCount == 1
                ? "One selected image could not be opened."
                : "\(unreadableCount) selected images could not be opened.")
        }
        defer {
            if !failures.isEmpty, conversationImportIsCurrent(for: key, revision: revision, generation: generation) {
                failedConversationImageImports.insert(binding)
                conversationImportNotices[binding] = failures.joined(separator: "\n")
            }
        }
        if !permitsDelivery {
            failures += await addLocalImages(images, for: key, revision: revision, generation: generation)
            return
        }
        guard let conversationFiles else { return }
        var cap: UInt64?
        if case let .bytes(limit)? = NativeRelayLifecycle.shared.v2UploadCap(expected: profileContext) {
            cap = limit
        }
        let uploadLimit = cap
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("chat-images-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        for (index, image) in images.enumerated() {
            guard conversationImportIsCurrent(for: key, revision: revision, generation: generation) else { break }
            defer { preparingConversationImages[binding]?.removeAll { $0.id == preparing[index].id } }
            do {
                let prepared = try await Task.detached {
                    try ConversationImageImport.prepare(image.data, baseName: image.baseName, cap: uploadLimit)
                }.value
                guard conversationImportIsCurrent(for: key, revision: revision, generation: generation) else { break }
                try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
                let url = scratch.appendingPathComponent(prepared.fileName)
                try prepared.data.write(to: url, options: .atomic)
                if let failure = await retainConversationFile(url, in: conversationFiles, for: key, revision: revision, generation: generation) {
                    failures.append(failure)
                }
                try? FileManager.default.removeItem(at: url)
            } catch {
                failures.append(ConversationImageImport.message(for: error, name: image.baseName))
                diagnose(.fileAccess, .fileRetention,
                         NativeDiagnosticCauseCode.failureTransition(for: error), error: error,
                         request: key, revision: revision)
            }
        }
    }

    func dismissProgressFromUser(_ key: RequestKey, revision: UInt64) {
        guard canSendToCurrentServer, let row = inboxRow(for: key), row.canDismissProgress,
              row.requestRevision == revision else { return }
        let expected = profileContext
        Task {
            do {
                try await NativeRelayLifecycle.shared.dismissProgress(key, revision: revision, expected: expected)
            } catch {
                guard profileContext == expected else { return }
                connectionWarning = "Progress could not be dismissed. Try again."
            }
        }
    }

    /// True when the Server and this build have Seen (viewed) apart from
    /// Acknowledged (the checkmark). Otherwise the viewed writes do nothing
    /// and rows carry no viewed state.
    var supportsViewedSeen: Bool {
        #if DEBUG
        if marksViewedLocallyInUITest { return true }
        #endif
        return NativeRelayLifecycle.shared.supportsViewedSeen(expected: profileContext)
    }

    var usesAcknowledgement: Bool {
        #if DEBUG
        if usesAcknowledgementInUITest { return true }
        #endif
        return NativeRelayLifecycle.shared.usesAcknowledgement(expected: profileContext)
    }

    var supportsMarkUnseen: Bool {
        NativeRelayLifecycle.shared.supportsMarkUnseen(expected: profileContext)
    }

    /// Swipe writes wait for the Server's item or feed before changing row state and badges.
    func setRowSeen(_ row: InboxRequestRow, seen: Bool) {
        guard canSendToCurrentServer, supportsViewedSeen, seen || supportsMarkUnseen,
              let request = requestsByKey[row.key], request.requestRevision == row.requestRevision,
              conversationThreads[row.key]?.shared == nil else { return }
        let expected = profileContext
        Task {
            _ = try? await NativeRelayLifecycle.shared.markViewed(row.key, revision: row.requestRevision,
                                                                  seen: seen, expected: expected)
        }
    }

    /// The Server offers this account Not pressing, Buried and the open
    /// report. Without it nothing below is shown or sent.
    var supportsImportanceFeedback: Bool {
        NativeRelayLifecycle.shared.supportsImportanceFeedback(expected: profileContext)
    }

    /// The person opened a message's own view. The report is only a record,
    /// so one that fails is dropped.
    func messageOpened(_ key: RequestKey, from context: MessageOpenContext) {
        unreportedOpen = nil
        guard canSendToCurrentServer else { return }
        openContexts[key] = context
        guard NativeRelayLifecycle.shared.hasConnection(for: profileContext),
              let request = requestsByKey[key] else {
            // At launch a message can open before the connection is ready, and
            // a notification can open one that has not loaded.
            unreportedOpen = (key, context)
            return
        }
        guard supportsImportanceFeedback else { return }
        let expected = profileContext
        Task {
            await NativeRelayLifecycle.shared.reportOpened(key, revision: request.requestRevision,
                                                           from: context, expected: expected)
        }
    }

    func reportHeldOpen() {
        guard let open = unreportedOpen, requestsByKey[open.key] != nil,
              NativeRelayLifecycle.shared.hasConnection(for: profileContext) else { return }
        messageOpened(open.key, from: open.context)
    }

    /// What a message's own view offers: Buried when it was found low in its
    /// list, or the mark it already carries.
    func openMessageImportanceControl(for key: RequestKey) -> ImportanceControl? {
        guard let row = inboxRow(for: key), row.canMarkImportance, row.isWaiting else { return nil }
        if let mark = row.importanceMark { return .marked(mark) }
        guard row.prominentPriority == nil,
              case let .list(.priority, _, waitingAbove)? = openContexts[key], waitingAbove >= 3 else { return nil }
        return .offer(.buried)
    }

    /// A mark set from the message's own view carries how it was opened.
    func setOpenMessageImportanceMark(_ mark: ImportanceMark?, for key: RequestKey) {
        guard let row = inboxRow(for: key) else { return }
        clearActionError()
        sendImportanceMark(mark, on: row, from: openContexts[key] ?? .other) { [weak self] in
            self?.actionErrorRequest = key
            self?.actionError = Self.importanceMarkFailure
        }
    }

    /// A mark set from the message's row carries the row's place.
    func setImportanceMark(_ mark: ImportanceMark?, on row: InboxRequestRow, from context: MessageOpenContext) {
        importanceMarkWarning = nil
        sendImportanceMark(mark, on: row, from: context) { [weak self] in
            self?.importanceMarkWarning = Self.importanceMarkFailure
        }
    }

    private static let importanceMarkFailure = "That change could not be saved. Try again."

    /// The Server's answer carries the message's new mark and place; until it
    /// arrives nothing here changes and further taps do nothing.
    private func sendImportanceMark(_ mark: ImportanceMark?, on row: InboxRequestRow,
                                    from context: MessageOpenContext, failed: @escaping () -> Void) {
        guard row.canMarkImportance, sendingImportanceMarks.insert(row.key).inserted else { return }
        let expected = profileContext
        Task {
            defer { sendingImportanceMarks.remove(row.key) }
            do {
                _ = try await NativeRelayLifecycle.shared.setImportanceMark(
                    mark, for: row.key, revision: row.requestRevision, openedFrom: context, expected: expected)
            } catch {
                failed()
            }
        }
    }

    /// Seen (viewed) for the revision the person is looking at. The row reads
    /// as viewed at once; a refusal reverts it, and a moved revision is
    /// dropped silently.
    func markViewed(_ key: RequestKey, requestRevision: UInt64) {
        guard let row = viewedCandidates([(key, requestRevision)]).first else { return }
        let expected = profileContext
        localViewed[row.key] = row.revision
        #if DEBUG
        if marksViewedLocallyInUITest {
            // Scratch: a live change lands while the message is still opening.
            if ProcessInfo.processInfo.arguments.contains("--harklight-test-refresh-after-open") {
                let delays = [0.05, 0.2, 0.35, 0.5, 0.8]
                let delay = delays[refreshAfterOpenCount % delays.count]
                refreshAfterOpenCount += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    try? self?.refreshFromDurableStore()
                }
            }
            return
        }
        #endif
        Task {
            let outcome = try? await NativeRelayLifecycle.shared.markViewed(row.key, revision: row.revision,
                                                                            expected: expected)
            guard profileContext == expected else { return }
            if outcome?.isSeen != true { dropLocalViewed(row.key, revision: row.revision) }
        }
    }

    /// Seen (viewed) for a displayed snapshot (Mark all seen), in one request.
    func markViewed(_ rows: [(key: RequestKey, requestRevision: UInt64)]) {
        let candidates = viewedCandidates(rows)
        guard !candidates.isEmpty else { return }
        let expected = profileContext
        for row in candidates { localViewed[row.key] = row.revision }
        Task {
            let results = (try? await NativeRelayLifecycle.shared.markViewed(candidates, expected: expected)) ?? []
            guard profileContext == expected else { return }
            let answered = Dictionary(results.map { ($0.itemID, $0) }, uniquingKeysWith: { $1 })
            for row in candidates {
                let result = answered[row.key.messageID]
                if result?.requestRevision != row.revision || result?.outcome.isSeen != true {
                    dropLocalViewed(row.key, revision: row.revision)
                }
            }
        }
    }

    /// The rows a viewed write is for: current revisions, not yet viewed,
    /// never shared.
    private func viewedCandidates(_ rows: [(key: RequestKey, requestRevision: UInt64)])
        -> [(key: RequestKey, revision: UInt64)] {
        var canSend = canSendToCurrentServer
        #if DEBUG
        if marksViewedLocallyInUITest { canSend = true }
        #endif
        guard canSend, supportsViewedSeen else { return [] }
        return rows.compactMap { row in
            guard let request = requestsByKey[row.key], request.requestRevision == row.requestRevision,
                  conversationThreads[row.key]?.shared == nil,
                  request.fyiInboxEntry?.itemViewed != true,
                  localViewed[row.key] != row.requestRevision else { return nil }
            return (row.key, row.requestRevision)
        }
    }

    private func dropLocalViewed(_ key: RequestKey, revision: UInt64) {
        if localViewed[key] == revision { localViewed[key] = nil }
    }

    /// Local viewed marks end once the feed shows the revision viewed, or
    /// the message moved on to another revision or is gone.
    private func reconcileLocalViewed() {
        guard !localViewed.isEmpty else { return }
        localViewed = localViewed.filter { key, revision in
            guard let request = requestsByKey[key], request.requestRevision == revision else { return false }
            return request.fyiInboxEntry?.itemViewed != true
        }
    }

    /// Every Inbox and Replied row. The list and the app badge both read this
    /// on each update, so the rows are built once and shared until something
    /// they depend on changes: an observed input (tracked while building), the
    /// relay's untracked progress-dismissal availability, the clock passing a
    /// due time or midnight, or the calendar, time zone or locale changing,
    /// which a row's due phrase depends on.
    var inboxRows: [InboxRequestRow] {
        _ = inboxRowsVersion
        let canDismissProgress = NativeRelayLifecycle.shared.canDismissProgress(expected: profileContext)
        let now = Date()
        let duePhraseFormat = DuePhraseFormat.current
        if let cached = currentInboxRowsCache(canDismissProgress: canDismissProgress, now: now,
                                              duePhraseFormat: duePhraseFormat) {
            return cached.rows
        }
        // Drawn from one counter for all stores, so a build number is never
        // shared by two stores (for example after switching saved accounts).
        Self.lastInboxRowsBuild &+= 1
        inboxRowsCacheGeneration = Self.lastInboxRowsBuild
        let generation = inboxRowsCacheGeneration
        let importanceFeedback = supportsImportanceFeedback
        var built: (rows: [InboxRequestRow], dueTimes: [Int]) = ([], [])
        withObservationTracking {
            built = buildInboxRows(canDismissProgress: canDismissProgress, now: now,
                                   duePhraseFormat: duePhraseFormat)
        } onChange: { [weak self] in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.invalidateInboxRows(generation) }
            } else {
                Task { @MainActor in self?.invalidateInboxRows(generation) }
            }
        }
        let validUntil = Self.inboxRowsValidUntil(now: now, dueTimes: built.dueTimes)
        inboxRowMemoValidUntil = validUntil
        let threads = InboxThreadProjection.threads(in: built.rows)
        inboxRowsCache = InboxRowsCache(rows: built.rows,
                                        rowIndices: Dictionary(built.rows.indices.map { (built.rows[$0].key, $0) },
                                                               uniquingKeysWith: { first, _ in first }),
                                        threads: threads,
                                        completedThreads: CompletedInboxThreads(timelines: threads),
                                        canDismissProgress: canDismissProgress,
                                        importanceFeedback: importanceFeedback,
                                        validUntil: validUntil,
                                        duePhraseFormat: duePhraseFormat)
        return built.rows
    }

    /// Identifies the current build of `inboxRows`: it changes whenever the
    /// rows are rebuilt and is unique across all stores in the app. Read it
    /// right after `inboxRows` so views can key work derived from those rows
    /// without comparing them.
    var inboxRowsBuild: UInt64 { inboxRowsCacheGeneration }

    func inboxThreadTimeline(for thread: InboxThreadID) -> InboxThreadTimeline? {
        _ = inboxRows
        return inboxRowsCache?.threads[thread]
    }

    var completedInboxThreads: CompletedInboxThreads? {
        _ = inboxRows
        return inboxRowsCache?.completedThreads
    }

    private func currentInboxRowsCache(canDismissProgress: Bool, now: Date,
                                       duePhraseFormat: DuePhraseFormat) -> InboxRowsCache? {
        guard let cached = inboxRowsCache, cached.canDismissProgress == canDismissProgress,
              cached.importanceFeedback == supportsImportanceFeedback,
              now < cached.validUntil, cached.duePhraseFormat == duePhraseFormat else { return nil }
        return cached
    }

    private func invalidateInboxRows(_ generation: UInt64) {
        guard generation == inboxRowsCacheGeneration, inboxRowsCache != nil else { return }
        inboxRowsCache = nil
        inboxRowsVersion &+= 1
    }

    /// Due phrases read the clock: the day wording changes at midnight, and
    /// "Due" becomes "Was due" when the due time passes.
    private static func inboxRowsValidUntil(now: Date, dueTimes: [Int]) -> Date {
        let calendar = Calendar.current
        let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
        let nextDue = dueTimes
            .map { Date(timeIntervalSince1970: Double($0) / 1_000) }
            .filter { $0 > now }
            .min()
        return min(midnight, nextDue ?? midnight)
    }

    /// Builds the rows, reusing each row whose inputs have not changed since
    /// the last build. Every observed property a row is built from is read
    /// here whether or not any row is rebuilt, so a change to any of them
    /// still invalidates the rows.
    private func buildInboxRows(canDismissProgress: Bool, now: Date = Date(),
                                duePhraseFormat: DuePhraseFormat = .current)
        -> (rows: [InboxRequestRow], dueTimes: [Int]) {
        let skippedMessageRequestTags = completedSkippedMessageRequestTags
        let presentation = presentation
        let threads = conversationThreads
        let warnings = failedResponseWarnings
        let cleared = clearedRetractions
        let sendingAnswers = sendingAnswerIntentIDs
        let progressByKey = submissionProgress
        let phases = submissionPhases
        let explicitSeen = explicitSeenFlags
        let isReadOnly = isReadOnly
        let visibilityTime = retractionVisibilityTime
        let settings = InboxRowSettings(canSendToCurrentServer: canSendToCurrentServer,
                                        progressInboxEnabled: progressInboxEnabled,
                                        isReadOnly: isReadOnly,
                                        canDismissProgress: canDismissProgress,
                                        importanceFeedback: supportsImportanceFeedback,
                                        duePhraseFormat: duePhraseFormat)
        if settings != inboxRowMemoSettings || now >= inboxRowMemoValidUntil {
            inboxRowMemos = [:]
            inboxRowMemoSettings = settings
        }
        // Each status's label is looked up once per build, not once per row.
        var lifecycleLabels: [AppLifecycleStatus: String] = [:]
        var memos: [RequestKey: InboxRowMemo] = [:]
        memos.reserveCapacity(presentation.requests.count)
        var rows: [InboxRequestRow] = []
        rows.reserveCapacity(presentation.requests.count)
        var dueTimes: [Int] = []
        // One pass, without copying the requests into filtered arrays first.
        for request in presentation.requests {
            guard request.lifecycleStatus != .superseded ||
                (!isReadOnly && request.messageType == .progress) else { continue }
            let key = request.key
            let thread = threads[key]
            if Self.isRetracted(request, thread: thread),
               Self.isRetractionExpired(retractionDate: retractionDate(request), at: visibilityTime) {
                continue
            }
            if let due = request.inboxDueAtMilliseconds { dueTimes.append(due) }
            // A failed answer's warning may read the diagnostic journal, so
            // such rows are always built afresh.
            let reusable = !request.answerNotDelivered && !request.noCommentUnavailable
            let inputs = InboxRowInputs(
                request: request,
                thread: thread,
                failedResponseWarning: warnings[key],
                hasMessageLoadWarning: !skippedMessageRequestTags.isEmpty &&
                    (requestTag(for: key).map(skippedMessageRequestTags.contains) ?? false),
                isCleared: cleared.contains(key),
                isSendingAnswer: request.intentReceipt.map { sendingAnswers.contains($0.intentID) } ?? false,
                submissionProgress: progressByKey[key],
                submissionPhase: phases[key],
                explicitSeenFlagPending: explicitSeen[key].map { explicit in
                    explicit.requestRevision == request.requestRevision &&
                        presentation.revision < explicit.storeRevision
                })
            if reusable, let memo = inboxRowMemos[key], memo.inputs == inputs {
                memos[key] = memo
                if let row = memo.row { rows.append(row) }
                continue
            }
            let row = makeInboxRow(for: request, skippedMessageRequestTags: skippedMessageRequestTags,
                                   canDismissProgress: canDismissProgress) { status in
                if let label = lifecycleLabels[status] { return label }
                let label = String(localized: LiveLifecycleTitle(status).label)
                lifecycleLabels[status] = label
                return label
            }
            if reusable { memos[key] = InboxRowMemo(inputs: inputs, row: row) }
            if let row { rows.append(row) }
        }
        inboxRowMemos = memos
        return (rows, dueTimes)
    }

    var expiredRetractionSearchRows: [InboxRequestRow] {
        let skippedMessageRequestTags = completedSkippedMessageRequestTags
        return presentation.requests
            .filter { $0.lifecycleStatus != .superseded }
            .filter { request in
                isRetracted(request) &&
                    Self.isRetractionExpired(
                        retractionDate: retractionDate(request), at: retractionVisibilityTime)
            }
            .compactMap { makeInboxRow(for: $0, skippedMessageRequestTags: skippedMessageRequestTags) }
    }

    var nextRetractionExpiry: Date? {
        let threads = conversationThreads
        return presentation.requests.compactMap { request -> Date? in
            guard request.lifecycleStatus != .superseded,
                  Self.isRetracted(request, thread: threads[request.key]),
                  !clearedRetractions.contains(request.key),
                  let expiry = Self.retractionExpiryDate(for: retractionDate(request)),
                  expiry > retractionVisibilityTime else { return nil }
            return expiry
        }.min()
    }


    var replyItemAreaStore: ReplyItemAreaStore? { replyAreaStore }

    private nonisolated static func replyObservations(
        in conversationThreads: [RequestKey: ConversationThread],
        account: ExactText,
        ledger: ReplyItemLedger,
        request: RequestKey? = nil
    ) -> (observations: [ReplyItemObservation], parentScope: Set<RequestKey>?) {
        // A partial conversation view cannot establish the account's first-run
        // baseline. Fall back to the full snapshot until that baseline exists.
        let scopedRequest = request.flatMap {
            ledger.baselineEstablishedAccounts.contains(account) ? $0 : nil
        }
        var observations: [ReplyItemObservation] = []
        for (key, thread) in conversationThreads where scopedRequest == nil || key == scopedRequest {
            for turn in thread.turns where turn.kind == .reply && turn.author == .origin {
                let isSeen: Bool
                if let cursor = thread.accountReadThroughConversationSequence,
                   let sequence = turn.conversationSequence {
                    isSeen = sequence <= cursor
                } else {
                    isSeen = false
                }
                observations.append(ReplyItemObservation(parent: key,
                                                         turnID: turn.id,
                                                         conversationSequence: turn.conversationSequence,
                                                         isSeen: isSeen,
                                                         text: turn.text.rawValue))
            }
        }
        return (observations, scopedRequest.map { Set([$0]) })
    }

    private func reconcileReplyItemArea(for request: RequestKey? = nil,
                                        using store: ReplyItemAreaStore? = nil) {
        guard let store = store ?? replyAreaStore else { return }
        let account = profileContext.identity.personID
        let preparedInput = Self.replyObservations(in: conversationThreads, account: account,
                                                   ledger: store.ledger, request: request)
        store.reconcile(preparedInput.observations, accountScopes: [account],
                        parentScope: preparedInput.parentScope)
    }

    /// One message's row. Views ask per reply row on every evaluation, so a
    /// row already in the shared Inbox rows is returned from there; rows the
    /// list leaves out (superseded, expired retractions) are built as before.
    func inboxRow(for key: RequestKey) -> InboxRequestRow? {
        // Never builds every row for one: only rows that are already current
        // are reused. Readers observe the version, as with inboxRows.
        _ = inboxRowsVersion
        if let cached = currentInboxRowsCache(
               canDismissProgress: NativeRelayLifecycle.shared.canDismissProgress(expected: profileContext),
               now: Date(), duePhraseFormat: .current),
           let index = cached.rowIndices[key] {
            let shared = cached.rows[index]
            return shared
        }
        guard let request = request(for: key) else { return nil }
        return makeInboxRow(for: request, skippedMessageRequestTags: completedSkippedMessageRequestTags)
    }

    private func makeInboxRow(for request: PresentedRequest,
                              skippedMessageRequestTags: Set<String>,
                              canDismissProgress: Bool? = nil,
                              lifecycleLabel: (AppLifecycleStatus) -> String = {
                                  String(localized: LiveLifecycleTitle($0).label)
                              }) -> InboxRequestRow? {
        let retracted = isRetracted(request)
        if retracted, clearedRetractions.contains(request.key) { return nil }
        let thread = conversation(for: request.key)
        let sharedAnswerSettled = thread?.shared != nil &&
            (thread?.terminal == .answered || thread?.terminal == .noComment)
        let hasKnownDeliveryFailure = failedResponseWarning(for: request) != nil
        let hasDeliveryWarning = hasKnownDeliveryFailure || request.staleAnswerRevision != nil
        // Hash the request only when some message was skipped (rare).
        let hasMessageLoadWarning = !skippedMessageRequestTags.isEmpty &&
            (requestTag(for: request.key).map(skippedMessageRequestTags.contains) ?? false)
        let hasAcceptedSenderRevision = hasAcceptedUpdate(for: request.key)
        let hasUnconfirmedOwnSubmission = request.intentReceipt != nil &&
            request.receiptFacts?.ownOutcome == .unconfirmed &&
            request.lifecycleStatus != .pending
        let serverReportedFinalResponse = request.inboxStateIsCurrent &&
            (request.lifecycleStatus == .answered || request.lifecycleStatus == .noComment)
        let hasAcceptedOwnSubmission = request.receiptFacts?.ownOutcome == .accepted
        let receiptStatus = request.answerNotDelivered ? .some(.failed) :
            InboxRequestRow.responseReceiptStatus(
            request.intentReceipt,
            hasUnconfirmedOutcome: hasUnconfirmedOwnSubmission,
            serverReportedFinalResponse: serverReportedFinalResponse,
            hasAcceptedOwnSubmission: hasAcceptedOwnSubmission)
        var statusParts: [String] = []
        if hasAcceptedSenderRevision { statusParts.append("Updated") }
        if request.inboxStateIsCurrent {
            let lifecycle = retracted ? retractionLabel(for: request) :
                thread?.sharedAnswerStatusText ??
                    request.defaultAnswerStatusText ??
                    lifecycleLabel(request.lifecycleStatus)
            if request.lifecycleStatus != .open || retracted || request.defaultAnswerStatusText != nil ||
                hasAcceptedSenderRevision {
                statusParts.append(lifecycle)
            }
            if let seenStatus = request.informationalSeenStatus, seenStatus != .available {
                statusParts.append(informationalSeenRowStatus(seenStatus))
            }
        } else {
            if !hasKnownDeliveryFailure, !request.answerNotDelivered,
               let localStatus = cachedOperationStatus(request.intentReceipt?.localState) {
                statusParts.append(localStatus)
            }
            if let defaultStatus = request.defaultAnswerStatusText {
                statusParts.append(defaultStatus)
            }
            statusParts.append("Cached history · status not refreshed")
        }
        let localStatus: String?
        if serverReportedFinalResponse || request.answerNotDelivered || hasKnownDeliveryFailure {
            localStatus = nil
        } else if let sendStatus = answerOperationStatus(request.intentReceipt) {
            localStatus = sendStatus
        } else if receiptStatus == .failed,
                  request.receiptFacts?.ownOutcome == .unconfirmed {
            localStatus = "Submission unconfirmed · saved draft retained"
        } else if receiptStatus == .failed && !hasKnownDeliveryFailure {
            localStatus = cachedOperationStatus(request.intentReceipt?.localState)
        } else {
            localStatus = nil
        }
        let progress = progressInboxEnabled ? request.messageProgress : nil
        let canAnswerSeen = canSendToCurrentServer && !retracted && request.lifecycleStatus == .open &&
            request.intentReceipt == nil && request.informationalSeenStatus == .available
        var row = InboxRequestRow(key: request.key, requestRevision: request.requestRevision,
            title: request.title?.rawValue ?? "Message",
            sender: request.key.senderID.rawValue,
            status: statusParts.joined(separator: " · "),
            senderDisplayName: request.senderDisplayName?.rawValue,
            senderVia: request.via,
            bodyText: request.needsNewerApp ? UpdateHarklight.message : request.body?.rawValue,
            symbol: request.informationalSeenStatus == nil ? "envelope" : "info.circle",
            isResolved: progress != nil ? request.isResolved :
                (request.answerNotDelivered || receiptStatus == .failed || hasDeliveryWarning
                ? false : request.isResolved),
            createdAt: request.createdAt,
            localStatus: localStatus,
            informationalSeenStatus: request.informationalSeenStatus,
            declaredMessageType: request.messageType,
            declaredMessageKind: request.messageKind,
            progress: progress,
            canMarkSeen: !request.usesProgressControls && canAnswerSeen,
            canNoComment: progress == nil && canNoComment(request, isRetracted: retracted),
            noCommentUnavailable: request.noCommentUnavailable,
            hasUserAction: receiptStatus == .pendingOrAccepted ||
                request.lifecycleStatus == .answered ||
                request.lifecycleStatus == .noComment,
            inboxStateIsCurrent: request.inboxStateIsCurrent,
            hasFinalServerAnswer: serverReportedFinalResponse || sharedAnswerSettled,
            hasFailedResponse: receiptStatus == .failed || hasDeliveryWarning,
            hasDeliveryWarning: hasDeliveryWarning,
            hasMessageLoadWarning: hasMessageLoadWarning,
            isRetracted: retracted,
            chatUnread: listChatUnread(request.key),
            sharedUnreadChatCount: thread?.unreadSharedChatCount,
            isSharedAnswerSettled: sharedAnswerSettled,
            sharedRequestCanAnswer: thread?.shared?.answerPolicy == nil ? nil : thread?.shared?.canAnswer,
            submissionProgress: submissionProgress[request.key].map { progress in
                InboxRowSubmissionProgress(
                    state: progress.state == .awaiting ? .awaiting : .notSent(detail: progress.detail))
            },
            tier: .middle,
            isAlarm: request.isAlarm,
            inboxPriority: request.inboxPriority,
            inboxScore: request.inboxScore,
            inboxReplyPriorities: request.inboxReplyPriorities,
            inboxReplyScores: request.inboxReplyScores,
            duePhrase: request.inboxDueAtMilliseconds.map { InboxDuePhrase.presentation(for: $0) },
            orderingReason: request.inboxReason?.rawValue,
            defaultAnswerStatus: request.defaultAnswerStatusText)

        row.hidesDuringInboxSubmission = request.intentReceipt != nil && receiptStatus == .pendingOrAccepted
        let inboxEntry = request.fyiInboxEntry
        row.threadName = inboxEntry?.thread
        row.threadAsk = request.ask
        row.serverPostedAt = inboxEntry?.itemCreatedAtMilliseconds.map {
            Date(timeIntervalSince1970: Double($0) / 1_000)
        }
        row.isSuperseded = request.lifecycleStatus == .superseded
        row.usesAcknowledgement = usesAcknowledgement
        row.viewed = localViewed[request.key] == request.requestRevision ? true : inboxEntry?.itemViewed
        row.isOpen = request.lifecycleStatus == .open
        row.canMarkImportance = supportsImportanceFeedback && canSendToCurrentServer && thread?.shared == nil
        row.importanceMark = row.canMarkImportance ? inboxEntry?.importanceMark : nil
        guard row.isFYI || row.isProgress else { return row }

        row.usesSharedSeenFlag = thread?.shared.map { $0.answerPolicy == nil } == true
        row.seenHasEnded = retracted || request.isResolved ||
            request.informationalSeenStatus == .resolvedWithoutSeen
        row.serverSeen = inboxEntry?.itemSeen
        row.canSetSeenFlag = (row.isFYI || request.usesProgressControls) &&
            row.serverSeen != nil && canSendToCurrentServer &&
            (row.usesSharedSeenFlag || request.informationalSeenStatus == nil ||
                (row.isProgress && request.lifecycleStatus == .open && request.intentReceipt == nil))

        if row.isProgress {
            row.progressDismissed = inboxEntry?.progressDismissed == true
            row.progressNextUpdateDueAt = inboxEntry?.progressNextUpdateDueAtMilliseconds
                .map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) }
            row.progressUpdatedAt = inboxEntry?.progressUpdatedAtMilliseconds
                .map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) }
            row.canDismissProgress = request.supportsProgressDismissal && !row.progressDismissed &&
                !retracted && canSendToCurrentServer &&
                (canDismissProgress ?? NativeRelayLifecycle.shared.canDismissProgress(expected: profileContext))
            row.progressIsFinished = !retracted && !request.isResolved &&
                request.messageProgress?.snapshot?.percent == 100
            row.canAnswerProgressSeen = request.usesProgressControls && canAnswerSeen
            // The Server ranks no level for Progress; bars order by the sender's urgency.
            if progress != nil {
                let urgency = (try? JSONValue.parse(Data(request.originalContentJSON.utf8)))?
                    .uniqueValue(named: "urgency")?.stringValue?.rawValue
                row.fyiPriority = urgency.flatMap(InboxMessagePriority.init(rawValue:)) ?? .normal
            }
        } else {
            row.fyiGroupingEnabled = !isReadOnly
            row.fyiAnsweredOtherwise = (request.lifecycleStatus == .answered || request.lifecycleStatus == .noComment) &&
                request.informationalSeenStatus != .confirmed
            row.fyiPriority = inboxEntry?.priority
            row.fyiPriorityScore = inboxEntry?.score
        }

        if !isReadOnly {
            row.seenFlagPending = request.itemOpenPending || (explicitSeenFlags[request.key].map { explicit in
                explicit.requestRevision == request.requestRevision &&
                    presentation.revision < explicit.storeRevision
            } ?? false)
            if row.isFYI && row.seenFlagPending {
                row.hidesDuringInboxSubmission = true
            }
            let isActive = row.isFYI ? row.isActiveFYI :
                request.usesProgressControls && !row.seenHasEnded && !row.progressDismissed
            row.seenFlagFailed = row.usesSeenFlag && request.itemOpenFailed && isActive
            let answerIsRetryable: Bool = switch submissionPhases[request.key]?.phase {
            case .sending, .confirmed: request.intentReceipt != nil
            default: false
            }
            row.canRetrySeen = canSendToCurrentServer && isActive && row.isSeenPending &&
                (row.seenFlagPending || answerIsRetryable)
        }
        return row
    }

    private func isRetracted(_ request: PresentedRequest) -> Bool {
        Self.isRetracted(request, thread: conversationThreads[request.key])
    }

    private static func isRetracted(_ request: PresentedRequest, thread: ConversationThread?) -> Bool {
        if thread?.isRetracted == true { return true }
        if let outcome = request.intentReceipt?.relayOutcome,
           case .refusedByRetraction = outcome { return true }
        return false
    }

    private func retractionLabel(for request: PresentedRequest) -> String {
        let thread = conversationThreads[request.key]
        let timestamp = thread?.retraction?.retractedAtMilliseconds ?? thread?.reportedRetractedAtMilliseconds ?? {
            guard let outcome = request.intentReceipt?.relayOutcome,
                  case let .refusedByRetraction(retractedAtMilliseconds) = outcome else { return nil }
            return retractedAtMilliseconds
        }()
        guard let timestamp else { return "Retracted" }
        let date = Date(timeIntervalSince1970: Double(timestamp) / 1_000)
        return "Retracted · " + date.formatted(date: .abbreviated, time: .shortened)
    }

    func canSubmitAnswer(for key: RequestKey) -> Bool {
        conversation(for: key)?.shared?.canAnswer != false
    }

    private func canNoComment(_ request: PresentedRequest, isRetracted: Bool) -> Bool {
        guard canSendToCurrentServer, !isRetracted, canSubmitAnswer(for: request.key),
              request.lifecycleStatus == .open, request.intentReceipt == nil,
              request.informationalSeenStatus == nil else { return false }
        // No comment is its own wire answer and does not depend on the
        // request's typed-answer interface being understood by this client.
        return true
    }

    private func cachedOperationStatus(_ state: LocalIntentState?) -> String? {
        guard let state else { return nil }
        return switch state {
        case .durable, .queuedForRelay: nil
        case .accepted: "Answer accepted"
        case .refusedByRetraction: "This message was retracted."
        case .terminalUnconfirmed: "Submission unconfirmed · saved draft retained"
        case .notDelivered: "Answer not delivered"
        case .refusedClosed: "This message was closed."
        case .refusedNotFound: "This request is no longer available"
        case .unsupported: "No comment was not accepted"
        case .repairRequired: "Answer needs recovery"
        }
    }

    func answerOperationStatus(_ receipt: IntentReceipt?) -> String? {
        guard let receipt else { return nil }
        if sendingAnswerIntentIDs.contains(receipt.intentID) { return "Sending" }
        return cachedOperationStatus(receipt.localState)
    }

    func isSendingAnswer(_ intentID: UUID) -> Bool {
        sendingAnswerIntentIDs.contains(intentID)
    }

    private func sendAnswerOperationForUserTap(_ intentID: UUID, request: RequestKey) {
#if DEBUG
        if profileContext.identity.trustedRelayAuthority == ExactText("fixture.invalid"),
           ProcessInfo.processInfo.arguments.contains("--harklight-test-settle-thread-answer") {
            Task { [weak self] in
                guard let self else { return }
                let snapshot = try attentionStore.snapshot(context: profileContext)
                guard let answer = snapshot.intents[intentID], answer.isNoComment else { return }
                let sequence = snapshot.cursor + 1
                try attentionStore.recordAcceptedOperation(intentID, operationID: answer.operationID,
                                                           terminalSequence: sequence, context: profileContext)
                _ = try attentionStore.apply(RelayEvent(sequence: sequence,
                    body: .terminal(request, .noComment, nil), accountAnswerOutcome: .noComment),
                    context: profileContext)
                try refreshFromDurableStore()
            }
            return
        }
#endif
        beginRefresh()
        Task { [weak self] in
            guard let self else { return }
            defer { self.endRefresh() }
            do {
                try await NativeRelayLifecycle.shared.sendOriginalOperationForUserTap(
                    intentID, expected: self.profileContext,
                    onSendCallStateChange: { [weak self] isSending in
                        guard let self else { return }
                        if isSending {
                            self.sendingAnswerIntentIDs.insert(intentID)
                        } else {
                            self.sendingAnswerIntentIDs.remove(intentID)
                        }
                    },
                    onSendCallCompleted: { [weak self] in
                        guard let self else { return }
                        do { try self.refreshFromDurableStore() }
                        catch {
                            self.diagnose(.localStore, .projectionRefresh, .failed, error: error,
                                          request: request)
                        }
                    })
            } catch {
                self.actionErrorRequest = request
                self.actionError = "Can't reach the server. Your answer is saved and will resume when connected."
                self.diagnose(.answer, .originalOperationDelivery, .unresolved, error: error,
                              operationID: intentID, request: request, receiptState: .unknown)
            }
            do { try self.refreshFromDurableStore() }
            catch {
                self.diagnose(.localStore, .projectionRefresh, .failed, error: error, request: request)
            }
        }
    }

    private func informationalSeenRowStatus(_ status: InformationalSeenStatus) -> String {
        switch status {
        case .available: "Seen available"
        case .pending: "Seen pending"
        case .confirmed: "Seen"
        case .resolvedWithoutSeen: "Seen not confirmed"
        }
    }

    var openRequests: [PresentedRequest] {
        presentation.requests.filter { $0.lifecycleStatus == .open || $0.lifecycleStatus == .pending }
    }

    var resolvedRequests: [PresentedRequest] {
        presentation.requests.filter {
            $0.lifecycleStatus != .open && $0.lifecycleStatus != .pending &&
                $0.lifecycleStatus != .superseded
        }
    }

    var selectedRequest: PresentedRequest? {
        selectedRequestKey.flatMap { requestsByKey[$0] }
    }

    func request(for key: RequestKey) -> PresentedRequest? {
        requestsByKey[key]
    }

    func cachedSupersedesTarget(_ originalMessageID: ExactText, relativeTo replacement: RequestKey) -> RequestKey? {
        guard request(for: replacement) != nil,
              let key = try? attentionStore.cachedSupersedesTarget(originalMessageID: originalMessageID,
                  relativeTo: replacement, context: profileContext),
              request(for: key) != nil else { return nil }
        return key
    }

    func supersedesDestination(_ originalID: ExactText, relativeTo replacement: RequestKey) -> RelatedMessageTarget? {
        if let key = cachedSupersedesTarget(originalID, relativeTo: replacement) { return .supersedes(key) }
        guard canSendToCurrentServer, request(for: replacement) != nil,
              conversation(for: replacement)?.shared == nil else { return nil }
        return .supersedesLookup(replacement, originalID)
    }

    func resolveSupersedesTarget(_ originalID: ExactText, relativeTo replacement: RequestKey) async throws -> RequestKey? {
        if let key = cachedSupersedesTarget(originalID, relativeTo: replacement) { return key }
        guard let key = try await NativeRelayLifecycle.shared.resolveSupersedesTarget(originalID,
            relativeTo: replacement, expected: profileContext) else { return nil }
        try refreshFromDurableStore()
        guard request(for: key) != nil else { throw ClientConnectionError.inactive }
        return key
    }

    /// Relation labels use only messages already held by this profile, including
    /// superseded messages omitted from the lists. Navigation keeps the full key.
    func relatedMessageLabel(for key: RequestKey, fallback: String) -> String {
        let title = request(for: key)?.title?.rawValue
        return title.flatMap { $0.isEmpty ? nil : $0 } ?? fallback
    }

    func historicalRequest(for key: RequestKey, revision: UInt64) -> PresentedRequest? {
        guard conversationThreads[key]?.revisionNumbers.contains(revision) == true else { return nil }
        return try? inspectedRequest(key, revision: revision)
    }

    @discardableResult
    func markProgressSeen(_ key: RequestKey, requestRevision: UInt64) -> Bool {
        markSeen(key, requestRevision: requestRevision, action: \.progressSeenAction)
    }

    @discardableResult
    func markFYISeen(_ key: RequestKey, requestRevision: UInt64) -> Bool {
        markSeen(key, requestRevision: requestRevision, action: \.fyiSeenAction)
    }

    private func markSeen(_ key: RequestKey, requestRevision: UInt64,
                          action: KeyPath<InboxRequestRow, MessageSeenAction?>) -> Bool {
        guard let request = request(for: key), let row = inboxRow(for: key),
              row.requestRevision == requestRevision, let action = row[keyPath: action] else {
            actionErrorRequest = key
            actionError = "This message changed. Review its latest status before marking it Seen."
            return false
        }
        switch action {
        case .seenFlag:
            if enqueueSeenFlag(request) {
                clearActionError()
                return true
            }
            actionErrorRequest = key
            actionError = "Seen could not be saved. Try again."
            return false
        case .answer:
            // An explicit Seen tap must not submit an unrelated buffered draft.
            return submitAnswerFromUser(key, answerDraftOverride: RequestDraft(inputs: [:]),
                explicitCompatibilityAction: ExactText("seen"), requestRevision: requestRevision)
        }
    }

    @discardableResult
    func retrySeen(_ key: RequestKey, requestRevision: UInt64) -> Bool {
        guard let row = inboxRow(for: key), row.requestRevision == requestRevision,
              row.canRetrySeen else { return false }
        if row.seenFlagPending {
            // Retry the saved Seen flag with its original operation ID.
            Task { await NativeRelayLifecycle.shared.sendPendingMessageOpens(expected: profileContext) }
            return true
        }
        guard let receipt = request(for: key)?.intentReceipt else { return false }
        if case .accepted = receipt.localState {
            retryPendingDelivery()
        } else {
            sendAnswerOperationForUserTap(receipt.intentID, request: key)
        }
        return true
    }

    @discardableResult
    private func enqueueSeenFlag(_ request: PresentedRequest) -> Bool {
        // The outbox keeps the explicit Seen write until the relay can send it.
        guard permitsDelivery, !isReadOnly, !isLocalExample,
              request.requestRevision > 0 else { return false }
        do {
            let operation = try attentionStore.enqueueMessageOpen(request.key,
                requestRevision: request.requestRevision, context: profileContext)
            let revision = (try? attentionStore.presentationRevision(context: profileContext))
                ?? presentation.revision
            explicitSeenFlags[request.key] = ExplicitSeenFlag(
                requestRevision: operation.requestRevision, storeRevision: revision)
            #if DEBUG
            if rejectFYIOpenInUITest {
                // Exercise the same durable refusal projection as the relay.
                Task { [weak self] in
                    try await Task.sleep(for: .seconds(4))
                    guard let self else { return }
                    try self.attentionStore.retireMessageOpen(operation.operationID, rejected: true,
                                                              context: self.profileContext)
                    try self.refreshFromDurableStore()
                }
            }
            #endif
        } catch {
            diagnostics?.record(area: .localStore, phase: .messageOpen, transition: .failed,
                                error: error, request: request.key,
                                requestRevision: request.requestRevision,
                                receiptState: .unknown)
            return false
        }
        do { try refreshFromDurableStore() }
        catch { diagnose(.localStore, .projectionRefresh, .failed, error: error, request: request.key) }
        Task { await NativeRelayLifecycle.shared.sendPendingMessageOpens(expected: profileContext) }
        return true
    }

    private func reconcileExplicitSeenFlags() {
        guard !explicitSeenFlags.isEmpty else { return }
        explicitSeenFlags = explicitSeenFlags.filter { key, open in
            if presentation.revision < open.storeRevision { return true }
            guard let request = requestsByKey[key] else { return false }
            return request.requestRevision == open.requestRevision && request.itemOpenPending
        }
    }

    func failedResponseWarning(for key: RequestKey,
                               revision: UInt64? = nil) -> FailedResponseWarning? {
        guard let request = request(for: key),
              revision == nil || request.requestRevision == revision else { return nil }
        return failedResponseWarning(for: request)
    }

    func skippedMessageWarning(for request: RequestKey) -> SkippedMessageWarning? {
        guard let diagnostics, let requestTag = requestTag(for: request) else { return nil }
        guard let event = diagnostics.events.reversed().first(where: {
            Self.isCompletedSkippedMessage($0) && $0.requestTag == requestTag
        }), let requestRevision = event.requestRevision,
           let conversationSequence = event.conversationSequence else { return nil }
        return SkippedMessageWarning(eventID: event.id,
                                     requestRevision: requestRevision,
                                     conversationSequence: conversationSequence)
    }

    func skippedMessageDiagnosticText(for warning: SkippedMessageWarning) -> String? {
        guard let diagnostics,
              diagnostics.events.contains(where: { $0.id == warning.eventID }) else { return nil }
        return diagnostics.shareText
    }

    /// Read from the journal's derived set, not its events, so ordinary
    /// diagnostic events do not invalidate the shared Inbox rows.
    private var completedSkippedMessageRequestTags: Set<String> {
        diagnostics?.completedSkippedMessageRequestTags ?? []
    }

    private static func isCompletedSkippedMessage(_ event: NativeClientDiagnosticEvent) -> Bool {
        NativeClientDiagnosticJournal.isCompletedSkippedMessage(event)
    }

    private func requestTag(for request: RequestKey) -> String? {
        NativeClientDiagnosticEvent.requestTag(for: request)
    }

    private func failedResponseWarning(for request: PresentedRequest) -> FailedResponseWarning? {
        guard request.informationalSeenStatus == nil,
              request.staleAnswerRevision == nil else { return nil }
        if let warning = failedResponseWarnings[request.key],
           warning.requestRevision == request.requestRevision {
            return warning
        }
        guard request.answerNotDelivered || request.noCommentUnavailable else { return nil }
        return Self.makeFailedResponseWarning(for: request, submission: nil,
            retryOperationID: nil, diagnosticEvents: diagnostics?.events ?? [])
    }

    func canRetryUnconfirmedAnswer(for key: RequestKey) -> Bool {
        guard canSendToCurrentServer, canSubmitAnswer(for: key),
              let request = request(for: key),
              let receipt = request.intentReceipt,
              [.terminalUnconfirmed, .notDelivered, .unsupported].contains(receipt.localState),
              request.lifecycleStatus == .open || request.lifecycleStatus == .pending,
              request.staleAnswerRevision == nil, !isRetracted(key),
              !sendingAnswerIntentIDs.contains(receipt.intentID) else { return false }
        return true
    }

    @discardableResult
    func retryUnconfirmedAnswerFromUser(_ key: RequestKey) -> Bool {
        guard canRetryUnconfirmedAnswer(for: key),
              let receipt = request(for: key)?.intentReceipt else { return false }
        sendAnswerOperationForUserTap(receipt.intentID, request: key)
        return true
    }

    /// Retry from the control that shows a failed send: resends the same
    /// operation, including one whose outcome was lost with the connection.
    @discardableResult
    func retrySubmissionFromUser(_ key: RequestKey) -> Bool {
        if retryUnconfirmedAnswerFromUser(key) { return true }
        guard canSendToCurrentServer, !isRetracted(key), canSubmitAnswer(for: key),
              case .failed(retryable: true, _)? = submissionPhases[key]?.phase,
              let saved = savedSubmission(for: key),
              !sendingAnswerIntentIDs.contains(saved.intentID) else { return false }
        do {
            // A definitively failed operation left the outbox; queue the same
            // operation again before sending it.
            let queued = try attentionStore.queueOriginalOperationForUserTap(saved.intentID,
                                                                             context: profileContext)
            guard queued.operationID == saved.operationID else { return false }
            try refreshFromDurableStore()
        } catch {
            diagnose(.answer, .originalOperationDelivery, .failed, error: error,
                     operationID: saved.intentID, request: key)
            return false
        }
        sendAnswerOperationForUserTap(saved.intentID, request: key)
        return true
    }

    /// The saved operation the control's phase describes. A definitively
    /// failed one is not the presented submission, so it is read from the store.
    private func savedSubmission(for key: RequestKey) -> Submission? {
        guard let operationID = submissionPhases[key]?.operationID,
              let snapshot = try? attentionStore.snapshot(context: profileContext) else { return nil }
        return snapshot.intents.values.first { $0.operationID == operationID && $0.requestKey == key }
    }

    /// Edit on a failed answer: drops the failed operation and makes what it
    /// sent the draft again; the next send is a new operation. Offered only
    /// where the server definitively did not take it.
    @discardableResult
    func releaseFailedSubmissionForEdit(_ key: RequestKey, restoresReplySession: Bool = true) -> Bool {
        guard case .failed(_, editable: true)? = submissionPhases[key]?.phase,
              let saved = savedSubmission(for: key),
              !sendingAnswerIntentIDs.contains(saved.intentID) else { return false }
        // A Reply box send keeps no saved draft, so the sent answer becomes
        // the draft to edit.
        let sentAnswer = request(for: key).flatMap { $0.failedAnswer ?? $0.submittedAnswer }
        do {
            try attentionStore.releaseFailedOperationForEdit(saved.intentID, context: profileContext)
            if restoresReplySession, let sentAnswer, let session = replyEditorSessions[key] {
                session.restore(sentAnswer)
            }
            try refreshFromDurableStore()
            if let sentAnswer, draft(for: key, revision: nil)?.hasEdits != true {
                editDraft(for: key) { $0 = sentAnswer }
            }
            return true
        } catch {
            diagnose(.answer, .draftSave, .failed, error: error, operationID: saved.intentID, request: key)
            return false
        }
    }

    /// After a definitive failure, changing the answer or sending again starts
    /// a new operation, so the failed one is dropped first. Lost and in-flight
    /// sends keep their operation for Retry.
    func releaseDefinitiveFailureBeforeChange(_ key: RequestKey) {
        guard case .failed(_, editable: true)? = submissionPhases[key]?.phase else { return }
        // The change itself is already in any open Reply box session.
        releaseFailedSubmissionForEdit(key, restoresReplySession: false)
    }

    func canRetryFailedResponse(for key: RequestKey) -> Bool {
        guard permitsDelivery, canSendToCurrentServer, canSubmitAnswer(for: key),
              let request = request(for: key),
              let warning = failedResponseWarning(for: key, revision: request.requestRevision),
              warning.canRetry,
              request.lifecycleStatus == .open,
              request.informationalSeenStatus == nil,
              request.staleAnswerRevision == nil,
              !isRetracted(key) else { return false }
        if let receipt = request.intentReceipt {
            return warning.retryOperationID == receipt.opID &&
                Self.matches(receipt: receipt, warning: warning)
        }
        return warning.retryOperationID == nil
    }

    /// Reuses the exact typed response retained by the failed durable submission.
    /// If that retry is already pending, only the same operation is replayed.
    @discardableResult
    func retryFailedResponse(for key: RequestKey) -> Bool {
        guard canRetryFailedResponse(for: key),
              let request = request(for: key),
              let warning = failedResponseWarning(for: key, revision: request.requestRevision) else {
            return false
        }
        do {
            // The failure dialog retries the saved operation, not a newly
            // composed answer. Editing and submitting is a separate action.
            guard let operationID = request.intentReceipt?.opID ?? warning.failedOperationID,
                  let saved = try attentionStore.snapshot(context: profileContext).intents.values.first(where: {
                      $0.operationID == operationID && $0.requestKey == key &&
                          ($0.requestRevision ?? 1) == warning.requestRevision
                  }) else { throw LiveReplyError.notOpen }
            let queued = try attentionStore.queueOriginalOperationForUserTap(saved.intentID, context: profileContext)
            if var current = failedResponseWarnings[key],
               current.failedOperationID == warning.failedOperationID {
                current.retryOperationID = queued.operationID
                failedResponseWarnings[key] = current
                failedResponseWarningGeneration &+= 1
            }
            do { try refreshFromDurableStore() }
            catch { diagnose(.localStore, .projectionRefresh, .failed, error: error, request: key) }
            sendAnswerOperationForUserTap(queued.intentID, request: key)
            return true
        } catch {
            diagnose(.localStore, .draftSave, .failed, error: error,
                     request: key, revision: warning.requestRevision,
                     receiptState: .unknown)
            actionErrorRequest = key
            actionError = "The saved response could not be retried. Review the latest message and try again."
            return false
        }
    }

    func draft(for key: RequestKey, revision: UInt64? = nil) -> RequestDraft? {
        // Binding reads use the revision already displayed by the observer.
        // Historical revisions still need an explicit inspection.
        if let current = request(for: key),
           revision == nil || revision == current.requestRevision {
            let bufferKey = DraftBufferKey(request: key, revision: current.requestRevision)
            return pendingDrafts[bufferKey] ?? current.draft
        }
        guard let revision,
              let presented = try? inspectedRequest(key, revision: revision) else { return nil }
        let bufferKey = DraftBufferKey(request: key, revision: presented.requestRevision)
        return pendingDrafts[bufferKey] ?? presented.draft
    }

    func replyEditorSession(for request: PresentedRequest, canSubmit: Bool = true) -> ReplyEditorDraftSession {
        if let session = replyEditorSessions[request.key] {
            session.adoptRequest(request, canSubmit: canSubmit)
            return session
        }
        let session = ReplyEditorDraftSession(request: request, canSubmitFromSnapshot: canSubmit)
        replyEditorSessions[request.key] = session
        return session
    }

    func retainedReplyEditorSession(for key: RequestKey) -> ReplyEditorDraftSession? {
        replyEditorSessions[key]
    }

    func discardReplyEditorSession(for key: RequestKey) {
        replyEditorSessions.removeValue(forKey: key)
    }

    func selectRequest(_ key: RequestKey?) {
        guard let key else { selectedRequestKey = nil; clearActionError(); return }
        guard presentation.requests.contains(where: { $0.key == key }) else { return }
        if selectedRequestKey != key { clearActionError() }
        selectedRequestKey = key
    }

    func selectAction(_ action: ExactText, input: ExactText?, for key: RequestKey,
                      requestRevision: UInt64? = nil) {
        editDraft(for: key, revision: requestRevision) { draft in
            draft.noCommentSelected = false
            if let input {
                draft.inputs[input]?.selectedActionID = action
            } else {
                draft.compatibility.selectedActionID = action
            }
        }
    }

    func selectNoComment(for key: RequestKey, requestRevision: UInt64? = nil) {
        editDraft(for: key, revision: requestRevision) { draft in
            draft.noCommentSelected = true
            draft.compatibility.selectedActionID = nil
            for inputID in Array(draft.inputs.keys) {
                draft.inputs[inputID]?.selectedActionID = nil
            }
        }
    }

    func updateText(_ text: String, input: ExactText, action: ExactText?, for key: RequestKey,
                    requestRevision: UInt64? = nil) {
        let update: (inout RequestDraft) -> Void = { draft in
            draft.noCommentSelected = false
            if let action {
                draft.inputs[input]?.textByActionID[action] = ExactText(text)
            } else {
                draft.inputs[input]?.text = ExactText(text)
            }
        }
        if permitsDelivery {
            stageDraftText(for: key, revision: requestRevision, update)
        } else {
            editDraft(for: key, revision: requestRevision, update)
        }
    }

    func stageText(_ text: String, input: ExactText, action: ExactText?, for key: RequestKey,
                   requestRevision: UInt64? = nil) {
        let currentDraft = draft(for: key, revision: requestRevision)
        let currentText: ExactText?
        if let action {
            currentText = currentDraft?.inputs[input]?.textByActionID[action]
        } else {
            currentText = currentDraft?.inputs[input]?.text
        }
        let textChanged = (currentText?.rawValue ?? "") != text
        let update: (inout RequestDraft) -> Void = { draft in
            if textChanged { draft.noCommentSelected = false }
            if let action {
                draft.inputs[input]?.textByActionID[action] = ExactText(text)
            } else {
                draft.inputs[input]?.text = ExactText(text)
            }
        }
        stageDraftText(for: key, revision: requestRevision, update)
    }

    /// The note on a UI/1 response pick (`features.ui1_selections`).
    func stageNote(_ text: String, input: ExactText, for key: RequestKey, requestRevision: UInt64? = nil) {
        let noteChanged = (draft(for: key, revision: requestRevision)?.inputs[input]?.note?.rawValue ?? "") != text
        stageDraftText(for: key, revision: requestRevision) { draft in
            if noteChanged { draft.noCommentSelected = false }
            draft.inputs[input]?.note = ExactText(text)
        }
    }

    func updateCompatibilityText(_ text: String, action: ExactText, for key: RequestKey,
                                requestRevision: UInt64? = nil) {
        let update: (inout RequestDraft) -> Void = { draft in
            draft.noCommentSelected = false
            draft.compatibility.textByActionID[action] = ExactText(text)
        }
        if permitsDelivery {
            stageDraftText(for: key, revision: requestRevision, update)
        } else {
            editDraft(for: key, revision: requestRevision, update)
        }
    }

    func stageCompatibilityText(_ text: String, action: ExactText, for key: RequestKey,
                                requestRevision: UInt64? = nil) {
        let currentText = draft(for: key, revision: requestRevision)?
            .compatibility.textByActionID[action]?.rawValue ?? ""
        let textChanged = currentText != text
        stageDraftText(for: key, revision: requestRevision) { draft in
            if textChanged { draft.noCommentSelected = false }
            draft.compatibility.textByActionID[action] = ExactText(text)
        }
    }

    func setPoint(_ point: PointValue, input: ExactText, for key: RequestKey,
                  requestRevision: UInt64? = nil) {
        editDraft(for: key, revision: requestRevision) { draft in
            draft.noCommentSelected = false
            draft.inputs[input]?.point = point
            draft.inputs[input]?.horizontalText = ExactText(String(point.x))
            draft.inputs[input]?.verticalText = ExactText(String(point.y))
        }
    }

    func updateLocalExampleAnnotation(_ text: String, point: PointValue?, for key: RequestKey) {
        guard !permitsDelivery, !isReadOnly else { return }
        let input = ExactText("point")
        editDraft(for: key) { draft in
            draft.noCommentSelected = false
            draft.inputs[ExactText("annotation")]?.text = ExactText(text)
            draft.inputs[input]?.point = point
            draft.inputs[input]?.horizontalText = point.map { ExactText(String($0.x)) }
            draft.inputs[input]?.verticalText = point.map { ExactText(String($0.y)) }
        }
    }

    /// C composes the exact answer and durably stores one original operation
    /// before any network send. A persisted receipt prevents a second intent.
    @discardableResult
    func submit(_ key: RequestKey,
                explicitCompatibilityAction: ExactText? = nil,
                requestRevision: UInt64? = nil) throws -> IntentReceipt {
        try submit(key,
                   answerDraftOverride: nil,
                   explicitCompatibilityAction: explicitCompatibilityAction,
                   requestRevision: requestRevision)
    }

    /// Submits the Reply box's in-memory contents without first saving them as
    /// a resumable draft. The displayed revision is still checked by the same
    /// submit path before the answer is committed.
    @discardableResult
    func submit(_ key: RequestKey,
                answerDraft: RequestDraft,
                requestRevision: UInt64) throws -> IntentReceipt {
        try submit(key,
                   answerDraftOverride: answerDraft,
                   explicitCompatibilityAction: nil,
                   requestRevision: requestRevision)
    }

    private func submit(_ key: RequestKey,
                        answerDraftOverride: RequestDraft?,
                        explicitCompatibilityAction: ExactText?,
                        requestRevision: UInt64?) throws -> IntentReceipt {
        guard !isReadOnly else { throw LiveReplyError.disconnected }
        guard permitsDelivery else { throw LiveReplyError.localExample }
        let inspected = try inspectedRequest(key, revision: requestRevision)
        let revision = inspected.requestRevision
        let bufferKey = DraftBufferKey(request: key, revision: revision)
        let answerDraft = answerDraftOverride ?? pendingDrafts[bufferKey] ?? inspected.draft
        guard !isRetracted(key), canSubmitAnswer(for: key), inspected.lifecycleStatus == .open,
              inspected.intentReceipt == nil,
              let selector = inspected.selector else {
            throw LiveReplyError.notOpen
        }
        if answerDraft.noCommentSelected {
            if answerDraftOverride == nil {
                try persistPendingDraft(for: bufferKey)
            }
            return try submitNoComment(key,
                                       request: inspected,
                                       discardDraft: answerDraftOverride != nil)
        }

        let records = try typedInputs(for: inspected, draft: answerDraft,
                                      explicitCompatibilityAction: explicitCompatibilityAction)
        let hasAnswerContent = records.contains { record in
            switch record {
            case let .responseText(_, _, text), let .text(_, text), let .compatibilityText(_, text):
                // Whitespace-only text is as incomplete as empty text; real text
                // still goes out exactly as typed, surrounding spaces included.
                return text.rawValue.contains { !$0.isWhitespace }
            case .responseValue, .responseNote, .point, .compatibilityValue, .compatibilityChoiceNote:
                return true
            }
        }
        guard hasAnswerContent else { throw LiveReplyError.incomplete }

        if answerDraftOverride == nil {
            try persistPendingDraft(for: bufferKey)
            let request = try inspectedRequest(key, revision: revision)
            guard !isRetracted(bufferKey.request), request.lifecycleStatus == .open,
                  request.intentReceipt == nil else {
                throw LiveReplyError.notOpen
            }
        }
        let receipt = try port.submit(SubmitIntent(context: port.context,
                                                   selector: selector,
                                                   intentID: UUID(),
                                                   inputs: records,
                                                   persistAnswerDraft: answerDraftOverride == nil))
        do { try refreshFromDurableStore() }
        catch { diagnose(.localStore, .projectionRefresh, .failed, error: error, request: key) }
        clearActionError()
        return receipt
    }

    /// Returns whether an intent for this request now exists, so callers can
    /// avoid treating a validation refusal as a submission.
    @discardableResult
    func submitFromUser(_ key: RequestKey,
                        explicitCompatibilityAction: ExactText? = nil,
                        requestRevision: UInt64? = nil) -> Bool {
        guard permitsDelivery, !isReadOnly else { return false }
        let selectedNoComment: Bool
        guard let request = try? inspectedRequest(key, revision: requestRevision) else { return false }
        if explicitCompatibilityAction == ExactText("seen"), request.usesProgressControls {
            return markProgressSeen(key, requestRevision: request.requestRevision)
        }
        if explicitCompatibilityAction == ExactText("seen"), request.informationalSeenStatus == .available,
           let shared = conversation(for: key)?.shared, shared.answerPolicy == nil {
            return markFYISeen(key, requestRevision: request.requestRevision)
        }
        let bufferKey = DraftBufferKey(request: key, revision: request.requestRevision)
        selectedNoComment = (pendingDrafts[bufferKey] ?? request.draft).noCommentSelected
        if selectedNoComment {
            return submitNoCommentFromUser(key, requestRevision: requestRevision)
        }
        return submitAnswerFromUser(key,
                                    answerDraftOverride: nil,
                                    explicitCompatibilityAction: explicitCompatibilityAction,
                                    requestRevision: requestRevision)
    }

    /// Commits a Reply box session directly, without reading or saving the
    /// shared draft buffer first.
    @discardableResult
    func submitFromUser(_ key: RequestKey,
                        answerDraft: RequestDraft,
                        requestRevision: UInt64) -> Bool {
        guard validateUserAction(for: key) else { return false }
        if answerDraft.noCommentSelected {
            return submitNoCommentFromUser(key, requestRevision: requestRevision,
                                           selectionIsLocal: true)
        }
        return submitAnswerFromUser(key,
                                    answerDraftOverride: answerDraft,
                                    explicitCompatibilityAction: nil,
                                    requestRevision: requestRevision)
    }

    private func submitAnswerFromUser(_ key: RequestKey,
                                      answerDraftOverride: RequestDraft?,
                                      explicitCompatibilityAction: ExactText?,
                                      requestRevision: UInt64?) -> Bool {
        releaseDefinitiveFailureBeforeChange(key)
        guard validateUserAction(for: key) else { return false }
        do {
            let receipt: IntentReceipt
            if let answerDraftOverride {
                guard let requestRevision else { return false }
                receipt = try submit(key, answerDraftOverride: answerDraftOverride,
                                     explicitCompatibilityAction: explicitCompatibilityAction,
                                     requestRevision: requestRevision)
            } else {
                receipt = try submit(key, explicitCompatibilityAction: explicitCompatibilityAction,
                                     requestRevision: requestRevision)
            }
            sendAnswerOperationForUserTap(receipt.intentID, request: key)
            return true
        } catch {
            diagnose(.localStore, .draftSave, .failed, error: error, request: key,
                     receiptState: .unknown)
            do { try refreshFromDurableStore() }
            catch { diagnose(.localStore, .projectionRefresh, .failed, error: error, request: key) }
            // A stale Send callback can arrive after the original intent or
            // its receipt. Never mint another intent or contradict that fact.
            let current: PresentedRequest?
            do { current = try inspectedRequest(key) }
            catch {
                diagnose(.localStore, .projectionRefresh, .failed, error: error, request: key)
                current = nil
            }
            if let current, current.intentReceipt != nil ||
                current.lifecycleStatus == .answered || current.lifecycleStatus == .noComment {
                clearActionError()
                return true
            } else {
                actionErrorRequest = key
                if let current, current.lifecycleStatus != .open {
                    actionError = "This request is no longer open for an answer."
                } else if let requestRevision, let current,
                          current.requestRevision != requestRevision {
                    actionError = "This message changed. Review the latest version before answering."
                } else if case .some(.incomplete) = error as? LiveReplyError {
                    actionError = "Complete the response before sending your answer."
                } else {
                    // A thrown save/refresh is not proof of non-delivery.
                    actionError = "Your answer could not be confirmed. Check its saved status before trying again."
                }
                return false
            }
        }
    }

    /// Returns whether an intent for this request now exists, so callers can
    /// avoid treating a validation refusal as a submission.
    @discardableResult
    func submitNoCommentFromUser(_ key: RequestKey,
                                 requestRevision: UInt64? = nil,
                                 selectionIsLocal: Bool = false) -> Bool {
        guard canSubmitAnswer(for: key) else { return false }
        releaseDefinitiveFailureBeforeChange(key)
        guard validateUserAction(for: key) else { return false }
        let revision: UInt64?
        if !selectionIsLocal {
            guard let request = try? inspectedRequest(key, revision: requestRevision),
                      !isRetracted(key), request.lifecycleStatus == .open,
                  request.intentReceipt == nil, request.informationalSeenStatus == nil else { return false }
            revision = request.requestRevision
            selectNoComment(for: key, requestRevision: revision)
            guard flushPendingDraft(for: key, requestRevision: revision) else { return false }
        } else {
            revision = requestRevision
        }
        do {
            let receipt = try submitNoComment(key,
                                             requestRevision: revision,
                                             discardDraft: selectionIsLocal)
            sendAnswerOperationForUserTap(receipt.intentID, request: key)
            return true
        } catch {
            diagnose(.localStore, .draftSave, .failed, error: error, request: key,
                     receiptState: .unknown)
            do { try refreshFromDurableStore() }
            catch { diagnose(.localStore, .projectionRefresh, .failed, error: error, request: key) }
            let current: PresentedRequest?
            do { current = try inspectedRequest(key) }
            catch {
                diagnose(.localStore, .projectionRefresh, .failed, error: error, request: key)
                current = nil
            }
            if current?.intentReceipt != nil {
                clearActionError()
                return true
            } else {
                actionErrorRequest = key
                if let current, current.lifecycleStatus != .open {
                    actionError = "This request is no longer open for an answer."
                } else if let revision, let current, current.requestRevision != revision {
                    actionError = "This message changed. Review the latest version before answering."
                } else {
                    actionError = "No comment could not be confirmed. Check its saved status before trying again."
                }
                return false
            }
        }
    }

    @discardableResult
    private func submitNoComment(_ key: RequestKey,
                                 requestRevision: UInt64? = nil,
                                 discardDraft: Bool = false) throws -> IntentReceipt {
        let request = try inspectedRequest(key, revision: requestRevision)
        return try submitNoComment(key, request: request, discardDraft: discardDraft)
    }

    @discardableResult
    private func submitNoComment(_ key: RequestKey,
                                 request: PresentedRequest,
                                 discardDraft: Bool = false) throws -> IntentReceipt {
        guard !isRetracted(key),
              request.lifecycleStatus == .open, request.intentReceipt == nil,
              request.informationalSeenStatus == nil,
              let selector = request.selector,
              canSubmitNoComment(request) else { throw LiveReplyError.notOpen }
        let receipt = try port.submitNoComment(context: port.context,
                                               selector: selector,
                                               intentID: UUID(),
                                               discardDraft: discardDraft)
        do { try refreshFromDurableStore() }
        catch { diagnose(.localStore, .projectionRefresh, .failed, error: error, request: key) }
        clearActionError()
        return receipt
    }

    private func canSubmitNoComment(_ request: PresentedRequest) -> Bool {
        request.informationalSeenStatus == nil && canSubmitAnswer(for: request.key)
    }

    func retryPendingDelivery() {
        guard permitsDelivery, !isReadOnly else { return }
        Task {
            beginRefresh()
            defer { endRefresh() }
            let result = await NativeRelayLifecycle.shared.refreshAfterAnswerStored()
            applyRefreshResult(result)
        }
    }

    func applyRefreshResult(_ result: NativeRelayRefreshResult) {
        let confirmedForCurrentContext = result.confirms(
            notificationContext, transportAttemptID: result.confirmedTransportAttemptID)
        refreshPriorityLevelsRelayStatus()
        if !NativeRelayLifecycle.shared.didRecover(result, for: notificationContext) {
            connectionWarning = confirmedForCurrentContext ? nil :
                result.failureMessage ??
                    "Couldn’t refresh from the server. Saved requests, answers and confirmed receipts remain on this device."
        }
        if confirmedForCurrentContext {
            confirmedRelayRefresh?()
            pushRegistrationWarning = result.pushRegistration == .unconfirmed ?
                "Notification setup could not be confirmed. Your answer status is shown with each request." : nil
        }
    }

    func beginRefresh() { activeRefreshCount += 1 }

    func endRefresh() { activeRefreshCount = max(0, activeRefreshCount - 1) }

    func dismissStaleAnswerDialog() {
        if let staleAnswerDialog {
            presentedStaleAnswerOperationIDs.insert(staleAnswerDialog.operationID)
        }
        staleAnswerDialog = nil
    }

    private func editDraft(for key: RequestKey, revision: UInt64? = nil,
                           _ change: (inout RequestDraft) -> Void) {
        guard !isReadOnly else { return }
        releaseDefinitiveFailureBeforeChange(key)
        do {
            let request = try inspectedRequest(key, revision: revision)
            guard !isRetracted(key), request.lifecycleStatus == .open,
                  request.intentReceipt == nil,
                  let selector = request.selector else { throw LiveReplyError.notOpen }
            let bufferKey = DraftBufferKey(request: key, revision: request.requestRevision)
            var draft = pendingDrafts[bufferKey] ?? request.draft
            change(&draft)
            try replyDraftWrites.immediate(bufferKey) {
                try port.saveDraft(context: port.context, selector: selector, completeDraft: draft)
            }
            do {
                try refreshFromDurableStore()
                pendingDrafts.removeValue(forKey: bufferKey)
                draftsAwaitingAdoption.removeValue(forKey: bufferKey)
                pendingDraftSaveTasks[bufferKey]?.cancel()
                pendingDraftSaveTasks[bufferKey] = nil
            } catch { diagnose(.localStore, .projectionRefresh, .failed, error: error, request: key) }
            clearActionError()
        } catch {
            diagnose(.localStore, .draftSave, .failed, error: error, request: key)
            actionErrorRequest = key
            actionError = "Your edit could not be saved."
            do { try refreshFromDurableStore() }
            catch { diagnose(.localStore, .projectionRefresh, .failed, error: error, request: key) }
        }
    }

    private func stageDraftText(for key: RequestKey, revision: UInt64? = nil,
                                _ change: (inout RequestDraft) -> Void) {
        // Staging is local and tentative. The debounced save and any submit
        // inspect the durable revision before writing or sending.
        if !isReadOnly { releaseDefinitiveFailureBeforeChange(key) }
        guard !isReadOnly,
              let request = request(for: key),
              revision == nil || revision == request.requestRevision,
              !isRetracted(key), request.lifecycleStatus == .open,
              request.intentReceipt == nil else { return }
        let bufferKey = DraftBufferKey(request: key, revision: request.requestRevision)
        var draft = pendingDrafts[bufferKey] ?? request.draft
        change(&draft)
        pendingDrafts[bufferKey] = draft
        clearActionError()
        scheduleDraftPersistence(for: bufferKey)
    }

    private func scheduleDraftPersistence(for bufferKey: DraftBufferKey) {
        pendingDraftSaveTasks[bufferKey]?.cancel()
        pendingDraftSaveTasks[bufferKey] = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(450)) }
            catch { return }
            guard let self else { return }
            self.pendingDraftSaveTasks[bufferKey] = nil
            await self.persistPendingDraftAfterTypingPause(for: bufferKey)
        }
    }

    /// The reply editor's save after a pause in typing. The durable write runs
    /// off the main actor, and the live observer adopts the new revision with
    /// its own off-main preparation, so typing never waits for a disk flush or
    /// a whole-Inbox projection. The edit stays buffered until that adoption
    /// shows it. Without a live observer this keeps the immediate save.
    private func persistPendingDraftAfterTypingPause(for bufferKey: DraftBufferKey) async {
        guard !isReadOnly, let draft = pendingDrafts[bufferKey] else { return }
        guard observation != nil else {
            do { try persistPendingDraft(for: bufferKey) }
            catch { recordDraftSaveFailure(error, for: bufferKey.request) }
            return
        }
        guard !isRetracted(bufferKey.request) else {
            recordDraftSaveFailure(LiveReplyError.notOpen, for: bufferKey.request)
            return
        }
        let gate = replyDraftWrites
        let generation = gate.reserve(bufferKey)
        let port = self.port
        let store = attentionStore
        let context = profileContext
        let outcome = await Task.detached(priority: .userInitiated) { () -> BackgroundDraftSave<UInt64> in
            do {
                let revision = try gate.writeIfCurrent(bufferKey, generation: generation) { () throws -> UInt64 in
                    let snapshot = try port.inspect(context: port.context, request: bufferKey.request,
                                                    revision: bufferKey.revision)
                    guard let request = snapshot.requests.first,
                          request.lifecycleStatus == .open, request.intentReceipt == nil,
                          let selector = request.selector else { throw LiveReplyError.notOpen }
                    try port.saveDraft(context: port.context, selector: selector, completeDraft: draft)
                    return try store.committedRevision(context: context)
                }
                return revision.map { BackgroundDraftSave<UInt64>.saved($0) } ?? .superseded
            } catch {
                return .failed(String(describing: error))
            }
        }.value
        guard !isReadOnly, profileContext == context else { return }
        switch outcome {
        case let .saved(revision):
            guard pendingDrafts[bufferKey] == draft else { return }
            if presentation.revision >= revision {
                pendingDrafts.removeValue(forKey: bufferKey)
                draftsAwaitingAdoption.removeValue(forKey: bufferKey)
            } else {
                draftsAwaitingAdoption[bufferKey] = (revision, draft)
            }
        case .superseded:
            return
        case .failed:
            guard gate.isCurrent(bufferKey, generation: generation),
                  pendingDrafts[bufferKey] == draft else { return }
            // Repeat it as an immediate save so the failure is reported, and
            // the edit kept, exactly as before.
            do { try persistPendingDraft(for: bufferKey) }
            catch { recordDraftSaveFailure(error, for: bufferKey.request) }
        }
    }

    /// Drops reply edits saved in the background once the adopted presentation
    /// contains them. An edit changed since its save stays buffered.
    private func releaseAdoptedDrafts(at revision: UInt64) {
        guard !draftsAwaitingAdoption.isEmpty else { return }
        for (bufferKey, saved) in draftsAwaitingAdoption where saved.revision <= revision {
            draftsAwaitingAdoption.removeValue(forKey: bufferKey)
            if pendingDrafts[bufferKey] == saved.draft {
                pendingDrafts.removeValue(forKey: bufferKey)
            }
        }
    }

    private func persistPendingDraft(for bufferKey: DraftBufferKey) throws {
        guard let draft = pendingDrafts[bufferKey] else { return }
        let request = try inspectedRequest(bufferKey.request, revision: bufferKey.revision)
        guard !isRetracted(bufferKey.request), request.lifecycleStatus == .open,
              request.intentReceipt == nil,
              let selector = request.selector else { throw LiveReplyError.notOpen }
        try replyDraftWrites.immediate(bufferKey) {
            try port.saveDraft(context: port.context, selector: selector, completeDraft: draft)
        }
        do {
            try refreshFromDurableStore()
            if pendingDrafts[bufferKey] == draft {
                pendingDrafts.removeValue(forKey: bufferKey)
                draftsAwaitingAdoption.removeValue(forKey: bufferKey)
                pendingDraftSaveTasks[bufferKey]?.cancel()
                pendingDraftSaveTasks[bufferKey] = nil
            }
        } catch {
            diagnose(.localStore, .projectionRefresh, .failed, error: error, request: bufferKey.request)
            throw error
        }
        clearActionError()
    }

    @discardableResult
    func flushPendingDraft(for key: RequestKey, requestRevision: UInt64? = nil) -> Bool {
        let bufferKeys: [DraftBufferKey]
        if let requestRevision {
            bufferKeys = [DraftBufferKey(request: key, revision: requestRevision)]
        } else {
            bufferKeys = pendingDrafts.keys.filter { $0.request == key }
        }
        for bufferKey in bufferKeys {
            pendingDraftSaveTasks[bufferKey]?.cancel()
            pendingDraftSaveTasks[bufferKey] = nil
            do { try persistPendingDraft(for: bufferKey) }
            catch {
                recordDraftSaveFailure(error, for: key)
                return false
            }
        }
        return true
    }

    @discardableResult
    func flushPendingDrafts() -> Bool {
        var saved = true
        for bufferKey in Array(pendingDrafts.keys) {
            if !flushPendingDraft(for: bufferKey.request, requestRevision: bufferKey.revision) {
                saved = false
            }
        }
        return saved
    }

    func unsentConversationPrompts() -> [UnsentConversationPrompt] {
        (try? attentionStore.unsentConversationPrompts(context: profileContext)) ?? []
    }

    func recoveredPreviousProtocolText() throws -> [ExactText] {
        try attentionStore.recoveredPreviousProtocolText(context: profileContext)
    }

    func prepareRevokedTextRecovery() -> (all: [ExactText], staged: [ExactText]) {
        flushPendingDrafts()
        let staged = pendingDrafts.values.flatMap(\.textContents) +
            pendingConversationTextByBinding.values.filter { !$0.isEmpty }.map(ExactText.init)
        let saved = (try? attentionStore.unsentText(context: profileContext)) ?? []
        return (Set(saved + staged).sorted { $0.rawValue < $1.rawValue }, staged)
    }

    private func recordDraftSaveFailure(_ error: Error, for key: RequestKey) {
        diagnose(.localStore, .draftSave, .failed, error: error, request: key)
        actionErrorRequest = key
        actionError = "Your edit could not be saved."
    }

    func enterReadOnlyMode() {
        isReadOnly = true
        observation?.cancel()
        observation = nil
    }

    func prepareForLocalAccountDeletion() {
        enterReadOnlyMode()
        pendingDraftSaveTasks.values.forEach { $0.cancel() }
        pendingDraftSaveTasks.removeAll()
        replyDraftWrites.invalidateAllAndDrain()
        conversationDraftWrites.invalidateAllAndDrain()
    }

    private func inspectedRequest(_ key: RequestKey, revision: UInt64? = nil) throws -> PresentedRequest {
        let snapshot: PresentationSnapshot
        if let revision {
            snapshot = try port.inspect(context: port.context, request: key, revision: revision)
        } else {
            snapshot = try port.inspect(context: port.context, request: key)
        }
        guard let request = snapshot.requests.first else {
            throw LiveReplyError.notOpen
        }
        return request
    }

    private func typedInputs(for request: PresentedRequest,
                             draft answerDraft: RequestDraft,
                             explicitCompatibilityAction: ExactText? = nil) throws -> [TypedInputRecord] {
        try Self.resolvedTypedInputs(for: request, draft: answerDraft,
                                     explicitCompatibilityAction: explicitCompatibilityAction)
    }

    private nonisolated static func resolvedTypedInputs(
        for request: PresentedRequest,
        draft answerDraft: RequestDraft,
        explicitCompatibilityAction: ExactText? = nil
    ) throws -> [TypedInputRecord] {
        switch request.projection {
        case let .sender(sender):
            return try sender.inputs.map { input in
                guard let draft = answerDraft.inputs[input.id] else { throw LiveReplyError.incomplete }
                switch input.kind {
                case let .response(actions):
                    guard let selected = draft.selectedActionID,
                          let action = actions.first(where: { $0.id == selected }) else {
                        throw LiveReplyError.incomplete
                    }
                    switch action.kind {
                    case .value:
                        // A pick may carry a note (`features.ui1_selections`);
                        // a blank note is no note.
                        if request.ui1Selections, let note = draft.note,
                           note.rawValue.contains(where: { !$0.isWhitespace }) {
                            return .responseNote(input: input.id, action: selected, note: note)
                        }
                        return .responseValue(input: input.id, action: selected)
                    case .text:
                        return .responseText(input: input.id,
                                             action: selected,
                                             text: draft.textByActionID[selected] ?? ExactText(""))
                    }
                case .text:
                    return .text(input: input.id, text: draft.text ?? ExactText(""))
                case .point:
                    guard let point = draft.effectivePoint else { throw LiveReplyError.incomplete }
                    return .point(input: input.id, point: point)
                }
            }
        case let .compatibility(actions):
            if let explicitCompatibilityAction {
                guard request.informationalSeenStatus == .available,
                      request.informationalSeenStatus != nil,
                      explicitCompatibilityAction == ExactText("seen"),
                      actions.count == 1,
                      let action = actions.first,
                      action.id == explicitCompatibilityAction,
                      action.kind == .value else {
                    throw LiveReplyError.unsupported
                }
                return [.compatibilityValue(action: explicitCompatibilityAction)]
            }
            guard let selected = answerDraft.compatibility.selectedActionID,
                  let action = actions.first(where: { $0.id == selected }) else {
                throw LiveReplyError.incomplete
            }
            switch action.kind {
            case .value:
                // A listed choice may carry a note (`features.choice_notes`); a
                // blank note is no note.
                if request.choiceNotes, selected != ExactText("seen"),
                   let note = answerDraft.compatibility.textByActionID[selected],
                   note.rawValue.contains(where: { !$0.isWhitespace }) {
                    return [.compatibilityChoiceNote(action: selected, note: note)]
                }
                return [.compatibilityValue(action: selected)]
            case .text:
                return [.compatibilityText(action: selected,
                                           text: answerDraft.compatibility.textByActionID[selected] ?? ExactText(""))]
            }
        case let .groups(groups):
            // Every question is answered: a pick (with its note when it has
            // text) or Other with its written answer.
            return try groups.map { group in
                guard let draft = answerDraft.inputs[group.id], group.isAnswered(by: draft),
                      let selected = draft.selectedActionID,
                      let action = group.actions.first(where: { $0.id == selected }) else {
                    throw LiveReplyError.incomplete
                }
                switch action.kind {
                case .value:
                    if let note = draft.note, note.rawValue.contains(where: { !$0.isWhitespace }) {
                        return .responseNote(input: group.id, action: selected, note: note)
                    }
                    return .responseValue(input: group.id, action: selected)
                case .text:
                    return .responseText(input: group.id, action: selected,
                                         text: draft.textByActionID[selected] ?? ExactText(""))
                }
            }
        case .unsupported:
            throw LiveReplyError.unsupported
        }
    }

    func startObserving() {
        guard observation == nil else { return }
        observation = Task { @MainActor in
            do {
                let updates = try port.snapshots(context: port.context,
                                                 afterRevision: presentation.revision)
                for try await snapshot in updates {
                    // A synchronous action has usually adopted this revision
                    // already (refreshFromDurableStore); don't adopt it twice.
                    if isFullyAdopted(snapshot.revision) { continue }
                    _ = try await adoptForLiveUpdates(snapshot)
                }
            } catch is CancellationError {
                return
            } catch {
                // The stream has ended. Clear it so a later start can resume.
                observation = nil
                observationError = "The local request view could not be refreshed."
                diagnose(.localStore, .projectionRefresh,
                         NativeDiagnosticCauseCode.failureTransition(for: error), error: error)
            }
        }
    }

    func stopObserving() {
        observation?.cancel()
        observation = nil
    }

    func refreshFromDurableStore() throws {
        let snapshot = try port.observe(context: port.context)
        adopt(snapshot)
    }

    private func clearActionError() {
        guard actionError != nil || actionErrorRequest != nil else { return }
        actionError = nil
        actionErrorRequest = nil
    }

    @ObservationIgnored private var reportedUnprojectableKeys = Set<RequestKey>()

    /// A request shown as unsupported because its scene could not be
    /// projected is reported once; the rest of the inbox is unaffected.
    private func reportUnprojectable(_ snapshot: PresentationSnapshot) {
        let newKeys = snapshot.unprojectableRequestKeys.filter { reportedUnprojectableKeys.insert($0).inserted }
        guard !newKeys.isEmpty else { return }
        diagnose(.localStore, .projectionRefresh, .observed, causeCode: "unprojectable_request_shown_unsupported")
    }

    private func adopt(_ snapshot: PresentationSnapshot) {
        reportUnprojectable(snapshot)
        refreshPriorityLevelsProjection()
        let previousRoutingStates = noReplyRoutingStates(for: presentation.requests)
        let locallyReconciledRead = locallyReconciledConversationReadRevisions.remove(snapshot.revision) != nil
        locallyReconciledConversationReadRevisions = Set(
            locallyReconciledConversationReadRevisions.filter { $0 > snapshot.revision })
        if !locallyReconciledRead {
            do {
                conversationThreads = try port.conversations(context: port.context).threads
                releaseAdoptedConversationText(at: snapshot.revision)
                let attentionSnapshot = try attentionStore.snapshot(context: profileContext)
                submissionProgress = InboxSubmissionProgress.project(
                    snapshot: attentionSnapshot, threads: conversationThreads)
                submissionPhases = SubmissionControlPhase.project(snapshot: attentionSnapshot)
                conversationProjectionRevision = snapshot.revision
            }
            catch {
                conversationProjectionRevision = nil
                observationError = "The local conversation could not be refreshed."
                diagnose(.localStore, .projectionRefresh, .failed, error: error)
            }
        }
        presentation = snapshot
        releaseAdoptedDrafts(at: snapshot.revision)
        requestsByKey = Dictionary(uniqueKeysWithValues: snapshot.requests.map { ($0.key, $0) })
        reconcileExplicitSeenFlags()
        reconcileLocalViewed()
        reportHeldOpen()
        if !locallyReconciledRead { reconcileReplyItemArea() }
        refreshFailedResponseWarnings(for: snapshot.requests)
        recordNoReplyRoutingChanges(from: previousRoutingStates, in: snapshot.requests)
        presentStaleAnswerIfAvailable(in: snapshot)
        if let key = actionErrorRequest,
           let current = snapshot.requests.first(where: { $0.key == key }),
           current.intentReceipt != nil || current.lifecycleStatus != .open {
            clearActionError()
        }
        if let selectedRequestKey,
           !snapshot.requests.contains(where: { $0.key == selectedRequestKey }) {
            self.selectedRequestKey = nil
        }
        reconcileDiscussionNotices()
        notificationProjectionDidChange?()
        fullyAdoptedRevision = snapshot.revision
    }

    func adoptForLiveUpdates(_ firstSnapshot: PresentationSnapshot) async throws -> Double {
        var snapshot = firstSnapshot
        let port = self.port
        let store = attentionStore
        let context = profileContext
        let account = context.identity.personID
        var mainActorWorkNanoseconds: UInt64 = 0

        while !Task.isCancelled {
            guard presentation.revision <= snapshot.revision, !isFullyAdopted(snapshot.revision) else {
                return Double(mainActorWorkNanoseconds) / 1_000_000
            }
            reportUnprojectable(snapshot)
            let replySeed = replyAreaStore?.reconciliationSeed()
            let previousRequests = presentation.requests
            let previousWarnings = failedResponseWarnings
            let warningGeneration = failedResponseWarningGeneration
            let diagnosticEvents = diagnostics?.events ?? []
            let shouldRecordNoReplyRouting = diagnostics != nil
            let presentedStaleIDs = presentedStaleAnswerOperationIDs
            let capturedActionErrorRequest = actionErrorRequest
            let updateSnapshot = snapshot
            var mainActorSegmentStartedAt = DispatchTime.now().uptimeNanoseconds
            let preparation = Task.detached(priority: .userInitiated) {
                let conversationThreads = try port.conversations(context: port.context).threads
                let attentionSnapshot = try store.snapshot(context: context)
                let replyItemArea = replySeed.map { seed in
                    let observations = Self.replyObservations(
                        in: conversationThreads, account: account, ledger: seed.ledger)
                    return VersionedPreparedReplyItemAreaReconciliation(
                        value: ReplyItemAreaStore.prepareReconciliation(
                            ledger: seed.ledger, observations: observations.observations,
                            accountScopes: [account], parentScope: observations.parentScope),
                        generation: seed.generation)
                }
                let failedResponseWarnings = Self.prepareFailedResponseWarnings(
                    previous: previousWarnings, requests: updateSnapshot.requests,
                    attentionSnapshot: attentionSnapshot, diagnosticEvents: diagnosticEvents)
                let previousRoutingStates = Self.noReplyRoutingStates(
                    for: previousRequests, failedResponseWarnings: previousWarnings)
                let currentRoutingStates = Self.noReplyRoutingStates(
                    for: updateSnapshot.requests, failedResponseWarnings: failedResponseWarnings)
                let noReplyRoutingChanges = shouldRecordNoReplyRouting
                    ? Self.noReplyRoutingChanges(from: previousRoutingStates,
                        currentStates: currentRoutingStates, in: updateSnapshot.requests)
                    : []
                let staleAnswerDialog = Self.staleAnswerDialog(
                    in: updateSnapshot, presentedIDs: presentedStaleIDs)
                let requestsByKey = Dictionary(uniqueKeysWithValues: updateSnapshot.requests.map {
                    ($0.key, $0)
                })
                let shouldClearActionError = capturedActionErrorRequest.flatMap { key in
                    requestsByKey[key].map {
                        $0.intentReceipt != nil || $0.lifecycleStatus != .open
                    }
                } ?? false
                return PreparedLivePresentationUpdate(
                    requestsByKey: requestsByKey,
                    conversationThreads: conversationThreads,
                    submissionProgress: InboxSubmissionProgress.project(
                        snapshot: attentionSnapshot, threads: conversationThreads),
                    submissionPhases: SubmissionControlPhase.project(snapshot: attentionSnapshot),
                    replyItemArea: replyItemArea,
                    failedResponseWarnings: failedResponseWarnings,
                    warningGeneration: warningGeneration,
                    noReplyRoutingChanges: noReplyRoutingChanges,
                    staleAnswerDialog: staleAnswerDialog,
                    requestKeys: Set(updateSnapshot.requests.map(\.key)),
                    actionErrorRequest: capturedActionErrorRequest,
                    shouldClearActionError: shouldClearActionError)
            }
            mainActorWorkNanoseconds += DispatchTime.now().uptimeNanoseconds - mainActorSegmentStartedAt
            let prepared = try await preparation.value
            #if DEBUG
            if let liveUpdateWillApply { await liveUpdateWillApply() }
            #endif
            mainActorSegmentStartedAt = DispatchTime.now().uptimeNanoseconds

            // A synchronous refresh may have adopted this revision while it
            // was being prepared; never apply it a second time.
            guard presentation.revision <= snapshot.revision, !isFullyAdopted(snapshot.revision) else {
                mainActorWorkNanoseconds += DispatchTime.now().uptimeNanoseconds - mainActorSegmentStartedAt
                return Double(mainActorWorkNanoseconds) / 1_000_000
            }
            let locallyReconciledRead = locallyReconciledConversationReadRevisions
                .contains(snapshot.revision)
            let replySeedIsCurrent = locallyReconciledRead || (prepared.replyItemArea.map {
                replyAreaStore?.reconciliationSeed().generation == $0.generation
            } ?? true)
            guard replySeedIsCurrent &&
                    failedResponseWarningGeneration == prepared.warningGeneration else {
                mainActorWorkNanoseconds += DispatchTime.now().uptimeNanoseconds - mainActorSegmentStartedAt
                let refresh = Task.detached(priority: .userInitiated) {
                    try port.observe(context: port.context)
                }
                snapshot = try await refresh.value
                mainActorSegmentStartedAt = DispatchTime.now().uptimeNanoseconds
                continue
            }

            if !locallyReconciledRead, let replyItemArea = prepared.replyItemArea {
                _ = replyAreaStore?.applyPreparedReconciliation(
                    replyItemArea.value, basedOn: replyItemArea.generation)
            }
            if locallyReconciledRead {
                locallyReconciledConversationReadRevisions.remove(snapshot.revision)
            } else {
                conversationThreads = prepared.conversationThreads
                releaseAdoptedConversationText(at: snapshot.revision)
                submissionProgress = prepared.submissionProgress
                submissionPhases = prepared.submissionPhases
                conversationProjectionRevision = snapshot.revision
            }
            locallyReconciledConversationReadRevisions = Set(
                locallyReconciledConversationReadRevisions.filter { $0 > snapshot.revision })
            presentation = snapshot
            releaseAdoptedDrafts(at: snapshot.revision)
            requestsByKey = prepared.requestsByKey
            reconcileExplicitSeenFlags()
            reconcileLocalViewed()
            failedResponseWarnings = prepared.failedResponseWarnings
            failedResponseWarningGeneration &+= 1
            recordNoReplyRoutingChanges(prepared.noReplyRoutingChanges)
            if staleAnswerDialog == nil, let candidate = prepared.staleAnswerDialog,
               !presentedStaleAnswerOperationIDs.contains(candidate.operationID) {
                staleAnswerDialog = candidate
            }
            if prepared.shouldClearActionError,
               actionErrorRequest == prepared.actionErrorRequest {
                clearActionError()
            }
            if selectedRequestKey.map(prepared.requestKeys.contains) != true {
                selectedRequestKey = nil
            }
            reconcileDiscussionNotices()
            notificationProjectionDidChange?()
            fullyAdoptedRevision = snapshot.revision
            #if DEBUG
            liveAdoptionCount += 1
            #endif
            mainActorWorkNanoseconds += DispatchTime.now().uptimeNanoseconds - mainActorSegmentStartedAt
            return Double(mainActorWorkNanoseconds) / 1_000_000
        }
        return Double(mainActorWorkNanoseconds) / 1_000_000
    }

    private func refreshFailedResponseWarnings(
        for requests: [PresentedRequest],
        attentionSnapshot suppliedSnapshot: AttentionStoreSnapshot? = nil
    ) {
        let snapshot: AttentionStoreSnapshot
        if let suppliedSnapshot {
            snapshot = suppliedSnapshot
        } else {
            guard let loaded = try? attentionStore.snapshot(context: profileContext) else { return }
            snapshot = loaded
        }
        failedResponseWarnings = Self.prepareFailedResponseWarnings(
            previous: failedResponseWarnings, requests: requests, attentionSnapshot: snapshot,
            diagnosticEvents: diagnostics?.events ?? [])
        failedResponseWarningGeneration &+= 1
    }

    private nonisolated static func prepareFailedResponseWarnings(
        previous: [RequestKey: FailedResponseWarning],
        requests: [PresentedRequest],
        attentionSnapshot snapshot: AttentionStoreSnapshot,
        diagnosticEvents: [NativeClientDiagnosticEvent]
    ) -> [RequestKey: FailedResponseWarning] {
        let submissionsByID = Dictionary(grouping: snapshot.intents.values, by: \.operationID)
            .compactMapValues { $0.first }
        let submissionsByRequest = Dictionary(grouping: snapshot.intents.values, by: \.requestKey)
        let requestsByKey = Dictionary(uniqueKeysWithValues: requests.map { ($0.key, $0) })
        var refreshed = previous

        for (key, warning) in previous {
            guard let retryOperationID = warning.retryOperationID,
                  let retry = submissionsByID[retryOperationID] else { continue }
            switch retry.disposition {
            case .accepted, .terminal:
                refreshed.removeValue(forKey: key)
            case .failed, .unsupported:
                refreshed.removeValue(forKey: key)
            default:
                if let request = requestsByKey[key],
                   request.intentReceipt?.opID == retryOperationID,
                   request.receiptFacts?.ownOutcome == .accepted {
                    refreshed.removeValue(forKey: key)
                }
            }
        }

        for request in requests {
            guard request.informationalSeenStatus == nil,
                  request.staleAnswerRevision == nil else {
                refreshed.removeValue(forKey: request.key)
                continue
            }
            let serverReportedAcceptedResponse = request.inboxStateIsCurrent &&
                (request.lifecycleStatus == .answered || request.lifecycleStatus == .noComment)
            if request.receiptFacts?.ownOutcome == .accepted || serverReportedAcceptedResponse {
                refreshed.removeValue(forKey: request.key)
                continue
            }
            if refreshed[request.key]?.requestRevision != request.requestRevision {
                refreshed.removeValue(forKey: request.key)
            }
            let candidates = (submissionsByRequest[request.key] ?? []).filter {
                ($0.requestRevision ?? 1) == request.requestRevision &&
                    isDefinitiveFailure($0.disposition)
            }

            if request.answerNotDelivered || request.noCommentUnavailable {
                if let failed = failureSubmission(for: request, among: candidates,
                                                  diagnosticEvents: diagnosticEvents) {
                    let retryOperationID = request.intentReceipt?.opID == failed.operationID
                        ? failed.operationID : refreshed[request.key].flatMap {
                            $0.failedOperationID == failed.operationID ? $0.retryOperationID : nil
                        }
                    refreshed[request.key] = makeFailedResponseWarning(
                        for: request, submission: failed, retryOperationID: retryOperationID,
                        diagnosticEvents: diagnosticEvents)
                } else if refreshed[request.key]?.requestRevision != request.requestRevision {
                    refreshed[request.key] = makeFailedResponseWarning(
                        for: request, submission: nil, retryOperationID: nil,
                        diagnosticEvents: diagnosticEvents)
                }
                continue
            }

            if let receipt = request.intentReceipt,
               request.receiptFacts?.ownOutcome != .accepted,
               let failed = failureSubmission(for: request,
                    among: candidates.filter { matches(receipt: receipt, submission: $0) },
                    diagnosticEvents: diagnosticEvents) {
                refreshed[request.key] = makeFailedResponseWarning(
                    for: request, submission: failed, retryOperationID: receipt.opID,
                    diagnosticEvents: diagnosticEvents)
                continue
            }
            let serverReportedTerminal = request.inboxStateIsCurrent &&
                request.lifecycleStatus != .open && request.lifecycleStatus != .pending
            if !serverReportedTerminal && request.inboxStateIsCurrent {
                refreshed.removeValue(forKey: request.key)
            }
        }

        return refreshed
    }

    private nonisolated static func failureSubmission(
        for request: PresentedRequest,
        among candidates: [Submission],
        diagnosticEvents: [NativeClientDiagnosticEvent]
    ) -> Submission? {
        guard !candidates.isEmpty else { return nil }
        let candidateIDs = Set(candidates.map(\.operationID))
        for event in diagnosticEvents.reversed()
        where event.area == .answer && event.phase == .originalOperationDelivery &&
            event.transition == .rejected {
            if let operationID = event.operationID, candidateIDs.contains(operationID),
               event.requestRevision == nil || event.requestRevision == request.requestRevision {
                return candidates.first { $0.operationID == operationID }
            }
        }
        if candidates.count == 1 { return candidates.first }
        guard let first = candidates.first,
              candidates.dropFirst().allSatisfy({ Self.matches($0, response: first) }) else { return nil }
        return first
    }

    private nonisolated static func makeFailedResponseWarning(
        for request: PresentedRequest,
        submission: Submission?,
        retryOperationID: UUID?,
        diagnosticEvents: [NativeClientDiagnosticEvent]
    ) -> FailedResponseWarning {
        let answerKind: SubmissionAnswerKind = submission?.isNoComment == true ||
            (submission == nil && request.noCommentUnavailable) ? .noComment : .answer
        return FailedResponseWarning(
            requestRevision: request.requestRevision,
            failedOperationID: submission?.operationID,
            answerKind: answerKind,
            submittedInputs: submission?.typedInputs ?? [],
            answerDraft: submission.flatMap { retryDraft(for: $0, request: request) },
            detail: submission.map { failureDetail(for: $0, diagnosticEvents: diagnosticEvents) }
                ?? "No additional safe failure detail was retained.",
            retryOperationID: retryOperationID)
    }

    private nonisolated static func retryDraft(for submission: Submission,
                                               request: PresentedRequest) -> RequestDraft? {
        let blankInputs: [ExactText: InputDraft]
        switch request.projection {
        case let .sender(sender):
            blankInputs = Dictionary(uniqueKeysWithValues: sender.inputs.map { ($0.id, InputDraft()) })
        case let .groups(groups):
            blankInputs = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, InputDraft()) })
        default:
            blankInputs = [:]
        }
        var draft = RequestDraft(inputs: blankInputs)
        if submission.isNoComment {
            draft.noCommentSelected = true
            return draft
        }

        for input in submission.typedInputs {
            switch input {
            case let .responseValue(inputID, action):
                guard var field = draft.inputs[inputID] else { return nil }
                field.selectedActionID = action
                draft.inputs[inputID] = field
            case let .responseNote(inputID, action, note):
                guard var field = draft.inputs[inputID] else { return nil }
                field.selectedActionID = action
                field.note = note
                draft.inputs[inputID] = field
            case let .responseText(inputID, action, text):
                guard var field = draft.inputs[inputID] else { return nil }
                field.selectedActionID = action
                field.textByActionID[action] = text
                draft.inputs[inputID] = field
            case let .text(inputID, text):
                guard var field = draft.inputs[inputID] else { return nil }
                field.text = text
                draft.inputs[inputID] = field
            case let .point(inputID, point):
                guard var field = draft.inputs[inputID] else { return nil }
                field.point = point
                field.horizontalText = ExactText(String(point.x))
                field.verticalText = ExactText(String(point.y))
                draft.inputs[inputID] = field
            case let .compatibilityValue(action):
                draft.compatibility.selectedActionID = action
            case let .compatibilityText(action, text):
                draft.compatibility.selectedActionID = action
                draft.compatibility.textByActionID[action] = text
            case let .compatibilityChoiceNote(action, note):
                draft.compatibility.selectedActionID = action
                draft.compatibility.textByActionID[action] = note
            }
        }
        guard let rebuilt = try? resolvedTypedInputs(for: request, draft: draft),
              rebuilt == submission.typedInputs else { return nil }
        return draft
    }

    private nonisolated static func failureDetail(
        for submission: Submission,
        diagnosticEvents: [NativeClientDiagnosticEvent]
    ) -> LocalizedStringResource {
        let events = diagnosticEvents.filter { $0.operationID == submission.operationID }
        if submission.isNoComment,
           let responseClass = events.last(where: {
               $0.phase == .noReplyResponseDecode && $0.transition == .completed
           })?.noReplyResponseClass {
            switch responseClass {
            case .unsupportedRefusal:
                return "The app classified the server reply as an unsupported refusal."
            case .serverError:
                if let code = meaningfulFailureCode(in: events) { return failureDescription(for: code) }
                return "The app classified the reply as a server error."
            case .unknownFrame:
                return "The reply did not match a response the app recognizes."
            case .unparseableFrame:
                return "A reply arrived, but the app could not read it."
            case .noResponse:
                return "No reply was recorded."
            default:
                break
            }
        }
        if let code = meaningfulFailureCode(in: events) {
            // An older Server refuses a choice that carries a note with a plain
            // invalid request; say what to do. The answer stays as a draft.
            if ["server_invalid_request", "server_invalid_field"].contains(code), submission.typedInputs.contains(where: {
                if case .compatibilityChoiceNote = $0 { true } else { false }
            }) {
                return "This Server does not accept a note with a choice yet. Your answer is still here. Remove the note, or choose Other and write it there."
            }
            return failureDescription(for: code)
        }
        return "No additional safe failure detail was retained."
    }

    private nonisolated static func meaningfulFailureCode(in events: [NativeClientDiagnosticEvent]) -> String? {
        events.reversed().compactMap(\.causeCode).first {
            !["answer_not_delivered", "no_comment_unsupported", "unknown_error"].contains($0)
        }
    }

    private nonisolated static func failureDescription(for code: String) -> LocalizedStringResource {
        switch code {
        case "server_invalid_request": "The server reported that the request was invalid."
        case "server_invalid_field": "The server reported that a field in the response was invalid."
        case "server_not_supported": "The server does not support this response."
        case "server_revision_mismatch": "The server reported that the message revision did not match."
        case "server_unauthorized": "The server did not authorize the request."
        case "server_forbidden": "The server did not allow the request."
        case "server_not_found": "The server could not find the requested item."
        case "server_request_closed": "The server reported that the request was closed."
        case "server_conflict": "The server reported a conflict."
        case "server_expired": "The server reported that the request had expired."
        case "server_too_large": "The server reported that the response was too large."
        case "server_upload_discarded": "The server reported that an uploaded file was discarded."
        case "unknown_server_reason": "The server returned a reason the app does not recognize."
        case "unexpected_relay_frame", "unknown_no_comment_response_frame":
            "The reply did not match a response the app recognizes."
        case "relay_server_rejected": "The server rejected the response."
        default: "The app recorded error code \(code)."
        }
    }

    private nonisolated static func isDefinitiveFailure(_ disposition: IntentDisposition) -> Bool {
        switch disposition {
        case .failed, .unsupported: true
        default: false
        }
    }

    private nonisolated static func matches(receipt: IntentReceipt,
                                            warning: FailedResponseWarning) -> Bool {
        receipt.inputs == warning.submittedInputs &&
            (receipt.answerKind ?? .answer) == warning.answerKind
    }

    private nonisolated static func matches(receipt: IntentReceipt, submission: Submission) -> Bool {
        receipt.inputs == submission.typedInputs &&
            (receipt.answerKind ?? .answer) == (submission.answerKind ?? .answer)
    }

    private nonisolated static func matches(_ candidate: Submission, response: Submission) -> Bool {
        candidate.typedInputs == response.typedInputs &&
            (candidate.answerKind ?? .answer) == (response.answerKind ?? .answer)
    }

    private func noReplyRoutingStates(for requests: [PresentedRequest]) -> [RequestKey: NoReplyRoutingState] {
        Self.noReplyRoutingStates(for: requests, failedResponseWarnings: failedResponseWarnings)
    }

    private nonisolated static func noReplyRoutingStates(
        for requests: [PresentedRequest],
        failedResponseWarnings: [RequestKey: FailedResponseWarning]
    ) -> [RequestKey: NoReplyRoutingState] {
        var states: [RequestKey: NoReplyRoutingState] = [:]
        for request in requests {
            let isNoReply = request.intentReceipt?.answerKind == .noComment ||
                request.lifecycleStatus == .noComment || request.noCommentUnavailable
            let hasKnownDeliveryFailure = request.informationalSeenStatus == nil &&
                request.staleAnswerRevision == nil &&
                (failedResponseWarnings[request.key]?.requestRevision == request.requestRevision ||
                 request.answerNotDelivered || request.noCommentUnavailable)
            let hasDeliveryWarning = hasKnownDeliveryFailure || request.staleAnswerRevision != nil
            let hasUnconfirmedOwnSubmission = request.intentReceipt != nil &&
                request.receiptFacts?.ownOutcome == .unconfirmed &&
                request.lifecycleStatus != .pending
            let serverReportedFinalResponse = request.inboxStateIsCurrent &&
                (request.lifecycleStatus == .answered || request.lifecycleStatus == .noComment)
            let hasAcceptedOwnSubmission = request.receiptFacts?.ownOutcome == .accepted
            let receiptStatus = request.answerNotDelivered ? .some(InboxResponseReceiptStatus.failed) :
                InboxRequestRow.responseReceiptStatus(request.intentReceipt,
                    hasUnconfirmedOutcome: hasUnconfirmedOwnSubmission,
                    serverReportedFinalResponse: serverReportedFinalResponse,
                    hasAcceptedOwnSubmission: hasAcceptedOwnSubmission)
            let hasFailedResponse = receiptStatus == .failed || hasDeliveryWarning
            let hasUserAction = receiptStatus == .pendingOrAccepted ||
                request.lifecycleStatus == .answered || request.lifecycleStatus == .noComment
            let belongsToReplied = !hasFailedResponse &&
                (hasUserAction || request.informationalSeenStatus == .pending ||
                 request.informationalSeenStatus == .confirmed)
            let route = isNoReply
                ? (belongsToReplied ? NativeDiagnosticNoReplyRoute.replied : .inbox)
                : nil
            states[request.key] = NoReplyRoutingState(requestRevision: request.requestRevision,
                isNoReply: isNoReply, route: route)
        }
        return states
    }

    private func recordNoReplyRoutingChanges(from previousStates: [RequestKey: NoReplyRoutingState],
                                             in requests: [PresentedRequest]) {
        recordNoReplyRoutingChanges(from: previousStates,
            currentStates: Self.noReplyRoutingStates(for: requests,
                failedResponseWarnings: failedResponseWarnings), in: requests)
    }

    private func recordNoReplyRoutingChanges(from previousStates: [RequestKey: NoReplyRoutingState],
                                             currentStates: [RequestKey: NoReplyRoutingState],
                                             in requests: [PresentedRequest]) {
        recordNoReplyRoutingChanges(Self.noReplyRoutingChanges(from: previousStates,
            currentStates: currentStates, in: requests))
    }

    private func recordNoReplyRoutingChanges(_ changes: [PreparedNoReplyRoutingChange]) {
        guard let diagnostics else { return }
        for change in changes {
            diagnostics.recordNoReplyRoutingIfChanged(request: change.request,
                revision: change.revision, operationID: change.operationID, route: change.route)
        }
    }

    private nonisolated static func noReplyRoutingChanges(
        from previousStates: [RequestKey: NoReplyRoutingState],
        currentStates: [RequestKey: NoReplyRoutingState],
        in requests: [PresentedRequest]
    ) -> [PreparedNoReplyRoutingChange] {
        var changes: [PreparedNoReplyRoutingChange] = []
        for request in requests {
            // A row newly appearing in a projection may be old paged history, not
            // a routing transition observed by this client.
            guard let previous = previousStates[request.key],
                  let current = currentStates[request.key], current.isNoReply,
                  let route = current.route else { continue }
            let changed = previous.requestRevision != current.requestRevision ||
                !previous.isNoReply || previous.route != route
            guard changed else { continue }
            changes.append(PreparedNoReplyRoutingChange(request: request.key,
                revision: request.requestRevision,
                operationID: request.intentReceipt?.answerKind == .noComment
                    ? request.intentReceipt?.opID : nil,
                route: route))
        }
        return changes
    }

    private func presentStaleAnswerIfAvailable(in snapshot: PresentationSnapshot) {
        guard staleAnswerDialog == nil,
              let prepared = Self.staleAnswerDialog(in: snapshot,
                  presentedIDs: presentedStaleAnswerOperationIDs) else { return }
        staleAnswerDialog = prepared
    }

    private nonisolated static func staleAnswerDialog(
        in snapshot: PresentationSnapshot,
        presentedIDs: Set<UUID>
    ) -> StaleAnswerDialog? {
        guard let stale = snapshot.requests.first(where: { request in
            guard let notice = request.staleAnswerRevision else { return false }
            return !presentedIDs.contains(notice.operationID)
        }), let notice = stale.staleAnswerRevision else { return nil }
        return StaleAnswerDialog(operationID: notice.operationID,
            requestKey: stale.key, submittedRevision: notice.submittedRevision,
            currentRevision: notice.currentRevision,
            title: stale.title?.rawValue ?? "Message",
            body: stale.body?.rawValue ?? "")
    }

    private func discussionOperationID(for request: RequestKey, revision: UInt64) -> UUID? {
        switch conversationDraft(for: request, revision: revision).disposition {
        case let .submitting(id), let .outcomeUnknown(id), let .acceptedPendingReplay(id, _): id
        default: nil
        }
    }

    private func diagnose(_ area: NativeDiagnosticArea,
                          _ phase: NativeDiagnosticPhase,
                          _ transition: NativeDiagnosticTransition,
                          error: Error? = nil,
                          causeCode: String? = nil,
                          operationID: UUID? = nil,
                          request: RequestKey? = nil,
                          revision: UInt64? = nil,
                          receiptState: NativeDiagnosticReceiptState? = nil) {
        guard permitsDelivery else { return }
        diagnostics?.record(area: area, phase: phase, transition: transition, error: error,
            causeCode: causeCode, operationID: operationID, request: request,
            requestRevision: revision, receiptState: receiptState)
    }
}

enum LiveReplyError: Error {
    case localExample
    case disconnected
    case notOpen
    case incomplete
    case unsupported
}

extension AttentionTier {
    var inboxRowStyleTier: InboxAttentionTier {
        switch self {
        case .top: .top
        case .middle: .middle
        case .low: .low
        }
    }
}

#if DEBUG
extension LivePresentationStore {
    func fyiTestSnapshot() throws -> AttentionStoreSnapshot {
        try attentionStore.snapshot(context: profileContext)
    }

    func settleFYITestFlag(_ operationID: UUID, rejected: Bool = false) throws {
        _ = try attentionStore.retireMessageOpen(operationID, rejected: rejected, context: profileContext)
        try refreshFromDurableStore()
    }

    func rejectFYITestAnswer(_ answer: Submission) throws {
        try attentionStore.recordAnswerNotDelivered(
            answer.intentID, operationID: answer.operationID, context: profileContext)
        try refreshFromDurableStore()
    }

    func applyFYIProgressTestSnapshot(percent: Int?, seen: Bool, revision: Int,
                                      requestRevision: Int? = nil,
                                      title: String = "Progress with a Seen response",
                                      wireType: MessageTypeValue = .progress) throws {
        let model = ServerModelV2Store(fileURL: nil)
        let page = NativeAppLaunch.fyiProgressTestPage(progressPercent: percent, progressSeen: seen,
                                                        revision: revision, requestRevision: requestRevision,
                                                        title: title, wireType: wireType)
        try model.apply(APIInboxPage(json: JSONValue.parse(Data(page.utf8))))
        try attentionStore.restoreCachedServerState(
            ServerModelV2Projection.cachedState(model.snapshot, identity: profileContext.identity),
            context: profileContext)
        try refreshFromDurableStore()
    }
}
#endif
