import SwiftUI
import AttentionDomain

/// One sender's thread in one account. Only the name the sender gave counts;
/// a shared subject never makes a thread.
struct InboxThreadID: Hashable {
    let accountScope: ExactText
    let senderID: ExactText
    let name: ExactText
}

extension InboxRequestRow {
    var threadID: InboxThreadID? {
        threadName.map { InboxThreadID(accountScope: key.accountScope, senderID: key.senderID, name: $0) }
    }
}

enum InboxThreadProjection {
    /// Every known message of the thread, answered and acknowledged ones
    /// included, newest first by when it was originally sent.
    static func threads(in rows: [InboxRequestRow]) -> [InboxThreadID: InboxThreadTimeline] {
        var threads: [InboxThreadID: [InboxRequestRow]] = [:]
        for row in rows {
            guard let thread = row.threadID else { continue }
            threads[thread, default: []].append(row)
        }
        return threads.mapValues { rows in
            InboxThreadTimeline(rows: rows.sorted { left, right in
                let leftDate = left.postedAt ?? .distantPast
                let rightDate = right.postedAt ?? .distantPast
                if leftDate != rightDate { return leftDate > rightDate }
                return left.key.messageID.rawValue < right.key.messageID.rawValue
            })
        }
    }
}

struct InboxThreadTimeline {
    enum Entry: Identifiable {
        case ask(ExactText, firstMessage: RequestKey)
        case message(InboxRequestRow)

        enum ID: Hashable {
            case ask(RequestKey)
            case message(RequestKey)
        }

        var id: ID {
            switch self {
            case let .ask(_, firstMessage): .ask(firstMessage)
            case let .message(row): .message(row.key)
            }
        }
    }

    let entries: [Entry]
    let messageCount: Int

    init(rows: [InboxRequestRow]) {
        messageCount = rows.count
        var entries: [Entry] = []
        var previousAsk: ExactText?
        for row in rows {
            if let ask = row.threadAsk, ask != previousAsk {
                entries.append(.ask(ask, firstMessage: row.key))
            }
            entries.append(.message(row))
            previousAsk = row.threadAsk
        }
        self.entries = entries
    }
}

struct CompletedInboxThreads {
    struct Group {
        let id: InboxThreadID
        let newest: InboxRequestRow
        let members: [RequestKey]

        var selection: InboxSelection { .request(newest.key) }
    }

    let groups: [Group]
    private let groupByMember: [RequestKey: Group]

    init(timelines: [InboxThreadID: InboxThreadTimeline]) {
        groups = timelines.compactMap { id, timeline -> Group? in
            let rows = timeline.entries.compactMap { entry -> InboxRequestRow? in
                if case let .message(row) = entry { return row }
                return nil
            }
            guard let newest = rows.first, rows.allSatisfy(\.isCompletedThreadMember) else { return nil }
            return Group(id: id, newest: newest, members: rows.map(\.key))
        }.sorted { left, right in
            let leftDate = left.newest.postedAt ?? .distantPast
            let rightDate = right.newest.postedAt ?? .distantPast
            if leftDate != rightDate { return leftDate > rightDate }
            return (left.id.accountScope.rawValue, left.id.senderID.rawValue, left.id.name.rawValue) <
                (right.id.accountScope.rawValue, right.id.senderID.rawValue, right.id.name.rawValue)
        }
        var byMember: [RequestKey: Group] = [:]
        for group in groups {
            for member in group.members { byMember[member] = group }
        }
        groupByMember = byMember
    }

    subscript(key: RequestKey) -> Group? { groupByMember[key] }

    func group(for selection: InboxSelection?) -> Group? {
        guard case let .request(key)? = selection else { return nil }
        return self[key]
    }

    /// Use the first member's position in Replied, opening the newest message
    /// even if it was previously listed under Seen FYIs instead.
    func collapse(_ entries: [InboxNormalListDisplayEntry]) -> [InboxNormalListDisplayEntry] {
        guard !groups.isEmpty else { return entries }
        var inserted: Set<InboxThreadID> = []
        var result = entries.compactMap { entry -> InboxNormalListDisplayEntry? in
            guard case let .message(.request(row)) = entry, let group = self[row.key] else { return entry }
            guard inserted.insert(group.id).inserted else { return nil }
            return .message(.request(group.newest))
        }
        // A thread entirely from a digest may have no normal list reference.
        result.append(contentsOf: groups.filter { !inserted.contains($0.id) }.map {
            .message(.request($0.newest))
        })
        return result
    }
}

struct InboxThreadList: View {
    struct ScrollTarget: Equatable {
        let serial: UInt64
        let key: RequestKey
    }

