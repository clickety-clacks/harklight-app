import Foundation

/// Keeps the last projection of the v2 model and, on the next publish,
/// projects again only the items whose content changed. A live change
/// touches one item, so a large inbox is not rebuilt on every change.
///
/// The result is always the same as projecting the whole model afresh
/// (`ServerModelV2Projection.cachedState` is a fresh projector):
/// - An item is projected again when its item, its held entries or its
///   local arrival number differ from the last publish.
/// - The server order is kept while no item's `rank.key` changed; an added
///   or re-ranked item is moved into place, and many at once re-sort.
/// - The inbox rows follow the kept order. They are rebuilt only when the
///   order or a row's sort key changed; otherwise changed rows are replaced
///   where they stand.
public final class ServerModelV2Projector: @unchecked Sendable {
    /// What every item's projection depends on besides its own content.
    private struct Basis: Equatable {
        let identity: ProfileIdentity
        let handoffCaptions: Bool
    }

    /// One item's projection and the content it was projected from. A class,
    /// so looking one up while checking every item for changes copies nothing.
    private final class Part {
        let item: APIItem
        let entries: [ExactText: APIEntry]?
        let localArrival: UInt64?
        let captionRefreshes: [ExactText]
        let key: RequestKey
        let rank: [UInt8]
        let id: [UInt8]
        let request: StoredRequest?
        let remote: RemoteRequestState
        let conversation: ConversationThread
        let readPosition: UInt64?
        let viewEntry: InboxViewEntry
        let messageRow: InboxViewListItem
        let replyRow: (sortKey: [UInt8], item: InboxViewListItem)?
        let replies: [InboxViewReply]
        /// Where the item stands: its index in the server order, and its rows'
        /// indexes in the inbox rows.
        var index = 0
        var messageSlot = 0
        var replySlot: Int?

        init(item: APIItem, entries: [ExactText: APIEntry]?, localArrival: UInt64?, captionRefreshes: [ExactText],
             key: RequestKey, rank: [UInt8], id: [UInt8], request: StoredRequest?, remote: RemoteRequestState,
             conversation: ConversationThread, readPosition: UInt64?, viewEntry: InboxViewEntry,
             messageRow: InboxViewListItem, replyRow: (sortKey: [UInt8], item: InboxViewListItem)?,
             replies: [InboxViewReply]) {
            self.item = item
            self.entries = entries
            self.localArrival = localArrival
            self.captionRefreshes = captionRefreshes
            self.key = key
            self.rank = rank
            self.id = id
            self.request = request
            self.remote = remote
            self.conversation = conversation
            self.readPosition = readPosition
            self.viewEntry = viewEntry
            self.messageRow = messageRow
            self.replyRow = replyRow
            self.replies = replies
        }

        var hasGroup: Bool { item.rank.group != nil }
        var hasFreeReplyRow: Bool { replyRow?.item.freeSection != nil }

        func precedes(_ other: Part) -> Bool {
            if rank != other.rank { return rank.lexicographicallyPrecedes(other.rank) }
            return id.lexicographicallyPrecedes(other.id)
        }
    }

    private let lock = NSLock()
    private var basis: Basis?
    /// The model last projected; its entries and arrival numbers are compared
    /// whole first, so a change that did not touch them skips them per item.
    private var previous: ServerModelV2?
    private var parts: [ExactText: Part] = [:]
    /// The items in the server's order.
    private var order: [Part] = []
    private var requests: [RequestKey: StoredRequest] = [:]
    private var remoteStates: [RequestKey: RemoteRequestState] = [:]
    private var conversations: [RequestKey: ConversationThread] = [:]
    private var readPositions: [RequestKey: UInt64] = [:]
    private var currentKeys: Set<RequestKey> = []
    private var viewEntries: [InboxViewEntry] = []
    private var listItems: [InboxViewListItem] = []
    private var replies: [InboxViewReply] = []
    private var groupedItems = 0
    private var freeReplyRows = 0

    public init() {}

