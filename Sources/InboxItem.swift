import AttentionDomain
import Foundation

enum InboxDuePhrase {
    struct Presentation: Equatable {
        let dayLine: String
        let timeLine: String
        let accessibilityLabel: String
    }

    static func presentation(for milliseconds: Int,
                             now: Date = .now,
                             calendar: Calendar = .current,
                             locale: Locale = .current) -> Presentation {
        let dueAt = Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
        let today = calendar.startOfDay(for: now)
        let dueDay = calendar.startOfDay(for: dueAt)
        let dayOffset = calendar.dateComponents([.day], from: today, to: dueDay).day
        let timeFormatter = DateFormatter()
        timeFormatter.locale = locale
        timeFormatter.calendar = calendar
        timeFormatter.timeZone = calendar.timeZone
        timeFormatter.timeStyle = .short
        let time = timeFormatter.string(from: dueAt)
        let pastPrefix = dueAt < now ? "Was due" : "Due"
        let timeLine = String(localized: "at \(time)")

        switch dayOffset {
        case 0:
            return Presentation(
                dayLine: String(localized: "\(pastPrefix) today"),
                timeLine: timeLine,
                accessibilityLabel: String(localized: "\(pastPrefix) today at \(time)"))
        case 1:
            return Presentation(dayLine: String(localized: "Due tomorrow"),
                                timeLine: timeLine,
                                accessibilityLabel: String(localized: "Due tomorrow at \(time)"))
        case -1:
            return Presentation(dayLine: String(localized: "Was due yesterday"),
                                timeLine: timeLine,
                                accessibilityLabel: String(localized: "Was due yesterday at \(time)"))
        default:
            let dateFormatter = DateFormatter()
            dateFormatter.locale = locale
            dateFormatter.calendar = calendar
            dateFormatter.timeZone = calendar.timeZone
            let sameYear = calendar.component(.year, from: dueAt) == calendar.component(.year, from: now)
            dateFormatter.setLocalizedDateFormatFromTemplate(sameYear ? "MMMd" : "yMMMd")
            let date = dateFormatter.string(from: dueAt)
            return Presentation(dayLine: String(localized: "\(pastPrefix) \(date)"),
                                timeLine: timeLine,
                                accessibilityLabel: String(localized: "\(pastPrefix) \(date) at \(time)"))
        }
    }

    static func label(for milliseconds: Int,
                      now: Date = .now,
                      calendar: Calendar = .current,
                      locale: Locale = .current) -> String {
        presentation(for: milliseconds, now: now, calendar: calendar, locale: locale)
            .accessibilityLabel
    }
}

/// An identity-bound row from an ordinary domain projection, with optional local
/// visual metadata. Both sources use the same inbox navigation and card surface.
enum InboxItem: Identifiable {
    case request(InboxRequestRow)
    case example(SampleMessage, SampleResponse)

    var id: InboxSelection {
        switch self {
        case let .request(row): .request(row.key)
        case let .example(message, _): .sample(message.id)
        }
    }

    var postedAt: Date? {
        switch self {
        case let .request(row): row.postedAt
        case let .example(sample, _):
            Date(timeIntervalSince1970: Double(sample.fixtureCreatedAtMilliseconds) / 1_000)
        }
    }

    var isProgress: Bool {
        if case let .request(row) = self { return row.isProgress }
        return false
    }

    var usesNormalMessageList: Bool {
        guard case let .request(row) = self else { return true }
        guard !row.progressDismissed else { return false }
        return row.isRetracted || row.progress == nil
    }

    @MainActor
    func belongsToMessageTab(_ tab: InboxMessageTab) -> Bool {
        if isRetracted { return tab == .inbox }
        return belongsToReplied == (tab == .replied)
    }

    var isSettledFYI: Bool {
        if case let .request(row) = self { return row.isSettledFYI }
        return false
    }

    @MainActor var hasPendingSeenAnswer: Bool {
        let row: InboxRequestRow? = switch self {
        case let .request(row): row
        case let .example(_, response): response.inboxRow
        }
        return row?.informationalSeenStatus == .pending && row?.hasFailedResponse == false
    }

    var resolvedMessageType: HarklightMessageType {
        switch self {
        case let .request(row): row.resolvedMessageType
        case let .example(message, _): message.kind.designMessageType
        }
    }

