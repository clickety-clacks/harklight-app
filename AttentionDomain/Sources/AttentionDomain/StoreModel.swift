import Foundation
import os

public enum AttentionTransportMode: String, Codable, Sendable {
    case fixture
    case relay
}

public struct ProfileIdentity: Equatable, Hashable, Codable, Sendable {
    public let trustedRelayAuthority: ExactText
    public let personID: ExactText
    public let deviceID: ExactText

    public init(trustedRelayAuthority: ExactText, personID: ExactText, deviceID: ExactText) {
        self.trustedRelayAuthority = trustedRelayAuthority
        self.personID = personID
        self.deviceID = deviceID
    }
}

public struct ProfileContext: Equatable, Codable, Sendable {
    public let identity: ProfileIdentity
    public let generation: UUID
    public let transportMode: AttentionTransportMode

    public init(identity: ProfileIdentity,
                generation: UUID = UUID(),
                transportMode: AttentionTransportMode) {
        self.identity = identity
        self.generation = generation
        self.transportMode = transportMode
    }
}

public struct CompatibilityDraft: Equatable, Codable, Sendable {
    public var selectedActionID: ExactText?
    public var textByActionID: [ExactText: ExactText]

    public init(selectedActionID: ExactText? = nil,
                textByActionID: [ExactText: ExactText] = [:]) {
        self.selectedActionID = selectedActionID
        self.textByActionID = textByActionID
    }

    public var hasEdits: Bool {
        selectedActionID != nil || textByActionID.values.contains(where: { !$0.rawValue.isEmpty })
    }
}

public struct RequestDraft: Equatable, Codable, Sendable {
    public var inputs: [ExactText: InputDraft]
    public var compatibility: CompatibilityDraft
    public var noCommentSelected: Bool

    private enum CodingKeys: String, CodingKey {
        case inputs, compatibility, noCommentSelected
    }

    public init(inputs: [ExactText: InputDraft],
                compatibility: CompatibilityDraft = CompatibilityDraft(),
                noCommentSelected: Bool = false) {
        self.inputs = inputs
        self.compatibility = compatibility
        self.noCommentSelected = noCommentSelected
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        inputs = try container.decodeIfPresent([ExactText: InputDraft].self, forKey: .inputs) ?? [:]
        compatibility = try container.decodeIfPresent(CompatibilityDraft.self, forKey: .compatibility)
            ?? CompatibilityDraft()
        noCommentSelected = try container.decodeIfPresent(Bool.self, forKey: .noCommentSelected) ?? false
    }

    public init(interface: RequestInterface) {
        switch interface {
        case let .sender(document):
            inputs = Dictionary(uniqueKeysWithValues: document.inputs.map { ($0.id, InputDraft.initial(for: $0)) })
        case let .groups(form):
            // One draft per question, keyed by group id: its pick, its Other
            // text (by the Other action's id) and the pick's note.
            inputs = Dictionary(uniqueKeysWithValues: form.groups.map { ($0.id, InputDraft()) })
        case .compatibility, .unsupported:
            inputs = [:]
        }
        compatibility = CompatibilityDraft()
        noCommentSelected = false
    }

    public var hasEdits: Bool {
        noCommentSelected || compatibility.hasEdits || inputs.values.contains { draft in
            draft.selectedActionID != nil || draft.point != nil ||
                draft.textByActionID.values.contains(where: { !$0.rawValue.isEmpty }) ||
                (draft.text.map { !$0.rawValue.isEmpty } ?? false) ||
                draft.horizontalText != nil || draft.verticalText != nil ||
                (draft.note.map { !$0.rawValue.isEmpty } ?? false)
        }
    }

    public var textContents: [ExactText] {
        var text = Array(compatibility.textByActionID.values)
        for input in inputs.values {
            if let value = input.text { text.append(value) }
            text.append(contentsOf: input.textByActionID.values)
        }
        return text.filter { !$0.rawValue.isEmpty }
    }
}

public struct InputSubmission: Equatable, Codable, Sendable {
    public let inputID: ExactText
    public let actionID: ExactText?
    public let text: ExactText?
    public let point: PointValue?

    public init(inputID: ExactText,
                actionID: ExactText? = nil,
                text: ExactText? = nil,
                point: PointValue? = nil) {
        self.inputID = inputID
        self.actionID = actionID
        self.text = text
        self.point = point
    }
}

public enum TypedSubmission: Equatable, Codable, Sendable {
    case senderInputs([InputSubmission])
    case compatibility(actionID: ExactText, text: ExactText?)
    /// One answer per group of a grouped request: `inputID` is the group id,
    /// `actionID` its pick and `text` the Other answer. Notes travel in the
    /// submission's typed inputs.
    case groups([InputSubmission])
}

/// Distinguishes a deliberate No comment answer from an ordinary answer whose
/// exact JSON value happens to be null or empty.
public enum SubmissionAnswerKind: String, Equatable, Codable, Sendable {
    case answer
    case noComment
}

public enum IntentDisposition: Equatable, Codable, Sendable {
    case pending
    case accepted(sequence: UInt64?)
    case lost
    /// The server explicitly rejected this operation. Stop automatic attempts
    /// but retain its identity and payload for an explicit Retry.
    case failed
    /// The server definitively closed the request. Never resend this operation.
    /// The server supplies the specific final state.
    case refusedClosed
    case refusedNotFound
    /// The server declined the submitted revision and named the current one.
    case staleRevision(currentRevision: UInt64)
    case terminal(state: TerminalState, sequence: UInt64, authorizedAnswer: JSONValue?)
    case refusedByRetraction(retractedAtMilliseconds: UInt64)
    case unsupported
    case repairRequired
}

