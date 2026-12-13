import Foundation

public struct AccountScope: Equatable, Hashable, Codable, Sendable {
    public let relayAuthority: ExactText
    public let personID: ExactText

    public init(relayAuthority: ExactText, personID: ExactText) {
        self.relayAuthority = relayAuthority
        self.personID = personID
    }
}

/// Issued by the native account/profile owner. H treats this as opaque trusted context.
public struct PortContext: Equatable, Codable, Sendable {
    public let trustedAccount: AccountScope
    public let deviceProfileID: ExactText
    public let deviceGeneration: ExactText

    public init(trustedAccount: AccountScope, deviceProfileID: ExactText, deviceGeneration: ExactText) {
        self.trustedAccount = trustedAccount
        self.deviceProfileID = deviceProfileID
        self.deviceGeneration = deviceGeneration
    }
}

public struct BoundDocumentSelector: Equatable, Codable, Sendable {
    public let request: RequestKey
    public let requestRevision: UInt64
    public let opaqueDocumentID: ExactText
    public let opaqueSubmissionID: ExactText

    public init(request: RequestKey,
                requestRevision: UInt64 = 1,
                opaqueDocumentID: ExactText,
                opaqueSubmissionID: ExactText) {
        self.request = request
        self.requestRevision = requestRevision
        self.opaqueDocumentID = opaqueDocumentID
        self.opaqueSubmissionID = opaqueSubmissionID
    }

    private enum CodingKeys: String, CodingKey {
        case request, requestRevision, opaqueDocumentID, opaqueSubmissionID
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        request = try values.decode(RequestKey.self, forKey: .request)
        requestRevision = try values.decodeIfPresent(UInt64.self, forKey: .requestRevision) ?? 1
        opaqueDocumentID = try values.decode(ExactText.self, forKey: .opaqueDocumentID)
        opaqueSubmissionID = try values.decode(ExactText.self, forKey: .opaqueSubmissionID)
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(request, forKey: .request)
        try values.encode(requestRevision, forKey: .requestRevision)
        try values.encode(opaqueDocumentID, forKey: .opaqueDocumentID)
        try values.encode(opaqueSubmissionID, forKey: .opaqueSubmissionID)
    }
}

/// Typed edits only. The sender's literal values and the final answer remain in C's descriptor.
public enum TypedInputRecord: Equatable, Codable, Sendable {
    case responseValue(input: ExactText, action: ExactText)
    case responseText(input: ExactText, action: ExactText, text: ExactText)
    /// A UI/1 response pick with the person's non-empty note
    /// (`features.ui1_selections`); the result is the pick's, the note goes
    /// in `selections`.
    case responseNote(input: ExactText, action: ExactText, note: ExactText)
    case text(input: ExactText, text: ExactText)
    case point(input: ExactText, point: PointValue)
    case compatibilityValue(action: ExactText)
    case compatibilityText(action: ExactText, text: ExactText)
    /// A listed choice with the person's non-empty note (`features.choice_notes`),
    /// answered as `choice` plus `comment`.
    case compatibilityChoiceNote(action: ExactText, note: ExactText)

    var writtenText: ExactText? {
        switch self {
        case let .responseText(_, _, text), let .text(_, text), let .compatibilityText(_, text),
             let .compatibilityChoiceNote(_, text), let .responseNote(_, _, text):
            return text.rawValue.isEmpty ? nil : text
        default:
            return nil
        }
    }
}

public struct SubmitIntent: Equatable, Sendable {
    public let context: PortContext
    public let selector: BoundDocumentSelector
    public let intentID: UUID
    public let inputs: [TypedInputRecord]
    /// Reply editors may commit their local values without retaining an
    /// editable draft alongside the durable submission.
    public let persistAnswerDraft: Bool

    public init(context: PortContext,
                selector: BoundDocumentSelector,
                intentID: UUID,
                inputs: [TypedInputRecord],
                persistAnswerDraft: Bool = true) {
        self.context = context
        self.selector = selector
        self.intentID = intentID
        self.inputs = inputs
        self.persistAnswerDraft = persistAnswerDraft
    }
}

public enum LocalIntentState: Equatable, Sendable {
    case durable
    case queuedForRelay
    case accepted(sequence: UInt64?)
    case refusedByRetraction(retractedAtMilliseconds: UInt64)
    case terminalUnconfirmed
    case notDelivered
    case refusedClosed
    case refusedNotFound
    case unsupported
    case repairRequired
}

public enum RelayOutcome: Equatable, Sendable {
    case unknown
    case accepted(sequence: UInt64?)
    case terminal(state: TerminalState, authorizedAnswer: JSONValue?, sequence: UInt64?)
    case refusedByRetraction(retractedAtMilliseconds: UInt64)
    case unsupported
}

public struct IntentReceipt: Equatable, Sendable {
    public let context: PortContext
    public let selector: BoundDocumentSelector
    public let intentID: UUID
    public let opID: UUID
    public let inputs: [TypedInputRecord]
    public let exactAnswer: JSONValue
    public let answerKind: SubmissionAnswerKind?
    public let localState: LocalIntentState
    public let relayOutcome: RelayOutcome?

    /// Serialize this exact UTF-8 JSON string across the host boundary; do not bridge it as JS numbers.
    public var exactAnswerJSON: String { exactAnswer.jsonString }

    public init(context: PortContext,
                selector: BoundDocumentSelector,
                intentID: UUID,
                opID: UUID,
                inputs: [TypedInputRecord],
                exactAnswer: JSONValue,
                answerKind: SubmissionAnswerKind? = nil,
                localState: LocalIntentState,
                relayOutcome: RelayOutcome?) {
        self.context = context
        self.selector = selector
        self.intentID = intentID
        self.opID = opID
        self.inputs = inputs
        self.exactAnswer = exactAnswer
        self.answerKind = answerKind
        self.localState = localState
        self.relayOutcome = relayOutcome
    }
}

public enum ApplyEventResult: Equatable, Sendable {
    case committed(contiguousCursor: UInt64, publishable: PresentationSnapshot?)
    case compatibleRepeat(contiguousCursor: UInt64, classificationChanged: Bool)
    case deferred(contiguousCursor: UInt64)
    case gap(expected: UInt64)
    case repairRequired
}

public enum AppLifecycleStatus: String, Equatable, Codable, Sendable {
    case open
    case pending
    case answered
    case noComment = "no_comment"
    case cleared
    case expired
    case superseded
}

public struct ReceiptPresentationFacts: Equatable, Sendable {
    public let evidenceLabel: String
    public let ownOutcome: OwnOutcome
    public let originalOperationUncertainty: Bool

    public init(evidenceLabel: String, ownOutcome: OwnOutcome, originalOperationUncertainty: Bool) {
        self.evidenceLabel = evidenceLabel
        self.ownOutcome = ownOutcome
        self.originalOperationUncertainty = originalOperationUncertainty
    }
}

public enum ProjectedActionKind: Equatable, Sendable {
    case value
    case text
}

public struct ProjectedAction: Equatable, Sendable {
    public let id: ExactText
    public let label: ExactText
    public let kind: ProjectedActionKind
    public let illustrationID: ExactText?
    public let value: JSONValue?
    public let style: MessageChoiceStyle?

    public init(id: ExactText,
                label: ExactText,
                kind: ProjectedActionKind,
                illustrationID: ExactText? = nil,
                value: JSONValue? = nil,
                style: MessageChoiceStyle? = nil) {
        self.id = id
        self.label = label
        self.kind = kind
        self.illustrationID = illustrationID
        self.value = value
        self.style = style
    }
}

public struct ProjectedActionReference: Equatable, Sendable {
    public let inputID: ExactText?
    public let actionID: ExactText

    public init(inputID: ExactText?, actionID: ExactText) {
        self.inputID = inputID
        self.actionID = actionID
    }
}

/// A C-admitted scene. Result-point paths are replaced with authorized integer coordinates.
public enum ProjectedSceneKind: Equatable, Sendable {
    case stack(SceneAxis, [ProjectedSceneNode])
    case grid(columns: Int, [ProjectedSceneNode])
    case text(ExactText, SceneTextStyle)
    case illustration(ExactText)
    case input(ExactText, InputLayout)
    case resultPoint(illustrationID: ExactText, label: ExactText, point: PointValue)
}

public struct ProjectedSceneNode: Equatable, Identifiable, Sendable {
    public let id: String
    public let kind: ProjectedSceneKind

    public init(id: String, kind: ProjectedSceneKind) {
        self.id = id
        self.kind = kind
    }
}

public enum ProjectedInputKind: Equatable, Sendable {
    case response([ProjectedAction])
    case text
    case point(illustrationID: ExactText)
}

public struct ProjectedInput: Equatable, Sendable {
    public let id: ExactText
    public let label: ExactText
    public let kind: ProjectedInputKind

    public init(id: ExactText, label: ExactText, kind: ProjectedInputKind) {
        self.id = id
        self.label = label
        self.kind = kind
    }
}

public struct AdmittedSenderProjection: Equatable, Sendable {
    public let scene: ProjectedSceneNode
    public let inputs: [ProjectedInput]
    public let illustrations: [SenderIllustration]
    public let submissionLabel: ExactText

    public init(scene: ProjectedSceneNode,
                inputs: [ProjectedInput],
                illustrations: [SenderIllustration],
                submissionLabel: ExactText) {
        self.scene = scene
        self.inputs = inputs
        self.illustrations = illustrations
        self.submissionLabel = submissionLabel
    }
}

public enum AdmittedRequestProjection: Equatable, Sendable {
    case sender(AdmittedSenderProjection)
    case compatibility([ProjectedAction])
    /// A grouped request: each question with its choices, Other last.
    case groups([ProjectedChoiceGroup])
    case unsupported(UnsupportedInterfaceReason)
}

/// One question of a grouped request as shown: its question and its
/// choices, with Other as its one text action.
public struct ProjectedChoiceGroup: Equatable, Sendable, Identifiable {
    public let id: ExactText
    public let question: ExactText
    public let actions: [ProjectedAction]

