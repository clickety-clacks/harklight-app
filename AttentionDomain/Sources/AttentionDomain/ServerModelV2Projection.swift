import Foundation

/// Projects the client API v2 model onto the store's existing server-state
/// shape (`CachedAttentionServerState`), so the app's presentation and UI read
/// v2 data through the same path they use today. Only the sync bookkeeping is
/// replaced; the product content is carried as the server sent it.
///
/// - An item is keyed by its opaque `item_id` (in `RequestKey.messageID`); the
///   sender is display data.
/// - Arrival order (`acceptanceOrder`) is the server's `Item.arrival`, placed
///   above every local number, so the new-messages area orders exactly as
///   today. Items without one (from before free order, drawn as earlier
///   messages) keep the model's durable local number and never count as new.
/// - The inbox view follows `Rank.key` byte-wise, with today's sections from
///   `Rank.section`/`Rank.group` and reply rows from `Chat.reply_rank_key`.
/// - Conversation turns are entries ordered by `Entry.position`, which also
///   serves as each turn's conversation sequence within its item.
public enum ServerModelV2Projection {
    public static func key(for itemID: ExactText, sender: ExactText, identity: ProfileIdentity) -> RequestKey {
        RequestKey(accountScope: identity.personID, senderID: sender, messageID: itemID)
    }

    /// The whole model projected afresh. The live path keeps a
    /// `ServerModelV2Projector`, which gives the same result for the same model
    /// while projecting only what changed since its last publish.
    public static func cachedState(_ model: ServerModelV2, identity: ProfileIdentity,
                                   handoffCaptions: Bool = false,
                                   answerScreenRules: AnswerScreenRules = .today) -> CachedAttentionServerState {
        ServerModelV2Projector().cachedState(model, identity: identity, handoffCaptions: handoffCaptions,
                                             answerScreenRules: answerScreenRules)
    }

    /// Server arrival numbers sit above every local one.
    static let serverArrivalBase: UInt64 = 1 << 40

    static func priority(_ level: String?) -> InboxMessagePriority? {
        level.flatMap(InboxMessagePriority.init(rawValue:))
    }

    // MARK: Terminal and answer

    static func terminalState(_ terminal: APITerminal?) -> TerminalState? {
        guard let terminal else { return nil }
        switch terminal.state {
        case "answered": return terminal.isNoComment ? .noComment : .answered
        case "cleared": return .cleared
        case "expired": return .expired
        case "superseded": return .superseded
        // Shown as retracted on the thread; the answer flow is closed.
        case "retracted": return .cleared
        default: return nil
        }
    }

    public static func answerOutcome(_ answer: APIAnswer?) -> AccountAnswerOutcome? {
        guard let answer else { return nil }
        switch answer.kind {
        // The checkmark's outcome: `acknowledged` once Seen is split.
        case "seen", "acknowledged": return .seen
        case "reply": return .reply(answer.text ?? ExactText(""))
        case "no_comment": return .noComment
        case "default": return .defaultAnswer(value: answer.value, text: answer.text)
        case "choice":
            guard let id = answer.id, let label = answer.label else { return nil }
            return .choice(id: id, label: label, note: answer.note)
        case "result":
            // Chosen by the screen, never by the value's shape; null is a value.
            guard let value = answer.value else { return nil }
            return .result(value)
        case "groups":
            let groups = (answer.groups ?? []).compactMap { group in
                answerOutcome(group.answer).map { AccountGroupAnswerOutcome(id: group.id, answer: $0) }
            }
            return groups.isEmpty ? nil : .groups(groups)
        default: return nil
        }
    }

    // MARK: Conversation