public enum V2AnswerTerminalRefusal: String, Codable, Sendable {
    case alreadyAnswered
    case alreadyRetracted

    var terminal: TerminalState { self == .alreadyAnswered ? .answered : .cleared }
    var evidence: String {
        switch self {
        case .alreadyAnswered: "This request was already answered."
        case .alreadyRetracted: "The sender retracted this message."
        }
    }
}

public struct Submission: Equatable, Codable, Sendable {
    /// Local durable preparation time, for presentation ordering only.
    /// Nil preserves old receipts without inventing their send time.
    public let submittedAt: Date?
    public let requestRevision: UInt64?
    /// The schema of this answer's bound revision. It stays available after
    /// another revision changes the message's current answer screen.
    public let answerUISchema: ExactText?
    public let requestKey: RequestKey
    public let answer: JSONValue
    /// Missing values decode existing schema-2 answer receipts unchanged.
    public let answerKind: SubmissionAnswerKind?
    public let intentID: UUID
    public let operationID: UUID
    public let operation: JSONValue
    public let typedInputs: [TypedInputRecord]
    public let opaqueDocumentID: ExactText
    public let opaqueSubmissionID: ExactText
    public let descriptorFingerprint: String
    public let contentFingerprint: String
    public var disposition: IntentDisposition
    public internal(set) var v2TerminalRefusal: V2AnswerTerminalRefusal? = nil
    /// Files the person attached to this answer, retained locally until the
    /// answer is sent. Nil for answers without files and for older receipts.
    public internal(set) var files: [ConversationFile]? = nil

    public var isNoComment: Bool { answerKind == .noComment }
    /// The attached files, empty when there are none.
    public var attachedFiles: [ConversationFile] { files ?? [] }

    public var wireFrame: Data {
        Data((operation.jsonString + "\n").utf8)
    }

    public init(requestKey: RequestKey,
                answer: JSONValue,
                answerKind: SubmissionAnswerKind? = nil,
                intentID: UUID,
                operationID: UUID,
                operation: JSONValue,
                typedInputs: [TypedInputRecord] = [],
                opaqueDocumentID: ExactText = ExactText(""),
                opaqueSubmissionID: ExactText = ExactText(""),
                descriptorFingerprint: String,
                contentFingerprint: String,
                disposition: IntentDisposition = .pending,
                requestRevision: UInt64? = nil,
                submittedAt: Date? = nil,
                answerUISchema: ExactText? = nil) {
        self.submittedAt = submittedAt
        self.requestRevision = requestRevision
        self.answerUISchema = answerUISchema
        self.requestKey = requestKey
        self.answer = answer
        self.answerKind = answerKind
        self.intentID = intentID
        self.operationID = operationID
        self.operation = operation
        self.typedInputs = typedInputs
        self.opaqueDocumentID = opaqueDocumentID
        self.opaqueSubmissionID = opaqueSubmissionID
        self.descriptorFingerprint = descriptorFingerprint
        self.contentFingerprint = contentFingerprint
        self.disposition = disposition
    }
}

/// A deliberate message-content open identified by its request revision and
/// operation ID. A permanent refusal leaves the outbox and stays visible
/// until the request revision or Server state supersedes it.
public struct PendingMessageOpen: Equatable, Codable, Identifiable, Sendable {
    public let requestKey: RequestKey
    public let requestRevision: UInt64
    public let operationID: UUID
    // Older clients used this same record for navigation and deliberate Seen.
    // An absent value therefore cannot authorize a write after upgrade.
    let explicitlyMarkedSeen: Bool?
    var checkedRevision: UInt64?
    var checkedMessage: JSONValue?
    var checkedFiles: [APIFileRef]?

    mutating func carriesForward(to thread: ConversationThread) -> Bool {
        guard thread.currentRevision > (checkedRevision ?? requestRevision) else { return true }
        guard let old = checkedMessage, let oldFiles = checkedFiles,
              let currentFiles = thread.currentItemFiles, oldFiles == currentFiles else { return false }
        let current = thread.currentQuestionPayload
        guard let oldContent = Self.withoutProgress(old),
              oldContent == Self.withoutProgress(current) else { return false }
        checkedRevision = thread.currentRevision
        checkedMessage = current
        return true
    }

    private static func withoutProgress(_ message: JSONValue) -> [ExactText: JSONValue]? {
        guard let members = message.objectMembers, message.hasUniqueObjectKeys,
              message.uniqueValue(named: "progress") != nil,
              MessageTypeValue.resolve(MessageTypeValue.declared(in: message), hasProgress: true) == .progress
        else { return nil }
        // Old and negotiated Server views may encode the same Progress with
        // different types. That representation does not invalidate a Seen.
        var content: [ExactText: JSONValue] = Dictionary(uniqueKeysWithValues: members.compactMap { member in
            guard member.key != ExactText("progress"), member.key != ExactText("created_at") else { return nil }
            return (member.key, member.value)
        })
        content[ExactText("message_type")] = .string(ExactText(MessageTypeValue.progress.rawValue))
        return content
    }

    public var id: UUID { operationID }

    public init(requestKey: RequestKey, requestRevision: UInt64, operationID: UUID = UUID()) {
        self.requestKey = requestKey
        self.requestRevision = requestRevision
        self.operationID = operationID
        self.explicitlyMarkedSeen = true
    }
}