    public init(id: ExactText, question: ExactText, actions: [ProjectedAction]) {
        self.id = id
        self.question = question
        self.actions = actions
    }

    /// True when the draft answers this question: a listed choice is
    /// picked, or the picked written answer has text other than spaces.
    public func isAnswered(by draft: InputDraft?) -> Bool {
        guard let draft, let selected = draft.selectedActionID,
              let action = actions.first(where: { $0.id == selected }) else { return false }
        switch action.kind {
        case .value: return true
        case .text:
            // Other answers its question only with text, not just spaces.
            return (draft.textByActionID[selected]?.rawValue ?? "").contains { !$0.isWhitespace }
        }
    }
}

public enum InformationalSeenStatus: Equatable, Sendable {
    case available
    case pending
    case confirmed
    case resolvedWithoutSeen
}

public struct PresentedRequest: Equatable, Sendable {
    public let key: RequestKey
    /// Optional sender-authored display text. It never supplies request identity.
    public let senderDisplayName: ExactText?
    /// The proven connection the message came through; nil from older Servers.
    public let via: APIVia?
    public let isProcessNotice: Bool
    /// The exact sender-authored version represented by this projection.
    public let requestRevision: UInt64
    /// Durable order assigned by C at first acceptance; consumers preserve this order.
    public let acceptanceOrder: UInt64
    public let title: ExactText?
    public let body: ExactText?
    /// Sender-authored creation time, if the original message supplied one.
    /// It never changes the server-assigned inbox order.
    public let createdAt: Date?
    /// A UTF-8 JSON string for inert inspection. H must not parse it to render answers.
    public let originalContentJSON: String
    /// Files offered for the answer screen, used only to resolve
    /// sender-authored image primitives and the existing attachment list.
    public let deliveredFiles: [ConversationFile]
    public let selector: BoundDocumentSelector?
    public let draft: RequestDraft
    /// The submitted answer projected from its durable intent, not from
    /// editable draft storage.
    public let submittedAnswer: RequestDraft?
    /// The answer this device sent and the server accepted, kept after the
    /// request is answered so the answered card can show which choice it was.
    public let acceptedOwnAnswer: RequestDraft?
    /// What a definitively failed operation sent, while it is the request's
    /// latest one. That operation is not the presented submission, so this is
    /// how its control keeps showing the sent answer until Edit or a new answer.
    public let failedAnswer: RequestDraft?
    /// Whether this device's retained answer attempt was definitively refused
    /// after the sender retracted the request. This narrow presentation fact
    /// survives account-terminal projections that hide the full local receipt.
    public let ownAnswerWasRefusedByRetraction: Bool
    /// The exact written content of a reply refused because the asking agent exited.
    /// Nil means there was no such refusal. A refused choice may contain no text.
    public let agentExitRefusedAnswerText: [ExactText]?
    public var ownAnswerWasRefusedByAgentExit: Bool { agentExitRefusedAnswerText != nil }
    public let lifecycleStatus: AppLifecycleStatus
    public let receiptFacts: ReceiptPresentationFacts?
    public let intentReceipt: IntentReceipt?
    public let projection: AdmittedRequestProjection
    /// Its message type or answer format came after this build: it is shown
    /// as "Can't show this message. Please update Harklight."
    public var needsNewerApp: Bool {
        if case .unsupported = projection { return true }
        return false
    }
    public let informationalSeenStatus: InformationalSeenStatus?
    /// Explicit sender-stated message type, if recognized from the current message.
    public let messageType: MessageTypeValue?
    /// Explicit sender-stated message kind, if recognized from the current message.
    public let messageKind: MessageKindValue?
    /// Progress from this admitted revision; malformed marked FYIs stay marked.
    public let messageProgress: MessageProgress?
    public let usesProgressControls: Bool
    public let supportsProgressDismissal: Bool
    /// The server's account-wide terminal outcome, when supported.
    public let accountAnswerOutcome: AccountAnswerOutcome?
    /// The first value action matching a default outcome in the current revision.
    /// A historical revision is never marked as the winner for a later default.
    public let defaultAnswerAction: ProjectedActionReference?
    public let attentionTier: AttentionTier
    /// Current fields from the server's account inbox view. Absence means the
    /// server has not supplied a usable entry for this row.
    public let fyiInboxEntry: InboxViewEntry?
    public let itemOpenPending: Bool
    public let itemOpenFailed: Bool
    public let isAlarm: Bool
    public let inboxPriority: InboxMessagePriority?
    public let inboxScore: Double?
    public let inboxThread: ExactText?
    public let inboxDueAtMilliseconds: Int?
    public let inboxReason: ExactText?
    public let hasInboxViewEntry: Bool
    /// Priority and scores the server's view applies to individual chat replies in this
    /// request's conversation, keyed by conversation sequence. Unlike the
    /// row-level view fields these survive resolved lifecycles, because a
    /// reply item can outlive its parent's open state.
    public let inboxReplyPriorities: [UInt64: InboxMessagePriority]
    public let inboxReplyScores: [UInt64: Double]
    /// Sender-authored fields from the message's current revision.
    public let stakeText: ExactText?
    public let byWhenMilliseconds: Int?
    /// The relay explicitly rejected No comment; other answer methods remain usable.
    public let noCommentUnavailable: Bool
    /// The relay explicitly rejected the latest answer operation.
    public let answerNotDelivered: Bool
    /// A server-declined stale answer whose newer revision is now available.
    public let staleAnswerRevision: StaleAnswerRevision?
    /// Whether lifecycle and Seen state were established by the accepted
    /// bounded snapshot, a receipt, or later contiguous relay activity.
    public let inboxStateIsCurrent: Bool
    /// Message IDs listed on the original delivery, if any. Later revisions
    /// cannot add or replace superseded targets.
    public let supersedesMessageIDs: [ExactText]
    /// Locally received identities of accepted messages that replaced this one.
    public let supersededByMessageKeys: [RequestKey]
    public let choiceNotes: Bool
    /// `features.ui1_selections`: each UI/1 pick may carry a note.
    public let ui1Selections: Bool
    /// The answer the terminal's selections describe, for every device's
    /// answered card. Nil when the terminal served none.
    public let answeredSelections: RequestDraft?

    public var isResolved: Bool {
        lifecycleStatus != .open && lifecycleStatus != .pending
    }

    public init(key: RequestKey,
                senderDisplayName: ExactText? = nil,
                via: APIVia? = nil,
                isProcessNotice: Bool = false,
                requestRevision: UInt64 = 1,
                acceptanceOrder: UInt64,
                title: ExactText?,
                body: ExactText?,
                createdAt: Date? = nil,
                originalContentJSON: String,
                deliveredFiles: [ConversationFile] = [],
                selector: BoundDocumentSelector?,
                draft: RequestDraft,
                submittedAnswer: RequestDraft? = nil,
                acceptedOwnAnswer: RequestDraft? = nil,
                failedAnswer: RequestDraft? = nil,
                ownAnswerWasRefusedByRetraction: Bool = false,
                agentExitRefusedAnswerText: [ExactText]? = nil,
                lifecycleStatus: AppLifecycleStatus,
                receiptFacts: ReceiptPresentationFacts?,
                intentReceipt: IntentReceipt?,
                projection: AdmittedRequestProjection,
                informationalSeenStatus: InformationalSeenStatus? = nil,
                messageType: MessageTypeValue? = nil,
                messageKind: MessageKindValue? = nil,
                messageProgress: MessageProgress? = nil,
                accountAnswerOutcome: AccountAnswerOutcome? = nil,
                defaultAnswerAction: ProjectedActionReference? = nil,
                attentionTier: AttentionTier = .middle,
                fyiInboxEntry: InboxViewEntry? = nil,
                itemOpenPending: Bool = false,
                itemOpenFailed: Bool = false,
                isAlarm: Bool = false,
                inboxPriority: InboxMessagePriority? = nil,
                inboxScore: Double? = nil,
                inboxThread: ExactText? = nil,
                inboxDueAtMilliseconds: Int? = nil,
                inboxReason: ExactText? = nil,
                hasInboxViewEntry: Bool = false,
                inboxReplyPriorities: [UInt64: InboxMessagePriority] = [:],
                inboxReplyScores: [UInt64: Double] = [:],
                stakeText: ExactText? = nil,
                byWhenMilliseconds: Int? = nil,
                noCommentUnavailable: Bool = false,
                answerNotDelivered: Bool = false,
                staleAnswerRevision: StaleAnswerRevision? = nil,
                inboxStateIsCurrent: Bool = true,
                supersedesMessageIDs: [ExactText] = [],
                supersededByMessageKeys: [RequestKey] = [],
                choiceNotes: Bool = false,
                ui1Selections: Bool = false, answeredSelections: RequestDraft? = nil) {
        self.ui1Selections = ui1Selections
        self.answeredSelections = answeredSelections
        self.key = key
        self.senderDisplayName = senderDisplayName
        self.via = via
        self.isProcessNotice = isProcessNotice
        self.requestRevision = requestRevision
        self.acceptanceOrder = acceptanceOrder
        self.title = title
        self.body = body
        self.createdAt = createdAt
        self.originalContentJSON = originalContentJSON
        self.deliveredFiles = deliveredFiles
        self.selector = selector
        self.draft = draft
        self.submittedAnswer = submittedAnswer
        self.acceptedOwnAnswer = acceptedOwnAnswer
        self.failedAnswer = failedAnswer
        self.ownAnswerWasRefusedByRetraction = ownAnswerWasRefusedByRetraction
        self.agentExitRefusedAnswerText = agentExitRefusedAnswerText
        self.lifecycleStatus = lifecycleStatus
        self.receiptFacts = receiptFacts
        self.intentReceipt = intentReceipt
        self.projection = projection
        self.informationalSeenStatus = informationalSeenStatus
        let normalizedType = MessageTypeValue.resolve(messageType, hasProgress: messageProgress != nil)
        self.messageType = normalizedType
        self.messageKind = messageKind
        self.messageProgress = normalizedType == .progress ? (messageProgress ?? .unavailable) : nil
        // Read old revisions as Progress without granting Progress actions to
        // unrelated requests that happened to carry a stray progress member.
        let progressWireType = messageType == .fyi || messageType == .progress
        self.usesProgressControls = normalizedType == .progress &&
            (progressWireType || (messageType == nil && informationalSeenStatus != nil))
        self.supportsProgressDismissal = normalizedType == .progress && progressWireType
        self.accountAnswerOutcome = accountAnswerOutcome
        self.defaultAnswerAction = defaultAnswerAction
        self.attentionTier = attentionTier
        self.fyiInboxEntry = fyiInboxEntry
        self.itemOpenPending = itemOpenPending
        self.itemOpenFailed = itemOpenFailed
        self.isAlarm = isAlarm
        self.inboxPriority = inboxPriority
        self.inboxScore = inboxScore
        self.inboxThread = inboxThread
        self.inboxDueAtMilliseconds = inboxDueAtMilliseconds
        self.inboxReason = inboxReason
        self.hasInboxViewEntry = hasInboxViewEntry
        self.inboxReplyPriorities = inboxReplyPriorities
        self.inboxReplyScores = inboxReplyScores
        self.stakeText = stakeText
        self.byWhenMilliseconds = byWhenMilliseconds
        self.noCommentUnavailable = noCommentUnavailable
        self.answerNotDelivered = answerNotDelivered
        self.staleAnswerRevision = staleAnswerRevision
        self.inboxStateIsCurrent = inboxStateIsCurrent
        self.supersedesMessageIDs = supersedesMessageIDs
        self.supersededByMessageKeys = supersededByMessageKeys
        self.choiceNotes = choiceNotes
    }

