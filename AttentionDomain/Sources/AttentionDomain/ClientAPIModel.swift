import Foundation

// Resources of the Harklight client API v2 (docs/client-api-v2.md, accepted
// edff7e9, with contract rulings rounds 2-4). Decoded from exact JSON: unknown
// members are ignored, and the sender's message content passes through
// unchanged.

public enum ClientAPIModelError: Error, Equatable {
    case invalid(String)
    case unknownKind(String)
}

/// The identifier on an attached file's FileRef, usable for download.
public struct FileDownloadID: Hashable, Codable, Sendable {
    public let value: ExactText

    public init(_ value: ExactText) { self.value = value }

    // Keep the representation of an already persisted FileRef unchanged.
    public init(from decoder: any Decoder) throws {
        value = try decoder.singleValueContainer().decode(ExactText.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

/// The handle returned for a staged upload, usable for attachment or discard.
public struct UploadHandle: Hashable, Codable, Sendable {
    public let value: ExactText

    fileprivate init(_ value: ExactText) { self.value = value }
}

public struct APIFileCreated: Equatable, Sendable {
    public let handle: UploadHandle
    public let name: ExactText
    public let size: UInt64
    public let sha256: String
}

public struct APIFileRef: Equatable, Codable, Sendable {
    public let fileID: FileDownloadID
    public let name: ExactText
    public let size: UInt64
    public let sha256: String
    public let contentType: String?
}

public struct APIChat: Equatable, Codable, Sendable {
    /// Whether the item has an agent conversation. It does not turn false
    /// when Chat closes; `closed` and `closesAtMs` say that.
    public let available: Bool?
    public let started: Bool
    public let readPosition: ExactText?
    public let lastOriginReply: ExactText?
    /// Server-computed count of agent replies after the read position.
    public let unreadReplies: Int?
    /// The reply row's group in free order. Ranked rows can omit this field.
    public let replyGroup: String?
    /// Where that reply row sorts, in `Rank.key`'s space.
    public let replyRankKey: ExactText?
    /// The reply row's priority: the highest level among its unseen replies,
    /// with the row's score and due time (contract round 7).
    public let replyPriority: APIPriority?
    /// When Chat closes: ten minutes after the item became terminal (Server
    /// 0.2.45). Absent before the item is terminal and from older Servers.
    public var closesAtMs: UInt64? = nil
    /// True once that time has passed or the agent closed Chat.
    public var closed: Bool? = nil
}

/// A priority as the server's view gives it: a level, with an optional score
/// and due time.
public struct APIPriority: Equatable, Codable, Sendable {
    /// now, high, normal or low.
    public let level: String?
    public let score: JSONNumber?
    public let dueAtMs: UInt64?
}

public struct APIAvailability: Equatable, Codable, Sendable {
    /// listening, not_listening, gone or unsupported. Information, never a block.
    public let state: String
    public let lastDetachedAtMs: UInt64?
}

/// The person-facing answer outcome, shown on every client of the person
/// (round 4 item 3). `value` is present only for `default`.
public struct APIAnswer: Equatable, Codable, Sendable {
    /// seen, reply, default, no_comment, choice or result.
    public let kind: String
    public let text: ExactText?
    /// Any JSON. Nil when absent; a present `null` is `.null` (round 16).
    public let value: JSONValue?
    /// For `choice` (round 15): the matched action's id and label.
    public let id: ExactText?
    public let label: ExactText?
    /// For `choice` (`features.choice_notes`): the person's optional note on that choice.
    public let note: ExactText?
    /// For `groups`: one answer per question of a grouped request, in the
    /// item's group order. Nil for every other kind.
    public var groups: [APIGroupAnswer]? = nil
}

/// One question's answer in a `groups` outcome: a `choice` or `reply` answer.
public struct APIGroupAnswer: Equatable, Codable, Sendable {
    public let id: ExactText
    public let answer: APIAnswer
}

public struct APISpeaker: Equatable, Codable, Sendable {
    public let kind: String
    public let id: ExactText
    public let displayName: ExactText
    public let handle: ExactText?
}

public struct APISharedMember: Equatable, Codable, Sendable {
    public let person: APISpeaker
    public let seenRevision: UInt64?
    public let seenAtMs: UInt64?
}

public struct APISharedAnswer: Equatable, Codable, Sendable {
    public let personID: ExactText
    public let terminal: APITerminal
}

public struct APISharedItem: Equatable, Codable, Sendable {
    public let sharedID: ExactText
    public let chatWritable: Bool
    public let canAnswer: Bool
    public let answerPolicy: JSONValue?
    public let members: [APISharedMember]
    public let answers: [APISharedAnswer]
}

public struct APITerminal: Equatable, Codable, Sendable {
    /// answered, cleared, expired, superseded or retracted.
    public let state: String
    public let atMs: UInt64
    /// Answered by any client of this person, not only this device.
    public let byThisPerson: Bool
    public let answer: APIAnswer?

    public let speaker: APISpeaker?
    public let answerID: ExactText?
    /// What the person chose on a UI/1 answer (`features.ui1_selections`).
    public var selections: [UI1Selection]? = nil

    public var isNoComment: Bool { answer?.kind == "no_comment" }
}

public struct APIOriginResult: Equatable, Codable, Sendable {
    public let status: ExactText
    public let resultRef: ExactText?
    public let revision: UInt64
}

public struct APIRank: Equatable, Codable, Sendable {
    /// Sort ascending, byte-wise, for the server's inbox order.
    public let key: ExactText
    public let score: JSONNumber?
    public let dueAtMs: UInt64?
    /// current or resolved; the History heading is drawn for resolved.
    public let section: String?
    /// common or earlier_messages, for current items in free order; common
    /// has no heading.
    public let group: String?
    /// now, high, normal or low (round 15): the urgency the marks are drawn
    /// from in every order. Always present for current items.
    public var level: String? = nil
}

/// What the person said about where a waiting message was placed.
public enum ImportanceMark: String, Codable, Sendable {
    case notPressing = "not_pressing"
    case buried
}

public struct APIItem: Equatable, Codable, Sendable {
    public let itemID: ExactText
    public let rev: UInt64
    public let sender: ExactText
    public let requestRevision: UInt64
    /// The sender's current message content, unchanged.
    public let message: JSONValue
    public var isProcessNotice: Bool {
        message.uniqueValue(named: "sender_kind")?.stringValue == ExactText("process")
    }
    public let files: [APIFileRef]
    /// The checkmark: the person acknowledged the item, and its agent is
    /// told. `acknowledged` once Seen is split
    /// (`HarklightAPIVersion.seenAcknowledgedSplit`), `seen` before.
    public let acknowledged: Bool
    /// The person viewed the item's current request revision (Seen). Nil
    /// from a Server before the split, which has no Seen state, and
    /// in caches saved before it.
    public let viewed: Bool?
    /// Optional for caches saved before Progress dismissal was introduced.
    public let progressDismissed: Bool?
    /// `message` or `knock` when this client is a recipient, not the origin.
    public let recipientAs: String?
    public let chat: APIChat
    public let availability: APIAvailability?
    public let terminal: APITerminal?
    public let result: APIOriginResult?
    public let rank: APIRank
    /// When the item was accepted; display only (contract round 8).
    public let createdAtMs: UInt64?
    /// Today's per-person arrival counter; the new-messages area orders by it.
    /// Absent for items from before free order, which are earlier messages.
    public let arrival: UInt64?
    /// The effective group thread for adjacent inbox items from the same sender.
    public let thread: ExactText?
    public let shared: APISharedItem?
    /// The proven connection the item came through; absent from older Servers.
    public var via: APIVia? = nil
    /// Progress: when the sender expects its next update, and when the Server
    /// accepted the latest one. Absent from Servers without progress_reminders.
    public var nextUpdateDueAtMs: UInt64? = nil
    public var progressUpdatedAtMs: UInt64? = nil
    /// The person's own mark on the message's importance. Absent when unmarked.
    public var importanceMark: ImportanceMark? = nil

    /// Saved models keep the checkmark under `seen`, the name it had before
    /// Seen was split, so caches of either age decode, and so does a model
    /// saved by this build read by an earlier one.
    enum CodingKeys: String, CodingKey {
        case itemID, rev, sender, requestRevision, message, files
        case acknowledged = "seen"
        case viewed
        case progressDismissed, recipientAs, chat, availability, terminal, result, rank, createdAtMs, arrival,
             thread, shared, via, nextUpdateDueAtMs, progressUpdatedAtMs, importanceMark
    }
}

/// The proven connection a message or Chat entry came through. The sender
/// label is only a friendly name the agent picks; this is the identity.
public struct APIVia: Equatable, Codable, Sendable {
    /// device, connector or harklight. Unknown kinds are kept as sent.
    public let kind: String
    /// The connection's current name, shown beside the sender label.
    public let label: ExactText
    /// Opaque, for grouping and debugging; never displayed.
    public let id: ExactText?

    public init(kind: String, label: ExactText, id: ExactText? = nil) {
        self.kind = kind
        self.label = label
        self.id = id
    }

    /// The one rule for a genuine Harklight notice. Only the Server produces
    /// this kind; a sender label never establishes it.
    public var isHarklightNotice: Bool { kind == "harklight" }
}

public struct APIEntryDelivery: Equatable, Codable, Sendable {
    public let delivered: Bool?
    public let acted: Bool?
    /// Unknown outcomes are retained for forward-compatible cached decoding.
    public let outcome: String?
    public let reason: ExactText?
    public let agent: ExactText?
    public let rerouted: Bool?
    public let ack2Expected: Bool?
    public let listenerReceived: Bool?
    public let agentSeen: Bool?
    public let agentActed: Bool?
    public let legacyCaption: Bool?
    public let receiptExpected: Bool?
    /// What the agent reported about each attached file.
    public var fileUses: [APIFileUseReport]? = nil
}

public struct APIFileUseReport: Equatable, Codable, Sendable {
    public let fileID: ExactText
    /// transferred or not_transferred.
    public let transfer: String?
    public let transferReason: ExactText?
    /// used or unusable.
    public let use: String?
    public let useReason: ExactText?
}

public struct APIEntry: Equatable, Codable, Sendable {
    public let entryID: ExactText
    public let speaker: APISpeaker?
    public let sharedEntryID: ExactText?
    public let itemID: ExactText
    public let rev: UInt64
    /// Immutable creation order within the item; entries sort by it.
    public let position: UInt64
    /// reply, lifecycle (a retraction), revision or availability. Answers are
    /// read from Item.terminal, receipts from `delivery`.
    public let kind: String
    /// person, origin or server.
    public let author: String
    /// Absent on entries from before the cut-over; order by `position`.
    public let atMs: UInt64?
    public let requestRevision: UInt64
    public let text: ExactText?
    public let files: [APIFileRef]
    public let inReplyTo: ExactText?
    /// active, withdrawn or retracted; entries are never removed.
    public let state: String?
    public let terminal: APITerminal?
    public let availability: APIAvailability?
    public let delivery: APIEntryDelivery?
    /// For a `result` entry: the origin's result fact (contract round 7).
    public let result: APIOriginResult?
    /// For an agent reply: its priority from the server's view (round 7).
    public let priority: APIPriority?
    /// The proven connection an agent-, connector- or Harklight-authored entry
    /// came through. Person-authored entries and older Servers omit it.
    public var via: APIVia? = nil
    /// Original Idempotency-Key, emitted only for the originating authenticated
    /// client. Older entries and other clients omit it.
    public var clientOperationID: ExactText? = nil
}

public struct APICounts: Equatable, Codable, Sendable {
    public let unresolved: Int
    /// Open items not yet viewed, the Server's icon badge number. Nil from a
    /// Server that does not count it.
    public let unseen: Int?

    public init(unresolved: Int, unseen: Int? = nil) {
        self.unresolved = unresolved
        self.unseen = unseen
    }
}

public enum APIAlerts: String, Sendable {
    case important
    case all
}

/// Settings are kept as the server sent them. Typed projections read the fields they use.
public struct APISettings: Equatable, Codable, Sendable {
    public let rev: UInt64
    public let body: JSONValue
}

public enum APIPushEnvironment: String, Codable, Sendable {
    case production
    case sandbox
}

public struct APIPushStatus: Equatable, Sendable {
    public let state: String
    public let revision: UInt64
    public let environment: APIPushEnvironment?
    public let bindingID: ExactText?
}

/// Notification identity from authenticated GET /v2/me.
public struct APIPushPrincipal: Codable, Equatable, Sendable {
    public let serverID: ExactText
    public let personID: ExactText
    public let deviceID: ExactText?

    public init(serverID: ExactText, personID: ExactText, deviceID: ExactText?) {
        self.serverID = serverID
        self.personID = personID
        self.deviceID = deviceID
    }
}

// MARK: Decoding

fileprivate struct Reader {
    let value: JSONValue
    let context: String

    init(_ value: JSONValue, _ context: String) throws {
        guard case .object = value, value.hasUniqueObjectKeys else {
            throw ClientAPIModelError.invalid(context)
        }
        self.value = value
        self.context = context
    }

    private func member(_ name: String) -> JSONValue? {
        guard let found = value.uniqueValue(named: name), found != .null else { return nil }
        return found
    }

    func string(_ name: String) throws -> ExactText {
        guard let text = member(name)?.stringValue else { throw ClientAPIModelError.invalid("\(context).\(name)") }
        return text
    }

    func optionalString(_ name: String) throws -> ExactText? {
        guard let found = member(name) else { return nil }
        guard let text = found.stringValue else { throw ClientAPIModelError.invalid("\(context).\(name)") }
        return text
    }

    func unsigned(_ name: String) throws -> UInt64 {
        guard let found = try optionalUnsigned(name) else { throw ClientAPIModelError.invalid("\(context).\(name)") }
        return found
    }

    func optionalUnsigned(_ name: String) throws -> UInt64? {
        guard let found = member(name) else { return nil }
        guard let integer = found.integerValue, integer >= 0 else {
            throw ClientAPIModelError.invalid("\(context).\(name)")
        }
        return UInt64(integer)
    }

    func bool(_ name: String) throws -> Bool {
        guard let found = try optionalBool(name) else { throw ClientAPIModelError.invalid("\(context).\(name)") }
        return found
    }

    func optionalBool(_ name: String) throws -> Bool? {
        guard let found = member(name) else { return nil }
        guard case let .bool(flag) = found else { throw ClientAPIModelError.invalid("\(context).\(name)") }
        return flag
    }

    func object(_ name: String) throws -> Reader {
        guard let found = member(name) else { throw ClientAPIModelError.invalid("\(context).\(name)") }
        return try Reader(found, "\(context).\(name)")
    }

    func optionalObject(_ name: String) throws -> Reader? {
        guard let found = member(name) else { return nil }
        return try Reader(found, "\(context).\(name)")
    }

    func raw(_ name: String) -> JSONValue? { member(name) }

    /// A member as sent, `null` included: nil only when it is absent.
    func present(_ name: String) -> JSONValue? { value.uniqueValue(named: name) }

    func array(_ name: String) throws -> [JSONValue] {
        guard let found = member(name) else { return [] }
        guard let values = found.arrayValues else { throw ClientAPIModelError.invalid("\(context).\(name)") }
        return values
    }
}

extension APIFileCreated {
    public init(json: JSONValue) throws {
        let reader = try Reader(json, "file_created")
        handle = try UploadHandle(reader.string("file_id"))
        name = try reader.string("name")
        size = try reader.unsigned("size")
        sha256 = try reader.string("sha256").rawValue
    }
}

extension APIFileRef {
    fileprivate init(_ reader: Reader) throws {
        fileID = try FileDownloadID(reader.string("file_id"))
        name = try reader.string("name")
        size = try reader.unsigned("size")
        sha256 = try reader.string("sha256").rawValue
        contentType = try reader.optionalString("content_type")?.rawValue
    }

    fileprivate static func list(_ values: [JSONValue], _ context: String) throws -> [APIFileRef] {
        try values.map { try APIFileRef(Reader($0, context)) }
    }
}

extension APIPriority {
    fileprivate init(_ reader: Reader) throws {
        level = try reader.optionalString("level")?.rawValue
        if let raw = reader.raw("score") {
            guard case let .number(number) = raw else { throw ClientAPIModelError.invalid("priority.score") }
            score = number
        } else {
            score = nil
        }
        dueAtMs = try reader.optionalUnsigned("due_at_ms")
    }
}

extension APIAvailability {
    fileprivate init(_ reader: Reader) throws {
        state = try reader.string("state").rawValue
        lastDetachedAtMs = try reader.optionalUnsigned("last_detached_at_ms")
    }
}

extension APIAnswer {
    fileprivate init(_ reader: Reader) throws {
        kind = try reader.string("kind").rawValue
        text = try reader.optionalString("text")
        value = reader.present("value")
        id = try reader.optionalString("id")
        label = try reader.optionalString("label")
        // An empty note is no note.
        note = try reader.optionalString("note").flatMap { $0.rawValue.isEmpty ? nil : $0 }
        let groupValues = try reader.array("groups")
        groups = groupValues.isEmpty ? nil : try groupValues.map { value in
            let group = try Reader(value, "answer.groups")
            return APIGroupAnswer(id: try group.string("id"), answer: try APIAnswer(group.object("answer")))
        }
    }
}

extension APISpeaker {
    fileprivate init(_ reader: Reader) throws {
        kind = try reader.string("kind").rawValue
        id = try reader.string("id")
        displayName = try reader.string("display_name")
        handle = try reader.optionalString("handle")
    }
}

extension APISharedItem {
    fileprivate init(_ reader: Reader) throws {
        sharedID = try reader.string("shared_id")
        chatWritable = try reader.bool("chat_writable")
        canAnswer = try reader.bool("can_answer")
        answerPolicy = reader.raw("answer_policy")
        members = try reader.array("members").map { value in
            let member = try Reader(value, "item.shared.members")
            return APISharedMember(person: try APISpeaker(member.object("person")),
                                   seenRevision: try member.optionalUnsigned("seen_revision"),
                                   seenAtMs: try member.optionalUnsigned("seen_at_ms"))
        }
        answers = try reader.array("answers").map { value in
            let answer = try Reader(value, "item.shared.answers")
            return APISharedAnswer(personID: try answer.string("person_id"),
                                   terminal: try APITerminal(answer.object("terminal")))
        }
    }
}

extension APIVia {
    fileprivate init(_ reader: Reader) throws {
        kind = try reader.string("kind").rawValue
        label = try reader.string("label")
        id = try reader.optionalString("id")
    }
}

extension APITerminal {
    fileprivate init(_ reader: Reader) throws {
        state = try reader.string("state").rawValue
        atMs = try reader.unsigned("at_ms")
        byThisPerson = try reader.optionalBool("by_this_person") ?? false
        // The sender's view serves the choice outcome as `outcome`, beside the
        // raw `answer`; a person's view serves it as `answer`.
        answer = try reader.optionalObject("outcome").map(APIAnswer.init)
            ?? reader.optionalObject("answer").map(APIAnswer.init)
        speaker = try reader.optionalObject("speaker").map(APISpeaker.init)
        answerID = try reader.optionalString("answer_id")
        selections = UI1Selection.list(reader.raw("selections"))
    }
}

extension APIItem {
    public init(json: JSONValue) throws {
        let reader = try Reader(json, "item")
        itemID = try reader.string("item_id")
        rev = try reader.unsigned("rev")
        sender = try reader.string("sender")
        requestRevision = try reader.unsigned("request_revision")
        guard let message = reader.raw("message"), case .object = message else {
            throw ClientAPIModelError.invalid("item.message")
        }
        self.message = message
        files = try APIFileRef.list(reader.array("files"), "item.files")
        // The one mapping from the wire to this shape. An item names its own
        // dialect: once Seen is split the checkmark is `acknowledged`
        // and `seen` means viewed; before it the checkmark is `seen` and
        // there is no viewed state.
        if let acknowledged = try reader.optionalBool("acknowledged") {
            self.acknowledged = acknowledged
            viewed = try reader.optionalBool("seen")
        } else {
            acknowledged = try reader.bool("seen")
            viewed = nil
        }
        progressDismissed = try reader.optionalBool("progress_dismissed")
        nextUpdateDueAtMs = try reader.optionalUnsigned("next_update_due_at_ms")
        progressUpdatedAtMs = try reader.optionalUnsigned("progress_updated_at_ms")
        importanceMark = try reader.optionalString("importance_mark")
            .flatMap { ImportanceMark(rawValue: $0.rawValue) }
        recipientAs = try reader.optionalString("as")?.rawValue
        let chat = try reader.object("chat")
        self.chat = APIChat(available: try chat.optionalBool("available"), started: try chat.bool("started"),
                            readPosition: try chat.optionalString("read_position"),
                            lastOriginReply: try chat.optionalString("last_origin_reply"),
                            unreadReplies: try chat.optionalUnsigned("unread_replies").map { Int($0) },
                            replyGroup: try chat.optionalString("reply_group")?.rawValue,
                            replyRankKey: try chat.optionalString("reply_rank_key"),
                            replyPriority: try chat.optionalObject("reply_priority").map(APIPriority.init),
                            closesAtMs: try chat.optionalUnsigned("closes_at_ms"),
                            closed: try chat.optionalBool("closed"))
        availability = try reader.optionalObject("availability").map(APIAvailability.init)
        terminal = try reader.optionalObject("terminal").map(APITerminal.init)
        result = try reader.optionalObject("result").map { result in
            APIOriginResult(status: try result.string("status"), resultRef: try result.optionalString("result_ref"),
                            revision: try result.unsigned("revision"))
        }
        let rank = try reader.object("rank")
        let score: JSONNumber?
        if let raw = rank.raw("score") {
            guard case let .number(number) = raw else { throw ClientAPIModelError.invalid("item.rank.score") }
            score = number
        } else {
            score = nil
        }
        self.rank = APIRank(key: try rank.string("key"), score: score,
                            dueAtMs: try rank.optionalUnsigned("due_at_ms"),
                            section: try rank.optionalString("section")?.rawValue,
                            group: try rank.optionalString("group")?.rawValue,
                            level: try rank.optionalString("level")?.rawValue)
        createdAtMs = try reader.optionalUnsigned("created_at_ms")
        arrival = try reader.optionalUnsigned("arrival")
        thread = try reader.optionalString("thread")
        shared = try reader.optionalObject("shared").map(APISharedItem.init)
        via = try reader.optionalObject("via").map(APIVia.init)
        guard rev >= 1 else { throw ClientAPIModelError.invalid("item.rev") }
    }
}

extension APIEntry {
    public init(json: JSONValue) throws {
        let reader = try Reader(json, "entry")
        entryID = try reader.string("entry_id")
        speaker = try reader.optionalObject("speaker").map(APISpeaker.init)
        sharedEntryID = try reader.optionalString("shared_entry_id")
        itemID = try reader.string("item_id")
        rev = try reader.unsigned("rev")
        position = try reader.unsigned("position")
        kind = try reader.string("kind").rawValue
        author = try reader.string("author").rawValue
        atMs = try reader.optionalUnsigned("at_ms")
        requestRevision = try reader.unsigned("request_revision")
        text = try reader.optionalString("text")
        files = try APIFileRef.list(reader.array("files"), "entry.files")
        inReplyTo = try reader.optionalString("in_reply_to")
        clientOperationID = try reader.optionalString("client_operation_id")
        state = try reader.optionalString("state")?.rawValue
        terminal = try reader.optionalObject("terminal").map(APITerminal.init)
        availability = try reader.optionalObject("availability").map(APIAvailability.init)
        delivery = try reader.optionalObject("delivery").map { delivery in
            var decoded = APIEntryDelivery(delivered: try delivery.optionalBool("delivered"), acted: try delivery.optionalBool("acted"),
                             outcome: try delivery.optionalString("outcome")?.rawValue,
                             reason: try delivery.optionalString("reason"),
                             agent: try delivery.optionalString("agent"),
                             rerouted: try delivery.optionalBool("rerouted"),
                             ack2Expected: try delivery.optionalBool("ack2_expected"),
                             listenerReceived: try delivery.optionalBool("listener_received"),
                             agentSeen: try delivery.optionalBool("agent_seen"),
                             agentActed: try delivery.optionalBool("agent_acted"),
                             legacyCaption: try delivery.optionalBool("legacy_caption"),
                             receiptExpected: delivery.value.uniqueValue(named: "receipt_expected") == .bool(false)
                                 ? false : nil)
            decoded.fileUses = try delivery.array("file_uses").map { json in
                let report = try Reader(json, "entry.delivery.file_uses")
                return APIFileUseReport(fileID: try report.string("file_id"),
                    transfer: try report.optionalString("transfer")?.rawValue,
                    transferReason: try report.optionalString("transfer_reason"),
                    use: try report.optionalString("use")?.rawValue,
                    useReason: try report.optionalString("use_reason"))
            }
            return decoded
        }
        result = try reader.optionalObject("result").map { result in
            APIOriginResult(status: try result.string("status"), resultRef: try result.optionalString("result_ref"),
                            revision: try result.unsigned("revision"))
        }
        priority = try reader.optionalObject("priority").map(APIPriority.init)
        via = try reader.optionalObject("via").map(APIVia.init)
        guard rev >= 1, position >= 1 else { throw ClientAPIModelError.invalid("entry.rev") }
    }
}

extension APICounts {
    public init(json: JSONValue) throws {
        let reader = try Reader(json, "counts")
        let unresolved = try reader.unsigned("unresolved")
        self.unresolved = Int(unresolved)
        unseen = try? Int(reader.unsigned("unseen"))
    }
}

extension APISettings {
    public init(json: JSONValue) throws {
        let reader = try Reader(json, "settings")
        rev = try reader.unsigned("rev")
        body = json
    }

    public var alerts: APIAlerts? {
        body.uniqueValue(named: "alerts")?.stringValue.flatMap { APIAlerts(rawValue: $0.rawValue) }
    }

    /// A malformed or missing table leaves the other settings usable.
    public var priorityLevels: [PriorityLevel]? {
        guard let rows = body.uniqueValue(named: "priority_levels")?.arrayValues else { return nil }
        if rows.isEmpty { return [] }
        var drafts: [PriorityLevelDraftRow] = []
        for row in rows {
            guard row.hasUniqueObjectKeys, let name = row.uniqueValue(named: "name")?.stringValue,
                  case let .number(bound)? = row.uniqueValue(named: "lower_bound"),
                  let bounce = row.uniqueValue(named: "bounce_after_days") else { return nil }
            let days: String
            switch bounce {
            case .null: days = ""
            case let .number(value): days = value.lexeme
            default: return nil
            }
            drafts.append(PriorityLevelDraftRow(name: name.rawValue, lowerBound: bound.lexeme,
                                                bounceAfterDays: days))
        }
        return PriorityLevelsTableValidation.levels(from: drafts)
    }

    public var push: APIPushStatus? {
        guard let push = body.uniqueValue(named: "push") else { return nil }
        return try? APIPushStatus(json: push)
    }
}

extension APIPushStatus {
    fileprivate init(json: JSONValue) throws {
        let reader = try Reader(json, "settings.push")
        state = try reader.string("state").rawValue
        revision = try reader.unsigned("revision")
        bindingID = try reader.optionalString("binding_id")
        if let value = try reader.optionalString("environment") {
            guard let known = APIPushEnvironment(rawValue: value.rawValue) else {
                throw ClientAPIModelError.invalid("settings.push.environment")
            }
            environment = known
        } else {
            environment = nil
        }
    }
}

/// `{rev, items, counts, next_page?}`
/// A resource in a page that could not be read. It is reported and skipped,
/// so one bad item never stops a whole page (or a rebaseline).
public struct APIUnreadableResource: Equatable, Sendable {
    /// The resource's id when even that much could be read.
    public let id: ExactText?

    static func from(_ value: JSONValue, idMember: String) -> Self {
        Self(id: value.uniqueValue(named: idMember)?.stringValue)
    }
}

public struct APIInboxPage: Equatable, Sendable {
    public let position: UInt64
    public let items: [APIItem]
    /// Items in the page that could not be read.
    public let unreadable: [APIUnreadableResource]
    public let counts: APICounts
    public let nextPage: ExactText?
    public let continuation: ExactText?

    public init(json: JSONValue) throws {
        let reader = try Reader(json, "inbox")
        position = try reader.unsigned("rev")
        var items: [APIItem] = []
        var unreadable: [APIUnreadableResource] = []
        for value in try reader.array("items") {
            if let item = try? APIItem(json: value) { items.append(item) }
            else { unreadable.append(.from(value, idMember: "item_id")) }
        }
        self.items = items
        self.unreadable = unreadable
        counts = try APICounts(json: reader.raw("counts") ?? .null)
        nextPage = try reader.optionalString("next_page")
        continuation = try reader.optionalString("continuation")
    }
}

/// `{rev, entries, older}`
public struct APIEntriesPage: Equatable, Sendable {
    public let position: UInt64
    public let entries: [APIEntry]
    /// Entries in the page that could not be read.
    public let unreadable: [APIUnreadableResource]
    public let older: Bool

    public init(json: JSONValue) throws {
        let reader = try Reader(json, "entries")
        position = try reader.unsigned("rev")
        var entries: [APIEntry] = []
        var unreadable: [APIUnreadableResource] = []
        for value in try reader.array("entries") {
            if let entry = try? APIEntry(json: value) { entries.append(entry) }
            else { unreadable.append(.from(value, idMember: "entry_id")) }
        }
        self.entries = entries
        self.unreadable = unreadable
        older = try reader.bool("older")
    }
}

/// `{rev, item?, entry?, settings?}`: what a write changed.
public struct APIWriteResult: Equatable, Sendable {
    public let position: UInt64
    public let item: APIItem?
    public let entry: APIEntry?
    public let settings: APISettings?

    public init(json: JSONValue) throws {
        let reader = try Reader(json, "write")
        position = try reader.unsigned("rev")
        item = try reader.raw("item").map(APIItem.init(json:))
        entry = try reader.raw("entry").map(APIEntry.init(json:))
        settings = try reader.raw("settings").map(APISettings.init(json:))
    }
}

/// `GET /v2/items/{item_id}/revisions/{n}`: `{rev, revision: {request_revision, message, files}}`.
public struct APIRevision: Equatable, Sendable {
    public let position: UInt64
    public let requestRevision: UInt64
    /// That revision's message, unchanged.
    public let message: JSONValue
    public let files: [APIFileRef]

    public init(json: JSONValue) throws {
        let reader = try Reader(json, "revision")
        position = try reader.unsigned("rev")
        let revision = try reader.object("revision")
        requestRevision = try revision.unsigned("request_revision")
        guard let message = revision.raw("message"), case .object = message else {
            throw ClientAPIModelError.invalid("revision.message")
        }
        self.message = message
        files = try APIFileRef.list(revision.array("files"), "revision.files")
    }
}

/// `GET /v2/me`: the principal's facts. Members not used yet are kept raw.
public enum APIUploadCap: Equatable, Sendable {
    case bytes(UInt64)
    case unlimited
}

/// Company-provided display metadata, never a lock or recovery decision.
public struct APICompanySignInContact: Equatable, Codable, Sendable {
    public let name: String?
    public let email: String?

    public init(name: String? = nil, email: String? = nil) {
        func nonblank(_ value: String?) -> String? {
            guard let value else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        self.name = nonblank(name)
        self.email = nonblank(email)
    }
    public var isEmpty: Bool { name == nil && email == nil }
}

public struct APIMe: Equatable, Sendable {
    /// active or paused.
    public let accountState: String?
    /// Authoritative company-source hold; absent means unsupported or unknown.
    public let companyLocked: Bool?
    /// Server-controlled client features still behind a flag at 0.2.
    public let features: [String: Bool]
    /// `limits.answer_ui_limits`, or nil when it is missing or incomplete.
    public let answerUILimits: SenderDocumentLimits?
    /// Nil while the server has not supplied a usable file limit.
    public let uploadCap: APIUploadCap?
    /// `api`: nil from a Server that predates API versions (it speaks the baseline).
    public let api: APIVersionRange?
    public let body: JSONValue

    public var sharedMessagesServerID: ExactText? {
        guard features["shared_messages"] == true,
              let organizationIDs = body.uniqueValue(named: "principal")?
                .uniqueValue(named: "organization_ids")?.arrayValues,
              organizationIDs.contains(where: { $0.stringValue?.rawValue.isEmpty == false }) else { return nil }
        return pushPrincipal?.serverID
    }

    public var minimumIOSAppBuild: Int? { body.uniqueValue(named: "min_ios_app_build")?.integerValue }

    public var handoffCaptionsEnabled: Bool { features["handoff_captions"] == true }

    public var companySignInContact: APICompanySignInContact {
        let value = body.uniqueValue(named: "account")?.uniqueValue(named: "company_sign_in_contact")
        return APICompanySignInContact(name: value?.uniqueValue(named: "name")?.stringValue?.rawValue,
                                       email: value?.uniqueValue(named: "email")?.stringValue?.rawValue)
    }

    public func companySignInContact(for identity: ProfileIdentity,
                                     expectedServerID: ExactText? = nil) -> APICompanySignInContact? {
        matchesEnrollment(identity, expectedServerID: expectedServerID) ? companySignInContact : nil
    }

    public var pushPrincipal: APIPushPrincipal? {
        guard let server = body.uniqueValue(named: "server")?.uniqueValue(named: "id")?.stringValue,
              let principal = body.uniqueValue(named: "principal"),
              let person = principal.uniqueValue(named: "person_id")?.stringValue,
              !server.rawValue.isEmpty, !person.rawValue.isEmpty else { return nil }
        return APIPushPrincipal(serverID: server, personID: person,
                                deviceID: principal.uniqueValue(named: "device_id")?.stringValue)
    }

    public func matchesEnrollment(_ identity: ProfileIdentity, expectedServerID: ExactText? = nil) -> Bool {
        guard let principal = pushPrincipal else { return false }
        return principal.personID == identity.personID && principal.deviceID == identity.deviceID &&
            (expectedServerID == nil || principal.serverID == expectedServerID)
    }

    public func companyLock(for identity: ProfileIdentity, expectedServerID: ExactText? = nil) -> Bool? {
        matchesEnrollment(identity, expectedServerID: expectedServerID) ? companyLocked : nil
    }

    /// Nil means this read does not change a previously known visibility decision.
    public func companyMessageVisibilityHidden(for identity: ProfileIdentity,
                                               expectedServerID: ExactText? = nil) -> Bool? {
        guard matchesEnrollment(identity, expectedServerID: expectedServerID) else { return nil }
        if companyLocked == true { return true }
        return accountState == "active" ? false : nil
    }

    public init(json: JSONValue) throws {
        let reader = try Reader(json, "me")
        let account = try reader.optionalObject("account")
        accountState = try account?.optionalString("state")?.rawValue
        companyLocked = try account?.optionalBool("company_locked")
        var features: [String: Bool] = [:]
        if let raw = reader.raw("features"), case let .object(members) = raw {
            for member in members { if case let .bool(on) = member.value { features[member.key.rawValue] = on } }
        }
        self.features = features
        answerUILimits = reader.raw("limits")?.uniqueValue(named: "answer_ui_limits")
            .flatMap(SenderDocumentLimits.init(answerUILimits:))
        let cap = reader.raw("limits")?.uniqueValue(named: "upload_cap_bytes_per_file")
        if cap == .string(ExactText("none")) {
            uploadCap = .unlimited
        } else if let bytes = cap?.integerValue, bytes >= 0 {
            uploadCap = .bytes(UInt64(bytes))
        } else {
            uploadCap = nil
        }
        let rawAPI = reader.raw("api")
        api = rawAPI?.uniqueValue(named: "version")?.stringValue.map { version in
            APIVersionRange(version: version.rawValue,
                            oldest: rawAPI?.uniqueValue(named: "oldest")?.stringValue?.rawValue,
                            newest: rawAPI?.uniqueValue(named: "newest")?.stringValue?.rawValue)
        }
        body = json
    }
}