    func matchesSearch(_ query: String) -> Bool {
        switch self {
        case let .request(row):
            row.title.localizedCaseInsensitiveContains(query) ||
            row.sender.localizedCaseInsensitiveContains(query) ||
            (row.bodyText ?? "").localizedCaseInsensitiveContains(query)
        case let .example(message, _):
            message.title.localizedCaseInsensitiveContains(query) ||
            message.sender.localizedCaseInsensitiveContains(query) ||
            message.body.localizedCaseInsensitiveContains(query)
        }
    }

    @MainActor var belongsToReplied: Bool {
        switch self {
        case let .request(row): row.belongsToReplied
        case let .example(_, response): response.inboxRow?.belongsToReplied ?? response.finished
        }
    }

    @MainActor var canMarkSeen: Bool {
        switch self {
        case let .request(row): row.canMarkSeen
        case let .example(_, response): response.canMarkSeenLocally
        }
    }

    @MainActor var canNoComment: Bool {
        switch self {
        case let .request(row): row.canNoComment
        case let .example(_, response): response.inboxRow?.canNoComment == true
        }
    }

    @MainActor var isRetracted: Bool {
        switch self {
        case let .request(row): row.isRetracted
        case let .example(_, response): response.inboxRow?.isRetracted == true
        }
    }

    @MainActor var noCommentUnavailable: Bool {
        switch self {
        case let .request(row): row.noCommentUnavailable
        case .example: false
        }
    }

    var accessibilityID: String {
        switch self {
        case let .request(row): "request-row-" + row.key.messageID.rawValue
        case let .example(message, _): message.id
        }
    }
}

enum InboxListEntryID: Hashable {
    case row(InboxSelection)
    case thread(firstMember: InboxSelection)
}

enum InboxListEntry: Identifiable {
    case row(InboxItem)
    case thread(thread: ExactText, members: [InboxItem])

    var id: InboxListEntryID {
        switch self {
        case let .row(item): .row(item.id)
        case let .thread(_, members): .thread(firstMember: members[0].id)
        }
    }

    var members: [InboxItem] {
        switch self {
        case let .row(item): [item]
        case let .thread(_, members): members
        }
    }
}

@MainActor
enum InboxThreadListProjection {
    private struct ThreadKey: Equatable {
        let senderID: ExactText
        let thread: ExactText
    }

    static func grouped(_ rows: [InboxItem]) -> [InboxListEntry] {
        var result: [InboxListEntry] = []
        var index = 0
        while index < rows.count {
            guard let key = threadKey(for: rows[index]) else {
                result.append(.row(rows[index]))
                index += 1
                continue
            }
            var members = [rows[index]]
            var next = index + 1
            while next < rows.count, threadKey(for: rows[next]) == key {
                members.append(rows[next])
                next += 1
            }
            if members.count > 1 {
                result.append(.thread(thread: key.thread, members: members))
            } else {
                result.append(.row(rows[index]))
            }
            index = next
        }
        return result
    }

    private static func threadKey(for item: InboxItem) -> ThreadKey? {
        guard case let .request(row) = item,
              !row.isResolved,
              !row.belongsToReplied,
              row.hasInboxViewEntry,
              let thread = row.thread else { return nil }
        return ThreadKey(senderID: row.key.senderID, thread: thread)
    }
}

struct InboxFreeHeading: Hashable {
    enum Kind: Hashable {
        case history, earlierActivity, earlierMessages, earlierChatReplies, unknownOrder
    }

    let state: InboxFreeSection.State
    let kind: Kind

    var title: String {
        switch kind {
        case .history: String(localized: "History")
        case .earlierActivity: String(localized: "Earlier activity")
        case .earlierMessages: String(localized: "Earlier messages")
        case .earlierChatReplies: String(localized: "Earlier chat replies")
        case .unknownOrder: String(localized: "Arrival order unavailable")
        }
    }

    var explanation: String? {
        switch kind {
        case .earlierActivity:
            String(localized: "Earlier messages and chat replies are grouped separately; their combined arrival order is unavailable.")
        case .unknownOrder:
            String(localized: "These chat replies have no verified arrival order. Their position here does not mean they are older than the replies above.")
        default: nil
        }
    }
}

enum InboxNormalListDisplayEntry: Identifiable {
    case message(InboxListEntry)
    case reply(InboxViewListItem)
    case heading(InboxFreeHeading)