public enum OwnOutcome: String, Equatable, Codable, Sendable {
    case accepted
    case refused
    case unconfirmed
    case notApplicable
}

public struct FixtureTerminal: Equatable, Codable, Sendable {
    public let state: TerminalState
    public let evidenceLabel: String
    public let authorizedAnswer: JSONValue?
    public let ownOutcome: OwnOutcome
    /// The person-facing outcome a fixture simulates, where it has one.
    public let accountAnswerOutcome: AccountAnswerOutcome?

    public init(state: TerminalState,
                evidenceLabel: String,
                authorizedAnswer: JSONValue?,
                ownOutcome: OwnOutcome,
                accountAnswerOutcome: AccountAnswerOutcome? = nil) {
        self.state = state
        self.evidenceLabel = evidenceLabel
        self.authorizedAnswer = authorizedAnswer
        self.ownOutcome = ownOutcome
        self.accountAnswerOutcome = accountAnswerOutcome
    }
}

public enum FixtureLifecycle: Equatable, Codable, Sendable {
    case open
    case pending(Submission)
    case terminal(FixtureTerminal, Submission)
}

public struct RequestSession: Equatable, Codable, Sendable {
    public var draft: RequestDraft
    public var lifecycle: FixtureLifecycle

    public init(draft: RequestDraft, lifecycle: FixtureLifecycle = .open) {
        self.draft = draft
        self.lifecycle = lifecycle
    }
}

public enum RemoteDeliveryClassification: String, Equatable, Codable, Sendable {
    case message
    case knock
}

public enum AttentionTier: String, Equatable, Codable, Sendable {
    case top
    case middle
    case low
}

/// Priority assigned by the server's current inbox view. Sender urgency is a
/// separate input and is never part of the client projection.
public enum InboxMessagePriority: String, Equatable, Codable, Sendable {
    case low
    case normal
    case high
    case now
}

/// The message purpose. The presentation model also recognizes stored
/// Progress messages from older senders that included a progress member.
public enum MessageTypeValue: String, Equatable, Sendable {
    case fyi
    case request
    case progress

    static func declared(in message: JSONValue) -> Self? {
        message.uniqueValue(named: "message_type")?.stringValue.flatMap { Self(rawValue: $0.rawValue) }
    }

    /// A `message_type` this build does not know (one added after it).
    static func isUnrecognized(in message: JSONValue) -> Bool {
        guard let declared = message.uniqueValue(named: "message_type")?.stringValue else { return false }
        return Self(rawValue: declared.rawValue) == nil
    }

    static func resolve(_ declared: Self?, hasProgress: Bool) -> Self? {
        hasProgress && declared != .request ? .progress : declared
    }
}

/// A sender-stated message kind, independent of its answer controls and priority.
public enum MessageKindValue: String, Equatable, Sendable {
    case blocker
    case success
}

/// The subset of top-level choice styles that has a stock control treatment.
/// Unknown styles intentionally map to the ordinary presentation.
public enum MessageChoiceStyle: String, Equatable, Codable, Sendable {
    case primary
    case secondary
    case destructive
}

/// One entry from the server's current waiting-message view. Invalid optional
/// entry fields are represented as absent so the rest of the entry survives.
public struct InboxViewEntry: Equatable, Codable, Sendable {
    public let key: RequestKey
    public let priority: InboxMessagePriority?
    public let score: Double?
    public let thread: ExactText?
    public let dueAtMilliseconds: Int?
    public let reason: ExactText?
    public let itemCreatedAtMilliseconds: UInt64?
    /// The item's checkmark (Acknowledged); the name predates the split.
    public let itemSeen: Bool?
    /// The person viewed the item's current revision (Seen). Nil when the
    /// Server has no Seen state, and for shared items, which never have one.
    public let itemViewed: Bool?
    public let progressDismissed: Bool?
    public var progressNextUpdateDueAtMilliseconds: UInt64? = nil
    public var progressUpdatedAtMilliseconds: UInt64? = nil
    public var importanceMark: ImportanceMark? = nil

    public init(key: RequestKey,
                priority: InboxMessagePriority? = nil,
                score: Double? = nil,
                thread: ExactText? = nil,
                dueAtMilliseconds: Int? = nil,
                reason: ExactText? = nil,
                itemCreatedAtMilliseconds: UInt64? = nil, itemSeen: Bool? = nil,
                itemViewed: Bool? = nil,
                progressDismissed: Bool? = nil,
                progressNextUpdateDueAtMilliseconds: UInt64? = nil,
                progressUpdatedAtMilliseconds: UInt64? = nil,
                importanceMark: ImportanceMark? = nil) {
        self.key = key
        self.priority = priority
        self.score = score
        self.thread = thread
        self.dueAtMilliseconds = dueAtMilliseconds
        self.reason = reason
        self.itemCreatedAtMilliseconds = itemCreatedAtMilliseconds
        self.itemSeen = itemSeen
        self.itemViewed = itemViewed
        self.progressDismissed = progressDismissed
        self.progressNextUpdateDueAtMilliseconds = progressNextUpdateDueAtMilliseconds
        self.progressUpdatedAtMilliseconds = progressUpdatedAtMilliseconds
        self.importanceMark = importanceMark
    }
}

/// One reply reference from the server's current view: which conversation
/// event it is and the score applied to it, when one was.
public struct InboxViewReply: Equatable, Codable, Sendable {
    public let key: RequestKey
    public let conversationSequence: UInt64
    public let priority: InboxMessagePriority?
    public let score: Double?