    public func cachedState(_ model: ServerModelV2, identity: ProfileIdentity,
                            handoffCaptions: Bool = false,
                            answerScreenRules: AnswerScreenRules = .today) -> CachedAttentionServerState {
        lock.withLock {
            update(model, basis: Basis(identity: identity, handoffCaptions: handoffCaptions))
            return CachedAttentionServerState(
                identity: identity, requests: requests, remoteStates: remoteStates,
                cursor: 0, conversationCursor: 0, conversations: conversations,
                inboxView: InboxView(revision: ExactText("v2"), entries: viewEntries, replies: replies,
                                     listItems: listItems,
                                     freeOrderVersion: groupedItems > 0 || freeReplyRows > 0 ? 1 : nil),
                currentRequestKeys: currentKeys,
                chatReadPositions: readPositions, priorityLevels: model.settings?.priorityLevels,
                answerScreenRules: answerScreenRules)
        }
    }

    // MARK: Update

    private func update(_ model: ServerModelV2, basis: Basis) {
        if basis != self.basis { reset(basis) }
        let entriesChanged = previous?.entries != model.entries ||
            previous?.handoffCaptionEntries != model.handoffCaptionEntries
        let arrivalsChanged = previous?.arrivalOrder != model.arrivalOrder
        previous = model

        var changed: [(old: Part?, new: Part)] = []
        var kept = 0
        for (itemID, item) in model.items {
            if let old = parts[itemID] {
                kept += 1
                if old.item == item,
                   !entriesChanged || Self.hasSameEntries(old, model: model, basis: basis),
                   !arrivalsChanged || old.localArrival == model.arrivalOrder[itemID] { continue }
            }
            changed.append((parts[itemID], Self.part(item, model: model, basis: basis)))
        }
        let removed = kept == parts.count ? [] : parts.keys.filter { model.items[$0] == nil }
        guard !changed.isEmpty || !removed.isEmpty else { return }

        var leaving: [Part] = []
        for itemID in removed {
            guard let old = parts.removeValue(forKey: itemID) else { continue }
            forget(old)
            leaving.append(old)
        }
        var arriving: [Part] = []
        var rowsMoved = !removed.isEmpty
        var repliesChanged = !removed.isEmpty
        for (old, new) in changed {
            if let old {
                forget(old)
                new.index = old.index
                new.messageSlot = old.messageSlot
                new.replySlot = old.replySlot
                if old.rank != new.rank {
                    leaving.append(old)
                    arriving.append(new)
                } else {
                    order[new.index] = new
                }
                if old.replyRow?.sortKey != new.replyRow?.sortKey { rowsMoved = true }
                if old.replies != new.replies { repliesChanged = true }
            } else {
                arriving.append(new)
                if !new.replies.isEmpty { repliesChanged = true }
            }
            hold(new)
        }

        let reordered = !leaving.isEmpty || !arriving.isEmpty
        if reordered { reorder(leaving: leaving, arriving: arriving) }
        if reordered || rowsMoved {
            viewEntries = order.map(\.viewEntry)
            rebuildRows()
        } else {
            for (_, new) in changed {
                viewEntries[new.index] = new.viewEntry
                listItems[new.messageSlot] = new.messageRow
                if let reply = new.replySlot, let row = new.replyRow { listItems[reply] = row.item }
            }
        }
        if reordered || repliesChanged {
            replies = order.flatMap(\.replies)
        }
        updateReplacementKeys()
    }

    /// Supersedes names original message IDs; navigation uses cached item keys.
    private func updateReplacementKeys() {
        var targets: [RequestKey: [RequestKey]] = [:]
        for part in parts.values where part.item.shared == nil {
            if let request = part.request,
               let originalID = request.originalPayload.uniqueValue(named: "message_id")?.stringValue {
                let originalKey = RequestKey(accountScope: request.key.accountScope,
                    senderID: request.key.senderID, messageID: originalID)
                targets[originalKey, default: []].append(request.key)
            }
        }
        var replacements: [RequestKey: [RequestKey]] = [:]
        for part in parts.values where part.item.shared == nil {
            guard let request = part.request else { continue }
            for originalID in request.supersedesMessageIDs {
                let originalKey = RequestKey(accountScope: request.key.accountScope,
                    senderID: request.key.senderID, messageID: originalID)
                for target in targets[originalKey] ?? [] where target != request.key {
                    replacements[target, default: []].append(request.key)
                }
            }
        }
        for key in remoteStates.keys {
            let isSuperseded = remoteStates[key]?.state == .superseded
            remoteStates[key]?.supersededByMessageKeys = isSuperseded
                ? replacements[key]?.sorted { $0.messageID.rawValue < $1.messageID.rawValue } : nil
        }
    }

