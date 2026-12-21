import SwiftUI
import UIKit
import AttentionDomain
import HarklightNativeRelay

/// View-facing reply reads observe only the conversation used by this row.
@MainActor
enum InboxReplyObservation {
    static func row(for reference: InboxViewListItem, in store: LivePresentationStore?) -> ReplyItemNormalRow? {
        ReplyItemNormalRowProjection.resolve(reference, in: store?.observedConversation(for: reference.key))
    }

    static func readThrough(for key: RequestKey, in store: LivePresentationStore?) -> UInt64? {
        store?.observedConversation(for: key)?.accountReadThroughConversationSequence
    }
}

struct ReplyItemNormalRowContent: View {
    let reference: InboxViewListItem
    let perReplyPriorities: [UInt64: InboxMessagePriority]
    let localPriority: InboxPriorityDisplay?
    let quote: String?
    let parentTitle: String
    let senderLabel: String
    let date: Date?
    let selected: Bool

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme

    private var palette: HarklightDesignSource.Appearance {
        HarklightDesignSystem.palette(for: colorScheme)
    }

    private var unseen: Bool { (reference.unseenCount ?? 0) > 0 }

    private var priority: InboxPriorityDisplay? {
        localPriority ?? ReplyItemPriorityProjection.display(for: reference, perReplyPriorities: perReplyPriorities)
    }

    private var priorityLabel: String? {
        guard let priority, priority == .high || priority == .urgent else { return nil }
        guard reference.scoreKind == .historical else { return String(localized: priority.title) }
        return switch priority {
        case .urgent: String(localized: "Previous priority: Urgent")
        case .high: String(localized: "Previous priority: High priority")
        case .alarm, .low: nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "arrowshape.turn.up.left")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
                Text(MessageMarkdown.title(
                    parentTitle,
                    prefixedBy: String(localized: "Reply · \(senderLabel) · ")))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .truncationMode(.tail)
                if unseen {
                    Spacer(minLength: 4)
                    UnseenDot()
                }
            }
            .harklightType(.rowSender, scalesWithMessageText: true)
            .foregroundStyle(palette.secondary)
            .tint(palette.secondary)

            HStack(alignment: .top, spacing: 8) {
                Capsule()
                    .fill(palette.amber.opacity(0.55))
                    .frame(width: 3)
                    .accessibilityHidden(true)
                if let quote {
                    Text(MessageMarkdown.preview(quote, characterLimit: 480))
                        .harklightType(.rowBody, scalesWithMessageText: true)
                        .foregroundStyle(palette.text)
                        .tint(palette.text)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 3)
                        .truncationMode(.tail)
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Loading reply")
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let date {
                    Text(InboxFriendlyDate.label(for: date))
                        .harklightType(.rowTime)
                        .foregroundStyle(palette.label)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let unseenCount = reference.unseenCount, unseenCount > 1 {
                    Text(String(localized: "\(unseenCount) new"))
                        .harklightType(.rowTime)
                        .foregroundStyle(palette.label)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        .accessibilityIdentifier("normal-reply-item-unseen-count")
                }
                Spacer(minLength: 4)
                if let priorityLabel {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "flag.fill")
                            .harklightScaledSystemFont(size: 12, weight: .semibold, relativeTo: .caption)
                            .accessibilityHidden(true)
                        Text(priorityLabel)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .harklightType(.priorityLine)
                    .foregroundStyle(palette.text)
                    .accessibilityIdentifier("normal-reply-item-priority-\(priority?.rawValue ?? "none")")
                }
            }
        }
        .padding(.horizontal, HarklightDesignSystem.shape(.rowHorizontalPadding))
        .padding(.vertical, HarklightDesignSystem.shape(.rowVerticalPadding))
        .inboxRowSurface(priority: priority, openType: selected ? .request : nil)
        .accessibilityElement(children: .combine)
        // The explicit label replaces the dot's own, so it carries Unseen itself.
        .accessibilityLabel(unseen
            ? String(localized: "Unseen, Chat reply from \(senderLabel) about \(String(MessageMarkdown.title(parentTitle).characters))")
            : String(localized: "Chat reply from \(senderLabel) about \(String(MessageMarkdown.title(parentTitle).characters))"))
    }
}

/// Owns Inbox projections and their existing bounded caches. Cache writes are
/// deliberately unobserved; evaluating a projection never schedules a render.
@MainActor
final class InboxListModel {
    struct CardKey: Equatable {
        let rowsBuild: UInt64?
        let activeFYIsOnly: Bool
        let tab: InboxWorkspaceTab
        let query: String
        let order: InboxOrder
        let serverItems: [InboxViewListItem]?
        let freeOrderVersion: Int?
    }

    struct ListKey: Equatable {
        let rowsBuild: UInt64?
        let tab: InboxWorkspaceTab
        let search: String
        let activeFYIsOnly: Bool
        let hasFYIInboxRow: Bool
        let order: InboxOrder
        let serverItems: [InboxViewListItem]?
        let freeOrderVersion: Int?
        let replyEntries: [ReplyItemEntry]
        let progressEnabled: Bool
    }