    public var defaultAnswerActionID: ExactText? { defaultAnswerAction?.actionID }

    public var defaultAnswerWords: String? {
        guard let accountAnswerOutcome,
              case let .defaultAnswer(_, text) = accountAnswerOutcome else { return nil }
        return text?.rawValue
    }

    public var isDefaultAnswered: Bool {
        guard let accountAnswerOutcome else { return false }
        if case .defaultAnswer = accountAnswerOutcome { return true }
        return false
    }

    public var defaultAnswerStatusText: String? {
        guard isDefaultAnswered else { return nil }
        guard let words = defaultAnswerWords, !words.isEmpty else { return "Answered by default" }
        return "Answered by default: \(words)"
    }

}

public struct StaleAnswerRevision: Equatable, Sendable {
    public let operationID: UUID
    public let submittedRevision: UInt64
    public let currentRevision: UInt64

    public init(operationID: UUID, submittedRevision: UInt64, currentRevision: UInt64) {
        self.operationID = operationID
        self.submittedRevision = submittedRevision
        self.currentRevision = currentRevision
    }
}

public struct PresentationSnapshot: Equatable, Sendable {
    public let revision: UInt64
    public let cursor: UInt64
    public let replayBarrier: UInt64?
    public let repairIssues: [StoreRepairIssue]
    public let inboxViewBasis: ExactText?
    /// The optional server-owned mixed order for normal message and reply rows.
    /// `nil` means the server does not support this projection; `[]` is empty.
    public let inboxViewListItems: [InboxViewListItem]?
    public let inboxFreeOrderVersion: Int?
    public let requests: [PresentedRequest]
    /// Requests shown as unsupported because their scene could not be
    /// projected. One such request never stops the rest from showing.
    public let unprojectableRequestKeys: [RequestKey]

    public var showsBasicOrderMarker: Bool {
        inboxViewBasis == ExactText("fallback")
    }

    public init(revision: UInt64,
                cursor: UInt64,
                replayBarrier: UInt64?,
                repairIssues: [StoreRepairIssue],
                inboxViewBasis: ExactText? = nil,
                inboxViewListItems: [InboxViewListItem]? = nil,
                inboxFreeOrderVersion: Int? = nil,
                requests: [PresentedRequest],
                unprojectableRequestKeys: [RequestKey] = []) {
        self.revision = revision
        self.cursor = cursor
        self.replayBarrier = replayBarrier
        self.repairIssues = repairIssues
        self.inboxViewBasis = inboxViewBasis
        self.inboxViewListItems = inboxViewListItems
        self.inboxFreeOrderVersion = inboxFreeOrderVersion
        self.requests = requests
        self.unprojectableRequestKeys = unprojectableRequestKeys
    }
}

/// Shared synchronous semantic port. The store and this object are created by the native trusted owner.
public final class AttentionDomainPort: @unchecked Sendable {
    public let context: PortContext
    private let profileContext: ProfileContext
    private let store: ClientRepository
    private let contents = RequestContentMemo()
    private let presented = PresentedRequestMemo()

    public init(store: ClientRepository) {
        self.store = store
        self.profileContext = store.profileContext
        self.context = PortContext(
            trustedAccount: AccountScope(relayAuthority: store.profileContext.identity.trustedRelayAuthority,
                                         personID: store.profileContext.identity.personID),
            deviceProfileID: store.profileContext.identity.deviceID,
            deviceGeneration: ExactText(store.profileContext.generation.uuidString.lowercased())
        )
    }

    public func conversations(context suppliedContext: PortContext) throws -> ConversationSnapshot {
        try validate(suppliedContext)
        return try store.conversationSnapshot(context: profileContext)
    }

    public func inspectAnswerDraft(context suppliedContext: PortContext, request key: RequestKey,
                                   revision: UInt64) throws -> PresentedRequest? {
        try validate(suppliedContext)
        let snapshot = try store.snapshot(context: profileContext)
        guard let thread = snapshot.conversationThreads[key], let payload = thread.revisions[revision],
              let draft = thread.answerDrafts?[revision], let stored = snapshot.requests[key] else { return nil }
        let currentPayload = thread.revisions[thread.currentRevision] ?? stored.originalPayload
        let currentRequest = StoredRequest(key: key, originalPayload: currentPayload)
            .assigningAcceptanceOrder(stored.acceptanceOrder ?? 0)
        let viewSlot = snapshot.inboxView.map {
            Self.viewSlots(for: Array(snapshot.requests.keys), in: $0,
                           remoteStates: snapshot.remoteStates)[key]
        } ?? nil
        let inboxViewEntry: InboxViewEntry? = if let viewSlot, viewSlot.isInherited {
            InboxViewEntry(key: key, priority: viewSlot.entry.priority,
                           score: viewSlot.entry.score,
                           thread: viewSlot.entry.thread,
                           dueAtMilliseconds: currentRequest.byWhenMilliseconds)
        } else {
            viewSlot?.entry
        }
        let deliveredFiles = thread.answerScreenFiles
        return try present(StoredRequest(key: key, originalPayload: payload).assigningVia(stored.via),
            acceptanceOrder: stored.acceptanceOrder ?? 0,
            draft: draft, deliveredFiles: deliveredFiles, rules: snapshot.answerScreenRules,
            session: nil, remote: nil, submission: nil, selector: nil,
            requestRevision: revision, supersedesMessageIDs: stored.supersedesMessageIDs,
            supersededByMessageKeys: snapshot.remoteStates[key]?.supersededByMessageKeys ?? [],
            currentRevisionByWhenMilliseconds: currentRequest.byWhenMilliseconds,
            inboxViewEntry: inboxViewEntry,
            inboxReplyPriorities: Self.replyPriorities(in: (snapshot.inboxView?.replies ?? []).filter { $0.key == key }),
            inboxReplyScores: Self.replyScores(in: (snapshot.inboxView?.replies ?? []).filter { $0.key == key }))
    }

    public func saveConversationDraft(_ draft: ConversationDraft, context suppliedContext: PortContext) throws {
        try validate(suppliedContext)
        try store.saveConversationDraft(draft, context: profileContext)
    }

    @discardableResult
    public func updateConversationDraftText(_ text: ExactText, for binding: ConversationBinding,
                                            context suppliedContext: PortContext,
                                            notifyingObservers: Bool = true) throws -> ConversationDraft {
        try validate(suppliedContext)
        return try store.updateConversationDraftText(text, for: binding, context: profileContext,
                                                     notifyingObservers: notifyingObservers)
    }

    @discardableResult
    public func markConversationRead(_ request: RequestKey,
                                    context suppliedContext: PortContext) throws -> PendingConversationReadPosition? {
        try validate(suppliedContext)
        return try store.markConversationRead(request, context: profileContext)
    }

    @discardableResult
    public func markConversationRead(_ request: RequestKey,
                                     through turnID: ExactText,
                                     context suppliedContext: PortContext) throws -> PendingConversationReadPosition? {
        try validate(suppliedContext)
        return try store.markConversationRead(request, through: turnID, context: profileContext)
    }

    public func markConversationReadAndProject(_ request: RequestKey,
                                               through turnID: ExactText,
                                               context suppliedContext: PortContext) throws -> ConversationReadUpdate {
        try validate(suppliedContext)
        return try store.markConversationReadAndProject(request, through: turnID,
                                                        context: profileContext)
    }

    public func appendFixtureDiscussion(_ binding: ConversationBinding, context suppliedContext: PortContext) throws {
        try validate(suppliedContext)
        try store.appendFixtureDiscussion(binding, context: profileContext)
    }

    public func abandonConversationUploads(for request: RequestKey, context suppliedContext: PortContext) throws -> [ConversationUploadCleanup] {
        try validate(suppliedContext)
        return try store.abandonConversationUploads(for: request, context: profileContext)
    }

    public func markConversationCleanupUnknown(for request: RequestKey, reason: ExactText, context suppliedContext: PortContext) throws {
        try validate(suppliedContext)
        let pending = try store.conversationSnapshot(context: profileContext).threads[request]?.uploadCleanups ?? [:]
        for cleanup in pending.values {
            if case .acknowledged = cleanup.outcome { continue }
            try store.recordConversationCleanup(cleanup.id, request: request, outcome: .unknown(reason), context: profileContext)
        }
    }

    public func prepareDiscussion(_ binding: ConversationBinding, context suppliedContext: PortContext) throws -> UUID {
        try validate(suppliedContext)
        return try store.prepareDiscussion(binding, context: profileContext)
    }

    public func observe(context suppliedContext: PortContext) throws -> PresentationSnapshot {
        try validate(suppliedContext)
        return try presentation(from: store.snapshot(context: profileContext), selectorFor: nil)
    }