    static func thread(for item: APIItem, key: RequestKey, entries: [APIEntry]) -> ConversationThread {
        var thread = ConversationThread(request: key, sessionHandle: item.itemID,
                                        revision: item.requestRevision, payload: item.message)
        thread.currentItemFiles = item.files
        thread.terminal = terminalState(item.terminal)
        thread.chatNeverCloses = true
        thread.chatClosesAtMilliseconds = item.chat.closesAtMs
        thread.chatClosed = item.chat.closed
        thread.shared = item.shared
        thread.answerSpeaker = item.terminal?.speaker
        if item.shared != nil { thread.sharedUnreadReplies = item.chat.unreadReplies }
        // Round 13: an item sent without a session has no conversation.
        if item.chat.available == false || item.isProcessNotice { thread.hasNoConversation = true }
        if item.chat.available == nil { thread.v2ChatAvailabilityUnconfirmed = true }
        if item.terminal?.state == "retracted" {
            thread.reportedRetractedAtMilliseconds = item.terminal?.atMs
        }
        if let availability = item.availability {
            thread.availability = Self.availability(availability)
        }
        for entry in entries {
            guard let kind = turnKind(entry) else { continue }
            let author: ConversationAuthor = switch entry.author {
            case "person": .person
            case "origin": .origin
            default: .server
            }
            var turn = ConversationTurn(
                id: entry.entryID,
                binding: ConversationBinding(request: key, revision: entry.requestRevision),
                author: author, sessionHandle: item.itemID, text: entry.text ?? ExactText(""),
                inReplyTo: entry.inReplyTo,
                operationID: author == .person && entry.kind == "reply" &&
                    (entry.speaker.map { $0.id == key.accountScope } ?? true)
                    ? entry.clientOperationID.flatMap { UUID(uuidString: $0.rawValue) } : nil,
                files: entry.files.map(file),
                contentRedacted: entry.state == "retracted" || entry.state == "withdrawn" ? true : nil,
                kind: kind, resultStatus: entry.result?.status, conversationSequence: entry.position,
                speaker: entry.speaker, createdAtMilliseconds: entry.atMs)
            turn.via = entry.via
            thread.turns.append(turn)
            if let delivery = entry.delivery, author != .person || turn.isOwnTurn {
                var facts = ConversationTurnFacts(acceptedAtMilliseconds: entry.atMs)
                facts.delivered = delivery.delivered ?? (delivery.acted == true)
                facts.personDelivery = delivery
                // The wire has no handoff timestamp; this is display-only metadata.
                let at = entry.atMs ?? 0
                switch delivery.outcome {
                case "handed":
                    facts.deliveryAck2 = .handed(atMilliseconds: at, rerouted: delivery.rerouted ?? false,
                        acknowledgerSystem: nil, acknowledgerAgent: delivery.agent)
                case "not_handed":
                    facts.deliveryAck2 = .notHanded(atMilliseconds: at, reason: delivery.reason ?? ExactText(""),
                        acknowledgerSystem: nil, acknowledgerAgent: delivery.agent)
                default: break
                }
                for report in delivery.fileUses ?? [] {
                    switch report.transfer {
                    case "transferred": facts.fileTransfers[report.fileID] = .transferred
                    case "not_transferred":
                        facts.fileTransfers[report.fileID] = .notTransferred(reason: report.transferReason ?? ExactText(""))
                    default: break
                    }
                    switch report.use {
                    case "used": facts.fileUses[report.fileID] = .used
                    case "unusable": facts.fileUses[report.fileID] = .unusable(reason: report.useReason)
                    default: break
                    }
                }
                thread.facts[entry.entryID] = facts
            }
        }
        if let read = item.chat.readPosition,
           let position = entries.first(where: { $0.entryID == read })?.position {
            thread.accountReadThroughConversationSequence = position
            if item.shared != nil { thread.sharedReadThroughConversationSequence = position }
        }
        return thread
    }

    /// Replies are chat turns (the person's are discussions); revision entries
    /// mark a new request revision. Lifecycle and availability entries are
    /// carried on the item instead. A kind added after this build is shown as
    /// the update placeholder.
    static func turnKind(_ entry: APIEntry) -> ConversationTurn.Kind? {
        switch entry.kind {
        case "reply": entry.author == "person" ? .discussion : .reply
        case "revision": .revision
        // Today's result status turns (contract round 7).
        case "result": .result
        case "lifecycle", "availability": nil
        default: .unrecognized
        }
    }

    static func availability(_ availability: APIAvailability) -> ConversationAvailability {
        switch availability.state {
        case "listening": .listening
        case "not_listening": .notListening(lastDetachedAt: availability.lastDetachedAtMs.map { ExactText(String($0)) })
        case "gone": .gone
        default: .unsupported(reason: ExactText(availability.state))
        }
    }

    public static func file(_ file: APIFileRef) -> ConversationFile {
        ConversationFile(id: file.fileID.value, name: file.name, byteCount: file.size,
                         sha256: ExactText(file.sha256), content: .v2Download(file.fileID, contentType: file.contentType))
    }

    // MARK: Inbox view