    struct FYIKey: Equatable {
        let rowsBuild: UInt64?
        let tab: InboxMessageTab
        let activeFYIsOnly: Bool
    }

    private var fyis: [(key: FYIKey, value: FYIListProjected)] = []
    private var keptItems: (build: UInt64, items: [InboxItem])?

    /// The rows as list items, kept for one rows build.
    func items(_ rows: [InboxRequestRow], build: UInt64?) -> [InboxItem] {
        if let build, let kept = keptItems, kept.build == build { return kept.items }
        let items = rows.map { InboxItem.request($0) }
        if let build { keptItems = (build, items) }
        return items
    }

    func fyiProjection(rows: [InboxRequestRow], key: FYIKey, completedThreads: CompletedInboxThreads? = nil) -> FYIListProjected {
        if key.rowsBuild != nil, let kept = fyis.first(where: { $0.key == key }) { return kept.value }
        let items = FYIDigest.rows(rows, in: key.tab, activeFYIsOnly: key.activeFYIsOnly).filter {
            completedThreads?[$0.key] == nil
        }
        let visible = items.filter { key.tab != .inbox || !$0.hidesDuringInboxSubmission }
        let value = FYIListProjected(items: items, visibleItems: visible)
        if key.rowsBuild != nil {
            fyis.removeAll { $0.key.rowsBuild != key.rowsBuild }
            fyis.append((key, value))
        }
        return value
    }

    private var cards: [(key: CardKey, ids: [InboxSelection])] = []
    private var lists: [(key: ListKey, value: InboxListProjected)] = []

    func cardNavigationIDs(rows: @autoclosure () -> [InboxItem], key: CardKey,
                           completedThreads: CompletedInboxThreads? = nil) -> [InboxSelection] {
        if key.rowsBuild != nil, let kept = cards.first(where: { $0.key == key }) { return kept.ids }
        let visibleRows = rows().filter { item in
            guard key.query.isEmpty, case let .request(row) = item, !row.isRetracted,
                  completedThreads?[row.key] == nil else { return true }
            return key.activeFYIsOnly ? !row.isBundledFYI(in: key.tab.messageTab) :
                (key.tab != .inbox || !row.isFYI)
        }
        let normalEntries = InboxNormalListProjection.entries(rows: visibleRows,
            serverItems: key.serverItems, freeOrderVersion: key.freeOrderVersion,
            in: key.tab, search: key.query, order: key.order)
        let entries = completedThreads?.collapse(normalEntries) ?? normalEntries
        let sections = key.tab == .inbox ? InboxNormalListProjection.inboxSections(entries) : (mixed: entries, retracted: [])
        let mixedIDs = sections.mixed.flatMap { entry -> [InboxSelection] in
            guard case let .message(message) = entry else { return [] }
            if let group = completedThreads?.group(for: message.id) {
                return group.members.map(InboxSelection.request)
            }
            return [message.id]
        }
        let ids = mixedIDs + sections.retracted.map(\.id)
        if key.rowsBuild != nil {
            cards.removeAll { $0.key.rowsBuild != key.rowsBuild }
            if cards.count >= 6 { cards.removeFirst() }
            cards.append((key, ids))
        }
        return ids
    }

    /// Lookup callbacks are evaluated only on a cache miss and never retained.
    func projected(rows: [InboxItem], key: ListKey, completedThreads: CompletedInboxThreads? = nil,
                   rowForReply: (RequestKey) -> InboxRequestRow?,
                   locallyReadThrough: (RequestKey) -> UInt64?,
                   replyReceiptDate: (InboxViewListItem) -> Date?) -> InboxListProjected {
        if key.rowsBuild != nil, let kept = lists.first(where: { $0.key == key }) { return kept.value }
        let localReplies = localReplyEntries(rows: rows, key: key, rowForReply: rowForReply)
        let progressRows = ProgressInboxProjection.rows(rows, search: key.search, in: key.tab.messageTab,
                                                        enabled: key.progressEnabled).filter { completedThreads?[$0.key] == nil }
        let dates = Dictionary(uniqueKeysWithValues: localReplies.map { ($0.parent, $0.receivedAt) })
        let historyIDs = Self.freeHistoryIDs(tab: key.tab, serverItems: key.serverItems,
                                             freeOrderVersion: key.freeOrderVersion)
        let normalEntries = InboxNormalListProjection.entries(
            rows: rows.filter { item in
                if completedThreads?.group(for: item.id) != nil { return true }
                guard !isBundledFYI(item, key: key) else { return false }
                guard key.tab.messageTab == .inbox, case let .request(row) = item else { return true }
                // Preserve a sending row only when free order retains it in History.
                return !row.hidesDuringInboxSubmission || historyIDs.contains(.message(item.id))
            },
            serverItems: key.serverItems, freeOrderVersion: key.freeOrderVersion,
            in: key.tab, search: key.search, order: key.order,
            localReplies: localReplies.map(\.reference), locallyReadThrough: locallyReadThrough,
            replyReceiptDate: { replyReceiptDate($0) ?? dates[$0.key] })
        let entries = completedThreads?.collapse(normalEntries) ?? normalEntries
        let value = InboxListProjected(
            progressRows: progressRows,
            localReplies: localReplies, entries: entries,
            sections: key.tab == .inbox ? InboxNormalListProjection.inboxSections(entries) : (entries, []))
        if key.rowsBuild != nil {
            lists.removeAll { $0.key.rowsBuild != key.rowsBuild }
            if lists.count >= 4 { lists.removeFirst() }
            lists.append((key, value))
        }
        return value
    }