    private func reset(_ basis: Basis) {
        self.basis = basis
        previous = nil
        parts = [:]
        order = []
        requests = [:]
        remoteStates = [:]
        conversations = [:]
        readPositions = [:]
        currentKeys = []
        viewEntries = []
        listItems = []
        replies = []
        groupedItems = 0
        freeReplyRows = 0
    }

    private func forget(_ part: Part) {
        requests[part.key] = nil
        remoteStates[part.key] = nil
        conversations[part.key] = nil
        readPositions[part.key] = nil
        currentKeys.remove(part.key)
        if part.hasGroup { groupedItems -= 1 }
        if part.hasFreeReplyRow { freeReplyRows -= 1 }
    }

    private func hold(_ part: Part) {
        parts[part.item.itemID] = part
        requests[part.key] = part.request
        remoteStates[part.key] = part.remote
        conversations[part.key] = part.conversation
        readPositions[part.key] = part.readPosition
        currentKeys.insert(part.key)
        if part.hasGroup { groupedItems += 1 }
        if part.hasFreeReplyRow { freeReplyRows += 1 }
    }

    /// Moves added or re-ranked items into place; when many moved at once
    /// (a first load or a rebaseline), sorts the whole order instead.
    private func reorder(leaving: [Part], arriving: [Part]) {
        if arriving.count > 64 || order.isEmpty {
            order = parts.values.sorted { $0.precedes($1) }
        } else {
            for index in leaving.map(\.index).sorted(by: >) { order.remove(at: index) }
            for part in arriving {
                var low = 0
                var high = order.count
                while low < high {
                    let middle = (low + high) / 2
                    if order[middle].precedes(part) { low = middle + 1 } else { high = middle }
                }
                order.insert(part, at: low)
            }
        }
        for (index, part) in order.enumerated() { part.index = index }
    }

    /// Item rows and unread-reply rows share `Rank.key`'s space. Message rows
    /// are already in order; reply rows are merged in where a stable sort of
    /// the rows in item order (each message row before its own reply row)
    /// would place them.
    private func rebuildRows() {
        var replyRows = order.filter { $0.replyRow != nil }
        replyRows.sort {
            let left = $0.replyRow!.sortKey
            let right = $1.replyRow!.sortKey
            if left != right { return left.lexicographicallyPrecedes(right) }
            return $0.index < $1.index
        }

        var rows: [InboxViewListItem] = []
        rows.reserveCapacity(order.count + replyRows.count)
        var next = 0
        func placeReply() {
            let part = replyRows[next]
            part.replySlot = rows.count
            rows.append(part.replyRow!.item)
            next += 1
        }
        for part in order {
            part.replySlot = nil
        }
        for part in order {
            while next < replyRows.count,
                  replyRows[next].replyRow!.sortKey.lexicographicallyPrecedes(part.rank) ||
                    (replyRows[next].replyRow!.sortKey == part.rank && replyRows[next].index < part.index) {
                placeReply()
            }
            part.messageSlot = rows.count
            rows.append(part.messageRow)
        }
        while next < replyRows.count { placeReply() }
        listItems = rows
    }

    // MARK: One item

    private static func hasSameEntries(_ part: Part, model: ServerModelV2, basis: Basis) -> Bool {
        part.entries == model.entries[part.item.itemID] &&
            part.captionRefreshes == captionRefreshes(of: part.item.itemID, model: model, basis: basis)
    }