    public func inspect(context suppliedContext: PortContext, request key: RequestKey) throws -> PresentationSnapshot {
        try inspect(context: suppliedContext, request: key, revision: nil)
    }

    public func inspect(context suppliedContext: PortContext,
                        request key: RequestKey,
                        revision: UInt64) throws -> PresentationSnapshot {
        try inspect(context: suppliedContext, request: key, revision: Optional(revision))
    }

    private func inspect(context suppliedContext: PortContext,
                         request key: RequestKey,
                         revision requestedRevision: UInt64?) throws -> PresentationSnapshot {
        try validate(suppliedContext)
        let snapshot = try store.snapshot(context: profileContext)
        let revision = requestedRevision ?? snapshot.conversationThreads[key]?.currentRevision ?? 1
        let currentRevision = snapshot.conversationThreads[key]?.currentRevision ?? 1
        let isRedacted = snapshot.conversationThreads[key]?.redactedRevisions?.contains(revision) == true
        if requestedRevision != nil, isRedacted {
            throw AttentionStoreError.requestMissing
        }
        if requestedRevision == nil, isRedacted {
            return try presentation(from: snapshot, selectorFor: nil).filtering(to: key)
        }
        if requestedRevision != nil, revision != currentRevision {
            guard snapshot.conversationThreads[key]?.revisions[revision] != nil else {
                throw AttentionStoreError.requestMissing
            }
            return try presentation(from: snapshot, selectorFor: nil,
                                    revisionFor: [key: revision]).filtering(to: key)
        }
        let selector = try store.selector(for: key, requestRevision: revision, context: profileContext)
        return try presentation(from: store.snapshot(context: profileContext), selectorFor: [key: selector])
            .filtering(to: key)
    }

    private func request(for selector: BoundDocumentSelector,
                         in snapshot: AttentionStoreSnapshot) -> StoredRequest? {
        guard let accepted = snapshot.requests[selector.request] else { return nil }
        guard let thread = snapshot.conversationThreads[selector.request] else {
            return selector.requestRevision == 1 ? accepted : nil
        }
        guard let payload = thread.revisions[selector.requestRevision],
              thread.redactedRevisions?.contains(selector.requestRevision) != true else { return nil }
        let request = StoredRequest(key: selector.request, originalPayload: payload)
        return accepted.acceptanceOrder.map { request.assigningAcceptanceOrder($0) } ?? request
    }

    private func deliveredFiles(for request: StoredRequest,
                                in snapshot: AttentionStoreSnapshot) -> [ConversationFile] {
        snapshot.conversationThreads[request.key]?.answerScreenFiles ?? []
    }

    private func interface(for request: StoredRequest,
                           in snapshot: AttentionStoreSnapshot) -> RequestInterface {
        let files = deliveredFiles(for: request, in: snapshot)
        return request.interface(deliveredFileNames: Set(files.map(\.name)), rules: snapshot.answerScreenRules)
    }

    public func saveDraft(context suppliedContext: PortContext,
                          selector: BoundDocumentSelector,
                          completeDraft: RequestDraft) throws {
        try validate(suppliedContext)
        try store.saveDraft(completeDraft, selector: selector, context: profileContext)
    }

    public func cancelDraft(context suppliedContext: PortContext, selector: BoundDocumentSelector) throws {
        try validate(suppliedContext)
        let snapshot = try store.snapshot(context: profileContext)
        guard let request = request(for: selector, in: snapshot) else { throw AttentionStoreError.requestMissing }
        try store.saveDraft(RequestDraft(interface: interface(for: request, in: snapshot)), selector: selector, context: profileContext)
    }

    public func preview(context suppliedContext: PortContext,
                        selector: BoundDocumentSelector,
                        inputs: [TypedInputRecord]) throws -> JSONValue {
        try validate(suppliedContext)
        let snapshot = try store.snapshot(context: profileContext)
        guard let request = request(for: selector, in: snapshot) else { throw AttentionStoreError.requestMissing }
        let (typedSubmission, draft) = try makeSubmission(inputs, for: interface(for: request, in: snapshot))
        return try store.previewSubmission(typedSubmission,
                                           draft: draft,
                                           selector: selector,
                                           context: profileContext)
    }

    public func submit(_ intent: SubmitIntent) throws -> IntentReceipt {
        try validate(intent.context)
        let snapshot = try store.snapshot(context: profileContext)
        guard let request = request(for: intent.selector, in: snapshot) else { throw AttentionStoreError.requestMissing }
        let (typedSubmission, draft) = try makeSubmission(intent.inputs, for: interface(for: request, in: snapshot))
        let stored = try store.submit(intentID: intent.intentID,
                                      typedSubmission: typedSubmission,
                                      typedInputs: intent.inputs,
                                      draft: draft,
                                      selector: intent.selector,
                                      context: profileContext,
                                      persistAnswerDraft: intent.persistAnswerDraft)
        return receipt(stored, context: context)
    }

    @discardableResult
    public func submitNoComment(context suppliedContext: PortContext,
                                selector: BoundDocumentSelector,
                                intentID: UUID,
                                discardDraft: Bool = false) throws -> IntentReceipt {
        try validate(suppliedContext)
        let stored = try store.submitNoComment(intentID: intentID,
                                               selector: selector,
                                               context: profileContext,
                                               discardDraft: discardDraft)
        return receipt(stored, context: context)
    }

    public func lookupIntent(context suppliedContext: PortContext, intentID: UUID) throws -> IntentReceipt? {
        try validate(suppliedContext)
        guard let stored = try store.lookupIntent(intentID, context: profileContext) else { return nil }
        return receipt(stored, context: context)
    }

    /// Returns the original receipt if it committed first. A nil result means
    /// the missing intent ID was durably fenced against any late submit.
    public func fenceUncommittedIntent(context suppliedContext: PortContext,
                                      requestKey: RequestKey,
                                      intentID: UUID) throws -> IntentReceipt? {
        try validate(suppliedContext)
        guard let stored = try store.fenceUncommittedIntent(intentID,
                                                            requestKey: requestKey,
                                                            context: profileContext) else { return nil }
        return receipt(stored, context: context)
    }

    public func retryIntent(context suppliedContext: PortContext, intentID: UUID) throws -> IntentReceipt? {
        try validate(suppliedContext)
        guard let stored = try store.retryOperation(intentID, context: profileContext) else { return nil }
        return receipt(stored, context: context)
    }

