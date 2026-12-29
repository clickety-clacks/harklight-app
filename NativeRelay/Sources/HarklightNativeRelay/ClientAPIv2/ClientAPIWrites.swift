import AttentionDomain
import Foundation

/// One client API v2 write, ready for the outbox: the target it is ordered
/// on, the Error Log operation name and the frozen request.
public struct ClientAPIWrite: Equatable, Sendable {
    public let target: String
    public let operation: String
    public let write: FrozenWrite
}

/// Builds the v2 write requests from the local records the app already keeps
/// (`docs/client-api-v2.md` §5). Under the v2 model a request key's message id
/// is the item id.
public enum ClientAPIWrites {
    public enum BuildError: Error, Equatable {
        /// The submission has no v2 answer form (for example an empty or mixed
        /// set of inputs that no answer screen produces).
        case unsupportedAnswer
        case missingRequestRevision
    }

    /// The checkmark's flag form: `POST /v2/items/{item_id}/acknowledge`
    /// once Seen is split from Acknowledged, `POST /v2/items/{item_id}/seen`
    /// before. The operation keeps its saved name, `mark_seen`.
    public static func acknowledge(itemID: ExactText, requestRevision: UInt64? = nil,
                                   seenAcknowledgedSplit: Bool) -> ClientAPIWrite {
        let fields = requestRevision.map { [JSONMember("request_revision", number($0))] } ?? []
        return write(itemID, "mark_seen", .post, seenAcknowledgedSplit ? "acknowledge" : "seen", body: .object(fields))
    }

    /// Set person Seen for an exact request revision with a direct, convergent
    /// `POST /v2/items/{item_id}/seen` or `/unseen`.
    public static func viewed(itemID: ExactText, requestRevision: UInt64, seen: Bool = true) -> APIRequest {
        let body = JSONValue.object([JSONMember("request_revision", number(requestRevision))])
        let action = seen ? "seen" : "unseen"
        return APIRequest(method: .post, path: "/v2/items/\(component(itemID))/\(action)", body: Data(body.jsonString.utf8))
    }

    /// Seen (viewed) for a displayed snapshot, once Seen is split:
    /// `POST /v2/items/seen`, one row per item, answered row by row in order.
    public static func viewed(_ items: [(itemID: ExactText, requestRevision: UInt64)]) -> APIRequest {
        let rows: [JSONValue] = items.map { item in
            .object([JSONMember("item_id", .string(item.itemID)),
                     JSONMember("request_revision", number(item.requestRevision))])
        }
        let body = JSONValue.object([JSONMember("items", .array(rows))])
        return APIRequest(method: .post, path: "/v2/items/seen", body: Data(body.jsonString.utf8))
    }

    /// `POST /v2/items/{item_id}/importance-mark`; nil removes the mark.
    public static func importanceMark(itemID: ExactText, requestRevision: UInt64, mark: ImportanceMark?,
                                      context: MessageOpenContext) -> APIRequest {
        let body = JSONValue.object([
            JSONMember("mark", .string(ExactText(mark?.rawValue ?? "none"))),
            JSONMember("request_revision", number(requestRevision)),
            JSONMember("context", context.json)
        ])
        return APIRequest(method: .post, path: "/v2/items/\(component(itemID))/importance-mark",
                          body: Data(body.jsonString.utf8))
    }

    /// `POST /v2/items/{item_id}/opened`: the person opened the message's own view.
    public static func opened(itemID: ExactText, requestRevision: UInt64,
                              context: MessageOpenContext) -> APIRequest {
        let body = JSONValue.object([JSONMember("request_revision", number(requestRevision)),
                                     JSONMember("context", context.json)])
        return APIRequest(method: .post, path: "/v2/items/\(component(itemID))/opened",
                          body: Data(body.jsonString.utf8))
    }

    fileprivate static func number(_ value: UInt64) -> JSONValue {
        .number(JSONNumber(lexeme: String(value)))
    }

    /// Dismiss the exact Progress revision displayed when the person acted.
    public static func dismiss(itemID: ExactText, requestRevision: UInt64) throws -> ClientAPIWrite {
        guard requestRevision > 0 else { throw BuildError.missingRequestRevision }
        return write(itemID, "dismiss_progress", .post, "dismiss", body: .object([
            JSONMember("request_revision", .number(JSONNumber(lexeme: String(requestRevision))))
        ]))
    }

    /// `PUT /v2/items/{item_id}/read-position`.
    public static func readPosition(itemID: ExactText, entryID: ExactText) -> ClientAPIWrite {
        write(itemID, "read_position", .put, "read-position",
              body: .object([JSONMember("entry_id", .string(entryID))]))
    }