    enum ID: Hashable {
        case message(InboxListEntryID)
        case reply(RequestKey)
        case heading(InboxFreeHeading)
    }

    var id: ID {
        switch self {
        case let .message(entry): .message(entry.id)
        case let .reply(item): .reply(item.key)
        case let .heading(heading): .heading(heading)
        }
    }

    /// Whether this entry shows `selection`.
    func shows(_ selection: InboxSelection) -> Bool {
        switch self {
        case let .message(entry): entry.members.contains { $0.id == selection }
        case let .reply(item): selection == .request(item.key)
        case .heading: false
        }
    }
}

extension InboxViewListItem {
    func postedAt(fallingBackTo receiptDate: @autoclosure () -> Date?) -> Date? {
        postedAtMilliseconds.map { Date(timeIntervalSince1970: Double($0) / 1_000) } ?? receiptDate()
    }
}

enum InboxRetractionRow: Identifiable {
    case current(InboxItem)
    case history(InboxRequestRow)

    var id: InboxSelection {
        switch self {
        case let .current(item): item.id
        case let .history(row): .request(row.key)
        }
    }

    var postedAt: Date? {
        switch self {
        case let .current(item): item.postedAt
        case let .history(row): row.postedAt
        }
    }
}

@MainActor
enum InboxNormalListProjection {
    /// Uses the server's mixed sequence when present. The old-server path keeps
    /// the existing message projection. An unread local reply without a server
    /// reference can still be opened from the normal Inbox.
    static func entries(rows: [InboxItem],
                        serverItems: [InboxViewListItem]?,
                        freeOrderVersion: Int? = nil,
                        in tab: InboxWorkspaceTab,
                        search: String,
                        order: InboxOrder = .priority,
                        localReplies: [InboxViewListItem] = [],
                        locallyReadThrough: (RequestKey) -> UInt64? = { _ in nil },
                        replyReceiptDate: (InboxViewListItem) -> Date? = { _ in nil }) -> [InboxNormalListDisplayEntry] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let sortsByPosted = order == .posted && tab == .inbox && query.isEmpty
        func includesUnreadReply(_ item: InboxViewListItem) -> Bool {
            guard tab == .inbox, (item.unseenCount ?? 0) > 0 else { return false }
            guard let quotedSequence = item.conversationSequence,
                  let readThrough = locallyReadThrough(item.key) else { return true }
            return quotedSequence > readThrough
        }
        let unreadLocalReplies = localReplies.filter(includesUnreadReply)
        guard let serverItems else {
            let visibleMessages = InboxListProjection.filteredRows(rows, in: tab, search: search)
            let entries = InboxThreadListProjection.grouped(visibleMessages).map(InboxNormalListDisplayEntry.message)
                + unreadLocalReplies.map(InboxNormalListDisplayEntry.reply)
            return sortsByPosted ? postedEntries(entries, replyReceiptDate: replyReceiptDate) : entries
        }

        var rowsByKey: [RequestKey: InboxRequestRow] = [:]
        var localExamples: [InboxItem] = []
        for item in rows {
            switch item {
            case let .request(row): rowsByKey[row.key] = row
            case .example: localExamples.append(item)
            }
        }

        let isFree = tab == .inbox && InboxFreeOrder.isSupported(
            version: freeOrderVersion, items: serverItems)
        var result: [InboxNormalListDisplayEntry] = []
        var pendingMessages: [InboxItem] = []
        var currentSection: InboxFreeSection?
        var headings = Set<InboxFreeHeading>()

        func flushMessages() {
            guard !pendingMessages.isEmpty else { return }
            let entries = isFree && currentSection?.state == .history
                ? pendingMessages.map { InboxListEntry.row($0) }
                : InboxThreadListProjection.grouped(pendingMessages)
            result.append(contentsOf: entries.map {
                .message($0)
            })
            pendingMessages.removeAll(keepingCapacity: true)
        }

        func enterSection(_ section: InboxFreeSection?) {
            guard isFree, let section, section != currentSection else { return }
            flushMessages()
            currentSection = section
            func heading(_ kind: InboxFreeHeading.Kind) {
                let heading = InboxFreeHeading(state: section.state, kind: kind)
                if headings.insert(heading).inserted { result.append(.heading(heading)) }
            }
            if section.state == .history { heading(.history) }
            if section.group != .common { heading(.earlierActivity) }
            switch section.group {
            case .common: break
            case .earlierMessages: heading(.earlierMessages)
            case .earlierChatReplies: heading(.earlierChatReplies)
            case .earlierChatRepliesUnknown:
                heading(.earlierChatReplies)
                heading(.unknownOrder)
            }
        }