    /// Emits the newest committed snapshot first, then every later durable revision.
    public func snapshots(context suppliedContext: PortContext,
                          afterRevision: UInt64 = 0) throws -> AsyncThrowingStream<PresentationSnapshot, Error> {
        try validate(suppliedContext)
        let revisions = try store.revisions(context: profileContext, after: afterRevision)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var lastRevision = afterRevision
                    var hasEmitted = false
                    for await _ in revisions {
                        try Task.checkCancellation()
                        let snapshot = try self.observe(context: suppliedContext)
                        guard !hasEmitted || snapshot.revision > lastRevision else { continue }
                        hasEmitted = true
                        lastRevision = snapshot.revision
                        continuation.yield(snapshot)
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func validate(_ suppliedContext: PortContext) throws {
        guard suppliedContext == context else { throw AttentionStoreError.staleProfile }
    }

    private func receipt(_ stored: Submission, context: PortContext) -> IntentReceipt {
        let selector = BoundDocumentSelector(request: stored.requestKey,
                                             requestRevision: stored.requestRevision ?? 1,
                                             opaqueDocumentID: stored.opaqueDocumentID,
                                             opaqueSubmissionID: stored.opaqueSubmissionID)
        let localState: LocalIntentState
        let relayOutcome: RelayOutcome?
        switch stored.disposition {
        case .pending:
            localState = contextTransport == .relay ? .queuedForRelay : .durable
            relayOutcome = contextTransport == .relay ? .unknown : nil
        case let .accepted(sequence):
            localState = .accepted(sequence: sequence)
            relayOutcome = .accepted(sequence: sequence)
        case .lost:
            // A missing send reply does not establish a terminal failure. The
            // same operation waits for automatic recovery or server evidence.
            localState = .queuedForRelay
            relayOutcome = .unknown
        case .failed:
            localState = .notDelivered
            relayOutcome = .unknown
        case .refusedClosed:
            localState = .refusedClosed
            relayOutcome = .unknown
        case .refusedNotFound:
            localState = .refusedNotFound
            relayOutcome = .unknown
        case .staleRevision:
            localState = .notDelivered
            relayOutcome = .unknown
        case let .terminal(state, sequence, authorizedAnswer):
            localState = .terminalUnconfirmed
            relayOutcome = .terminal(state: state, authorizedAnswer: authorizedAnswer, sequence: sequence)
        case let .refusedByRetraction(retractedAtMilliseconds):
            localState = .refusedByRetraction(retractedAtMilliseconds: retractedAtMilliseconds)
            relayOutcome = .refusedByRetraction(retractedAtMilliseconds: retractedAtMilliseconds)
        case .unsupported:
            localState = .unsupported
            relayOutcome = .unsupported
        case .repairRequired:
            localState = .repairRequired
            relayOutcome = .unknown
        }
        return IntentReceipt(context: context,
                             selector: selector,
                             intentID: stored.intentID,
                             opID: stored.operationID,
                             inputs: stored.typedInputs,
                             exactAnswer: stored.answer,
                             answerKind: stored.answerKind,
                             localState: localState,
                             relayOutcome: relayOutcome)
    }

    private var contextTransport: AttentionTransportMode { profileContext.transportMode }

    private func makeSubmission(_ records: [TypedInputRecord],
                                for interface: RequestInterface) throws -> (TypedSubmission, RequestDraft) {
        switch interface {
        case let .sender(document):
            var submissions: [InputSubmission] = []
            var draft = RequestDraft(interface: interface)
            for record in records {
                switch record {
                case let .responseValue(input, action):
                    submissions.append(InputSubmission(inputID: input, actionID: action))
                    draft.inputs[input]?.selectedActionID = action
                case let .responseNote(input, action, note):
                    submissions.append(InputSubmission(inputID: input, actionID: action))
                    draft.inputs[input]?.selectedActionID = action
                    draft.inputs[input]?.note = note
                case let .responseText(input, action, text):
                    submissions.append(InputSubmission(inputID: input, actionID: action, text: text))
                    draft.inputs[input]?.selectedActionID = action
                    draft.inputs[input]?.textByActionID[action] = text
                case let .text(input, text):
                    submissions.append(InputSubmission(inputID: input, text: text))
                    draft.inputs[input]?.text = text
                case let .point(input, point):
                    submissions.append(InputSubmission(inputID: input, point: point))
                    draft.inputs[input]?.point = point
                    draft.inputs[input]?.horizontalText = ExactText(String(point.x))
                    draft.inputs[input]?.verticalText = ExactText(String(point.y))
                case .compatibilityValue, .compatibilityText, .compatibilityChoiceNote:
                    throw AttentionStoreError.invalidSubmission
                }
            }
            guard records.count == document.inputs.count else { throw AttentionStoreError.invalidSubmission }
            return (.senderInputs(submissions), draft)
        case .compatibility(_):
            guard records.count == 1 else { throw AttentionStoreError.invalidSubmission }
            var draft = RequestDraft(interface: interface)
            switch records[0] {
            case let .compatibilityValue(action):
                draft.compatibility.selectedActionID = action
                return (.compatibility(actionID: action, text: nil), draft)
            case let .compatibilityText(action, text):
                draft.compatibility.selectedActionID = action
                draft.compatibility.textByActionID[action] = text
                return (.compatibility(actionID: action, text: text), draft)
            case let .compatibilityChoiceNote(action, note):
                draft.compatibility.selectedActionID = action
                draft.compatibility.textByActionID[action] = note
                return (.compatibility(actionID: action, text: note), draft)
            default:
                throw AttentionStoreError.invalidSubmission
            }
        case let .groups(form):
            var submissions: [InputSubmission] = []
            var draft = RequestDraft(interface: interface)
            for record in records {
                switch record {
                case let .responseValue(group, action):
                    submissions.append(InputSubmission(inputID: group, actionID: action))
                    draft.inputs[group]?.selectedActionID = action
                case let .responseNote(group, action, note):
                    submissions.append(InputSubmission(inputID: group, actionID: action))
                    draft.inputs[group]?.selectedActionID = action
                    draft.inputs[group]?.note = note
                case let .responseText(group, action, text):
                    submissions.append(InputSubmission(inputID: group, actionID: action, text: text))
                    draft.inputs[group]?.selectedActionID = action
                    draft.inputs[group]?.textByActionID[action] = text
                default:
                    throw AttentionStoreError.invalidSubmission
                }
            }
            // Every question is answered, once.
            guard records.count == form.groups.count,
                  Set(submissions.map(\.inputID)) == Set(form.groups.map(\.id)) else {
                throw AttentionStoreError.invalidSubmission
            }
            return (.groups(submissions), draft)
        case .unsupported:
            throw AttentionStoreError.unsupportedInterface
        }
    }

    private func presentation(from snapshot: AttentionStoreSnapshot,
                              selectorFor selectors: [RequestKey: BoundDocumentSelector]?,
                              revisionFor revisions: [RequestKey: UInt64]? = nil) throws -> PresentationSnapshot {
        let unorderedRequests = try snapshot.requests.values.map { request -> (order: UInt64, request: StoredRequest) in
            guard let order = request.acceptanceOrder else {
                throw AttentionStoreError.missingAcceptanceOrder
            }
            return (order, request)
        }
        // Sorted by index: moving the requests themselves in a large inbox
        // costs more than comparing them.
        let orderedRequests = unorderedRequests.indices.sorted { leftIndex, rightIndex in
            let left = unorderedRequests[leftIndex]
            let right = unorderedRequests[rightIndex]
            if left.order != right.order { return left.order < right.order }
            if left.request.key.senderID.rawValue != right.request.key.senderID.rawValue {
                return left.request.key.senderID.rawValue < right.request.key.senderID.rawValue
            }
            return left.request.key.messageID.rawValue < right.request.key.messageID.rawValue
        }.map { unorderedRequests[$0] }
        guard Set(orderedRequests.map(\.order)).count == orderedRequests.count else {
            throw AttentionStoreError.duplicateAcceptanceOrder
        }
        let currentView = snapshot.inboxView
        let currentViewSlots = currentView.map {
            Self.viewSlots(for: orderedRequests.map { $0.request.key }, in: $0,
                           remoteStates: snapshot.remoteStates)
        } ?? [:]
        let intentsByRequest = Dictionary(grouping: snapshot.intents.values, by: \.requestKey)
        let opensByRequest = Dictionary(grouping: snapshot.pendingMessageOpens, by: \.requestKey)
        let refusedOpensByRequest = Dictionary(grouping: snapshot.failedMessageOpens, by: \.requestKey)
        let repliesByKey = Dictionary(grouping: currentView?.replies ?? [], by: \.key)
        // Only the current presentation is kept: one for a chosen revision or
        // document selector is always built afresh.
        let keepsPresented = selectors == nil && revisions == nil
        var keptPresented: [RequestKey: PresentedRequestMemo.Kept] = [:]
        if keepsPresented { keptPresented.reserveCapacity(orderedRequests.count) }
        var unprojectable: [RequestKey] = []
        let requests = try orderedRequests.map { item in
            let key = item.request.key
            let session = snapshot.fixtureSessions[item.request.key]
            let thread = snapshot.conversationThreads[item.request.key]
            let viewSlot = currentViewSlots[item.request.key]
            let replies = repliesByKey[key] ?? []
            let inputs = keepsPresented ? PresentedRequestMemo.Inputs(
                request: item.request, order: item.order, session: session, thread: thread,
                intents: intentsByRequest[key] ?? [], draft: snapshot.drafts[key],
                rules: snapshot.answerScreenRules, remote: snapshot.remoteStates[key],
                viewEntry: viewSlot?.entry, viewEntryIsInherited: viewSlot?.isInherited ?? false,
                inboxStateIsCurrent: snapshot.inboxCurrentKeys.map { $0.contains(key) } ?? true,
                opens: opensByRequest[key] ?? [], refusedOpens: refusedOpensByRequest[key] ?? [],
                replies: replies) : nil
            if let inputs, let kept = presented.kept(key, inputs: inputs) {
                keptPresented[key] = kept
                if kept.isUnprojectable { unprojectable.append(key) }
                return kept.request
            }
            var isUnprojectable = false
            let deliveredFiles = thread?.answerScreenFiles ?? []
            let deliveredFileNames = Set(deliveredFiles.map(\.name))
            let conversationRevision = thread?.currentRevision ?? 1
            let presentedRevision = selectors?[item.request.key]?.requestRevision ??
                revisions?[item.request.key] ?? conversationRevision
            let matchesCurrentRevision: (Submission) -> Bool = { candidate in
                guard candidate.requestKey == item.request.key else { return false }
                return (candidate.requestRevision ?? 1) == conversationRevision
            }
            let requestIntents = intentsByRequest[item.request.key] ?? []
            let currentIntents = requestIntents.filter(matchesCurrentRevision)
            let projectedRequest: StoredRequest
            if let payload = thread?.revisions[presentedRevision] {
                projectedRequest = StoredRequest(key: item.request.key, originalPayload: payload)
                    .assigningAcceptanceOrder(item.order).assigningVia(item.request.via)
            } else {
                projectedRequest = item.request
            }
            let currentRevisionRequest: StoredRequest
            if let payload = thread?.revisions[conversationRevision] {
                currentRevisionRequest = StoredRequest(key: item.request.key, originalPayload: payload)
                    .assigningAcceptanceOrder(item.order).assigningVia(item.request.via)
            } else {
                currentRevisionRequest = item.request
            }
            let inboxViewEntry: InboxViewEntry? = if let viewSlot, viewSlot.isInherited {
                InboxViewEntry(key: item.request.key,
                               priority: viewSlot.entry.priority,
                               score: viewSlot.entry.score,
                               thread: viewSlot.entry.thread,
                               dueAtMilliseconds: currentRevisionRequest.byWhenMilliseconds)
            } else {
                viewSlot?.entry
            }
            let currentDraft: RequestDraft
            if presentedRevision == conversationRevision {
                currentDraft = snapshot.drafts[item.request.key] ??
                    thread?.answerDrafts?[presentedRevision] ??
                    RequestDraft(interface: contents.interface(of: projectedRequest,
                                                                 deliveredFileNames: deliveredFileNames,
                                                                 rules: snapshot.answerScreenRules))
            } else {
                currentDraft = thread?.answerDrafts?[presentedRevision] ??
                    RequestDraft(interface: contents.interface(of: projectedRequest,
                                                                 deliveredFileNames: deliveredFileNames,
                                                                 rules: snapshot.answerScreenRules))
            }
            let hasUnsupportedNoComment = currentIntents.contains { candidate in
                guard candidate.isNoComment else { return false }
                if case .unsupported = candidate.disposition { return true }
                return false
            }
            let hasFailedAnswer = currentIntents.contains { candidate in
                switch candidate.disposition {
                case .failed, .staleRevision: true
                default: false
                }
            }
            let submission = currentIntents.first { candidate in
                if candidate.isNoComment, case .unsupported = candidate.disposition { return false }
                return switch candidate.disposition {
                case .failed, .staleRevision: false
                default: true
                }
            }
                ?? session?.lifecycle.submissionValue.flatMap { value in
                    matchesCurrentRevision(value) ? value : nil
                }
            let failedSubmission = submission != nil ? nil : currentIntents.filter { candidate in
                switch candidate.disposition {
                case .failed: true
                case .unsupported: candidate.isNoComment
                default: false
                }
            }.max { ($0.submittedAt ?? .distantPast) < ($1.submittedAt ?? .distantPast) }
            // A newer saved attempt supersedes the earlier unsupported result
            // while its own delivery outcome is pending.
            let noCommentUnavailable = hasUnsupportedNoComment && submission == nil
            let answerNotDelivered = hasFailedAnswer && submission == nil && !noCommentUnavailable &&
                snapshot.remoteStates[item.request.key]?.isTerminal != true
            let staleAnswerRevision = requestIntents.compactMap { candidate -> StaleAnswerRevision? in
                guard case let .staleRevision(currentRevision) = candidate.disposition,
                      conversationRevision >= currentRevision else { return nil }
                let submittedRevision = candidate.requestRevision ?? 1
                return StaleAnswerRevision(operationID: candidate.operationID,
                                           submittedRevision: submittedRevision,
                                           currentRevision: currentRevision)
            }.sorted { $0.currentRevision < $1.currentRevision }.last
            let agentExitRefusal = requestIntents.first { $0.refusedByAgentExit == true }
            let request = try present(projectedRequest,
                        acceptanceOrder: item.order,
                        draft: currentDraft,
                        deliveredFiles: deliveredFiles,
                        rules: snapshot.answerScreenRules,
                        session: session,
                        remote: snapshot.remoteStates[item.request.key],
                        submission: submission,
                        agentExitRefusal: agentExitRefusal,
                        failedSubmission: failedSubmission,
                        selector: selectors?[item.request.key],
                        requestRevision: presentedRevision,
                        staleAnswerRevision: staleAnswerRevision,
                        noCommentUnavailable: noCommentUnavailable,
                        answerNotDelivered: answerNotDelivered,
                        inboxStateIsCurrent: snapshot.inboxCurrentKeys.map {
                            $0.contains(item.request.key)
                        } ?? true,
                        supersedesMessageIDs: item.request.supersedesMessageIDs,
                        supersededByMessageKeys: snapshot.remoteStates[item.request.key]?.supersededByMessageKeys ?? [],
                        currentRevisionByWhenMilliseconds: currentRevisionRequest.byWhenMilliseconds,
                        defaultAnswerAction: presentedRevision == conversationRevision
                            ? Self.defaultAnswerAction(for: snapshot.remoteStates[item.request.key]?.accountAnswerOutcome,
                                interface: contents.interface(of: currentRevisionRequest,
                                                                deliveredFileNames: deliveredFileNames,
                                                                rules: snapshot.answerScreenRules))
                            : nil,
                        inboxViewEntry: inboxViewEntry,
                        usesSharedSeenFlag: thread?.shared.map { $0.answerPolicy == nil } == true,
                        itemOpenPending: opensByRequest[item.request.key]?.contains {
                            $0.requestRevision == presentedRevision ||
                                (presentedRevision == conversationRevision && contents.progress(of: currentRevisionRequest) != nil)
                        } == true,
                        itemOpenFailed: refusedOpensByRequest[item.request.key]?.contains {
                            $0.requestRevision == presentedRevision
                        } == true,
                        inboxReplyPriorities: Self.replyPriorities(in: replies),
                        inboxReplyScores: Self.replyScores(in: replies),
                        onUnprojectableScene: {
                            unprojectable.append(item.request.key)
                            isUnprojectable = true
                        })
            if let inputs {
                keptPresented[key] = PresentedRequestMemo.Kept(inputs: inputs, request: request,
                                                               isUnprojectable: isUnprojectable)
            }
            return request
        }
        if keepsPresented {
            presented.keep(keptPresented)
            contents.keepOnly(requests.map(\.key))
        }
        let displayRequests = requests.indices.sorted { leftIndex, rightIndex in
            let left = requests[leftIndex]
            let right = requests[rightIndex]
            if left.inboxStateIsCurrent != right.inboxStateIsCurrent {
                return left.inboxStateIsCurrent
            }
            if left.isResolved != right.isResolved { return !left.isResolved }
            if left.acceptanceOrder != right.acceptanceOrder {
                return left.acceptanceOrder > right.acceptanceOrder
            }
            if left.key.senderID.rawValue != right.key.senderID.rawValue {
                return left.key.senderID.rawValue < right.key.senderID.rawValue
            }
            return left.key.messageID.rawValue < right.key.messageID.rawValue
        }.map { requests[$0] }
        var sourceOrderedRequests: [PresentedRequest]
        if currentView != nil {
            // Each open request's view rank and its place in the display
            // order, read once rather than on every comparison.
            let open = displayRequests.enumerated().filter { !$0.element.isResolved }.map {
                (request: $0.element, viewRank: currentViewSlots[$0.element.key]?.rank, localRank: $0.offset)
            }
            sourceOrderedRequests = open.indices.sorted { leftIndex, rightIndex in
                let left = open[leftIndex]
                let right = open[rightIndex]
                switch (left.viewRank, right.viewRank) {
                case let (.some(leftRank), .some(rightRank)) where leftRank != rightRank:
                    return leftRank < rightRank
                case (.some, .none): return true
                case (.none, .some): return false
                default: return left.localRank < right.localRank
                }
            }.map { open[$0].request }
            sourceOrderedRequests += displayRequests.filter(\.isResolved)
        } else {
            sourceOrderedRequests = displayRequests
        }
        return PresentationSnapshot(revision: snapshot.revision,
                                    cursor: snapshot.cursor,
                                    replayBarrier: snapshot.replayBarrier,
                                    repairIssues: snapshot.repairIssues,
                                    inboxViewBasis: snapshot.inboxView?.basis,
                                    inboxViewListItems: snapshot.inboxView?.listItems,
                                    inboxFreeOrderVersion: snapshot.inboxView?.freeOrderVersion,
                                    requests: sourceOrderedRequests,
                                    unprojectableRequestKeys: unprojectable)
    }

    private static func viewSlots(for keys: [RequestKey],
                                  in view: InboxView,
                                  remoteStates: [RequestKey: RemoteRequestState])
        -> [RequestKey: (rank: Int, entry: InboxViewEntry, isInherited: Bool)] {
        var entriesByKey: [RequestKey: (rank: Int, entry: InboxViewEntry)] = [:]
        for (rank, entry) in view.entries.enumerated() where entriesByKey[entry.key] == nil {
            entriesByKey[entry.key] = (rank, entry)
        }
        func resolve(_ candidate: RequestKey, visited: Set<RequestKey>)
            -> (rank: Int, entry: InboxViewEntry)? {
            if let direct = entriesByKey[candidate] { return direct }
            guard !visited.contains(candidate),
                  let target = remoteStates[candidate]?.supersedesOriginTarget else { return nil }
            return resolve(target, visited: visited.union([candidate]))
        }
        var result: [RequestKey: (rank: Int, entry: InboxViewEntry, isInherited: Bool)] = [:]
        for key in keys {
            if let slot = resolve(key, visited: []) {
                let inherited = slot.entry.key != key
                let entry = inherited
                    ? InboxViewEntry(key: key, priority: slot.entry.priority,
                                     score: slot.entry.score, thread: slot.entry.thread)
                    : slot.entry
                result[key] = (slot.rank, entry, inherited)
            }
        }
        return result
    }

    /// One message's reply priorities, from its replies in the view's order.
    private static func replyPriorities(in replies: [InboxViewReply]) -> [UInt64: InboxMessagePriority] {
        var priorities: [UInt64: InboxMessagePriority] = [:]
        for reply in replies {
            if let priority = reply.priority { priorities[reply.conversationSequence] = priority }
        }
        return priorities
    }

    private static func replyScores(in replies: [InboxViewReply]) -> [UInt64: Double] {
        var scores: [UInt64: Double] = [:]
        for reply in replies {
            if let score = reply.score { scores[reply.conversationSequence] = score }
        }
        return scores
    }

    private static func defaultAnswerAction(for outcome: AccountAnswerOutcome?,
                                            interface: RequestInterface) -> ProjectedActionReference? {
        guard let outcome, case let .defaultAnswer(optionalValue, _) = outcome,
              let value = optionalValue else { return nil }
        if case .null = value { return nil }
        return firstValueAction(matching: value, in: interface)
    }

    private static func firstValueAction(matching value: JSONValue,
                                         in interface: RequestInterface) -> ProjectedActionReference? {
        switch interface {
        case let .sender(document):
            for input in document.inputs {
                guard case let .response(actions) = input.kind else { continue }
                for action in actions {
                    guard case let .value(actionValue) = action.kind,
                          actionValue.semanticallyEquals(value) else { continue }
                    return ProjectedActionReference(inputID: input.id, actionID: action.id)
                }
            }
        case let .compatibility(form):
            for action in form.actions where action.kind == .value &&
                action.value?.semanticallyEquals(value) == true {
                return ProjectedActionReference(inputID: nil, actionID: action.id)
            }
        case .groups:
            // A grouped answer's value is keyed by group, never one action's value.
            break
        case .unsupported:
            break
        }
        return nil
    }

    private func present(_ request: StoredRequest,
                         acceptanceOrder: UInt64,
                         draft: RequestDraft,
                         deliveredFiles: [ConversationFile],
                         rules: AnswerScreenRules,
                         session: RequestSession?,
                         remote authoritativeRemote: RemoteRequestState?,
                         submission: Submission?,
                         agentExitRefusal: Submission? = nil,
                         failedSubmission: Submission? = nil,
                         selector: BoundDocumentSelector?,
                         requestRevision: UInt64 = 1,
                         staleAnswerRevision: StaleAnswerRevision? = nil,
                         noCommentUnavailable: Bool = false,
                         answerNotDelivered: Bool = false,
                         inboxStateIsCurrent: Bool = true,
                         supersedesMessageIDs: [ExactText] = [],
                         supersededByMessageKeys: [RequestKey] = [],
                         currentRevisionByWhenMilliseconds: Int? = nil,
                         defaultAnswerAction: ProjectedActionReference? = nil,
                         inboxViewEntry: InboxViewEntry? = nil,
                         usesSharedSeenFlag: Bool = false,
                         itemOpenPending: Bool = false,
                         itemOpenFailed: Bool = false,
                         inboxReplyPriorities: [UInt64: InboxMessagePriority] = [:],
                         inboxReplyScores: [UInt64: Double] = [:],
                         onUnprojectableScene: () -> Void = {}) throws -> PresentedRequest {
        let refusal = agentExitRefusal?.v2TerminalRefusal ?? submission?.v2TerminalRefusal
        let refusedByAgentExit = agentExitRefusal != nil
        var remote = authoritativeRemote
        if let refusal, remote?.state == nil {
            var confirmed = remote ?? RemoteRequestState()
            confirmed.state = refusal.terminal
            remote = confirmed
        }
        let status: AppLifecycleStatus
        let receiptFacts: ReceiptPresentationFacts?
        switch session?.lifecycle {
        case .some(.open) where remote?.isTerminal != true:
            status = .open
            receiptFacts = nil
        case .some(.pending(_)):
            status = .pending
            receiptFacts = ReceiptPresentationFacts(evidenceLabel: "Local fixture intent is durable; relay delivery is not claimed.",
                                                    ownOutcome: .unconfirmed,
                                                    originalOperationUncertainty: true)
        case let .some(.terminal(terminal, _)):
            status = AppLifecycleStatus(rawValue: terminal.state.rawValue) ?? .open
            receiptFacts = ReceiptPresentationFacts(evidenceLabel: terminal.evidenceLabel,
                                                    ownOutcome: terminal.ownOutcome,
                                                    originalOperationUncertainty: terminal.ownOutcome == .unconfirmed)
        case .some(.open), .none:
            if let terminal = remote?.state {
                status = AppLifecycleStatus(rawValue: terminal.rawValue) ?? .open
                let hasAcceptedIntent = submission.map { value in
                    if case .accepted = value.disposition { return true }
                    return false
                } ?? false
                let evidenceLabel = terminal == .noComment
                    ? "The sender recorded your No comment answer."
                    : "The server’s request status and your answer’s outcome are shown separately."
                receiptFacts = ReceiptPresentationFacts(
                    evidenceLabel: refusedByAgentExit ? AgentExitRetraction.replyRefusal : refusal?.evidence ?? evidenceLabel,
                    ownOutcome: refusal != nil ? .refused : (hasAcceptedIntent ? .accepted : .unconfirmed),
                    originalOperationUncertainty: refusal == nil && !hasAcceptedIntent)
            } else if let submission {
                let definitivelyUnavailable = submission.disposition == .refusedClosed ||
                    submission.disposition == .refusedNotFound
                status = definitivelyUnavailable ? .open : .pending
                if definitivelyUnavailable {
                    receiptFacts = ReceiptPresentationFacts(evidenceLabel: submission.disposition == .refusedNotFound ?
                                                            "This request is no longer available" : "This request was already closed",
                                                            ownOutcome: .refused,
                                                            originalOperationUncertainty: false)
                } else if case .accepted = submission.disposition {
                    receiptFacts = ReceiptPresentationFacts(evidenceLabel: "The server accepted your answer. The request outcome is still pending.",
                                                            ownOutcome: .accepted,
                                                            originalOperationUncertainty: false)
                } else {
                    receiptFacts = ReceiptPresentationFacts(evidenceLabel: "Submission unconfirmed · saved draft retained",
                                                            ownOutcome: .unconfirmed,
                                                            originalOperationUncertainty: true)
                }
            } else {
                status = .open
                receiptFacts = nil
            }
        }

        let projection: AdmittedRequestProjection
        let hasAccountTerminal = remote?.state != nil
        var ownAnswerWasRefusedByRetraction = refusal == .alreadyRetracted
        if let submission, case .refusedByRetraction = submission.disposition {
            ownAnswerWasRefusedByRetraction = true
        }
        let interface = contents.interface(of: request, deliveredFileNames: Set(deliveredFiles.map(\.name)),
                                             rules: rules)
        switch interface {
        case let .sender(document):
            let scene: SceneNode
            let terminalState: TerminalState?
            let authorizedAnswer: JSONValue?
            if let terminal = session?.lifecycle.terminalValue {
                terminalState = terminal.state
                authorizedAnswer = terminal.authorizedAnswer
                scene = document.terminalScene(state: terminal.state, authorizedAnswer: terminal.authorizedAnswer)
            } else if let remoteState = remote?.state {
                // The legacy answer field and a local receipt can differ by
                // device. Shared terminal details come only from the common
                // account outcome projection below.
                authorizedAnswer = nil
                terminalState = remoteState
                scene = document.terminalScene(state: remoteState, authorizedAnswer: authorizedAnswer)
            } else {
                terminalState = nil
                authorizedAnswer = nil
                scene = document.open
            }
            let admittedScene: ProjectedSceneNode
            if let projected = projectScene(from: scene, document: document, authorizedAnswer: authorizedAnswer) {
                admittedScene = projected
            } else if let terminalState,
                      let neutral = projectScene(from: document.terminalScene(state: terminalState,
                                                                              authorizedAnswer: nil),
                                                  document: document,
                                                  authorizedAnswer: nil) {
                admittedScene = neutral
            } else {
                // Not reachable for a parsed document: result points are
                // accepted only in the answered-with-result scene, which is
                // chosen only when every point resolves. If it ever happens,
                // show this one request as unsupported and report it; a
                // rebuild would bring the same item back.
                onUnprojectableScene()
                var readable: [JSONMember] = []
                if case let .object(members) = request.originalPayload {
                    readable = members.filter { ["title", "body"].contains($0.key.rawValue) }
                }
                return try present(StoredRequest(key: request.key, originalPayload: .object(readable))
                                       .assigningAcceptanceOrder(acceptanceOrder).assigningVia(request.via),
                                   acceptanceOrder: acceptanceOrder, draft: draft, deliveredFiles: [], rules: rules,
                                   session: session, remote: remote, submission: submission,
                                   agentExitRefusal: agentExitRefusal, selector: selector,
                                   requestRevision: requestRevision, inboxStateIsCurrent: inboxStateIsCurrent,
                                   inboxViewEntry: inboxViewEntry, inboxReplyPriorities: inboxReplyPriorities,
                                   inboxReplyScores: inboxReplyScores)
            }
            let inputs = document.inputs.map { input in
                let kind: ProjectedInputKind
                switch input.kind {
                case let .response(actions):
                    kind = .response(actions.map { action in
                        let value: JSONValue?
                        switch action.kind {
                        case let .value(rawValue): value = rawValue
                        case .text: value = nil
                        }
                        return ProjectedAction(id: action.id,
                                               label: action.label,
                                               kind: action.kind.isValue ? .value : .text,
                                               illustrationID: action.illustrationID,
                                               value: value,
                                               style: request.choiceStyles[action.id])
                    })
                case .text:
                    kind = .text
                case let .point(illustrationID):
                    kind = .point(illustrationID: illustrationID)
                }
                return ProjectedInput(id: input.id, label: input.label, kind: kind)
            }
            projection = .sender(AdmittedSenderProjection(scene: admittedScene,
                                                          inputs: inputs,
                                                          illustrations: document.illustrations,
                                                          submissionLabel: document.submissionLabel))
        case let .compatibility(form):
            projection = .compatibility(form.actions.map { action in
                ProjectedAction(id: action.id,
                                label: action.label,
                                kind: action.kind == .value ? .value : .text,
                                value: action.value,
                                style: request.choiceStyles[action.id])
            })
        case let .groups(form):
            projection = .groups(form.groups.map { group in
                ProjectedChoiceGroup(id: group.id, question: group.question,
                                     actions: group.form.actions.map { action in
                    ProjectedAction(id: action.id,
                                    label: action.label,
                                    kind: action.kind == .value ? .value : .text,
                                    value: action.value)
                })
            })
        case let .unsupported(reason):
            projection = .unsupported(reason)
        }

        return PresentedRequest(key: request.key,
                                senderDisplayName: request.senderDisplayName,
                                via: request.via,
                                isProcessNotice: request.isProcessNotice,
                                requestRevision: requestRevision,
                                acceptanceOrder: acceptanceOrder,
                                title: request.originalPayload.uniqueValue(named: "title")?.stringValue,
                                body: request.originalPayload.uniqueValue(named: "body")?.stringValue,
                                createdAt: request.createdAt,
                                originalContentJSON: contents.canonicalJSON(of: request),
                                deliveredFiles: deliveredFiles,
                                selector: selector,
                                draft: draft,
                                submittedAnswer: hasAccountTerminal || (session == nil && status != .pending) ? nil :
                                    submittedAnswer(for: submission, interface: interface),
                                acceptedOwnAnswer: acceptedOwnAnswer(for: submission, interface: interface),
                                failedAnswer: submittedAnswer(for: failedSubmission, interface: interface),
                                ownAnswerWasRefusedByRetraction: ownAnswerWasRefusedByRetraction,
                                agentExitRefusedAnswerText: agentExitRefusal?.typedInputs.compactMap(\.writtenText),
                                lifecycleStatus: status,
                                receiptFacts: hasAccountTerminal && refusal == nil ? nil : receiptFacts,
                                intentReceipt: hasAccountTerminal ? nil : submission.map { receipt($0, context: context) },
                                projection: projection,
                                informationalSeenStatus: informationalSeenStatus(for: request,
                                    status: status, remote: remote, submission: submission,
                                    usesSharedSeenFlag: usesSharedSeenFlag,
                                    itemSeen: inboxViewEntry?.itemSeen, itemOpenPending: itemOpenPending),
                                messageType: request.messageType,
                                messageKind: request.messageKind,
                                messageProgress: contents.progress(of: request),
                                accountAnswerOutcome: remote?.accountAnswerOutcome
                                    ?? session?.lifecycle.terminalValue?.accountAnswerOutcome,
                                defaultAnswerAction: defaultAnswerAction,
                                attentionTier: .middle,
                                fyiInboxEntry: inboxViewEntry,
                                itemOpenPending: itemOpenPending,
                                itemOpenFailed: itemOpenFailed,
                                isAlarm: (status == .open || status == .pending) && request.isAlarm,
                                inboxPriority: status == .open || status == .pending
                                    ? inboxViewEntry?.priority : nil,
                                inboxScore: status == .open || status == .pending
                                    ? inboxViewEntry?.score : nil,
                                inboxThread: status == .open || status == .pending
                                    ? inboxViewEntry?.thread : nil,
                                inboxDueAtMilliseconds: status == .open || status == .pending
                                    ? inboxViewEntry?.dueAtMilliseconds : nil,
                                inboxReason: status == .open || status == .pending
                                    ? inboxViewEntry?.reason : nil,
                                hasInboxViewEntry: (status == .open || status == .pending) &&
                                    inboxViewEntry != nil,
                                inboxReplyPriorities: inboxReplyPriorities,
                                inboxReplyScores: inboxReplyScores,
                                stakeText: request.stakeText,
                                byWhenMilliseconds: currentRevisionByWhenMilliseconds,
                                noCommentUnavailable: hasAccountTerminal ? false : noCommentUnavailable,
                                answerNotDelivered: hasAccountTerminal ? false : answerNotDelivered,
                                staleAnswerRevision: hasAccountTerminal ? nil : staleAnswerRevision,
                                inboxStateIsCurrent: inboxStateIsCurrent,
                                supersedesMessageIDs: supersedesMessageIDs,
                                supersededByMessageKeys: supersededByMessageKeys,
                                choiceNotes: rules.choiceNotes,
                                ui1Selections: rules.ui1Selections,
                                answeredSelections: RequestDraft.answered(selections: remote?.selections,
                                                                          projection: projection))
    }

    private func acceptedOwnAnswer(for submission: Submission?,
                                   interface: RequestInterface) -> RequestDraft? {
        guard let submission, case .accepted = submission.disposition,
              !submission.isNoComment else { return nil }
        return submittedAnswer(for: submission, interface: interface)
    }

    private func submittedAnswer(for submission: Submission?,
                                 interface: RequestInterface) -> RequestDraft? {
        guard let submission else { return nil }
        var answer = RequestDraft(interface: interface)
        if submission.isNoComment {
            answer.noCommentSelected = true
            return answer
        }
        for input in submission.typedInputs {
            switch input {
            case let .responseValue(inputID, actionID):
                answer.inputs[inputID]?.selectedActionID = actionID
            case let .responseNote(inputID, actionID, note):
                answer.inputs[inputID]?.selectedActionID = actionID
                answer.inputs[inputID]?.note = note
            case let .responseText(inputID, actionID, text):
                answer.inputs[inputID]?.selectedActionID = actionID
                answer.inputs[inputID]?.textByActionID[actionID] = text
            case let .text(inputID, text):
                answer.inputs[inputID]?.text = text
            case let .point(inputID, point):
                answer.inputs[inputID]?.point = point
                answer.inputs[inputID]?.horizontalText = ExactText(String(point.x))
                answer.inputs[inputID]?.verticalText = ExactText(String(point.y))
            case let .compatibilityValue(actionID):
                answer.compatibility.selectedActionID = actionID
            case let .compatibilityText(actionID, text):
                answer.compatibility.selectedActionID = actionID
                answer.compatibility.textByActionID[actionID] = text
            case let .compatibilityChoiceNote(actionID, note):
                answer.compatibility.selectedActionID = actionID
                answer.compatibility.textByActionID[actionID] = note
            }
        }
        return answer
    }

    private func informationalSeenStatus(for request: StoredRequest,
                                         status: AppLifecycleStatus,
                                         remote: RemoteRequestState?,
                                         submission: Submission?,
                                         usesSharedSeenFlag: Bool,
                                         itemSeen: Bool?,
                                         itemOpenPending: Bool) -> InformationalSeenStatus? {
        if usesSharedSeenFlag {
            guard request.hasExplicitInformationalSeenAction else { return nil }
            if itemSeen == true { return .confirmed }
            if status == .open { return itemOpenPending ? .pending : .available }
            return .resolvedWithoutSeen
        }
        if remote?.state == .answered,
           remote?.accountAnswerOutcome == .seen {
            return .confirmed
        }
        guard request.hasExplicitInformationalSeenAction else { return nil }
        if submission?.isNoComment == true || submission?.disposition == .refusedClosed ||
            submission?.disposition == .refusedNotFound {
            return .resolvedWithoutSeen
        }
        if status == .open || status == .pending {
            return submission == nil ? .available : .pending
        }
        return .resolvedWithoutSeen
    }

    private func projectScene(from node: SceneNode,
                              document: SenderDocument,
                              authorizedAnswer: JSONValue?) -> ProjectedSceneNode? {
        let kind: ProjectedSceneKind
        switch node.kind {
        case let .stack(axis, children):
            let projected = children.compactMap {
                projectScene(from: $0, document: document, authorizedAnswer: authorizedAnswer)
            }
            guard projected.count == children.count else { return nil }
            kind = .stack(axis, projected)
        case let .grid(columns, children):
            let projected = children.compactMap {
                projectScene(from: $0, document: document, authorizedAnswer: authorizedAnswer)
            }
            guard projected.count == children.count else { return nil }
            kind = .grid(columns: columns, projected)
        case let .text(text, style):
            kind = .text(text, style)
        case let .illustration(id):
            kind = .illustration(id)
        case let .input(id, layout):
            kind = .input(id, layout)
        case let .resultPoint(illustrationID, label, _):
            guard let authorizedAnswer,
                  let point = document.resultPoint(in: node, answer: authorizedAnswer) else { return nil }
            kind = .resultPoint(illustrationID: illustrationID, label: label, point: point)
        }
        return ProjectedSceneNode(id: node.id, kind: kind)
    }
}

private extension PresentationSnapshot {
    func filtering(to key: RequestKey) -> PresentationSnapshot {
        PresentationSnapshot(revision: revision,
                             cursor: cursor,
                             replayBarrier: replayBarrier,
                             repairIssues: repairIssues,
                             inboxViewBasis: inboxViewBasis,
                             inboxViewListItems: inboxViewListItems,
                             inboxFreeOrderVersion: inboxFreeOrderVersion,
                             requests: requests.filter { $0.key == key },
                             unprojectableRequestKeys: unprojectableRequestKeys.filter { $0 == key })
    }
}

private extension FixtureLifecycle {
    var submissionValue: Submission? {
        switch self {
        case .open:
            nil
        case let .pending(submission), let .terminal(_, submission):
            submission
        }
    }

    var terminalValue: FixtureTerminal? {
        if case let .terminal(terminal, _) = self { return terminal }
        return nil
    }
}

private extension SenderActionKind {
    var isValue: Bool {
        if case .value = self { return true }
        return false
    }
}

/// What is read from each request's content, kept while that content (and,
/// for the answer screen, its delivered files and rules) stays the same.
/// Every published change presents every request again; these readings are
/// pure functions of their inputs, so an unchanged request is not read again.
/// Each request's last presentation, reused while everything it is
/// presented from stays the same. A live change then presents only the
/// requests it touched.
final class PresentedRequestMemo: @unchecked Sendable {
    struct Inputs: Equatable {
        let request: StoredRequest
        let order: UInt64
        let session: RequestSession?
        let thread: ConversationThread?
        let intents: [Submission]
        let draft: RequestDraft?
        let rules: AnswerScreenRules
        let remote: RemoteRequestState?
        let viewEntry: InboxViewEntry?
        let viewEntryIsInherited: Bool
        let inboxStateIsCurrent: Bool
        let opens: [PendingMessageOpen]
        let refusedOpens: [PendingMessageOpen]
        let replies: [InboxViewReply]
    }

    final class Kept {
        let inputs: Inputs
        let request: PresentedRequest
        let isUnprojectable: Bool
        init(inputs: Inputs, request: PresentedRequest, isUnprojectable: Bool) {
            self.inputs = inputs
            self.request = request
            self.isUnprojectable = isUnprojectable
        }
    }

    private let lock = NSLock()
    private var kept: [RequestKey: Kept] = [:]

    func kept(_ key: RequestKey, inputs: Inputs) -> Kept? {
        guard let kept = lock.withLock({ kept[key] }), kept.inputs == inputs else { return nil }
        return kept
    }

    /// Replaces the kept presentations with one presentation's, so requests
    /// that have gone are not kept.
    func keep(_ presentations: [RequestKey: Kept]) {
        lock.withLock { kept = presentations }
    }
}

final class RequestContentMemo: @unchecked Sendable {
    private struct Interface {
        let payload: JSONValue
        let deliveredFileNames: Set<ExactText>
        let rules: AnswerScreenRules
        let interface: RequestInterface
    }

    private struct Content {
        let payload: JSONValue
        let canonicalJSON: String
        let progress: MessageProgress?
    }

    private let lock = NSLock()
    private var interfaces: [RequestKey: Interface] = [:]
    private var contents: [RequestKey: Content] = [:]

    func interface(of request: StoredRequest, deliveredFileNames: Set<ExactText>,
                   rules: AnswerScreenRules) -> RequestInterface {
        if let kept = lock.withLock({ interfaces[request.key] }), kept.payload == request.originalPayload,
           kept.deliveredFileNames == deliveredFileNames, kept.rules == rules {
            return kept.interface
        }
        let interface = request.interface(deliveredFileNames: deliveredFileNames, rules: rules)
        lock.withLock {
            interfaces[request.key] = Interface(payload: request.originalPayload,
                                                deliveredFileNames: deliveredFileNames, rules: rules,
                                                interface: interface)
        }
        return interface
    }

    /// Drops readings for requests that have left, once there are more
    /// readings than requests.
    func keepOnly(_ keys: [RequestKey]) {
        lock.withLock {
            guard interfaces.count > keys.count || contents.count > keys.count else { return }
            let current = Set(keys)
            interfaces = interfaces.filter { current.contains($0.key) }
            contents = contents.filter { current.contains($0.key) }
        }
    }

    func canonicalJSON(of request: StoredRequest) -> String { content(of: request).canonicalJSON }

    func progress(of request: StoredRequest) -> MessageProgress? { content(of: request).progress }

    private func content(of request: StoredRequest) -> Content {
        if let kept = lock.withLock({ contents[request.key] }), kept.payload == request.originalPayload {
            return kept
        }
        let content = Content(payload: request.originalPayload, canonicalJSON: request.originalPayload.canonicalJSON,
                              progress: MessageProgress.read(from: request.originalPayload))
        lock.withLock { contents[request.key] = content }
        return content
    }
}