    /// `POST /v2/items/{item_id}/replies`: one chat message.
    public static func reply(itemID: ExactText, text: ExactText, fileIDs: [UploadHandle] = []) -> ClientAPIWrite {
        var members = [JSONMember("text", .string(text))]
        if !fileIDs.isEmpty {
            members.append(JSONMember("file_ids", .array(fileIDs.map { .string($0.value) })))
        }
        return write(itemID, "reply", .post, "replies", body: .object(members))
    }

    public static func priorityLevels(_ operation: PendingPriorityLevelsSave) -> ClientAPIWrite? {
        guard let tag = operation.ifMatch, !tag.isEmpty else { return nil }
        let levels: [JSONValue] = operation.levels.map { level in
            .object([
                JSONMember("name", .string(level.name)),
                JSONMember("lower_bound", .number(JSONNumber(lexeme: String(level.lowerBound)))),
                JSONMember("bounce_after_days", level.bounceAfterDays.map {
                    .number(JSONNumber(lexeme: String($0)))
                } ?? .null)
            ])
        }
        let body = JSONValue.object([JSONMember("levels", .array(levels))])
        return ClientAPIWrite(target: "settings", operation: "priority_levels",
            write: FrozenWrite(method: .put, path: "/v2/settings/priority-levels",
                               body: Data(body.jsonString.utf8), ifMatch: tag))
    }

    public static func alerts(_ value: APIAlerts, ifMatch: String) -> ClientAPIWrite {
        let body = JSONValue.object([JSONMember("alerts", .string(ExactText(value.rawValue)))])
        return ClientAPIWrite(target: "settings", operation: "alerts",
            write: FrozenWrite(method: .put, path: "/v2/settings/alerts",
                               body: Data(body.jsonString.utf8), ifMatch: ifMatch))
    }

    /// `POST /v2/items/{item_id}/answer` for an answer the person submitted.
    /// New submissions hold the schema of their bound revision. For older
    /// saves, supply the same revision's `answer_ui` when it is held.
    ///
    /// - No comment sends only `request_revision`.
    /// - A value action, including an FYI's Seen (contract round 10), sends
    ///   `choice` with the action id.
    /// - A listed choice with a note (`features.choice_notes`) sends `choice`
    ///   and `comment`; an empty note sends only `choice`.
    /// - A text action, and the plain reply an unshowable answer screen
    ///   degrades to, sends `comment`.
    /// - An answer made on an `attention-client.ui/1` screen sends its built
    ///   result as `result`, whatever JSON it is, `null` included, and also
    ///   when the screen has no inputs (round 16). The screen's schema
    ///   decides, never the inputs or the value's shape. With
    ///   `ui1Selections` (`features.ui1_selections`) it also sends what the
    ///   person chose as `selections`, notes included; an older Server
    ///   refuses that member, so it is never sent otherwise.
    /// - An answer to a grouped request (`attention-client.choice-groups/1`)
    ///   sends `groups`, one element per question.
    /// - Files attached to the whole answer send their staged upload handles
    ///   as top-level `file_ids`, only when there are any, so an answer
    ///   without files keeps its earlier body.
    public static func answer(_ submission: Submission, answerUI: JSONValue? = nil,
                              ui1Selections: Bool = false,
                              fileIDs: [UploadHandle] = []) throws -> ClientAPIWrite {
        guard let revision = submission.requestRevision, revision >= 1 else {
            throw BuildError.missingRequestRevision
        }
        var members = [JSONMember("request_revision", .number(JSONNumber(lexeme: String(revision))))]
        if !submission.isNoComment {
            members.append(contentsOf: try answerMembers(submission, answerUI: answerUI,
                                                         ui1Selections: ui1Selections))
        }
        if !fileIDs.isEmpty {
            members.append(JSONMember("file_ids", .array(fileIDs.map { .string($0.value) })))
        }
        return write(submission.requestKey.messageID, "answer", .post, "answer", body: .object(members))
    }

    private static func answerMembers(_ submission: Submission, answerUI: JSONValue?,
                                      ui1Selections: Bool) throws -> [JSONMember] {
        let inputs = submission.typedInputs
        if inputs.count == 1, let only = inputs.first {
            switch only {
            case let .compatibilityValue(action):
                return [JSONMember("choice", .string(action))]
            case let .compatibilityText(_, text):
                return [JSONMember("comment", .string(text))]
            case let .compatibilityChoiceNote(action, note):
                // A choice with its note (`features.choice_notes`). The note is
                // sent trimmed; the draft keeps the typed text. A note that is
                // only whitespace is no note: the choice alone.
                var members = [JSONMember("choice", .string(action))]
                let trimmed = note.rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { members.append(JSONMember("comment", .string(ExactText(trimmed)))) }
                return members
            default:
                break
            }
        }
        let schema = submission.answerUISchema ?? answerUI?.uniqueValue(named: "schema")?.stringValue
        if schema == ChoiceGroupsForm.schema {
            return [JSONMember("groups", try groupsValue(inputs))]
        }
        let senderScreen = schema?.rawValue == "attention-client.ui/1"
        let senderInputs = inputs.allSatisfy {
            switch $0 {
            case .responseValue, .responseText, .responseNote, .text, .point: return true
            case .compatibilityValue, .compatibilityText, .compatibilityChoiceNote: return false
            }
        }
        guard senderScreen, senderInputs else { throw BuildError.unsupportedAnswer }
        // Present, so `null` is a structured answer whose value is null.
        var members = [JSONMember("result", submission.answer)]
        if ui1Selections, let selections = UI1Selection.wireValue(for: inputs) {
            members.append(JSONMember("selections", selections))
        }
        return members
    }

