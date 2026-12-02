import SwiftUI
import UIKit
import AttentionDomain
import HarklightNativeRelay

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
                Text(MessageMarkdown.attributed(
                    parentTitle,
                    prefixedBy: String(localized: "Reply · \(senderLabel) · ")))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .truncationMode(.tail)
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
        .accessibilityLabel(String(localized: "Chat reply from \(senderLabel) about \(MessageMarkdown.visibleText(parentTitle))"))
    }
}

/// Card-navigation results for the few recent (rows build, tab, search,
/// order) combinations a list shows. Not observed: reading or keeping a
/// result never re-renders anything.
final class CardNavigationMemo {
    struct Key: Equatable {
        let rowsBuild: UInt64
        let activeFYIsOnly: Bool
        let tab: InboxWorkspaceTab
        let query: String
        let order: InboxOrder
        let serverItems: [InboxViewListItem]?
        let freeOrderVersion: Int?
    }

    private var kept: [(key: Key, ids: [InboxSelection])] = []

    func ids(for key: Key) -> [InboxSelection]? {
        kept.first(where: { $0.key == key })?.ids
    }

    func keep(_ ids: [InboxSelection], for key: Key) {
        // Older builds can never be asked for again.
        kept.removeAll { $0.key.rowsBuild != key.rowsBuild }
        if kept.count >= 6 { kept.removeFirst() }
        kept.append((key, ids))
    }
}

struct InboxListProjected {
    let progressRows: [InboxRequestRow]
    let localReplies: [ReplyItemEntry]
    let entries: [InboxNormalListDisplayEntry]
}

/// InboxList projections for the few recent input combinations. Not
/// observed: reading or keeping a result never re-renders anything.
final class InboxListEntriesMemo {
    struct Key: Equatable {
        let rowsBuild: UInt64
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

    private var kept: [(key: Key, value: InboxListProjected)] = []

    func value(for key: Key) -> InboxListProjected? {
        kept.first(where: { $0.key == key })?.value
    }

    func keep(_ value: InboxListProjected, for key: Key) {
        // Older builds can never be asked for again.
        kept.removeAll { $0.key.rowsBuild != key.rowsBuild }
        if kept.count >= 4 { kept.removeFirst() }
        kept.append((key, value))
    }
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