    private static func captionRefreshes(of itemID: ExactText, model: ServerModelV2, basis: Basis) -> [ExactText] {
        guard basis.handoffCaptions, let held = model.entries[itemID], !held.isEmpty else { return [] }
        return held.values
            .filter { model.needsHandoffCaptionRefresh($0) && ($0.speaker?.id ?? basis.identity.personID) == basis.identity.personID }
            .map(\.entryID)
            .sorted { $0.rawValue < $1.rawValue }
    }

    private static func part(_ item: APIItem, model: ServerModelV2, basis: Basis) -> Part {
        typealias Projection = ServerModelV2Projection
        let key = Projection.key(for: item.itemID, sender: item.sender, identity: basis.identity)
        let localArrival = model.arrivalOrder[item.itemID]
        let captionRefreshes = captionRefreshes(of: item.itemID, model: model, basis: basis)

        let request: StoredRequest?
        if let arrival = item.arrival {
            request = StoredRequest(key: key, originalPayload: item.message)
                .assigningAcceptanceOrder(Projection.serverArrivalBase + arrival).assigningVia(item.via)
        } else if let localArrival {
            request = StoredRequest(key: key, originalPayload: item.message)
                .assigningAcceptanceOrder(localArrival).assigningVia(item.via)
        } else {
            request = nil
        }

        let entries = model.orderedEntries(of: item.itemID)
        var conversation = Projection.thread(for: item, key: key, entries: entries)
        conversation.handoffCaptions = basis.handoffCaptions
        for entryID in captionRefreshes {
            conversation.facts[entryID]?.handoffCaptionRefreshPending = true
        }
        let readPosition = item.chat.readPosition.flatMap { read in
            entries.first(where: { $0.entryID == read })?.position
        }

        let viewEntry = InboxViewEntry(key: key, priority: Projection.priority(item.rank.level),
                                       score: item.rank.score.flatMap { Double($0.lexeme) },
                                       thread: item.thread,
                                       dueAtMilliseconds: item.rank.dueAtMs.map { Int($0) },
                                       itemCreatedAtMilliseconds: item.createdAtMs, itemSeen: item.acknowledged,
                                       itemViewed: item.shared == nil ? item.viewed : nil,
                                       progressDismissed: item.progressDismissed,
                                       progressNextUpdateDueAtMilliseconds: item.nextUpdateDueAtMs,
                                       progressUpdatedAtMilliseconds: item.progressUpdatedAtMs,
                                       importanceMark: item.importanceMark)
        let state: InboxFreeSection.State = item.rank.section == "resolved" ? .history : .active
        let group: InboxFreeSection.Group = item.rank.group == "earlier_messages" ? .earlierMessages : .common
        let messageRow = InboxViewListItem(kind: .message, key: key,
                                           score: item.rank.score.flatMap { Double($0.lexeme) },
                                           freeSection: InboxFreeSection(state: state, group: group))
        // Each held agent reply's own priority, for the reply rows and New.
        let replies = entries.compactMap { entry -> InboxViewReply? in
            guard entry.kind == "reply", entry.author == "origin", let priority = entry.priority else { return nil }
            return InboxViewReply(key: key, conversationSequence: entry.position,
                                  priority: Projection.priority(priority.level),
                                  score: priority.score.flatMap { Double($0.lexeme) })
        }

        return Part(item: item, entries: model.entries[item.itemID], localArrival: localArrival,
                    captionRefreshes: captionRefreshes, key: key,
                    rank: Array(item.rank.key.rawValue.utf8), id: Array(item.itemID.rawValue.utf8),
                    request: request,
                    remote: RemoteRequestState(state: Projection.terminalState(item.terminal),
                                               accountAnswerOutcome: Projection.answerOutcome(item.terminal?.answer),
                                               selections: item.terminal?.selections,
                                               answerFiles: item.terminal?.files),
                    conversation: conversation, readPosition: readPosition, viewEntry: viewEntry,
                    messageRow: messageRow, replyRow: Projection.replyRow(for: item, key: key, model: model),
                    replies: replies)
    }
}