    public init(key: RequestKey, conversationSequence: UInt64, priority: InboxMessagePriority? = nil,
                score: Double? = nil) {
        self.key = key
        self.conversationSequence = conversationSequence
        self.priority = priority
        self.score = score
    }
}

public enum InboxViewListItemKind: String, Equatable, Hashable, Codable, Sendable {
    case message
    case reply
}

public enum InboxViewScoreKind: String, Equatable, Hashable, Codable, Sendable {
    case current
    case historical
}

/// Server-owned placement within one Free view revision, not an arrival rank.
public struct InboxFreeSection: Equatable, Hashable, Codable, Sendable {
    public enum State: String, Codable, Sendable {
        case active, history
    }

    public enum Group: String, Codable, Sendable {
        case common
        case earlierMessages = "earlier_messages"
        case earlierChatReplies = "earlier_chat_replies"
        case earlierChatRepliesUnknown = "earlier_chat_replies_unknown"
    }

    public let state: State
    public let group: Group

    public init(state: State, group: Group) {
        self.state = state
        self.group = group
    }

    fileprivate var position: Int {
        let groupPosition: Int = switch group {
        case .common: 0
        case .earlierMessages: 1
        case .earlierChatReplies: 2
        case .earlierChatRepliesUnknown: 3
        }
        return (state == .active ? 0 : 4) + groupPosition
    }
}

public enum InboxFreeOrder {
    /// Validate the complete projection before using any Free headings. Unknown
    /// or incomplete metadata leaves the compatible mixed references available.
    public static func isSupported(version: Int?, items: [InboxViewListItem]?) -> Bool {
        guard version == 1, let items else { return false }
        // Views ask several times per update about the same list, usually
        // the same storage, which compares at once.
        if let kept = lastCheck.withLock({ $0 }), kept.items == items { return kept.isSupported }
        let supported = check(items)
        lastCheck.withLock { $0 = (items, supported) }
        return supported
    }

    private static let lastCheck = OSAllocatedUnfairLock<(items: [InboxViewListItem], isSupported: Bool)?>(
        initialState: nil)

    private static func check(_ items: [InboxViewListItem]) -> Bool {
        var previousPosition = -1
        for item in items {
            guard let section = item.freeSection,
                  section.position >= previousPosition else { return false }
            switch section.group {
            case .common: break
            case .earlierMessages:
                guard item.kind == .message else { return false }
            case .earlierChatReplies, .earlierChatRepliesUnknown:
                guard item.kind == .reply else { return false }
            }
            previousPosition = section.position
        }
        return true
    }
}

/// One identity in the server-owned mixed order for the normal inbox list.
/// Reply-only fields stay optional so message references remain small and old
/// persisted views can be decoded without a migration.
public struct InboxViewListItem: Equatable, Codable, Sendable {
    public let kind: InboxViewListItemKind
    public let key: RequestKey
    public let conversationSequence: UInt64?
    public let openAtConversationSequence: UInt64?
    public let unseenCount: Int?
    public let score: Double?
    public let scoreKind: InboxViewScoreKind?
    public let freeSection: InboxFreeSection?
    /// The quoted agent reply's original server time, when known.
    public let postedAtMilliseconds: UInt64?
    /// The server reply row’s level, used when there is no usable score.
    public let priority: InboxMessagePriority?

    public init(kind: InboxViewListItemKind,
                key: RequestKey,
                conversationSequence: UInt64? = nil,
                openAtConversationSequence: UInt64? = nil,
                unseenCount: Int? = nil,
                score: Double? = nil,
                scoreKind: InboxViewScoreKind? = nil,
                freeSection: InboxFreeSection? = nil,
                postedAtMilliseconds: UInt64? = nil,
                priority: InboxMessagePriority? = nil) {
        self.kind = kind
        self.key = key
        self.conversationSequence = conversationSequence
        self.openAtConversationSequence = openAtConversationSequence
        self.unseenCount = unseenCount
        self.score = score
        self.scoreKind = scoreKind
        self.freeSection = freeSection
        self.postedAtMilliseconds = postedAtMilliseconds
        self.priority = priority
    }
}

/// The latest fetched server ordering and its opaque revision. It is retained
/// with the account state so a reconnect can send the revision it already holds.
public struct InboxView: Equatable, Codable, Sendable {
    public let revision: ExactText
    public let algorithm: ExactText?
    public let basis: ExactText?
    public let entries: [InboxViewEntry]
    /// Absent on servers that do not report replies; an optional stored field
    /// keeps previously persisted views decodable.
    public let replies: [InboxViewReply]?
    /// Absent on older servers; an empty array is a supported empty projection.
    public let listItems: [InboxViewListItem]?
    public let freeOrderVersion: Int?

    public init(revision: ExactText,
                algorithm: ExactText? = nil,
                basis: ExactText? = nil,
                entries: [InboxViewEntry],
                replies: [InboxViewReply]? = nil,
                listItems: [InboxViewListItem]? = nil,
                freeOrderVersion: Int? = nil) {
        self.revision = revision
        self.algorithm = algorithm
        self.basis = basis
        self.entries = entries
        self.replies = replies
        self.listItems = listItems
        self.freeOrderVersion = freeOrderVersion
    }
}

/// The feed whose cursor orders the latest tier projection for one request.
public enum AttentionTierFeed: String, Equatable, Codable, Sendable {
    case relay
    case conversation
}

