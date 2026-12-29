import AttentionDomain
import HarklightNativeRelay
import Observation
import SwiftUI
import UIKit

struct LiveRequestDetail: View {
    private struct StorePresentationSnapshot: Equatable {
        let conversationRevision: UInt64?
        let hasAcceptedUpdate: Bool
        let isRetracted: Bool
        let retractionLabel: String
        let conversationIndicator: Bool?
        let shared: APISharedItem?
        let sharedAnswerStatusText: String?
    }

    let request: PresentedRequest
    let store: LivePresentationStore
    var context: InboxCardContext = .standalone
    var localExample: SampleResponse? = nil
    var fixtureStore: PrototypeStore? = nil
    var noCommentUnavailableOverride: Bool? = nil
    private var showsNoCommentUnavailable: Bool {
        noCommentUnavailableOverride ?? request.noCommentUnavailable
    }
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.workspaceLayout) private var workspaceLayout
    @ScaledMetric(relativeTo: .body) private var savedConversationHeight: CGFloat = 320
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.harklightReduceMotionOverride) private var reduceMotionOverride
    /// Shared by the control the person picks and the answered card it becomes.
    @Namespace private var answerMorphNamespace
    /// The answer stage on screen. It starts as the current stage when the
    /// detail shows, so a reopened or already answered detail neither
    /// animates nor returns; until then the current stage shows.
    @State private var displayedMorphStage: [AnswerMorph.Stage]?
    /// Set when a single-pane send or Acknowledge returns to the list once
    /// its morph has played.
    @State private var returnsAfterMorph = false
    private struct DetailPresentationState {
        var chatPresented: Bool = false
        /// The detail's push has finished and its toolbar is in the window.
        var detailSettled: Bool = false
        /// A route asked for Chat before the detail settled.
        var chatOpenAwaitingSettle: Bool = false
        var savedHistoryExpanded = false
        /// Full scene size, including safe areas, for choosing how Chat presents.
        var sceneSize: CGSize = .zero
        var pendingChatScrollTarget: ConversationScrollTarget? = nil
        var enlargedPicture: SampleOption? = nil
        var fixtureOutcomePresented: Bool = false
        var requestDetailsPresented: Bool = false
        var warningDialog: WarningDialogKind? = nil
        var activeReplyEditor: ReplyEditorTarget? = nil
        var replyDraftSession: ReplyEditorDraftSession? = nil
        var localReplyEditingActive: Bool = false
        /// The question the checkmark last scrolled to, and the pending scroll.
        var lastGroupScrollID: String? = nil
        var groupScrollRequest: GroupScrollRequest? = nil
        var storePresentationSnapshot: StorePresentationSnapshot
    }

    @State private var detailState: DetailPresentationState
    @State private var showsUnconfirmedAnswerDetails = false

    private var chatPresented: Bool {
        get { detailState.chatPresented }
        nonmutating set { detailState.chatPresented = newValue }
    }
    private var pendingChatScrollTarget: ConversationScrollTarget? {
        get { detailState.pendingChatScrollTarget }
        nonmutating set { detailState.pendingChatScrollTarget = newValue }
    }
    private var enlargedPicture: SampleOption? {
        get { detailState.enlargedPicture }
        nonmutating set { detailState.enlargedPicture = newValue }
    }
    private var fixtureOutcomePresented: Bool {
        get { detailState.fixtureOutcomePresented }
        nonmutating set { detailState.fixtureOutcomePresented = newValue }
    }
    private var requestDetailsPresented: Bool {
        get { detailState.requestDetailsPresented }
        nonmutating set { detailState.requestDetailsPresented = newValue }
    }
    private var warningDialog: WarningDialogKind? {
        get { detailState.warningDialog }
        nonmutating set { detailState.warningDialog = newValue }
    }
    private var activeReplyEditor: ReplyEditorTarget? {
        get { detailState.activeReplyEditor }
        nonmutating set { detailState.activeReplyEditor = newValue }
    }
    private var replyDraftSession: ReplyEditorDraftSession? {
        get { detailState.replyDraftSession }
        nonmutating set { detailState.replyDraftSession = newValue }
    }
    private var localReplyEditingActive: Bool {
        get { detailState.localReplyEditingActive }
        nonmutating set { detailState.localReplyEditingActive = newValue }
    }
    private var storePresentationSnapshot: StorePresentationSnapshot {
        get { detailState.storePresentationSnapshot }
        nonmutating set { detailState.storePresentationSnapshot = newValue }
    }
    @FocusState private var focusedReplyActionID: String?

    private enum WarningDialogKind: String, Equatable, Identifiable {
        case failedResponse
        case skippedMessage

        var id: String { rawValue }
    }

    init(request: PresentedRequest,
         store: LivePresentationStore,
         context: InboxCardContext = .standalone,
         localExample: SampleResponse? = nil,
         fixtureStore: PrototypeStore? = nil,
         noCommentUnavailableOverride: Bool? = nil) {
        self.request = request
        self.store = store
        self.context = context
        self.localExample = localExample
        self.fixtureStore = fixtureStore
        self.noCommentUnavailableOverride = noCommentUnavailableOverride
        _detailState = State(initialValue: DetailPresentationState(
            storePresentationSnapshot: Self.storePresentationSnapshot(request: request, store: store)))
    }

    private var detailColors: HarklightMessageColors {
        HarklightDesignSystem.palette(for: colorScheme).message(context.messageType)
    }

    private var isSinglePanePresentation: Bool {
        // Use the split view's current adaptive width, not a device or fold-state guess.
        horizontalSizeClass == .compact
    }

    private var isSupersedesReadOnly: Bool {
        context.isSupersedesTarget || request.lifecycleStatus == .superseded
    }

    private var cannotAnswerOpenSharedRequest: Bool {
        // can_answer also becomes false after settlement. Closed requests keep
        // their existing disabled controls and saved answer presentation.
        (request.lifecycleStatus == .open || request.lifecycleStatus == .pending) &&
            request.informationalSeenStatus == nil &&
            store.observedConversation(for: request.key)?.shared?.canAnswer == false
    }


    private var failedResponseWarning: LivePresentationStore.FailedResponseWarning? {
#if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        let longDetail = arguments.contains("--harklight-test-long-failure-detail")
        if request.key.messageID.rawValue == "facilities-01",
           longDetail || arguments.contains("--harklight-test-copy-dialog") {
            let detail: LocalizedStringResource = if longDetail {
                "\(Array(repeating: "The server reported that a field in the response was invalid.", count: 32).joined(separator: "\n\n"))"
            } else {
                "A generated response was rejected for this test."
            }
            return LivePresentationStore.FailedResponseWarning(
                requestRevision: request.requestRevision,
                failedOperationID: nil,
                answerKind: .answer,
                submittedInputs: [],
                answerDraft: nil,
                detail: detail,
                retryOperationID: nil)
        }
#endif
        guard localExample == nil, fixtureStore == nil,
              request.informationalSeenStatus == nil else { return nil }
        return store.failedResponseWarning(for: request.key, revision: request.requestRevision)
    }

    #if DEBUG
    private static var skippedWarningFixtureID: UUID {
        UUID(uuid: (0, 0, 0, 0, 0, 0, 64, 0, 128, 0, 0, 0, 0, 0, 0, 1))
    }
    #endif

    private var skippedMessageWarning: LivePresentationStore.SkippedMessageWarning? {
        #if DEBUG
        if request.key.messageID.rawValue == "facilities-01",
           ProcessInfo.processInfo.arguments.contains("--harklight-test-skipped-warning") {
            return .init(eventID: Self.skippedWarningFixtureID,
                         requestRevision: request.requestRevision, conversationSequence: 0)
        }
        #endif
        guard localExample == nil, fixtureStore == nil else { return nil }
        return store.skippedMessageWarning(for: request.key)
    }

    private static func canEditSnapshot(request: PresentedRequest,
                                        store: LivePresentationStore,
                                        context: InboxCardContext) -> Bool {
        guard !context.isSupersedesTarget,
              !store.isReadOnly, !store.isRetracted(request.key, thread: store.observedConversation(for: request.key)),
              request.lifecycleStatus == .open,
              request.intentReceipt == nil else { return false }
        if request.informationalSeenStatus == nil,
           store.observedConversation(for: request.key)?.shared?.canAnswer == false { return false }
        switch request.projection {
        case .sender, .groups:
            return true
        case let .compatibility(actions):
            if request.informationalSeenStatus != nil {
                return request.informationalSeenStatus == .available && actions.count == 1
            }
            return !actions.isEmpty
        case .unsupported:
            return false
        }
    }

    private static func storePresentationSnapshot(request: PresentedRequest,
                                                  store: LivePresentationStore) -> StorePresentationSnapshot {
        let thread = store.observedConversation(for: request.key)
        let date = LivePresentationStore.retractionDate(thread: thread, receipt: request.intentReceipt)
        return StorePresentationSnapshot(
            conversationRevision: thread?.currentRevision,
            hasAcceptedUpdate: thread?.acceptedUpdates.isEmpty == false,
            isRetracted: LivePresentationStore.isRetracted(request, thread: thread),
            retractionLabel: LivePresentationStore.retractionLabel(for: date),
            conversationIndicator: thread.map { $0.hasUnreadAgentReply },
            shared: thread?.shared,
            sharedAnswerStatusText: thread?.sharedAnswerStatusText)
    }

    private var localReplySession: ReplyEditorDraftSession? {
        guard localExample == nil,
              let session = replyDraftSession,
              session.requestKey == request.key else { return nil }
        return session
    }

    /// Where this answer can take attachments: an editable answer of this device.
    private var answerAttachmentContext: AnswerAttachmentContext? {
        guard !controlsReadOnly, let session = localReplySession, session.canSubmitFromSnapshot else { return nil }
        return AnswerAttachmentContext(session: session, store: store)
    }

    private var isEditingLocalReply: Bool {
        guard let session = localReplySession, session.canSubmitFromSnapshot else { return false }
        // The view's focus flag resets on navigation; the retained draft does not.
        return localReplyEditingActive || session.hasLocalChanges
    }

    private func markLocalReplyInteraction() {
        guard localReplySession?.canSubmitFromSnapshot == true else { return }
        if !localReplyEditingActive { localReplyEditingActive = true }
        // Changing a definitively failed answer replaces it: drop the failed
        // operation so the failure marks leave and the next send is new.
        if localReplySession?.hasLocalChanges == true {
            store.releaseDefinitiveFailureBeforeChange(request.key)
        }
    }

    private func openReplyEditor(_ target: ReplyEditorTarget) {
        markLocalReplyInteraction()
        activeReplyEditor = target
        focusedReplyActionID = target.actionID
    }

    private func closeReplyEditor() {
        focusedReplyActionID = nil
        activeReplyEditor = nil
    }

    private func replyTextBinding(for target: ReplyEditorTarget) -> Binding<String> {
        if let session = localReplySession {
            return Binding(
                get: { target.replyText(in: session.draft) },
                set: { text in
                    guard !controlsReadOnly else { return }
                    NativePushedViewCoordinator.shared.noteReplyTextChanged()
                    markLocalReplyInteraction()
                    session.updateText(text, target: target)
                })
        }
        return Binding(
            get: {
                let draft = (controlsReadOnly ? request.submittedAnswer : nil)
                    ?? store.draft(for: request.key, revision: request.requestRevision)
                    ?? request.draft
                return draft.hasEdits ? target.replyText(in: draft) : ""
            },
            set: { text in
                guard !controlsReadOnly else { return }
                NativePushedViewCoordinator.shared.noteReplyTextChanged()
                if let inputID = target.inputID, target.isNote {
                    store.stageNote(text, input: ExactText(inputID),
                                    for: request.key, requestRevision: request.requestRevision)
                } else if let inputID = target.inputID {
                    store.stageText(text, input: ExactText(inputID), action: ExactText(target.actionID),
                                    for: request.key, requestRevision: request.requestRevision)
                } else {
                    store.stageCompatibilityText(text, action: ExactText(target.actionID),
                                                 for: request.key, requestRevision: request.requestRevision)
                }
            })
    }

    var controlsReadOnly: Bool {
        if isSupersedesReadOnly { return true }
        if let localExample {
            return store.isReadOnly || request.lifecycleStatus != .open ||
                request.intentReceipt != nil || store.isRetracted(request.key, thread: store.observedConversation(for: request.key)) || localExample.finished
        }
        if isEditingLocalReply {
            return localReplySession?.canSubmitFromSnapshot != true
        }
        return !canEdit
    }

    /// Send actions follow the visible request's eligibility. Freshness is
    /// carried by the request revision for answers and cannot block Seen while
    /// the inbox is checking whether its snapshot is current.
    private var sendControlsDisabled: Bool {
        if localExample != nil { return controlsReadOnly }
        return !canEdit
    }

    private var localSeenAction: ((ExactText) -> Void)? {
        if let localExample {
            return { _ in localExample.finishLocally() }
        }
        guard let fixtureStore else { return nil }
        return { action in
            guard fixtureStore.sendSelectedAnswer(for: request.key,
                                                   explicitCompatibilityAction: action) else { return }
            try? store.refreshFromDurableStore()
        }
    }

    private var hidesProgressAcknowledgement: Bool {
        request.messageType == .progress && store.usesAcknowledgement
    }

    private var progressSeenAlreadySet: Bool {
        store.progressSeenAlreadySet(for: request)
    }

    private var availableSeenAction: ExactText? {
        guard request.informationalSeenStatus == .available, !progressSeenAlreadySet,
              case let .compatibility(actions) = request.projection else { return nil }
        return actions.first?.id
    }

    private var canFinishSeenAction: Bool {
        guard request.informationalSeenStatus == .available else { return false }
        if let localExample {
            return localExample.canFinishLocally
        }
        return availableSeenAction != nil
    }

    private var seenActionPresentation: SeenActionPresentation {
        SeenActionPresentation(status: request.informationalSeenStatus ?? .available)
    }

    private func finishSeenAction() {
        // A failed Seen resends the same operation.
        if let retry = submissionDisplay.retryAction(.seen) {
            retry()
            return
        }
        if let localExample {
            guard localExample.canFinishLocally else { return }
            localExample.finishLocally()
        } else if let availableSeenAction {
            finishSeenAction(availableSeenAction, returnToList: returnToListAfterSeenMorph)
            return
        } else {
            return
        }
        returnToListIfSinglePane()
    }

    func finishSeenAction(_ action: ExactText, returnToList: () -> Void) {
        guard submitSeenAction(action) else { return }
        returnToList()
    }

    private var seenActionIsComplete: Bool {
        localExample?.localSeenSelected == true || seenActionPresentation.isCompleted
    }

    private var seenActionIsPending: Bool {
        seenActionPresentation.isPending
    }

    private var seenToolbarTint: Color? {
        guard !seenActionIsComplete, !seenActionIsPending else { return nil }
        return HarklightDesignSystem.palette(for: colorScheme).teal
    }

    /// A seen item carries no mark, so its Seen button goes away once seen.
    /// Acknowledged keeps its check.
    private var hidesCompletedSeenButton: Bool {
        seenActionIsComplete && !store.usesAcknowledgement
    }

    private var finishSeenButton: some View {
        Button(action: finishSeenAction) {
            if seenActionIsComplete {
                SubmissionStatusMark(state: .sent, tint: detailColors.text)
            } else if submissionDisplay.isFailed(.seen) {
                SubmissionStatusMark(state: .failed, tint: detailColors.text)
            } else if seenActionIsPending || submissionDisplay.isSending(.seen) {
                SubmissionStatusMark(state: .sending, tint: detailColors.text)
            } else {
                Image(systemName: store.usesAcknowledgement ? "checkmark" : "eye")
                    .foregroundStyle(seenToolbarTint == nil
                                     ? HarklightDesignSystem.palette(for: colorScheme).text
                                     : HarklightDesignSystem.palette(for: colorScheme).onBeam)
            }
        }
        .buttonStyle(.glassProminent)
        .tint(seenToolbarTint ?? HarklightDesignSystem.palette(for: colorScheme).raised)
        .disabled(submissionDisplay.retryAction(.seen) == nil &&
                  (sendControlsDisabled || !canFinishSeenAction || seenActionIsComplete))
        .accessibilityLabel(Text(store.usesAcknowledgement
            ? (seenActionIsComplete ? "Acknowledged" : "Acknowledge")
            : (seenActionIsComplete ? "Seen" : seenActionIsPending ? "Seen pending confirmation" : "Mark as seen")))
        .accessibilityValue(Text(seenActionIsComplete ? "Sent"
                                 : submissionDisplay.isFailed(.seen) ? "Did not send"
                                 : seenActionIsPending || submissionDisplay.isSending(.seen) ? "Sending"
                                 : seenActionPresentation.accessibilityValue))
        .accessibilityHint(submissionDisplay.retryAction(.seen) != nil ? "Retries the same Seen response." : "")
        .accessibilityIdentifier("request-finish-seen")
        // A fresh native glass host avoids retaining the pressed button's
        // oversized background when confirmation expands the label.
        .id(seenActionIsComplete ? "seen-complete" : "seen-action")
    }

    private var answerIsComplete: Bool {
        guard localExample == nil, request.informationalSeenStatus == nil,
              !storePresentationSnapshot.isRetracted else { return false }
        return Self.answerStatusIsComplete(lifecycleStatus: request.lifecycleStatus,
                                           ownOutcome: request.receiptFacts?.ownOutcome,
                                           answerNotDelivered: request.answerNotDelivered)
    }

    private var showsAnsweredConfirmation: Bool {
        (answerIsComplete || isDurablyAccepted(.answer)) && !isSupersedesReadOnly
    }

    /// The server durably accepted this message's answer or No comment: that
    /// is its confirmation, so the control becomes its card without waiting
    /// for the final state. A later refusal changes the phase and reverts it.
    func isDurablyAccepted(_ kind: SubmissionControlPhase.Kind) -> Bool {
        guard localExample == nil, request.informationalSeenStatus == nil,
              !storePresentationSnapshot.isRetracted,
              submissionPhase?.kind == kind else { return false }
        return submissionPhase?.phase == .confirmed
    }

    /// A custom answer form that has been answered or got No comment shows its
    /// declared closing scene beneath the card: the state's own scene, or the
    /// form's fallback resolved scene. The projection carries that scene once
    /// the request has reached either state.
    static func closingSceneProjection(_ projection: AdmittedRequestProjection,
                                       lifecycleStatus: AppLifecycleStatus) -> AdmittedSenderProjection? {
        guard lifecycleStatus == .answered || lifecycleStatus == .noComment,
              case let .sender(sender) = projection else { return nil }
        return sender
    }

    @ViewBuilder
    private var closingScene: some View {
        if let sender = Self.closingSceneProjection(request.projection,
                                                    lifecycleStatus: request.lifecycleStatus) {
            LiveProjectedSceneView(request: request, sender: sender, node: sender.scene,
                                   store: store, readOnly: true, hideAnswerControls: true,
                                   focusedReplyActionID: $focusedReplyActionID,
                                   replyTextBinding: replyTextBinding,
                                   enlargePicture: { enlargedPicture = $0 })
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("request-closing-scene")
        }
    }

    /// The picked pictures' labels, for an answered card with no other answer text.
    static func pictureAnswerText(_ pictures: [AnsweredPicture]) -> String? {
        pictures.isEmpty ? nil : pictures.map(\.label).joined(separator: "\n")
    }

    /// A confirmed answer shows only the check and the answer; a default
    /// answer still says so, because that is a reason the person can't see.
    static func answeredConfirmationTitle(isDefaultAnswered: Bool) -> LocalizedStringResource? {
        isDefaultAnswered ? "Answered by default" : nil
    }

    private var showsNoCommentConfirmation: Bool {
        Self.showsNoCommentConfirmation(lifecycleStatus: request.lifecycleStatus,
                                       isSupersedesReadOnly: isSupersedesReadOnly) ||
            (isDurablyAccepted(.noComment) && !isSupersedesReadOnly)
    }

    static func showsNoCommentConfirmation(lifecycleStatus: AppLifecycleStatus,
                                           isSupersedesReadOnly: Bool) -> Bool {
        lifecycleStatus == .noComment && !isSupersedesReadOnly
    }

    private var showsNotAcceptedConfirmation: Bool {
        Self.shouldShowNotAcceptedConfirmation(
            isRetracted: storePresentationSnapshot.isRetracted,
            isSupersedesReadOnly: isSupersedesReadOnly,
            ownOutcome: request.receiptFacts?.ownOutcome,
            relayOutcome: request.intentReceipt?.relayOutcome,
            attemptedAnswerText: attemptedAnswerText,
            ownAnswerWasRefusedByRetraction: request.ownAnswerWasRefusedByRetraction)
    }

    static func shouldShowNotAcceptedConfirmation(isRetracted: Bool,
                                                  isSupersedesReadOnly: Bool,
                                                  ownOutcome: OwnOutcome?,
                                                  relayOutcome: RelayOutcome?,
                                                  attemptedAnswerText: String?,
                                                  ownAnswerWasRefusedByRetraction: Bool = false) -> Bool {
        guard isRetracted, !isSupersedesReadOnly,
              let attemptedAnswerText, !attemptedAnswerText.isEmpty else { return false }
        if ownAnswerWasRefusedByRetraction { return true }
        if ownOutcome == .refused { return true }
        if let relayOutcome, case .refusedByRetraction = relayOutcome { return true }
        return false
    }

    /// What the answered card shows as picked: the terminal's selections,
    /// so every device shows the same answer, then this device's accepted
    /// answer.
    private var answeredPicks: RequestDraft? {
        request.answeredSelections
            ?? (request.receiptFacts?.ownOutcome == .accepted ? request.submittedAnswer : nil)
    }

    /// A grouped request's answer, one row per question: the Server's
    /// outcome, so every device shows the same answer, then this device's
    /// accepted answer.
    private var answeredGroups: [AnsweredGroup] {
        guard case .groups = request.projection else { return [] }
        if case let .groups(outcomes)? = request.accountAnswerOutcome {
            let rows = AnsweredGroup.rows(outcomes: outcomes, projection: request.projection)
            if !rows.isEmpty { return rows }
        }
        guard let answeredPicks else { return [] }
        return AnsweredGroup.rows(answer: answeredPicks, projection: request.projection)
    }

    private var confirmedAnswerText: String? {
        AnswerConfirmationText.formatted(
            accountAnswerOutcome: request.accountAnswerOutcome,
            submittedAnswer: answeredPicks,
            projection: request.projection,
            defaultAnswerAction: request.defaultAnswerAction)
    }

    private var attemptedAnswerText: String? {
        AnswerConfirmationText.formatted(accountAnswerOutcome: nil,
            submittedAnswer: request.submittedAnswer,
            projection: request.projection)
    }

    /// A send acknowledgement is not the final request state. Keep its saved
    /// answer pending until the Server reports an answered terminal.
    static func answerStatusIsComplete(lifecycleStatus: AppLifecycleStatus,
                                       ownOutcome: OwnOutcome?,
                                       answerNotDelivered: Bool) -> Bool {
        guard !answerNotDelivered else { return false }
        return lifecycleStatus == .answered
    }

    private func returnToListIfSinglePane() {
        guard isSinglePanePresentation else { return }
        context.dismissToList?()
    }

    private var reduceMotion: Bool { reduceMotionOverride ?? systemReduceMotion }

    /// On a single pane, a send that morphs into the answered card stays on
    /// screen until the morph completes, then returns to the list as before.
    private func returnToListAfterMorph() {
        guard isSinglePanePresentation else { return }
        returnsAfterMorph = true
    }

    private var shownMorphStage: [AnswerMorph.Stage] { displayedMorphStage ?? answerMorphStage }

    /// Shows the new stage with the morph. The list returns when the morph
    /// into a card completes, never when a failed send morphs back.
    private func showMorphStage(_ next: [AnswerMorph.Stage]) {
        let current = shownMorphStage
        let forward = AnswerMorph.becomesCard(from: current, to: next)
        let returns = returnsAfterMorph && forward
        if forward || AnswerMorph.becomesCard(from: next, to: current) { returnsAfterMorph = false }
        withAnimation(AnswerMorph.animation(reduceMotion: reduceMotion), completionCriteria: .logicallyComplete) {
            displayedMorphStage = next
        } completion: {
            UIDiagnostics.shared.record("detail.answerMorphCompleted returnsToList=\(returns)")
            if returns { returnToListIfSinglePane() }
        }
    }

    /// Acknowledge morphs into its card; a plain Seen has no card to show.
    private func returnToListAfterSeenMorph() {
        if store.usesAcknowledgement { returnToListAfterMorph() } else { returnToListIfSinglePane() }
    }

    /// A sent answer is shown as its card while it sends. A grouped answer,
    /// No comment and local examples keep their controls until confirmed.
    private var sendMorphsIntoCard: Bool {
        guard localExample == nil, request.informationalSeenStatus == nil,
              !noCommentSelected else { return false }
        if case .groups = request.projection { return false }
        return true
    }

    /// The answer area's stage: the morph runs when it changes.
    private var answerMorphStage: [AnswerMorph.Stage] {
        [answerConfirmation == nil ? .controls : .card, seenControlStage]
    }

    private var seenControlStage: AnswerMorph.Stage {
        guard let status = request.informationalSeenStatus else { return .controls }
        return InformationalSeenControl.stage(status: status,
                                              locallyCompleted: localExample?.localSeenSelected == true,
                                              acknowledges: store.usesAcknowledgement,
                                              sending: submissionDisplay.isSending(.seen),
                                              failed: submissionDisplay.isFailed(.seen))
    }

    /// The answer this device is sending, shown as its card from the tap
    /// until the Server confirms it. A failed send returns to the controls.
    private var showsSendingAnswerCard: Bool {
        guard localExample == nil, request.informationalSeenStatus == nil, !isSupersedesReadOnly,
              !storePresentationSnapshot.isRetracted,
              submissionPhase?.kind == .answer, submissionPhase?.phase == .sending else { return false }
        if case .groups = request.projection { return false }
        return sendingAnswerText != nil
    }

    private var sendingAnswerText: String? {
        let pictures = AnsweredPictureChoice.pictures(acceptedOwnAnswer: request.submittedAnswer,
                                                      projection: request.projection)
        guard let text = attemptedAnswerText ?? Self.pictureAnswerText(pictures), !text.isEmpty else { return nil }
        return text
    }

    private var hasUnconfirmedAnswer: Bool {
        request.intentReceipt?.localState == .terminalUnconfirmed ||
            (request.receiptFacts?.ownOutcome == .unconfirmed && request.intentReceipt != nil)
    }

    /// This device's latest answer, No comment or Seen is still on its way.
    /// Its control already shows Sending; an operation still in flight is
    /// not an unconfirmed delivery.
    private var ownSendIsInFlight: Bool {
        submissionPhase?.phase == .sending
    }

    private var answerStatusText: String? {
        guard !ownSendIsInFlight else { return nil }
        return Self.answerStatusText(lifecycleStatus: request.lifecycleStatus,
                                     ownOutcome: request.receiptFacts?.ownOutcome,
                                     answeredFromThisDevice: request.intentReceipt != nil,
                                     localState: request.intentReceipt?.localState,
                                     answerNotDelivered: request.answerNotDelivered)
    }

    private var byWhenDate: Date? {
        guard let milliseconds = request.byWhenMilliseconds else { return nil }
        return Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
    }

    /// Plain-language send status for the content area. Internal evidence
    /// wording stays in the request details sheet.
    static func answerStatusText(lifecycleStatus: AppLifecycleStatus,
                                 ownOutcome: OwnOutcome?,
                                 answeredFromThisDevice: Bool,
                                 localState: LocalIntentState? = nil,
                                 answerNotDelivered: Bool = false) -> String? {
        if localState == .refusedClosed { return "This message was closed." }
        if localState == .refusedNotFound { return "This request is no longer available" }
        // A plain failure has no status line: the control that sent it shows
        // the circled mark and Retry.
        if answerNotDelivered || localState == .notDelivered { return nil }
        if localState == .terminalUnconfirmed ||
            (ownOutcome == .unconfirmed && answeredFromThisDevice) {
            return "Submission unconfirmed · saved draft retained"
        }
        if ownOutcome == .refused {
            return "The sender retracted this request before your answer was accepted. The answer was not accepted."
        }
        return nil
    }

    private var failedResponseWarningButton: some View {
        Button {
            warningDialog = .failedResponse
        } label: {
            Image(systemName: "exclamationmark.triangle.fill")
        }
        .labelStyle(.iconOnly)
        .tint(HarklightColor(token: .coral))
        .accessibilityLabel("Response not delivered")
        .accessibilityHint("View the delivery details and retry the same response")
        .accessibilityIdentifier("request-delivery-warning")
    }

    private var skippedMessageWarningButton: some View {
        Button {
            warningDialog = .skippedMessage
        } label: {
            Image(systemName: "exclamationmark.triangle.fill")
        }
        .labelStyle(.iconOnly)
        .tint(HarklightColor(token: .coral))
        .accessibilityLabel("Message could not be loaded and was skipped")
        .accessibilityHint("View the safe diagnostic details")
        .accessibilityIdentifier("request-message-load-warning")
    }

    private var noCommentSelected: Bool {
        if submissionDisplay.isSending(.noComment) || submissionDisplay.isFailed(.noComment) { return true }
        if let localReplySession { return localReplySession.noCommentSelected }
        return localExample?.noCommentSelected
            ?? request.submittedAnswer?.noCommentSelected
            ?? request.draft.noCommentSelected
    }

    var canSubmitCurrentAnswer: Bool {
        let locallyValid: Bool
        if let session = localReplySession {
            locallyValid = session.noCommentSelected
                ? session.canSubmitFromSnapshot && request.informationalSeenStatus == nil
                : session.canSubmitFromSnapshot
        } else if noCommentSelected {
            locallyValid = canOfferNoComment
        } else {
            locallyValid = canAnswer
        }
        guard locallyValid, groupedQuestionsAnswered,
              localReplySession?.isPreparingAttachments != true else { return false }
        return canReachServerForAnswer
    }

    private var canReachServerForAnswer: Bool {
        if localExample != nil || fixtureStore != nil { return true }
        return store.canSendToCurrentServer
    }

    /// A grouped request is sent only once every question has an answer: a
    /// picked choice, or Other with text. No comment needs none.
    private var groupedQuestionsAnswered: Bool {
        unansweredGroupIDs.isEmpty
    }

    /// The questions still needing an answer, in order.
    private var unansweredGroupIDs: [String] {
        guard case let .groups(groups) = request.projection, !noCommentSelected else { return [] }
        let draft = localReplySession?.draft
            ?? store.draft(for: request.key, revision: request.requestRevision)
            ?? request.draft
        return groups.filter { !$0.isAnswered(by: draft.inputs[$0.id]) }.map(\.id.rawValue)
    }

    /// True when the only thing keeping the checkmark from sending is a
    /// grouped question still without an answer.
    private var onlyUnansweredGroupsBlockSubmit: Bool {
        guard !unansweredGroupIDs.isEmpty else { return false }
        let locallyValid = localReplySession?.canSubmitFromSnapshot ?? canAnswer
        return locallyValid && canReachServerForAnswer
    }

    /// Scrolls to the next unanswered question after the one last shown,
    /// wrapping to the first unanswered one.
    private func scrollToNextUnansweredGroup() {
        let unanswered = unansweredGroupIDs
        guard !unanswered.isEmpty, case let .groups(groups) = request.projection else { return }
        let order = groups.map(\.id.rawValue)
        let lastIndex = detailState.lastGroupScrollID.flatMap { order.firstIndex(of: $0) } ?? -1
        let target = unanswered.first { (order.firstIndex(of: $0) ?? -1) > lastIndex } ?? unanswered[0]
        detailState.lastGroupScrollID = target
        let serial = (detailState.groupScrollRequest?.serial ?? 0) + 1
        detailState.groupScrollRequest = GroupScrollRequest(groupID: target, serial: serial)
    }

    private var canOfferNoComment: Bool {
        guard !isSupersedesReadOnly, !cannotAnswerOpenSharedRequest,
              request.informationalSeenStatus == nil else { return false }
        if let localReplySession { return localReplySession.canSubmitFromSnapshot }
        if let localExample { return localExample.canDeclineLocally }
        if let fixtureStore { return fixtureStore.canSendNoCommentLocally(for: request.key) }
        if unlocksAfterDefinitiveFailure { return store.canSendToCurrentServer }
        guard !store.isReadOnly, store.canSendToCurrentServer,
              !store.isRetracted(request.key, thread: store.observedConversation(for: request.key)), request.lifecycleStatus == .open,
              request.intentReceipt == nil else { return false }
        return true
    }

    private func selectNoCommentAction() {
        closeReplyEditor()
        if let session = localReplySession {
            session.selectNoComment()
            markLocalReplyInteraction()
        } else {
            store.selectNoComment(for: request.key, requestRevision: request.requestRevision)
        }
    }

    private func submitSeenAction(_ action: ExactText) -> Bool {
        if let localSeenAction {
            localSeenAction(action)
            return true
        } else {
            return store.submitFromUser(request.key, explicitCompatibilityAction: action,
                                        requestRevision: request.requestRevision)
        }
    }

    var canAnswer: Bool {
        canEdit
    }

    /// Answer eligibility follows the visible request, not the cache's
    /// transient freshness. Every submission carries request.requestRevision;
    /// the server can decline that exact version if the message changed.
    var canEdit: Bool {
        if isEditingLocalReply { return true }
        return Self.canEditSnapshot(request: request, store: store, context: context) ||
            unlocksAfterDefinitiveFailure
    }

    /// After a definitive failure the controls open again: picking another
    /// answer or sending drops the failed operation first, so the next send is
    /// a new one. A lost send stays locked apart from its Retry.
    var unlocksAfterDefinitiveFailure: Bool {
        guard localExample == nil, !context.isSupersedesTarget, !store.isReadOnly,
              !store.isRetracted(request.key, thread: store.observedConversation(for: request.key)),
              store.observedConversation(for: request.key)?.shared?.canAnswer != false,
              request.lifecycleStatus == .open || request.lifecycleStatus == .pending,
              case .failed(_, editable: true)? = submissionPhase?.phase,
              submissionPhase?.kind != .seen else { return false }
        return true
    }

    /// The No comment row: offered for a new answer, and kept while a sent
    /// No comment is in flight or failed so it can carry that state.
    var showsNoCommentRow: Bool {
        guard !cannotAnswerOpenSharedRequest else { return false }
        if canOfferNoComment { return true }
        guard request.informationalSeenStatus == nil, !isSupersedesReadOnly,
              submissionPhase?.kind == .noComment else { return false }
        switch submissionPhase?.phase {
        case .sending?, .failed?: return true
        default: return false
        }
    }

    private var submitLabel: String {
        if noCommentSelected && showsNoCommentUnavailable { return "Retry No comment" }
        if case let .sender(sender) = request.projection { return sender.submissionLabel.rawValue }
        return "Send answer"
    }

    private var senderLabel: String {
        if let localExample { return localExample.message.sender }
        return InboxSenderDisplay.label(displayName: request.senderDisplayName?.rawValue,
                                        senderID: request.key.senderID.rawValue)
    }

    /// The latest answer, No comment or Seen sent from this message, for the
    /// control that sent it.
    var submissionPhase: SubmissionControlPhase? {
        SubmissionPhaseTestHook.phase(for: request.key) ?? store.submissionPhases[request.key]
    }

    var submissionDisplay: SubmissionDisplay {
        SubmissionDisplay(phase: submissionPhase, retry: { [store, key = request.key] in
            _ = store.retrySubmissionFromUser(key)
        }, edit: { [store, key = request.key] in
            _ = store.releaseFailedSubmissionForEdit(key)
        })
    }

    private func submissionReasonLine(_ reason: String) -> some View {
        Text(reason)
            .harklightType(.newStatus)
            .foregroundStyle(detailColors.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("request-submission-reason")
    }

    private var answerFileLoader: SenderPictureLoader {
        let store = store, key = request.key
        return { try await store.prepareAttachmentPreview($0, for: key) }
    }

    private var answerConfirmation: AnswerConfirmationCard? {
        if showsAnsweredConfirmation {
            let confirmsAnswer = isDurablyAccepted(.answer) ||
                request.receiptFacts?.ownOutcome == .accepted || request.accountAnswerOutcome != nil
            let symbol = confirmsAnswer || request.isDefaultAnswered || ownSendIsInFlight
                ? MessageIconRole.answered.token.sfSymbol : "questionmark.circle"
            let pictures = request.isDefaultAnswered ? [] : AnsweredPictureChoice.pictures(
                acceptedOwnAnswer: request.answeredSelections ?? request.acceptedOwnAnswer,
                projection: request.projection)
            return AnswerConfirmationCard(
                title: Self.answeredConfirmationTitle(isDefaultAnswered: request.isDefaultAnswered),
                answer: confirmedAnswerText ?? Self.pictureAnswerText(pictures),
                identifier: "request-answered",
                accessibilityValue: "Completed",
                symbolName: symbol,
                answerIdentifier: request.isDefaultAnswered
                    ? "request-default-answer" : "request-account-answer",
                note: AnswerConfirmationText.note(accountAnswerOutcome: request.accountAnswerOutcome)
                    ?? AnswerConfirmationText.notes(request.answeredSelections ?? request.acceptedOwnAnswer,
                                                    projection: request.projection),
                showsSentMark: !request.isDefaultAnswered && confirmsAnswer,
                pictures: pictures,
                deliveredFiles: request.deliveredFiles,
                pictureLoader: senderPictureLoader(for: request, store: store),
                groups: answeredGroups,
                files: request.answerFiles,
                fileStorage: store.conversationThumbnailStorage,
                fileLoader: answerFileLoader)
        } else if showsSendingAnswerCard {
            return AnswerConfirmationCard(
                title: nil,
                answer: sendingAnswerText,
                identifier: "request-answer-sending",
                accessibilityValue: "Sending",
                symbolName: MessageIconRole.answered.token.sfSymbol,
                answerIdentifier: "request-account-answer",
                note: AnswerConfirmationText.notes(request.submittedAnswer, projection: request.projection),
                sending: true,
                pictures: AnsweredPictureChoice.pictures(acceptedOwnAnswer: request.submittedAnswer,
                                                         projection: request.projection),
                deliveredFiles: request.deliveredFiles,
                pictureLoader: senderPictureLoader(for: request, store: store),
                files: request.answerFiles,
                fileStorage: store.conversationThumbnailStorage,
                fileLoader: answerFileLoader)
        } else if showsNoCommentConfirmation {
            return AnswerConfirmationCard(title: "No comment", answer: nil,
                identifier: "request-no-comment-status",
                accessibilityValue: "Completed", symbolName: "checkmark", showsSentMark: true)
        }
        // Sending and failed sends show in the control that sent them
        // (submissionPhase), not as separate Pending or Not accepted cards.
        return nil
    }

    private var lifecycleStatusText: String? {
        guard request.inboxStateIsCurrent else { return nil }
        if storePresentationSnapshot.isRetracted { return storePresentationSnapshot.retractionLabel }
        if let answerStatus = storePresentationSnapshot.sharedAnswerStatusText { return answerStatus }
        // Pending is shown by the control that is sending, not as a line.
        if isSupersedesReadOnly || (request.lifecycleStatus != .open &&
            request.lifecycleStatus != .answered && request.lifecycleStatus != .pending &&
            !showsNoCommentConfirmation) {
            return String(localized: LiveLifecycleTitle(request.lifecycleStatus).label)
        }
        return nil
    }

    private var lifecycleReplyText: String? {
        guard request.inboxStateIsCurrent, !showsAnsweredConfirmation,
              case let .reply(text)? = request.accountAnswerOutcome else { return nil }
        return text.rawValue
    }

    private var lifecycleSeenStatus: InformationalSeenStatus? {
        guard isSupersedesReadOnly, request.inboxStateIsCurrent, let status = request.informationalSeenStatus,
              (status != .available || isSupersedesReadOnly),
              !(seenActionIsComplete && !isSupersedesReadOnly),
              // A seen item carries no mark; Acknowledged keeps its check.
              !hidesCompletedSeenButton else { return nil }
        return status
    }

    private var answerButtonsFollowBody: Bool {
        if case .compatibility = request.projection { return true }
        return false
    }

    var body: some View {
        MessageCardSurface(context: context,
                           replyEditorIsOpen: activeReplyEditor != nil || focusedReplyActionID != nil,
                           scrollRequest: detailState.groupScrollRequest,
                           onDownwardContentSwipe: {
                               focusedReplyActionID = nil
                           }) {
            VStack(alignment: .leading, spacing: 12) {
                MessageHeading(sender: senderLabel,
                    title: request.title?.rawValue ?? "Message", createdAt: request.createdAt,
                    messageType: context.messageType,
                    metadata: MessageMetadataPresentation(declaredType: request.messageType, kind: request.messageKind,
                                                          hasSeenDescriptor: request.informationalSeenStatus != nil),
                    detail: .init(itemID: localExample == nil && !store.isLocalExample ? request.key.messageID : nil,
                                  onOpenDetails: { requestDetailsPresented = true }))
                if request.isProcessNotice {
                    Text("Automated notice")
                        .font(.subheadline)
                        .foregroundStyle(detailColors.secondary)
                        .accessibilityIdentifier("automated-notice-sender-kind")
                }
                if request.isProcessNotice,
                   store.observedConversation(for: request.key)?.hasSavedDiscussion == true {
                    DisclosureGroup("Saved conversation", isExpanded: $detailState.savedHistoryExpanded) {
                        ConversationPanel(store: store, key: request.key,
                            sender: senderLabel, title: request.title?.rawValue ?? "",
                            initialScrollTarget: pendingChatScrollTarget,
                            showsSavedHistoryOnly: true)
                        .frame(minHeight: savedConversationHeight)
                    }
                    .accessibilityIdentifier("process-notice-saved-history")
                }
                RequestDetailMetadata(isAlarm: request.isAlarm, inboxPriority: request.inboxPriority,
                    inboxScore: request.inboxScore,
                    deadline: byWhenDate, stake: request.stakeText?.rawValue,
                    supersedesMessageIDs: request.supersedesMessageIDs,
                    supersedesTarget: { store.supersedesDestination($0, relativeTo: request.key) },
                    secondaryTextColor: detailColors.secondary,
                    needsAnswer: request.messageType != .fyi && request.informationalSeenStatus == nil,
                    importanceControl: store.openMessageImportanceControl(for: request.key),
                    setImportanceMark: { store.setOpenMessageImportanceMark($0, for: request.key) })
                if let shared = storePresentationSnapshot.shared, !shared.members.isEmpty {
                    DisclosureGroup("People and Seen") {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(shared.members, id: \.person.id) { member in
                                let seen = member.seenRevision == request.requestRevision
                                LabeledContent {
                                    Text(seen ? "Seen" : "Unseen")
                                        .foregroundStyle(detailColors.secondary)
                                } label: {
                                    Text(verbatim: member.person.displayName.rawValue)
                                }
                            }
                        }
                        .font(.subheadline)
                    }
                    .accessibilityIdentifier("request-shared-members")
                }
                if let shared = storePresentationSnapshot.shared {
                    let answers = SharedAnswerPresentation.rows(in: shared, projection: request.projection)
                    if !answers.isEmpty {
                        DisclosureGroup("Answers") {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(answers) { answer in
                                    LabeledContent {
                                        VStack(alignment: .trailing, spacing: 2) {
                                            Text(verbatim: answer.answer).textSelection(.enabled)
                                            if let note = answer.note {
                                                Text(verbatim: note)
                                                    .foregroundStyle(detailColors.secondary)
                                                    .textSelection(.enabled)
                                                    .accessibilityIdentifier("request-shared-answer-note")
                                            }
                                            if !answer.files.isEmpty {
                                                AnswerFilesList(files: answer.files,
                                                                identifier: "request-shared-answer-\(answer.id.rawValue)",
                                                                storage: store.conversationThumbnailStorage,
                                                                loader: answerFileLoader)
                                            }
                                        }
                                    } label: {
                                        Text(verbatim: answer.name)
                                    }
                                }
                            }
                            .font(.subheadline)
                        }
                        .accessibilityIdentifier("request-shared-answers")
                    }
                }
                if !request.supersededByMessageKeys.isEmpty {
                    ReplacedByMessagesSection(
                        replacementKeys: request.supersededByMessageKeys,
                        messageLabel: store.relatedMessageLabel,
                        secondaryTextColor: detailColors.secondary)
                }
                if let localExample {
                    if localExample.message.revised || localExample.message.deadline != nil {
                        LocalSampleContext(response: localExample)
                    }
                    if localExample.finished && !localExample.localSeenSelected {
                        Label(localExample.noCommentSelected
                              ? "No comment selected locally · nothing sent"
                              : request.informationalSeenStatus == nil
                                  ? "Answered locally · nothing sent"
                                  : "Seen selected locally · nothing sent",
                              systemImage: "checkmark.circle")
                            .font(.subheadline).foregroundStyle(detailColors.secondary)
                            .accessibilityIdentifier(localExample.noCommentSelected
                                ? "request-local-no-comment-status"
                                : "request-local-answer-status")
                    }
                }
                HistoricalVersionAccess(key: request.key, store: store,
                    currentRevision: storePresentationSnapshot.conversationRevision,
                    hasAcceptedUpdate: storePresentationSnapshot.hasAcceptedUpdate,
                    secondaryTextColor: detailColors.secondary,
                    messageTextColor: detailColors.text,
                    messageBackgroundColor: detailColors.tint)
                    // Earlier versions show their picks read-only; they never morph.
                    .environment(\.harklightAnswerMorphNamespace, nil)
                if storePresentationSnapshot.isRetracted {
                    Text("The sender retracted this request. Saved work and its original delivery status are retained; no further answer will be sent.")
                        .font(.caption).foregroundStyle(detailColors.secondary)
                }
                if request.html != nil || request.body != nil, !request.needsNewerApp {
                    RevisionMessageBody(text: request.body?.rawValue ?? "", html: request.html?.rawValue, key: request.key, revision: request.requestRevision, enabled: store.messageFilesEnabled,
                            loadFiles: { try await store.messageBodyFiles(for: request.key, revision: request.requestRevision) },
                            previewFile: { file in try await store.prepareConversationPreview(file, for: request.key, revision: request.requestRevision) }, foregroundColor: detailColors.text, legacyFiles: request.deliveredFiles)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // Seen, Acknowledge and choices get one more page step, so
                        // the gap above them reads like the one above the text.
                        .padding(.bottom, answerButtonsFollowBody ? 12 : 0)
                }
                if localExample?.message.kind == .review {
                    SampleDiffView()
                }
                if let earlierText = localReplySession?.earlierDraftText {
                    RevisedAnswerDraftNotice(text: earlierText)
                }
                if let answerConfirmation, shownMorphStage[0] == .card {
                    answerConfirmation
                        .answerMorph()
                    if showsAnsweredConfirmation || showsNoCommentConfirmation { closingScene }
                } else if case let .compatibility(actions) = request.projection,
                          let seenStatus = request.informationalSeenStatus {
                    if let reason = submissionDisplay.reasonLine {
                        submissionReasonLine(reason)
                    }
                    InformationalSeenControl(status: seenStatus,
                        locallyCompleted: localExample?.localSeenSelected == true,
                        hidden: isSupersedesReadOnly || progressSeenAlreadySet || hidesProgressAcknowledgement,
                        acknowledges: store.usesAcknowledgement,
                        sendDisabled: sendControlsDisabled,
                        textColor: detailColors.text,
                        onSeen: {
                            guard let action = actions.first else { return }
                            finishSeenAction(action.id, returnToList: returnToListAfterSeenMorph)
                        })
                    .environment(\.harklightSubmissionDisplay, submissionDisplay)
                    .environment(\.harklightDisplayedSeenStage, shownMorphStage[1])
                } else {
                    if let reason = submissionDisplay.reasonLine {
                        submissionReasonLine(reason)
                    }
                    LiveRequestAnswerControls(
                        request: request, store: store,
                        controlsReadOnly: controlsReadOnly,
                        hideAnswerControls: isSupersedesReadOnly || cannotAnswerOpenSharedRequest,
                        sendControlsDisabled: sendControlsDisabled,
                        localExample: localExample,
                        canOfferNoComment: showsNoCommentRow,
                        noCommentSelected: noCommentSelected,
                        showsNoCommentUnavailable: showsNoCommentUnavailable,
                        canOpenFailureDetails: failedResponseWarning != nil,
                        secondaryTextColor: detailColors.secondary,
                        focusedReplyActionID: $focusedReplyActionID,
                        activeReplyEditor: activeReplyEditor,
                        localReplySession: localReplySession,
                        openReplyEditor: openReplyEditor,
                        replyTextBinding: replyTextBinding,
                        closeReplyEditor: closeReplyEditor,
                        markLocalReplyInteraction: markLocalReplyInteraction,
                        selectNoCommentAction: selectNoCommentAction,
                        onSeen: { action in
                            finishSeenAction(action, returnToList: returnToListAfterSeenMorph)
                        },
                        enlargePicture: { enlargedPicture = $0 })
                    .environment(\.harklightSubmissionDisplay, submissionDisplay)
                    .environment(\.harklightDisplayedSeenStage, shownMorphStage[1])
                    .environment(\.answerAttachments, answerAttachmentContext)
                    // While one answer is sending, the other controls step back.
                    .disabled(submissionDisplay.isSendingAny)
                }
                RequestDetailLifecycleContent(
                    isCurrent: request.inboxStateIsCurrent,
                    lifecycleText: lifecycleStatusText,
                    supersedingMessageKeys: request.lifecycleStatus == .superseded
                        ? request.supersededByMessageKeys : [],
                    messageLabel: { store.relatedMessageLabel(for: $0, fallback: $1) },
                    replyText: lifecycleReplyText,
                    seenStatus: lifecycleSeenStatus,
                    // Send states show in the controls themselves, never as a line here.
                    localOperationStatus: nil,
                    showsDefaultAnswer: request.isDefaultAnswered && !showsAnsweredConfirmation,
                    defaultAnswerWords: request.defaultAnswerWords,
                    textColor: detailColors.text,
                    secondaryTextColor: detailColors.secondary)
                // Retry lives in the control that failed; there is no separate
                // Retry or Refresh status button under the answers.
                if !isSupersedesReadOnly, let fixtureStore, request.lifecycleStatus == .pending {
                    Button("Simulate fixture outcome", systemImage: "testtube.2") {
                        fixtureOutcomePresented = true
                    }
                    .accessibilityIdentifier("fixture-outcome-menu")
                    .confirmationDialog("Simulate fixture outcome",
                                        isPresented: $detailState.fixtureOutcomePresented,
                                        titleVisibility: .visible) {
                        ForEach([DemoTerminalScenario.ownOperationAccepted,
                                 .answerOutcomeUnconfirmed, .cleared]) { scenario in
                            Button(scenario.simulationTitle) {
                                guard fixtureStore.simulateTerminal(for: request.key,
                                                                    scenario: scenario) else { return }
                                try? store.refreshFromDurableStore()
                            }
                            .accessibilityIdentifier("fixture-outcome-" + scenario.id)
                        }
                    }
                }
                if let actionError = store.actionError {
                    Label(actionError, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.hkCoral)
                        .accessibilityIdentifier("request-action-error")
                } else if localExample == nil, fixtureStore == nil,
                          request.lifecycleStatus == .open,
                          let reason = store.actionUnavailableReason(for: request.key) {
                    Label(reason, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(detailColors.secondary)
                        .accessibilityIdentifier("request-action-unavailable")
                }
                if let statusText = answerStatusText {
                    if hasUnconfirmedAnswer {
                        Button {
                            showsUnconfirmedAnswerDetails = true
                        } label: {
                            Image(systemName: "questionmark.circle")
                        }
                        .accessibilityLabel("View delivery details")
                        .accessibilityValue(Text(statusText))
                        .accessibilityIdentifier("request-unconfirmed-answer")
                        .alert("Response delivery", isPresented: $showsUnconfirmedAnswerDetails) {
                            Button("Done", role: .cancel) {}
                        } message: {
                            Text(statusText)
                        }
                    } else {
                        Text(statusText)
                            .font(.subheadline)
                            .foregroundStyle(detailColors.secondary)
                            .accessibilityIdentifier("request-receipt-evidence")
                    }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(detailColors.text)
            .tint(detailColors.text)
            // The picked control and its card share this namespace; the
            // stage change that swaps them runs on the morph spring, and the
            // content below follows on the same curve. A failed send's
            // card is gone with its store state, so the morph back to the
            // controls runs here rather than in showMorphStage.
            .environment(\.harklightAnswerMorphNamespace, reduceMotion ? nil : answerMorphNamespace)
            .animation(AnswerMorph.animation(reduceMotion: reduceMotion), value: answerMorphStage)
        }
        .onChange(of: answerMorphStage, initial: true) { _, next in
            guard displayedMorphStage != nil else {
                displayedMorphStage = next
                return
            }
            showMorphStage(next)
        }
        .toolbar {
            if skippedMessageWarning != nil, failedResponseWarning != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    DetailMessageWarningsMenu(
                        showMessageLoadWarning: { warningDialog = .skippedMessage },
                        showResponseWarning: { warningDialog = .failedResponse })
                }
            } else {
                if skippedMessageWarning != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        skippedMessageWarningButton
                    }
                }
                // A single warning keeps its existing one-tap button.
                if failedResponseWarning != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        failedResponseWarningButton
                    }
                }
            }
            ToolbarSpacer(.flexible, placement: .bottomBar)
            if !request.isProcessNotice {
                ToolbarItem(placement: .bottomBar) {
                    chatButton
                }
            }
            // The action check stays in place once it cannot apply (completed,
            // answered or superseded), shown greyed out rather than removed.
            ToolbarItem(placement: .confirmationAction) {
                if hidesProgressAcknowledgement || cannotAnswerOpenSharedRequest {
                    EmptyView()
                } else if isSupersedesReadOnly {
                    if request.informationalSeenStatus != nil {
                        if !progressSeenAlreadySet && !hidesCompletedSeenButton { finishSeenButton.disabled(true) }
                    } else {
                        submitReplyButton.disabled(true)
                    }
                } else if request.informationalSeenStatus != nil {
                    if !progressSeenAlreadySet && !hidesCompletedSeenButton { finishSeenButton }
                } else if let localExample {
                    Button {
                        closeReplyEditor()
                        localExample.finishLocally()
                    } label: {
                        Label("Finish locally", systemImage: "checkmark")
                            .labelStyle(.iconOnly)
                            .foregroundStyle(HarklightDesignSystem.palette(for: colorScheme).onInverse)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(HarklightDesignSystem.palette(for: colorScheme).inverse)
                    .disabled(!localExample.canFinishLocally || localExample.finished ||
                              localExample.localSeenSelected)
                    .accessibilityIdentifier("sample-finish")
                } else if isEditingLocalReply {
                    submitReplyButton
                } else if showsAnsweredConfirmation || showsNoCommentConfirmation ||
                            showsNotAcceptedConfirmation {
                    submitReplyButton.disabled(true)
                } else {
                    submitReplyButton
                }
            }
        }
        .modifier(ChatBottomBarVisibility(offersChat: !request.isProcessNotice))
        .modifier(DetailPresentationModifier(
            enlargedPicture: $detailState.enlargedPicture,
            requestDetailsPresented: $detailState.requestDetailsPresented,
            warningDialog: $detailState.warningDialog,
            chatPresented: $detailState.chatPresented,
            pendingChatScrollTarget: $detailState.pendingChatScrollTarget,
            requestKey: request.key, store: store,
            failedResponseWarning: failedResponseWarning,
            skippedMessageWarning: skippedMessageWarning,
            requestDetailsSheet: { requestDetailsSheet },
            conversationPanel: { conversationPanel }))
        .onAppear { refreshUneditedReplySession() }
        .task(id: request.isProcessNotice) {
            if request.isProcessNotice { _ = await store.loadDiscussionOnOpen(request.key) }
        }
        .onChange(of: request.isProcessNotice) { _, isProcess in
            if isProcess { chatPresented = false }
        }
        .modifier(DetailChangeEffects(
            inlineChat: context.inlineChat,
            chatTargetFallsBackToMessage: context.chatTargetFallsBackToMessage,
            messageOnlyRouteSerial: context.messageOnlyRouteSerial,
            notificationChatRouteSerial: context.notificationChatRouteSerial,
            request: request, conversationThread: store.observedConversation(for: request.key),
            focusedReplyActionID: focusedReplyActionID,
            failedResponseWarning: failedResponseWarning,
            skippedMessageWarning: skippedMessageWarning,
            chatPresented: $detailState.chatPresented, warningDialog: $detailState.warningDialog,
            openNotificationChat: openNotificationChat,
            cancelChatOpenAwaitingSettle: cancelChatOpenAwaitingSettle,
            refreshRequestPresentation: refreshRequestPresentation,
            activateReplyFocus: activateReplyFocus,
            resetReplyForRequest: resetReplyForRequest))
        .background {
            if workspaceLayout == nil {
                WorkspaceWindowReader { detailState.sceneSize = $0 }
            }
        }
        .onAppear { ShakeDiagnostics.record("detail appear \(ShakeDiagnostics.describe(request.key))") }
        .onDisappear { ShakeDiagnostics.record("detail disappear \(ShakeDiagnostics.describe(request.key))") }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            ShakeDiagnostics.noteRender("message size", "\(ShakeDiagnostics.describe(request.key)) \(Int(size.width))x\(Int(size.height))")
        }
        .uiDiagnostics("chat-layout-diagnostics",
                       "layout=\(chatFillsScreen ? "full-screen" : "popover") "
                       + "sizeClass=\(horizontalSizeClass == .compact ? "compact" : "regular") "
                       + "scene=\(Int(chatLayout.windowSize.width))x\(Int(chatLayout.windowSize.height))")
        .background {
            DetailSettleProbe(
                settled: { detailDidSettle(windowSize: $0) },
                unsettled: { detailState.detailSettled = false })
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        }
        .modifier(ChatEncounterHint(requestKey: request.key, offersChat: !request.isProcessNotice,
            chatOpen: chatPresented || context.inlineChatVisible || detailState.chatOpenAwaitingSettle))
        .guardsChatPopoverNavigation(whilePresented: chatPresented)
        .preference(key: ReplyEditorFocusKey.self, value: focusedReplyActionID != nil)
    }

    private struct RequestDetailsSheet: View {
        let sender: String
        let messageID: String
        let originalContentJSON: String
        let answerJSON: String?
        let receiptEvidence: String?
        @Binding var isPresented: Bool

        var body: some View {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Sender: \(sender)")
                        Text("Message: \(messageID)")
                        Text(originalContentJSON)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .accessibilityIdentifier("request-original-content-json")
                        if let answerJSON {
                            Text("Original answer")
                                .font(.headline)
                            Text(answerJSON)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .accessibilityIdentifier("request-details-original-answer-json")
                        }
                        if let receiptEvidence {
                            Text("Receipt evidence")
                                .font(.headline)
                            Text(receiptEvidence)
                                .font(.caption)
                                .textSelection(.enabled)
                                .accessibilityIdentifier("request-details-receipt-evidence")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                }
                .navigationTitle("Request details")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { isPresented = false }
                            .accessibilityIdentifier("request-details-done")
                    }
                }
            }
        }
    }

    private struct DetailPresentationModifier: ViewModifier {
        @Binding var enlargedPicture: SampleOption?
        @Binding var requestDetailsPresented: Bool
        @Binding var warningDialog: WarningDialogKind?
        @Binding var chatPresented: Bool
        @Binding var pendingChatScrollTarget: ConversationScrollTarget?
        let requestKey: RequestKey
        let store: LivePresentationStore
        let failedResponseWarning: LivePresentationStore.FailedResponseWarning?
        let skippedMessageWarning: LivePresentationStore.SkippedMessageWarning?
        let requestDetailsSheet: () -> RequestDetailsSheet
        let conversationPanel: () -> ConversationPanel

        func body(content: Content) -> some View {
            content
            .sheet(item: $enlargedPicture) { picture in
                SamplePictureViewer(initialPicture: picture)
            }
            .sheet(isPresented: $requestDetailsPresented) {
                requestDetailsSheet()
            }
            .sheet(item: $warningDialog) { dialogKind in
                Group {
                    switch dialogKind {
                    case .failedResponse:
                        if let warning = failedResponseWarning {
                            FailedResponseDialog(title: "Response delivery",
                                summary: warning.summary,
                                detail: .localized(warning.detail),
                                canRetry: store.canRetryFailedResponse(for: requestKey),
                                onRetry: { _ = store.retryFailedResponse(for: requestKey) },
                                onCopy: { UIPasteboard.general.string = $0 })
                        }
                    case .skippedMessage:
                        if let warning = skippedMessageWarning {
                            FailedResponseDialog(title: "Message not loaded",
                                summary: "The message could not be loaded and was skipped.",
                                detail: .plain(store.skippedMessageDiagnosticText(for: warning) ??
                                    "The safe diagnostic details are no longer retained."),
                                accessibilityPrefix: "message-load-warning",
                                canRetry: false,
                                onRetry: nil,
                                onCopy: { UIPasteboard.general.string = $0 })
                        }
                    }
                }
            }
        }
    }

    private struct DetailChangeEffects: ViewModifier {
        let inlineChat: Bool
        let chatTargetFallsBackToMessage: Bool
        let messageOnlyRouteSerial: UInt64?
        let notificationChatRouteSerial: UInt64?
        let request: PresentedRequest
        let conversationThread: ConversationThread?
        let focusedReplyActionID: String?
        let failedResponseWarning: LivePresentationStore.FailedResponseWarning?
        let skippedMessageWarning: LivePresentationStore.SkippedMessageWarning?
        @Binding var chatPresented: Bool
        @Binding var warningDialog: WarningDialogKind?
        let openNotificationChat: () -> Void
        let cancelChatOpenAwaitingSettle: () -> Void
        let refreshRequestPresentation: () -> Void
        let activateReplyFocus: () -> Void
        let resetReplyForRequest: () -> Void

        func body(content: Content) -> some View {
            content
            .onChange(of: inlineChat) { _, inline in
                if inline {
                    chatPresented = false
                    cancelChatOpenAwaitingSettle()
                }
            }
            .onChange(of: chatTargetFallsBackToMessage) { _, fallsBack in
                if fallsBack {
                    chatPresented = false
                    cancelChatOpenAwaitingSettle()
                }
            }
            .onChange(of: messageOnlyRouteSerial) { _, serial in
                guard serial != nil else { return }
                chatPresented = false
                cancelChatOpenAwaitingSettle()
            }
            .onChange(of: notificationChatRouteSerial, initial: true) { _, serial in
                guard serial != nil else { return }
                openNotificationChat()
            }
            .onChange(of: request) { _, _ in
                refreshRequestPresentation()
            }
            .onChange(of: focusedReplyActionID) { _, focused in
                if focused != nil {
                    activateReplyFocus()
                }
            }
            .onChange(of: failedResponseWarning) { previous, current in
                if previous != nil, current == nil, warningDialog == .failedResponse {
                    warningDialog = nil
                }
            }
            .onChange(of: skippedMessageWarning) { previous, current in
                if previous != nil, current == nil, warningDialog == .skippedMessage {
                    warningDialog = nil
                }
            }
            .onChange(of: conversationThread) { _, _ in
                refreshRequestPresentation()
            }
            .onChange(of: request.key) { _, _ in
                resetReplyForRequest()
            }
        }
    }

    private func openNotificationChat() {
        guard !request.isProcessNotice else {
            if let target = context.chatScrollTarget {
                pendingChatScrollTarget = target
                detailState.savedHistoryExpanded = true
            }
            context.notificationChatRouteDidOpen?()
            return
        }
        // Capture the scroll target before didOpen, which may clear the route.
        pendingChatScrollTarget = context.chatScrollTarget
        if context.inlineChat, context.reopenInlineChat != nil {
            context.notificationChatRouteDidOpen?()
        } else if chatPresented {
            context.notificationChatRouteDidOpen?()
        } else if detailState.detailSettled {
            // The popover acknowledges the route once its content appears.
            chatPresented = true
        } else {
            // The popover anchors to the Chat toolbar button. Presenting it
            // while the detail is still being pushed makes UIKit present from
            // a toolbar that is mid-transition, which aborts on iPhone. Wait
            // until the push has finished.
            // The route stays pending until Chat really opens, so a detail
            // that never finishes appearing doesn't swallow it.
            detailState.chatOpenAwaitingSettle = true
        }
    }

    private func detailDidSettle(windowSize: CGSize) {
        if detailState.sceneSize == .zero { detailState.sceneSize = windowSize }
        detailState.detailSettled = true
        guard detailState.chatOpenAwaitingSettle else { return }
        detailState.chatOpenAwaitingSettle = false
        if !context.inlineChat, !context.chatTargetFallsBackToMessage {
            // The popover acknowledges the route once its content appears.
            chatPresented = true
        } else {
            context.notificationChatRouteDidOpen?()
        }
    }

    private func cancelChatOpenAwaitingSettle() {
        guard detailState.chatOpenAwaitingSettle else { return }
        detailState.chatOpenAwaitingSettle = false
        context.notificationChatRouteDidOpen?()
    }

    private func refreshRequestPresentation() {
        storePresentationSnapshot = Self.storePresentationSnapshot(request: request, store: store)
        refreshUneditedReplySession()
    }

    private func activateReplyFocus() {
        NativePushedViewCoordinator.shared.replyEditorFocusChanged(true, resetActivity: true)
        activatePassivePushContent()
    }

    private func resetReplyForRequest() {
        closeReplyEditor()
        localReplyEditingActive = false
        let canSubmit = localExample == nil &&
            Self.canEditSnapshot(request: request, store: store, context: context)
        if canSubmit {
            replyDraftSession = store.replyEditorSession(for: request)
        } else {
            replyDraftSession = nil
        }
    }

    private func refreshUneditedReplySession() {
        let retained = localReplySession ?? (localExample == nil ? store.retainedReplyEditorSession(for: request.key) : nil)
        let revisionChanged = retained.map { $0.requestRevision != request.requestRevision } ?? false
        guard !localReplyEditingActive || revisionChanged else { return }
        let canSubmit = localExample == nil &&
            Self.canEditSnapshot(request: request, store: store, context: context)
        if canSubmit || (revisionChanged && retained?.hasLocalChanges == true) || retained?.earlierDraftText != nil {
            replyDraftSession = store.replyEditorSession(for: request, canSubmit: canSubmit)
            if revisionChanged {
                localReplyEditingActive = false
                closeReplyEditor()
            }
        } else {
            if request.lifecycleStatus != .open || request.intentReceipt != nil {
                store.discardReplyEditorSession(for: request.key)
            }
            replyDraftSession = nil
        }
    }

    private var submitReplyButton: some View {
        Button {
            // While the send is in flight the button only shows its spinner.
            guard !submissionIsSendingAnswer, localReplySession?.isPreparingAttachments != true else { return }
            let submitted: Bool
            if let fixtureStore {
                let sent: Bool
                if let session = localReplySession {
                    if session.noCommentSelected {
                        sent = fixtureStore.sendNoCommentLocally(for: request.key,
                                                                 selectionIsLocal: true)
                    } else {
                        sent = fixtureStore.sendSelectedAnswer(for: request.key,
                                                               answerDraft: session.draft,
                                                               files: session.attachments)
                    }
                } else {
                    sent = store.draft(for: request.key,
                                       revision: request.requestRevision)?.noCommentSelected == true
                        ? fixtureStore.sendNoCommentLocally(for: request.key)
                        : fixtureStore.sendSelectedAnswer(for: request.key)
                }
                guard sent else { return }
                submitted = true
                try? store.refreshFromDurableStore()
            } else if let session = localReplySession {
                if session.noCommentSelected {
                    submitted = store.submitNoCommentFromUser(request.key,
                                                             requestRevision: session.requestRevision,
                                                             selectionIsLocal: true)
                } else {
                    submitted = store.submitFromUser(request.key,
                                                     answerDraft: session.draft,
                                                     requestRevision: session.requestRevision,
                                                     files: session.attachments)
                }
                guard submitted else {
                    endLocalReplyIfRequestChanged(session)
                    return
                }
            } else {
                submitted = store.submitFromUser(request.key,
                                                 requestRevision: request.requestRevision)
                guard submitted else { return }
            }
            store.discardReplyEditorSession(for: request.key)
            localReplyEditingActive = false
            replyDraftSession = nil
            closeReplyEditor()
            if sendMorphsIntoCard { returnToListAfterMorph() } else { returnToListIfSinglePane() }
        } label: {
            if submissionIsSendingAnswer {
                // The send itself spins until the server answers.
                SubmissionStatusMark(state: .sending,
                                     tint: HarklightDesignSystem.palette(for: colorScheme).onInverse)
            } else {
                Label(submitLabel, systemImage: "checkmark")
                    .labelStyle(.iconOnly)
                    .foregroundStyle(HarklightDesignSystem.palette(for: colorScheme).onInverse)
            }
        }
        .buttonStyle(.glassProminent)
        .tint(HarklightDesignSystem.palette(for: colorScheme).inverse)
        // Not disabled while sending: a disabled button turns grey and its
        // spinner disappears against it. A tap does nothing meanwhile.
        .disabled(!submissionIsSendingAnswer && (isEditingLocalReply
                  ? !canSubmitCurrentAnswer
                  : (fixtureStore.map { !$0.canSend(for: request.key) } ?? !canSubmitCurrentAnswer)))
        .accessibilityLabel(submissionIsSendingAnswer ? Text("Sending") : Text(submitLabel))
        .accessibilityIdentifier("request-finish")
        // Looks as it does now, but while grouped questions are unanswered a
        // tap scrolls to the next one instead of doing nothing.
        .overlay {
            if !submissionIsSendingAnswer, onlyUnansweredGroupsBlockSubmit {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { scrollToNextUnansweredGroup() }
                    .accessibilityHidden(true)
            }
        }
    }

    private var submissionIsSendingAnswer: Bool {
        submissionDisplay.isSending(.answer) || submissionDisplay.isSending(.noComment)
    }

    private func endLocalReplyIfRequestChanged(_ session: ReplyEditorDraftSession) {
        guard let current = store.request(for: session.requestKey) else {
            store.discardReplyEditorSession(for: session.requestKey)
            localReplyEditingActive = false
            replyDraftSession = nil
            closeReplyEditor()
            return
        }
        let isSameEligibleRequest = current.requestRevision == session.requestRevision &&
            Self.canEditSnapshot(request: current, store: store, context: context) &&
            (!session.noCommentSelected || current.informationalSeenStatus == nil)
        guard !isSameEligibleRequest else { return }

        localReplyEditingActive = false
        let canEditCurrentRequest = localExample == nil &&
            Self.canEditSnapshot(request: current, store: store, context: context)
        replyDraftSession = store.replyEditorSession(for: current, canSubmit: canEditCurrentRequest)
        closeReplyEditor()
    }

    private var chatButton: some View {
        DetailChatPopoverButton(isPresented: $detailState.chatPresented,
                                hasUnreadReply: conversationIndicator == true,
                                fillsScreen: chatFillsScreen) {
            if localExample == nil {
                activatePassivePushContent()
                NativePushedViewCoordinator.shared.recordOwnOpen()
            }
            localExample?.chatRead = true
            if context.inlineChat, let reopenInlineChat = context.reopenInlineChat {
                reopenInlineChat()
            } else {
                chatPresented = true
            }
        } panel: {
            conversationPanel
                // A route is acknowledged only once Chat's content appears.
                .onAppear { context.notificationChatRouteDidOpen?() }
                .onDisappear { pendingChatScrollTarget = nil }
        }
    }

    private var chatLayout: WorkspaceLayout {
        workspaceLayout ?? WorkspaceLayout(windowSize: detailState.sceneSize,
                                            horizontalSizeClass: horizontalSizeClass,
                                            compatibility: .current)
    }

    /// Whether Chat should take the whole screen instead of a popover.
    private var chatFillsScreen: Bool {
        chatLayout.chatPresentation() == .fullScreen
    }

    private func activatePassivePushContent() {
        guard localExample == nil else { return }
        NativePushedViewCoordinator.shared.contentWasTouched(request.key)
    }

    private var requestDetailsSheet: RequestDetailsSheet {
        RequestDetailsSheet(sender: senderLabel, messageID: request.key.messageID.rawValue,
            originalContentJSON: request.originalContentJSON,
            answerJSON: request.intentReceipt?.exactAnswerJSON,
            receiptEvidence: request.receiptFacts?.evidenceLabel,
            isPresented: $detailState.requestDetailsPresented)
    }

    private var conversationIndicator: Bool? {
        if let localExample {
            return localExample.message.hasChat
                ? localExample.message.chatUnread && !localExample.chatRead : nil
        }
        return storePresentationSnapshot.conversationIndicator
    }

    private var conversationPanel: ConversationPanel {
        ConversationPanel(store: store, key: request.key,
            sender: senderLabel, title: request.title?.rawValue ?? "",
            initialScrollTarget: pendingChatScrollTarget,
            discussionUnavailableReason: isSupersedesReadOnly
                ? ConversationPanelText.supersededReadOnlyReason
                : nil)
    }

    static func informationalSeenText(_ status: InformationalSeenStatus) -> String {
        switch status {
        case .available: "Seen available"
        case .pending: "Seen pending confirmation"
        case .confirmed: "Seen"
        case .resolvedWithoutSeen: "Resolved without Seen confirmation"
        }
    }

    static func informationalSeenSymbol(_ status: InformationalSeenStatus) -> String {
        switch status {
        case .available: "info.circle"
        case .pending: "clock"
        case .confirmed: "checkmark.circle.fill"
        case .resolvedWithoutSeen: "checkmark.circle"
        }
    }

}