    /// The last server list's History IDs. The list asks several times per
    /// update; the same server list (usually the same storage) reuses them.
    private static var keptHistoryIDs: (version: Int?, items: [InboxViewListItem]?,
                                        ids: Set<InboxNormalListDisplayEntry.ID>)?

    static func freeHistoryIDs(tab: InboxWorkspaceTab, serverItems: [InboxViewListItem]?,
                               freeOrderVersion: Int?) -> Set<InboxNormalListDisplayEntry.ID> {
        guard tab == .inbox, InboxFreeOrder.isSupported(version: freeOrderVersion, items: serverItems) else { return [] }
        if let kept = keptHistoryIDs, kept.version == freeOrderVersion, kept.items == serverItems {
            return kept.ids
        }
        let ids = Set((serverItems ?? []).compactMap { item -> InboxNormalListDisplayEntry.ID? in
            guard item.freeSection?.state == .history else { return nil }
            return item.kind == .reply ? .reply(item.key) : .message(.request(item.key))
        })
        keptHistoryIDs = (freeOrderVersion, serverItems, ids)
        return ids
    }

    private func localReplyEntries(rows: [InboxItem], key: ListKey,
                                   rowForReply: (RequestKey) -> InboxRequestRow?) -> [ReplyItemEntry] {
        guard key.tab == .inbox, !key.replyEntries.isEmpty else { return [] }
        let serverReplyKeys = Set((key.serverItems ?? []).filter { $0.kind == .reply }.map(\.key))
        let query = key.search.trimmingCharacters(in: .whitespacesAndNewlines)
        let requests = Dictionary(rows.compactMap { item -> (RequestKey, InboxRequestRow)? in
            if case let .request(row) = item { return (row.key, row) }
            return nil
        }, uniquingKeysWith: { current, _ in current })
        return key.replyEntries.filter { entry in
            guard !serverReplyKeys.contains(entry.parent),
                  let row = rowForReply(entry.parent) ?? requests[entry.parent],
                  row.progress == nil, !row.isSettledFYI else { return false }
            return query.isEmpty || InboxItem.request(row).matchesSearch(query) ||
                entry.unseenReplies.contains { $0.text.localizedCaseInsensitiveContains(query) }
        }
    }

    private func isBundledFYI(_ item: InboxItem, key: ListKey) -> Bool {
        guard key.search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              case let .request(row) = item, row.isFYI, !row.isRetracted else { return false }
        if key.activeFYIsOnly { return row.isBundledFYI(in: key.tab.messageTab) }
        return key.tab == .inbox && key.hasFYIInboxRow
    }
}

struct InboxListProjected {
    let progressRows: [InboxRequestRow]
    let localReplies: [ReplyItemEntry]
    let entries: [InboxNormalListDisplayEntry]
    /// The Inbox's entries split into the mixed list and retractions; other
    /// tabs keep every entry in the mixed list.
    let sections: (mixed: [InboxNormalListDisplayEntry], retracted: [InboxItem])
}

enum InboxOrder: String, CaseIterable, Identifiable {
    case priority = "Priority"
    case posted = "Posted"

    var id: Self { self }

    func sortedFYIs(_ items: [InboxRequestRow]) -> [InboxRequestRow] {
        items.filter(\.isFYI).sorted { left, right in
            if self == .priority, left.fyiRankScore != right.fyiRankScore {
                return left.fyiRankScore > right.fyiRankScore
            }
            let leftDate = left.postedAt ?? .distantPast
            let rightDate = right.postedAt ?? .distantPast
            if leftDate != rightDate { return leftDate > rightDate }
            return (left.key.senderID.rawValue, left.key.messageID.rawValue) <
                (right.key.senderID.rawValue, right.key.messageID.rawValue)
        }
    }
}

extension InboxRequestRow {
    var fyiRankScore: Double {
        if let score = fyiPriorityScore ?? inboxScore, score.isFinite, (0...1).contains(score) {
            return score
        }
        return switch fyiPriority ?? inboxPriority {
        case .now: 1
        case .high: 0.75
        case .low: 0
        case .normal, nil: 0.5
        }
    }
}