/// A terminal answer outcome shared by the account-level lifecycle projection.
/// This is separate from the origin-only legacy answer payload.
public indirect enum AccountAnswerOutcome: Equatable, Codable, Sendable {
    case seen
    case reply(ExactText)
    case noComment
    case defaultAnswer(value: JSONValue?, text: ExactText?)
    /// A value action chosen, shown by its label (client API v2 round 15).
    /// With the person's optional note (`features.choice_notes`); stored state
    /// from before the note decodes with none.
    case choice(id: ExactText, label: ExactText, note: ExactText? = nil)
    /// A UI/1 screen's structured result, any JSON, `null` included
    /// (client API v2 round 16).
    case result(JSONValue)
    /// A grouped request's answer: each question's own answer (a choice with
    /// its optional note, or the Other reply), in the request's group order.
    case groups([AccountGroupAnswerOutcome])
}

public struct AccountGroupAnswerOutcome: Equatable, Codable, Sendable {
    public let id: ExactText
    public let answer: AccountAnswerOutcome

    public init(id: ExactText, answer: AccountAnswerOutcome) {
        self.id = id
        self.answer = answer
    }
}

public struct RemoteRequestState: Equatable, Codable, Sendable {
    public var state: TerminalState?
    public var authorizedOriginAnswer: JSONValue?
    public var accountAnswerOutcome: AccountAnswerOutcome?
    public var classification: RemoteDeliveryClassification?
    public var eventSequence: UInt64?
    /// Optional fields keep existing schema-2 account state readable.
    public var attentionTier: AttentionTier?
    public var attentionTierSequence: UInt64?
    public var attentionTierFeed: AttentionTierFeed?
    public var attentionTierOrigin: ExactText?
    /// The immediately superseded row whose held view slot this message takes.
    /// Optional so existing account state remains readable.
    public var supersedesOriginTarget: RequestKey?
    /// Accepted messages that replaced this message. Optional so existing
    /// schema-2 account state remains readable.
    public var supersededByMessageKeys: [RequestKey]?
    /// What the person chose on a UI/1 answer, as the terminal serves it
    /// (`features.ui1_selections`). Nil when it served none.
    public var selections: [UI1Selection]?
    /// Files attached to the terminal's answer, as the terminal serves them.
    /// Nil when it served none; optional so saved account state stays readable.
    public var answerFiles: [APIFileRef]?

    public init(state: TerminalState? = nil,
                authorizedOriginAnswer: JSONValue? = nil,
                accountAnswerOutcome: AccountAnswerOutcome? = nil,
                classification: RemoteDeliveryClassification? = nil,
                eventSequence: UInt64? = nil,
                attentionTier: AttentionTier? = nil,
                attentionTierSequence: UInt64? = nil,
                attentionTierFeed: AttentionTierFeed? = nil,
                attentionTierOrigin: ExactText? = nil,
                supersedesOriginTarget: RequestKey? = nil,
                supersededByMessageKeys: [RequestKey]? = nil,
                selections: [UI1Selection]? = nil,
                answerFiles: [APIFileRef]? = nil) {
        self.selections = selections
        self.answerFiles = answerFiles
        self.state = state
        self.authorizedOriginAnswer = authorizedOriginAnswer
        self.accountAnswerOutcome = accountAnswerOutcome
        self.classification = classification
        self.eventSequence = eventSequence
        self.attentionTier = attentionTier
        self.attentionTierSequence = attentionTierSequence
        self.attentionTierFeed = attentionTierFeed
        self.attentionTierOrigin = attentionTierOrigin
        self.supersedesOriginTarget = supersedesOriginTarget
        self.supersededByMessageKeys = supersededByMessageKeys
    }

    public var isTerminal: Bool { state != nil }
}

public struct StoredRequest: Equatable, Codable, Sendable {
    public let key: RequestKey
    public let originalPayload: JSONValue
    /// Native durable order assigned when C first accepts this item.
    public let acceptanceOrder: UInt64?
    /// The proven connection the message came through (`Item.via`); absent
    /// from older Servers and caches.
    public var via: APIVia? = nil

    public init(key: RequestKey, originalPayload: JSONValue) {
        self.key = key
        self.originalPayload = originalPayload
        self.acceptanceOrder = nil
    }

    public var isProcessNotice: Bool {
        originalPayload.uniqueValue(named: "sender_kind")?.stringValue == ExactText("process")
    }

    /// Optional sender-chosen display text. It never supplies request identity.
    public var senderDisplayName: ExactText? {
        originalPayload.uniqueValue(named: "display_name")?.stringValue
    }

    /// Explicit top-level type metadata. Missing, duplicate, or unrecognized
    /// values remain untyped; the answer descriptor is never inspected here.
    public var messageType: MessageTypeValue? {
        MessageTypeValue.declared(in: originalPayload)
    }

    /// Explicit top-level kind metadata. Missing, duplicate, or unrecognized
    /// values are presented with no kind.
    public var messageKind: MessageKindValue? {
        guard let rawValue = originalPayload.uniqueValue(named: "message_kind")?.stringValue?.rawValue else {
            return nil
        }
        return MessageKindValue(rawValue: rawValue)
    }

    /// The server marks Alarm within the retained message. Other values leave
    /// the ordinary priority presentation in place.
    public var isAlarm: Bool {
        originalPayload.uniqueValue(named: "alarm") == .bool(true)
    }