    /// A grouped request's answer (`attention-client.choice-groups/1`): one
    /// element per question. A pick sends `choice`, with its note trimmed as
    /// `comment` when it has text; the Other answer sends `comment` alone.
    private static func groupsValue(_ inputs: [TypedInputRecord]) throws -> JSONValue {
        var elements: [JSONValue] = []
        for record in inputs {
            switch record {
            case let .responseValue(group, action):
                elements.append(.object([JSONMember("id", .string(group)), JSONMember("choice", .string(action))]))
            case let .responseNote(group, action, note):
                var members = [JSONMember("id", .string(group)), JSONMember("choice", .string(action))]
                let trimmed = note.rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { members.append(JSONMember("comment", .string(ExactText(trimmed)))) }
                elements.append(.object(members))
            case let .responseText(group, _, text):
                elements.append(.object([JSONMember("id", .string(group)), JSONMember("comment", .string(text))]))
            default:
                throw BuildError.unsupportedAnswer
            }
        }
        guard !elements.isEmpty else { throw BuildError.unsupportedAnswer }
        return .array(elements)
    }

    /// True for an answer that carries a choice with a note: the one an older
    /// Server refuses with `400 invalid_field` and no `field` member.
    public static func isChoiceWithNote(_ write: FrozenWrite) -> Bool {
        guard let body = write.body,
              let members = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return false }
        return members["choice"] != nil && members["comment"] != nil
    }

    /// True for an answer that carries `selections`: the member an older
    /// Server refuses with `400 invalid_field`.
    public static func hasSelections(_ write: FrozenWrite) -> Bool {
        guard let body = write.body,
              let members = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return false }
        return members["selections"] != nil
    }

    private static func write(_ itemID: ExactText, _ operation: String, _ method: APIRequest.Method,
                              _ resource: String, body: JSONValue) -> ClientAPIWrite {
        ClientAPIWrite(target: "item:\(itemID.rawValue)", operation: operation,
                       write: FrozenWrite(method: method, path: "/v2/items/\(component(itemID))/\(resource)",
                                          body: Data(body.jsonString.utf8)))
    }

    /// One percent-encoded path segment; the transport does not encode again.
    static func component(_ id: ExactText) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        return id.rawValue.addingPercentEncoding(withAllowedCharacters: allowed) ?? id.rawValue
    }
}

/// One row's answer to a Seen (viewed) write.
public enum ViewedOutcome: String, Equatable, Sendable {
    /// Committed.
    case seen
    /// That revision was already Seen.
    case alreadySeen = "already_seen"
    /// The Server holds this revision as Unseen.
    case unseen
    /// The item has another current revision; nothing was written.
    case stale
    /// Not an ordinary item this person can read, including shared items.
    case ineligible
    /// Not confirmed. Also any outcome this build does not know.
    case retryable

    /// The Server holds this revision as Seen.
    public var isSeen: Bool { self == .seen || self == .alreadySeen }
}

public struct ViewedResult: Equatable, Sendable {
    public let itemID: ExactText
    public let requestRevision: UInt64
    public let outcome: ViewedOutcome

    public init(itemID: ExactText, requestRevision: UInt64, outcome: ViewedOutcome) {
        self.itemID = itemID
        self.requestRevision = requestRevision
        self.outcome = outcome
    }
}

/// How the person reached a message: its place in the list it was opened
/// from, or what opened it instead.
public enum MessageOpenContext: Equatable, Sendable {
    public enum ListOrder: String, Sendable {
        case priority, posted
    }

    /// `position` is 1-based among the list's messages as shown;
    /// `waitingAbove` counts the waiting messages placed before this one.
    case list(order: ListOrder, position: Int, waitingAbove: Int)
    case notification
    case agent
    case other

    var json: JSONValue {
        func via(_ value: String) -> JSONMember { JSONMember("via", .string(ExactText(value))) }
        switch self {
        case let .list(order, position, waitingAbove):
            return .object([via("list"), JSONMember("order", .string(ExactText(order.rawValue))),
                            JSONMember("position", ClientAPIWrites.number(UInt64(position))),
                            JSONMember("waiting_above", ClientAPIWrites.number(UInt64(waitingAbove)))])
        case .notification: return .object([via("notification")])
        case .agent: return .object([via("agent")])
        case .other: return .object([via("other")])
        }
    }
}