        for item in serverItems {
            switch item.kind {
            case .message:
                guard let row = rowsByKey[item.key], InboxItem.request(row).usesNormalMessageList,
                      (isFree && !row.isSharedAnswerSettled &&
                        !(row.isFYI && row.fyiGroupingEnabled)) ||
                        InboxItem.request(row).belongsToMessageTab(tab.messageTab),
                      query.isEmpty || InboxItem.request(row).matchesSearch(query) else {
                    flushMessages()
                    continue
                }
                enterSection(item.freeSection)
                pendingMessages.append(.request(row))
            case .reply:
                flushMessages()
                guard rowsByKey[item.key]?.progress == nil else { continue }
                guard includesUnreadReply(item),
                      matchesReplySearch(item, query: query, rowsByKey: rowsByKey) else { continue }
                enterSection(item.freeSection)
                result.append(.reply(item))
            }
        }
        flushMessages()

        // Local sample rows have no server identity or rank, so keep them after
        // the account projection in sample/demo mode.
        if !localExamples.isEmpty {
            let examples = InboxListProjection.visibleEntries(localExamples, in: tab, search: search)
            result.append(contentsOf: examples.map { .message($0) })
        }
        let serverReplyKeys = Set(serverItems.filter { $0.kind == .reply }.map(\.key))
        result.append(contentsOf: unreadLocalReplies.compactMap { serverReplyKeys.contains($0.key) ? nil : .reply($0) })
        return sortsByPosted ? postedEntries(result, replyReceiptDate: replyReceiptDate) : result
    }

    static let historyPageSize = 100

    /// History only grows, so the Inbox's History section and the Replied
    /// list are shown a page at a time, and the list asks for the next page
    /// when the last row shown appears. Every other entry is always shown. A
    /// page always reaches the entries showing `keeping` (the selection and
    /// the last viewed message), and `shown` is the number of History
    /// entries it allowed, so the next page starts after them. A History
    /// heading is shown only above a shown History entry.
    static func pagedHistory(_ entries: [InboxNormalListDisplayEntry], shownHistory: Int,
                             keeping: [InboxSelection],
                             isHistory: (InboxNormalListDisplayEntry) -> Bool)
        -> (entries: [InboxNormalListDisplayEntry], loadsMoreAfter: InboxNormalListDisplayEntry.ID?, shown: Int) {
        func counts(_ entry: InboxNormalListDisplayEntry) -> Bool {
            if case .heading = entry { return false }
            return isHistory(entry)
        }
        var limit = shownHistory
        if !keeping.isEmpty {
            var count = 0
            for entry in entries where counts(entry) {
                count += 1
                if keeping.contains(where: entry.shows) { limit = max(limit, count) }
            }
        }
        var shown: [InboxNormalListDisplayEntry] = []
        var count = 0
        var lastShown: InboxNormalListDisplayEntry.ID?
        var isCut = false
        for entry in entries {
            guard isHistory(entry) else {
                shown.append(entry)
                continue
            }
            guard counts(entry) else {
                if count < limit { shown.append(entry) }
                continue
            }
            count += 1
            if count <= limit {
                shown.append(entry)
                lastShown = entry.id
            } else {
                isCut = true
            }
        }
        return (shown, isCut ? lastShown : nil, limit)
    }

    /// Split an already ordered Inbox, preserving the order within each result.
    static func inboxSections(_ entries: [InboxNormalListDisplayEntry])
        -> (mixed: [InboxNormalListDisplayEntry], retracted: [InboxItem]) {
        var mixed: [InboxNormalListDisplayEntry] = []
        var retracted: [InboxItem] = []
        var historyHeading: InboxFreeHeading?

        func append(_ entry: InboxNormalListDisplayEntry) {
            if let heading = historyHeading {
                mixed.append(.heading(heading))
                historyHeading = nil
            }
            mixed.append(entry)
        }

        for entry in entries {
            switch entry {
            case let .heading(heading):
                if heading.kind == .history { historyHeading = heading }
            case .reply:
                append(entry)
            case let .message(message):
                let visible = message.members.filter { item in
                    guard item.isRetracted else { return true }
                    retracted.append(item)
                    return false
                }
                guard let first = visible.first else { continue }
                if case let .thread(thread, _) = message, visible.count > 1 {
                    append(.message(.thread(thread: thread, members: visible)))
                } else {
                    append(.message(.row(first)))
                }
            }
        }
        return (mixed, retracted)
    }

    static func retractedRows(current: [InboxItem], history: [InboxRequestRow],
                              order: InboxOrder, serverItems: [InboxViewListItem]?) -> [InboxRetractionRow] {
        let currentIDs = Set(current.map(\.id))
        let combined = current.map(InboxRetractionRow.current)
            + history.filter { !currentIDs.contains(.request($0.key)) }.map(InboxRetractionRow.history)
        switch order {
        case .posted:
            return combined.sorted { postedBefore($0.postedAt, $1.postedAt) }
        case .priority:
            guard !history.isEmpty, let serverItems else { return combined }
            let positions = Dictionary(serverItems.enumerated().compactMap { position, item in
                item.kind == .message ? (InboxSelection.request(item.key), position) : nil
            }, uniquingKeysWith: { first, _ in first })
            return combined.sorted { (positions[$0.id] ?? Int.max) < (positions[$1.id] ?? Int.max) }
        }
    }

    private static func postedBefore(_ left: Date?, _ right: Date?) -> Bool {
        if let left, let right { return left > right }
        return left != nil && right == nil
    }

    private static func postedEntries(_ entries: [InboxNormalListDisplayEntry],
                                      replyReceiptDate: (InboxViewListItem) -> Date?) -> [InboxNormalListDisplayEntry] {
        // Section headings and thread groups express the Server's order. Give
        // each message its own chronological position while retaining the
        // Priority sequence for equal times and for all undated rows.
        let dated = entries.flatMap { entry -> [(date: Date?, entry: InboxNormalListDisplayEntry)] in
            switch entry {
            case let .message(message):
                return message.members.map { ($0.postedAt, .message(.row($0))) }
            case let .reply(reference):
                return [(reference.postedAt(fallingBackTo: replyReceiptDate(reference)), entry)]
            case .heading:
                return []
            }
        }
        return dated.sorted { postedBefore($0.date, $1.date) }.map(\.entry)
    }

    private static func matchesReplySearch(_ item: InboxViewListItem,
                                           query: String,
                                           rowsByKey: [RequestKey: InboxRequestRow]) -> Bool {
        guard !query.isEmpty else { return true }
        if let row = rowsByKey[item.key] {
            return InboxItem.request(row).matchesSearch(query)
        }
        return item.key.senderID.rawValue.localizedCaseInsensitiveContains(query) ||
            item.key.messageID.rawValue.localizedCaseInsensitiveContains(query)
    }
}