    /// Sender-authored creation time, retained in the original message as Unix
    /// milliseconds. This is display metadata only; inbox order comes from the
    /// server-assigned acceptance order.
    public var createdAt: Date? {
        guard let milliseconds = originalPayload.uniqueValue(named: "created_at")?.integerValue else {
            return nil
        }
        return Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
    }

    /// Optional message fields are read independently. An invalid value does
    /// not affect the admitted request or its answer interface.
    public var stakeText: ExactText? {
        guard let value = originalPayload.uniqueValue(named: "stake")?.stringValue,
              !value.rawValue.isEmpty else { return nil }
        return value
    }

    public var byWhenMilliseconds: Int? {
        originalPayload.uniqueValue(named: "by_when")?.integerValue
    }

    public var choiceStyles: [ExactText: MessageChoiceStyle] {
        guard case .object? = originalPayload.uniqueValue(named: "choice_styles"),
              let members = originalPayload.uniqueValue(named: "choice_styles")?.objectMembers else {
            return [:]
        }
        let grouped = Dictionary(grouping: members, by: \.key)
        var styles: [ExactText: MessageChoiceStyle] = [:]
        for (id, values) in grouped where !id.rawValue.isEmpty && values.count == 1 {
            guard let rawStyle = values[0].value.stringValue,
                  let style = MessageChoiceStyle(rawValue: rawStyle.rawValue) else { continue }
            styles[id] = style
        }
        return styles
    }

    init(key: RequestKey, originalPayload: JSONValue, acceptanceOrder: UInt64) {
        self.key = key
        self.originalPayload = originalPayload
        self.acceptanceOrder = acceptanceOrder
    }

    func assigningAcceptanceOrder(_ acceptanceOrder: UInt64) -> StoredRequest {
        var request = StoredRequest(key: key, originalPayload: originalPayload, acceptanceOrder: acceptanceOrder)
        request.via = via
        return request
    }

    func assigningVia(_ via: APIVia?) -> StoredRequest {
        var request = self
        request.via = via
        return request
    }

    public var answerDescription: JSONValue? {
        let members = originalPayload.objectMembers?.filter { $0.key == ExactText("answer_ui") } ?? []
        return members.count == 1 ? members[0].value : nil
    }

    /// IDs from the original delivery message that this request supersedes.
    /// Malformed fields are absent, and later question revisions never replace
    /// this relationship.
    public var supersedesMessageIDs: [ExactText] {
        guard let values = originalPayload.uniqueValue(named: "supersedes")?.arrayValues else {
            return []
        }
        var seen = Set<ExactText>()
        return values.compactMap(\.stringValue).filter { seen.insert($0).inserted }
    }

    /// This is the one explicit informational convention supported by Spirit
    /// v19. Labels, body text, missing descriptors and unrelated values never
    /// imply that a message can be acknowledged as Seen.
    public var hasExplicitInformationalSeenAction: Bool {
        guard let description = answerDescription,
              description.hasExactlyKeys(["schema", "actions"]),
              description.uniqueValue(named: "schema")?.stringValue?.rawValue == "attention-client.actions/1",
              let actions = description.uniqueValue(named: "actions")?.arrayValues,
              actions.count == 1,
              let action = actions.first,
              action.hasExactlyKeys(["id", "label", "kind", "value"]),
              action.uniqueValue(named: "id")?.stringValue?.rawValue == "seen",
              action.uniqueValue(named: "label")?.stringValue?.rawValue == "Seen",
              action.uniqueValue(named: "kind")?.stringValue?.rawValue == "value",
              let value = action.uniqueValue(named: "value"),
              value.hasExactlyKeys(["acknowledgment"]),
              value.uniqueValue(named: "acknowledgment")?.stringValue?.rawValue == "seen" else {
            return false
        }
        return true
    }

    public var interface: RequestInterface {
        interface(deliveredFileNames: [])
    }

    /// A message type or answer format this build does not know is
    /// unsupported: the message is shown as the update placeholder.
    public func interface(deliveredFileNames: Set<ExactText>,
                          rules: AnswerScreenRules = .today) -> RequestInterface {
        guard !MessageTypeValue.isUnrecognized(in: originalPayload),
              let members = originalPayload.objectMembers?.filter({ $0.key == ExactText("answer_ui") }),
              members.count <= 1 else {
            return .unsupported(.unfamiliar)
        }
        return RequestInterface.recognize(members.first?.value,
                                          deliveredFileNames: deliveredFileNames, rules: rules)
    }
}

public enum RelayEventBody: Equatable, Codable, Sendable {
    case delivery(StoredRequest, RemoteDeliveryClassification)
    case originReference(RequestKey)
    case terminal(RequestKey, TerminalState, JSONValue?)
    case attentionTierChange(RequestKey)
}

public struct RelayEvent: Equatable, Codable, Sendable {
    public let sequence: UInt64
    public let body: RelayEventBody
    public let conversation: RelayConversationMetadata?
    public let origin: ExactText?
    public let accountAnswerOutcome: AccountAnswerOutcome?
    public let attentionTier: AttentionTier
    public let attentionTierWasProvided: Bool

    public init(sequence: UInt64,
                body: RelayEventBody,
                conversation: RelayConversationMetadata? = nil,
                origin: ExactText? = nil,
                accountAnswerOutcome: AccountAnswerOutcome? = nil,
                attentionTier: AttentionTier? = nil) {
        self.sequence = sequence
        self.body = body
        self.conversation = conversation
        self.origin = origin
        self.accountAnswerOutcome = accountAnswerOutcome
        self.attentionTier = attentionTier ?? .middle
        self.attentionTierWasProvided = attentionTier != nil
    }