    let thread: InboxThreadID
    let timeline: InboxThreadTimeline?
    let selected: InboxSelection?
    var scrollTarget: ScrollTarget? = nil
    let open: (RequestKey) -> Void
    @Environment(\.colorScheme) private var colorScheme

    private var palette: HarklightDesignSource.Appearance {
        HarklightDesignSystem.palette(for: colorScheme)
    }

    @ViewBuilder
    private var heading: some View {
        if let title = InboxThreadHeading.text(name: thread.name, timeline: timeline) {
            Text(verbatim: title)
        } else {
            Text("Thread")
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            threadList
                .onChange(of: scrollTarget, initial: true) { _, target in
                    guard let target else { return }
                    proxy.scrollTo(InboxThreadTimeline.Entry.ID.message(target.key), anchor: .center)
                }
        }
    }

    private var threadList: some View {
        let entries = timeline?.entries ?? []
        let count = timeline?.messageCount ?? 0
        return List {
            Section {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    let gap = entryGap(for: entry, after: index > 0 ? entries[index - 1] : nil)
                    let anchor: CGFloat = entry.isAsk ? 10 : 24
                    entryContent(entry)
                        .padding(.top, gap)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 16)
                        .background(alignment: .leading) {
                            SequenceLine(first: entry.id == entries.first?.id,
                                         last: entry.id == entries.last?.id,
                                         anchor: gap + anchor,
                                         color: palette.label.opacity(0.46))
                        }
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 12))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .id(entry.id)
                }
            } header: {
                VStack(alignment: .leading, spacing: 4) {
                    heading
                        .harklightType(.threadTitle)
                        .foregroundStyle(palette.text)
                        .accessibilityAddTraits(.isHeader)
                    Group {
                        if count == 1 {
                            Text("Thread · 1 message")
                        } else {
                            Text("Thread · \(count) messages")
                        }
                    }
                    .harklightType(.newStatus)
                    .foregroundStyle(palette.label)
                    .accessibilityIdentifier("inbox-thread-summary")
                }
                .textCase(nil)
                .padding(.vertical, 8)
            }
        }
        .listStyle(.plain)
        // The sequence line follows each entry's height, including its own
        // padding. A minimum cell height would add gaps around short asks.
        .environment(\.defaultMinListRowHeight, 0)
        .scrollContentBackground(.hidden)
        .background { palette.background.ignoresSafeArea() }
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("inbox-thread-list")
    }

    private func entryGap(for entry: InboxThreadTimeline.Entry, after previous: InboxThreadTimeline.Entry?) -> CGFloat {
        guard let previous else { return 0 }
        if entry.isAsk { return 18 }
        return previous.isAsk ? 0 : HarklightDesignSystem.shape(.rowStackSpacing)
    }

    @ViewBuilder
    private func entryContent(_ entry: InboxThreadTimeline.Entry) -> some View {
        switch entry {
        case let .ask(ask, _):
            Text(verbatim: ask.rawValue)
                .harklightType(.threadAsk)
                .foregroundStyle(palette.text)
                .padding(.bottom, 9)
                .overlay(alignment: .topLeading) {
                    Circle().fill(palette.text)
                        .frame(width: 6, height: 6)
                        .offset(x: -18.5, y: 7)
                        .accessibilityHidden(true)
                }
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("inbox-thread-ask")
        case let .message(row):
            InboxThreadMessageRow(row: row, isCurrent: selected == .request(row.key)) {
                open(row.key)
            }
        }
    }

    private struct SequenceLine: View {
        let first: Bool
        let last: Bool
        let anchor: CGFloat
        let color: Color

        var body: some View {
            VStack(spacing: 0) {
                Rectangle().fill(first ? .clear : color).frame(height: anchor)
                Rectangle().fill(last ? .clear : color)
            }
            .frame(width: 1)
            .accessibilityHidden(true)
        }
    }
}

private extension InboxThreadTimeline.Entry {
    var isAsk: Bool {
        if case .ask = self { return true }
        return false
    }
}

