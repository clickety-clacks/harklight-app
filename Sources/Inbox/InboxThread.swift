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
    let thread: InboxThreadID
    let timeline: InboxThreadTimeline?
    let selected: InboxSelection?
    let open: (RequestKey) -> Void
    @Environment(\.colorScheme) private var colorScheme

    private var palette: HarklightDesignSource.Appearance {
        HarklightDesignSystem.palette(for: colorScheme)
    }

    var body: some View {
        let entries = timeline?.entries ?? []
        let count = timeline?.messageCount ?? 0
        List {
            Section {
                ForEach(entries) { entry in
                    entryContent(entry)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 16)
                        .background(alignment: .leading) {
                            SequenceLine(first: entry.id == entries.first?.id,
                                         last: entry.id == entries.last?.id,
                                         color: palette.label.opacity(0.46))
                        }
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 12))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
            } header: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: thread.name.rawValue)
                        .harklightType(.sectionHeading)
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

    @ViewBuilder
    private func entryContent(_ entry: InboxThreadTimeline.Entry) -> some View {
        switch entry {
        case let .ask(ask, _):
            Text(verbatim: ask.rawValue)
                .harklightType(.sectionHeading)
                .foregroundStyle(palette.text)
                .padding(.top, 12)
                .padding(.bottom, 4)
                .overlay(alignment: .topLeading) {
                    Circle().fill(palette.text)
                        .frame(width: 6, height: 6)
                        .offset(x: -18.5, y: 15)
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
        let color: Color

        var body: some View {
            VStack(spacing: 0) {
                Rectangle().fill(first ? .clear : color).frame(height: 18)
                Rectangle().fill(last ? .clear : color)
            }
            .frame(width: 1)
            .accessibilityHidden(true)
        }
    }
}

private struct InboxThreadMessageRow: View {
    let row: InboxRequestRow
    let isCurrent: Bool
    let open: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    private var palette: HarklightDesignSource.Appearance {
        HarklightDesignSystem.palette(for: colorScheme)
    }

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: row.title)
                        .harklightType(.rowBody)
                        .foregroundStyle(isCurrent ? palette.onAccent : palette.text)
                    Text(verbatim: statusLine)
                        .harklightType(.newStatus)
                        .foregroundStyle(isCurrent ? palette.onAccent : palette.label)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let postedAt = row.postedAt {
                    Text(postedAt, format: .dateTime.hour().minute())
                        .harklightType(.rowTime)
                        .foregroundStyle(isCurrent ? palette.onAccent : palette.label)
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .background {
                if isCurrent { RoundedRectangle(cornerRadius: 7).fill(palette.accentFill) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.leading, row.threadAsk == nil ? 0 : 16)
        .overlay(alignment: .topLeading) {
            if row.threadAsk != nil {
                Rectangle()
                    .fill(isCurrent ? palette.accentFill : palette.label.opacity(0.46))
                    .frame(width: 23, height: isCurrent ? 2 : 1)
                    .offset(x: -16, y: 18)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityIdentifier("request-row-" + row.key.messageID.rawValue)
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