    private enum CodingKeys: String, CodingKey {
        case sequence, body, conversation, origin, accountAnswerOutcome, attentionTier
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        sequence = try values.decode(UInt64.self, forKey: .sequence)
        body = try values.decode(RelayEventBody.self, forKey: .body)
        conversation = try values.decodeIfPresent(RelayConversationMetadata.self, forKey: .conversation)
        origin = try values.decodeIfPresent(ExactText.self, forKey: .origin)
        accountAnswerOutcome = try values.decodeIfPresent(AccountAnswerOutcome.self, forKey: .accountAnswerOutcome)
        let decodedTier = try values.decodeIfPresent(AttentionTier.self, forKey: .attentionTier)
        attentionTier = decodedTier ?? .middle
        attentionTierWasProvided = decodedTier != nil
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(sequence, forKey: .sequence)
        try values.encode(body, forKey: .body)
        try values.encodeIfPresent(conversation, forKey: .conversation)
        try values.encodeIfPresent(origin, forKey: .origin)
        try values.encodeIfPresent(accountAnswerOutcome, forKey: .accountAnswerOutcome)
        if attentionTierWasProvided {
            try values.encode(attentionTier, forKey: .attentionTier)
        }
    }
}

/// Additive ordinary-stream metadata initializes or closes a conversation without
/// borrowing a conversation sequence number or changing the sender's message JSON.
public struct RelayConversationMetadata: Equatable, Codable, Sendable {
    /// Absent on inbox snapshot terminals, which report a retraction without its conversation join.
    public let revision: UInt64?
    public let sessionHandle: ExactText?
    public let eventID: ExactText?
    public let availability: ConversationAvailability?
    public let listeningSupport: JSONValue?
    public let author: ConversationAuthor?
    public let terminalReason: ExactText?
    public let retractedAtMilliseconds: UInt64?
    public let files: [ConversationFile]?

    public init(revision: UInt64?, sessionHandle: ExactText? = nil, eventID: ExactText? = nil,
                availability: ConversationAvailability? = nil, listeningSupport: JSONValue? = nil,
                author: ConversationAuthor? = nil, files: [ConversationFile]? = nil,
                terminalReason: ExactText? = nil, retractedAtMilliseconds: UInt64? = nil) {
        self.revision = revision
        self.sessionHandle = sessionHandle
        self.eventID = eventID
        self.availability = availability
        self.listeningSupport = listeningSupport
        self.author = author
        self.terminalReason = terminalReason
        self.retractedAtMilliseconds = retractedAtMilliseconds
        self.files = files
    }

}

public enum StoreRepairIssue: Equatable, Codable, Sendable {
    case eventGap(expected: UInt64, received: UInt64)
    case missingOriginContent(sequence: UInt64, requestKey: RequestKey)
}

public struct AttentionStoreSnapshot: Sendable {
    public let revision: UInt64
    public let requests: [RequestKey: StoredRequest]
    public let drafts: [RequestKey: RequestDraft]
    public let intents: [UUID: Submission]
    public let outbox: [Submission]
    public let remoteStates: [RequestKey: RemoteRequestState]
    public let fixtureSessions: [RequestKey: RequestSession]
    public let conversationThreads: [RequestKey: ConversationThread]
    public let cursor: UInt64
    public let replayBarrier: UInt64?
    public let repairIssues: [StoreRepairIssue]
    public let inboxView: InboxView?
    /// `nil` before bounded paging is established; an empty set while a new
    /// candidate is being reconciled; otherwise identities current at H plus
    /// subsequently applied live events and allowed page/receipt projections.
    public let inboxCurrentKeys: Set<RequestKey>?
    public let pendingRelayOverlays: [UInt64: RelayEvent]
    public let inboxReferences: [RequestKey: RemoteRequestState]
    public let pendingMessageOpens: [PendingMessageOpen]
    public let failedMessageOpens: [PendingMessageOpen]
    public let priorityLevels: PriorityLevelsStoreState
    public let answerScreenRules: AnswerScreenRules

    public init(requests: [RequestKey: StoredRequest],
                drafts: [RequestKey: RequestDraft],
                intents: [UUID: Submission],
                outbox: [Submission],
                remoteStates: [RequestKey: RemoteRequestState],
                fixtureSessions: [RequestKey: RequestSession],
                revision: UInt64,
                cursor: UInt64,
                replayBarrier: UInt64?,
                repairIssues: [StoreRepairIssue],
                conversationThreads: [RequestKey: ConversationThread] = [:],
                inboxView: InboxView? = nil,
                inboxCurrentKeys: Set<RequestKey>? = nil,
                pendingRelayOverlays: [UInt64: RelayEvent] = [:],
                inboxReferences: [RequestKey: RemoteRequestState] = [:],
                pendingMessageOpens: [PendingMessageOpen] = [],
                failedMessageOpens: [PendingMessageOpen] = [],
                priorityLevels: PriorityLevelsStoreState = .empty,
                answerScreenRules: AnswerScreenRules = .today) {
        self.conversationThreads = conversationThreads
        self.requests = requests
        self.drafts = drafts
        self.intents = intents
        self.outbox = outbox
        self.remoteStates = remoteStates
        self.fixtureSessions = fixtureSessions
        self.revision = revision
        self.cursor = cursor
        self.replayBarrier = replayBarrier
        self.repairIssues = repairIssues
        self.inboxView = inboxView
        self.inboxCurrentKeys = inboxCurrentKeys
        self.pendingRelayOverlays = pendingRelayOverlays
        self.inboxReferences = inboxReferences
        self.pendingMessageOpens = pendingMessageOpens
        self.failedMessageOpens = failedMessageOpens
        self.priorityLevels = priorityLevels
        self.answerScreenRules = answerScreenRules
    }
}