private struct InboxThreadMessageRow: View {
    let row: InboxRequestRow
    let isCurrent: Bool
    let open: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption) private var accessoryScale: CGFloat = 1

    private var palette: HarklightDesignSource.Appearance {
        HarklightDesignSystem.palette(for: colorScheme)
    }

    private var tintType: HarklightMessageType {
        row.isCompletedThreadMember ? .done : row.resolvedMessageType
    }

    private var iconRole: MessageIconRole {
        if row.isCompletedThreadMember { return .answered }
        return row.messageMetadata.iconRole(for: row.resolvedMessageType)
    }

    private var titleColor: Color { isCurrent ? palette.onAccent : palette.text }
    private var secondaryColor: Color { isCurrent ? palette.onAccent : palette.secondary }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: HarklightDesignSystem.shape(.rowStackSpacing)) {
                byline
                HStack(alignment: .firstTextBaseline, spacing: HarklightDesignSystem.shape(.rowTypeColumnGap)) {
                    Image(systemName: iconRole.token.sfSymbol)
                        .harklightScaledSystemFont(size: HarklightDesignSystem.shape(.rowTypeSymbolSize),
                                                  weight: .regular, relativeTo: .caption)
                        .foregroundStyle(isCurrent ? palette.onAccent : palette.typeColor(tintType))
                        .frame(width: HarklightDesignSystem.shape(.rowTypeColumnWidth) * accessoryScale)
                        .alignmentGuide(.firstTextBaseline) {
                            $0[VerticalAlignment.center] + HarklightDesignSystem.shape(.rowTypeBaselineOffset)
                        }
                        .accessibilityHidden(true)
                    content
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, HarklightDesignSystem.shape(.rowHorizontalPadding))
            .padding(.vertical, HarklightDesignSystem.shape(.rowVerticalPadding))
            .background(isCurrent ? palette.accentFill : palette.typeTint(tintType),
                        in: RoundedRectangle(cornerRadius: isCurrent ? 7 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.leading, row.threadAsk == nil ? 0 : 16)
        .overlay(alignment: .topLeading) {
            if row.threadAsk != nil {
                Rectangle()
                    .fill(isCurrent ? palette.accentFill : palette.label.opacity(0.46))
                    // Cross the timeline gutter and the additional ask-group indent.
                    .frame(width: 32, height: isCurrent ? 2 : 1)
                    .offset(x: -16, y: 24)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityIdentifier("request-row-" + row.key.messageID.rawValue)
    }

    private var byline: some View {
        let gap = HarklightDesignSystem.shape(.rowBylineGap)
        let initialsSize = HarklightDesignSystem.shape(.rowInitials) * accessoryScale
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: gap))
            : AnyLayout(HStackLayout(spacing: gap))
        return HStack(alignment: .top, spacing: gap) {
            Text(verbatim: row.displayInitials)
                .harklightScaledSystemFont(size: HarklightDesignSystem.shape(.rowInitialsTextSize),
                                          weight: .regular, relativeTo: .caption)
                .foregroundStyle(palette.label)
                .frame(width: initialsSize, height: initialsSize)
                .background(isCurrent ? palette.panel : palette.field, in: Circle())
                .overlay(Circle().strokeBorder(palette.line, lineWidth: 1))
                .accessibilityHidden(true)
            layout {
                Text(verbatim: row.senderLine)
                    .harklightType(.threadByline)
                    .foregroundStyle(secondaryColor)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                if !dynamicTypeSize.isAccessibilitySize {
                    Spacer(minLength: HarklightDesignSystem.shape(.rowTimeMinimumGap))
                }
                if let postedAt = row.postedAt {
                    Text(postedAt, format: .dateTime.hour().minute())
                        .harklightType(.rowTime)
                        .foregroundStyle(secondaryColor)
                        .monospacedDigit()
                }
            }
            .frame(minHeight: initialsSize)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: HarklightDesignSystem.shape(.rowContentSpacing)) {
            let title = Text(MessageMarkdown.title(row.title))
            title
                .harklightType(.threadMessageTitle, scalesWithMessageText: true)
                .foregroundStyle(titleColor)
                .tint(titleColor)
                .accessibilityLabel(row.messageMetadata.accessibilityTitle(title))
            if let body = row.bodyText, !body.isEmpty {
                Text(MessageMarkdown.attributed(body))
                    .harklightType(.threadMessageBody, scalesWithMessageText: true)
                    .foregroundStyle(secondaryColor)
                    .tint(secondaryColor)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
            }
            Text(verbatim: statusLine)
                .harklightType(.threadStatus)
                .foregroundStyle(secondaryColor)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var statusLine: String {
        if let status = row.localStatus { return status }
        if row.hasFailedResponse || row.seenFlagFailed { return String(localized: "Failed") }
        if row.isRepliedFYI {
            return row.usesAcknowledgement ? String(localized: "Acknowledged") : String(localized: "Seen")
        }
        if !row.visibleStatus.isEmpty { return row.visibleStatus }
        if row.isSeenPending { return String(localized: "Sending") }
        if row.isProgress {
            if let percent = row.progress?.snapshot?.percent {
                let amount = (percent / 100).formatted(.percent.precision(.fractionLength(0)))
                return String(localized: "In progress · \(amount)")
            }
            return String(localized: "In progress")
        }
        if row.hasUserAction || row.isSharedAnswerSettled { return String(localized: "Answered") }
        if row.isFYI {
            return row.viewed == false ? String(localized: "New · FYI") : String(localized: "FYI")
        }
        return row.isResolved ? String(localized: "Waiting") : String(localized: "Needs an answer")
    }
}