    /// Keep the server-ranked row visible while its conversation entries load.
    static func replyRow(for item: APIItem, key: RequestKey,
                         model: ServerModelV2) -> (sortKey: [UInt8], item: InboxViewListItem)? {
        guard let replyKey = item.chat.replyRankKey,
              let last = item.chat.lastOriginReply else { return nil }
        let entries = model.orderedEntries(of: item.itemID)
        let quote = entries.first { $0.entryID == last && $0.kind == "reply" && $0.author == "origin" }
        let readPosition = item.chat.readPosition.flatMap { read in
            entries.first { $0.entryID == read }?.position
        }
        let unreadReplies = entries.filter {
            $0.kind == "reply" && $0.author == "origin" && $0.position > (readPosition ?? 0)
        }
        let unread = (item.shared == nil ? item.chat.unreadReplies : nil) ?? unreadReplies.count
        let open: APIEntry?
        if unread == 0 {
            open = quote
        } else if quote != nil, unreadReplies.count == unread {
            open = unreadReplies.first
        } else {
            open = nil
        }
        let freeSection = item.chat.replyGroup.flatMap(InboxFreeSection.Group.init(rawValue:)).map { group in
            InboxFreeSection(state: unread > 0 ? .active : .history, group: group)
        }
        return (Array(replyKey.rawValue.utf8),
                InboxViewListItem(kind: .reply, key: key, conversationSequence: quote?.position,
                                  openAtConversationSequence: open?.position, unseenCount: unread,
                                  score: item.chat.replyPriority?.score.flatMap { Double($0.lexeme) },
                                  scoreKind: unread > 0 ? .current : .historical,
                                  freeSection: freeSection,
                                  postedAtMilliseconds: quote?.atMs,
                                  priority: unread > 0 ? Self.priority(item.chat.replyPriority?.level) : nil))
    }
}

/// The one way the v2 model reaches the screen. The answer-screen rules
/// `GET /v2/me` publishes are put in force before the first projection, so no
/// screen is ever judged by today's rules or the built-in limits while a v2
/// model is shown (review L-27).
public final class ServerModelV2Presentation: @unchecked Sendable {
    public enum PresentationError: Error, Equatable {
        /// No `GET /v2/me` has been read on this device yet.
        case rulesNotRead
    }

    private let lock = NSLock()
    private var me: APIMe?
    /// Each publish projects only the items that changed since the last one.
    private let projector = ServerModelV2Projector()

    /// The version this build declares; tests may name a later one.
    private let apiPin: String

    /// `savedMe` is the last `GET /v2/me` kept with the model, so a launch
    /// without a connection shows the saved model under the same rules.
    public init(savedMe: APIMe? = nil, apiPin: String = HarklightAPIVersion.pin) {
        self.apiPin = apiPin
        if let savedMe { apply(savedMe) }
    }

    /// Puts a freshly read `GET /v2/me` in force.
    public func apply(_ me: APIMe) {
        lock.withLock { self.me = me }
    }

    public var answerScreenRules: AnswerScreenRules? { lock.withLock { me.map(AnswerScreenRules.v2) } }
    public var progressDismissalEnabled: Bool { lock.withLock { me?.features["progress_dismissal"] == true } }
    /// The Server offers this account Not pressing, Buried and the open report.
    public var importanceFeedbackEnabled: Bool { lock.withLock { me?.features["importance_feedback"] == true } }
    /// True when this client and the Server speak a version with Seen split
    /// from Acknowledged. Before the first `GET /v2/me`, the baseline.
    public var seenAcknowledgedSplit: Bool {
        lock.withLock { HarklightAPIVersion.includesSeenAcknowledgedSplit(me?.api, pin: apiPin) }
    }
    public var viewedSeenEnabled: Bool {
        lock.withLock {
            me?.features["seen"] == true && HarklightAPIVersion.includesSeenAcknowledgedSplit(me?.api, pin: apiPin)
        }
    }
    public var markUnseenEnabled: Bool {
        lock.withLock {
            me?.features["unseen"] == true && HarklightAPIVersion.includesSeenAcknowledgedSplit(me?.api, pin: apiPin)
        }
    }
    public var hasRules: Bool { lock.withLock { me != nil } }
    public var uploadCap: APIUploadCap? { lock.withLock { me?.uploadCap } }

    public func cachedState(_ model: ServerModelV2, identity: ProfileIdentity) throws -> CachedAttentionServerState {
        guard let me = lock.withLock({ self.me }) else { throw PresentationError.rulesNotRead }
        return projector.cachedState(model, identity: identity,
            handoffCaptions: me.handoffCaptionsEnabled, answerScreenRules: .v2(me))
    }
}