/// Disposable server projection restored from the launch cache.
public struct CachedAttentionServerState: Sendable {
    public let identity: ProfileIdentity
    public let requests: [RequestKey: StoredRequest]
    public let remoteStates: [RequestKey: RemoteRequestState]
    public let cursor: UInt64
    public let conversationCursor: UInt64
    public let conversations: [RequestKey: ConversationThread]
    public let conversationEvents: [UInt64: ConversationEvent]
    public let inboxView: InboxView?
    public let currentRequestKeys: Set<RequestKey>?
    public let chatReadPositions: [RequestKey: UInt64]?
    public let pendingRelayOverlays: [UInt64: RelayEvent]
    public let inboxReferences: [RequestKey: RemoteRequestState]
    /// The last confirmed Server table; local drafts remain in the pending-action queue.
    public let priorityLevels: [PriorityLevel]?
    public let answerScreenRules: AnswerScreenRules

    public init(identity: ProfileIdentity, requests: [RequestKey: StoredRequest],
                remoteStates: [RequestKey: RemoteRequestState],
                cursor: UInt64,
                conversationCursor: UInt64,
                conversations: [RequestKey: ConversationThread],
                inboxView: InboxView?,
                currentRequestKeys: Set<RequestKey>?,
                chatReadPositions: [RequestKey: UInt64]? = nil,
                pendingRelayOverlays: [UInt64: RelayEvent] = [:],
                inboxReferences: [RequestKey: RemoteRequestState] = [:],
                conversationEvents: [UInt64: ConversationEvent] = [:],
                priorityLevels: [PriorityLevel]? = nil,
                answerScreenRules: AnswerScreenRules = .today) {
        self.identity = identity
        self.requests = requests
        self.remoteStates = remoteStates
        self.cursor = cursor
        self.conversationCursor = conversationCursor
        self.conversations = conversations
        self.conversationEvents = conversationEvents
        self.inboxView = inboxView
        self.currentRequestKeys = currentRequestKeys
        self.chatReadPositions = chatReadPositions
        self.pendingRelayOverlays = pendingRelayOverlays
        self.inboxReferences = inboxReferences
        self.priorityLevels = priorityLevels
        self.answerScreenRules = answerScreenRules
    }
}

public enum AttentionStoreError: Error, Equatable, LocalizedError, Sendable {
    case staleProfile
    case wrongAccount
    case requestMissing
    case selectorExpired
    case invalidDraft
    case invalidSubmission
    case unsupportedInterface
    case requestClosed
    case competingIntent(UUID)
    case intentConflict
    case intentMissing
    case eventGap(expected: UInt64, received: UInt64)
    case missingOriginContent(RequestKey)
    case replayAlreadyActive
    case replayNotActive
    case replayIncomplete(expected: UInt64, actual: UInt64)
    case fixtureOnlyOperation
    case missingAcceptanceOrder
    case duplicateAcceptanceOrder
    case invalidProjection
    case inboxPageConflict
    case inboxStateUnrefreshed
    case persistence(String)

    public var errorDescription: String? {
        switch self {
        case .staleProfile: return "The profile session is stale; refresh the current account context."
        case .wrongAccount: return "The request is outside the current account and device profile."
        case .requestMissing: return "The request is not present in the current account snapshot."
        case .selectorExpired: return "The request presentation selector is stale or belongs to another profile generation."
        case .invalidDraft: return "The draft contains missing, foreign, or malformed typed input state."
        case .invalidSubmission: return "The submission does not match every declared input and selected action."
        case .unsupportedInterface: return "The complete sender interface is not supported."
        case .requestClosed: return "The request is already terminal and cannot accept a new intent."
        case let .competingIntent(id): return "A different durable intent already owns this request: \(id.uuidString)."
        case .intentConflict: return "This intent ID is already bound to different immutable content."
        case .intentMissing: return "No durable intent exists for this ID in the current profile."
        case let .eventGap(expected, received): return "Event replay has a gap: expected sequence \(expected), received \(received)."
        case let .missingOriginContent(key): return "Origin content for \(key.senderID.rawValue)/\(key.messageID.rawValue) is missing; the cursor was not advanced."
        case .replayAlreadyActive: return "A replay barrier is already active."
        case .replayNotActive: return "There is no active replay barrier."
        case let .replayIncomplete(expected, actual): return "Replay cannot publish: barrier \(expected), applied cursor \(actual)."
        case .fixtureOnlyOperation: return "Local examples and signed-in accounts keep separate data."
        case .missingAcceptanceOrder: return "The accepted request is missing its durable native order."
        case .duplicateAcceptanceOrder: return "Accepted requests contain a conflicting durable native order."
        case .invalidProjection: return "The admitted sender scene could not be projected with its authorized evidence."
        case .inboxPageConflict: return "The server’s Inbox order conflicts with the saved messages."
        case .inboxStateUnrefreshed: return "This saved request hasn’t been refreshed from the server."
        case let .persistence(message): return "Durable state could not be committed: \(message)"
        }
    }
}