/// Membership changes retain the relative order of surviving rows. A failed
/// optimistic removal takes its old slot before priority order is applied.
enum InboxListMotion {
    enum Stage<ID: Hashable>: Equatable {
        case membership([ID])
        case reorder([ID])
    }

    static func nextStage<ID: Hashable>(from previous: [ID], to next: [ID],
                                       restoring positions: [ID: Int] = [:]) -> Stage<ID>? {
        guard previous != next else { return nil }
        let oldIDs = Set(previous)
        let newIDs = Set(next)
        guard oldIDs != newIDs else { return .reorder(next) }
        let restored = next.filter { !oldIDs.contains($0) && positions[$0] != nil }
            .sorted { positions[$0, default: 0] < positions[$1, default: 0] }
        let restoredIDs = Set(restored)

        // Place new rows near their priority neighbors without moving any of
        // the survivors. Walking backwards finds each insertion's next anchor.
        var anchor: ID?
        var before: [ID: [ID]] = [:]
        var trailing: [ID] = []
        for id in next.reversed() {
            if oldIDs.contains(id) {
                anchor = id
            } else if !restoredIDs.contains(id) {
                if let anchor { before[anchor, default: []].append(id) }
                else { trailing.append(id) }
            }
        }
        var result: [ID] = []
        for id in previous where newIDs.contains(id) {
            result.append(contentsOf: before[id, default: []].reversed())
            result.append(id)
        }
        result.append(contentsOf: trailing.reversed())
        for id in restored {
            result.insert(id, at: min(positions[id, default: 0], result.count))
        }
        return .membership(result)
    }
}
