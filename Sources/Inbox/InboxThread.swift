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
    /// included, oldest first by when it was originally sent.
    static func threads(in rows: [InboxRequestRow]) -> [InboxThreadID: [InboxRequestRow]] {
        var threads: [InboxThreadID: [InboxRequestRow]] = [:]
        for row in rows {
            guard let thread = row.threadID else { continue }
            threads[thread, default: []].append(row)
        }
        return threads.mapValues { rows in
            rows.sorted { left, right in
                let leftDate = left.postedAt ?? .distantPast
                let rightDate = right.postedAt ?? .distantPast
                if leftDate != rightDate { return leftDate < rightDate }
                return left.key.messageID.rawValue < right.key.messageID.rawValue
            }
        }
    }
}

/// The thread column: the open message's thread, in the Inbox's own rows.
struct InboxThreadList: View {
    let thread: InboxThreadID
    let rows: [InboxRequestRow]
    @Binding var selected: InboxSelection?
    let actions: InboxMessageActions
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        List(selection: $selected) {
            ForEach(rows) { row in
                InboxMessageRow(row: .request(row), isSelected: selected == .request(row.key),
                                tab: row.belongsToReplied ? .replied : .inbox,
                                rowSurface: .clear, actions: actions)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background { HarklightDesignSystem.palette(for: colorScheme).background.ignoresSafeArea() }
        .navigationTitle(thread.name.rawValue)
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("inbox-thread-list")
    }
}
