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

struct InboxThreadList: View {
    let thread: InboxThreadID
    let rows: [InboxRequestRow]
    @Binding var selected: InboxSelection?
    let open: ((RequestKey) -> Void)?
    @Environment(\.colorScheme) private var colorScheme

    private var palette: HarklightDesignSource.Appearance {
        HarklightDesignSystem.palette(for: colorScheme)
    }

    var body: some View {
        List(selection: $selected) {
            Section {
                ForEach(rows) { row in
                    messageRow(row)
                    .tag(InboxSelection.request(row.key))
                    .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
            } header: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: thread.name.rawValue)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(palette.text)
                        .accessibilityAddTraits(.isHeader)
                    Label {
                        if rows.count == 1 {
                            Text("Thread · 1 message")
                        } else {
                            Text("Thread · \(rows.count) messages")
                        }
                    } icon: {
                        Image(systemName: "list.bullet")
                    }
                    .font(.subheadline)
                    .foregroundStyle(palette.label)
                    .accessibilityIdentifier("inbox-thread-summary")
                }
                .textCase(nil)
                .padding(.vertical, 8)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background { palette.background.ignoresSafeArea() }
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("inbox-thread-list")
    }

    @ViewBuilder
    private func messageRow(_ row: InboxRequestRow) -> some View {
        let label = InboxThreadMessageRow(
            row: row, isCurrent: selected == .request(row.key),
            joinsPrevious: row.id != rows.first?.id, joinsNext: row.id != rows.last?.id)
        if let open {
            Button { open(row.key) } label: { label }
                .buttonStyle(.plain)
        } else {
            NavigationLink(value: InboxSelection.request(row.key)) { label }
                .buttonStyle(.plain)
                .navigationLinkIndicatorVisibility(.hidden)
        }
    }
}

private struct InboxThreadMessageRow: View {
    let row: InboxRequestRow
    let isCurrent: Bool
    let joinsPrevious: Bool
    let joinsNext: Bool
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .body) private var markSize = 34.0

    private var palette: HarklightDesignSource.Appearance {
        HarklightDesignSystem.palette(for: colorScheme)
    }

    var body: some View {
        HStack(spacing: 12) {
            mark.accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: row.title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(palette.text)
                Text(verbatim: statusLine)
                    .font(.subheadline)
                    .foregroundStyle(palette.label)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 4) {
                if let postedAt = row.postedAt {
                    Text(postedAt, format: .dateTime.hour().minute())
                        .foregroundStyle(palette.label)
                }
                if isCurrent {
                    Text("Current")
                        .fontWeight(.semibold)
                        .foregroundStyle(palette.link)
                } else {
                    Image(systemName: "chevron.right")
                        .foregroundStyle(palette.label)
                        .accessibilityHidden(true)
                }
            }
            .font(.caption)
            .monospacedDigit()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 12)
        .background(alignment: .leading) { connector.padding(.leading, 10 + markSize / 2 - 1) }
        .background {
            if isCurrent { RoundedRectangle(cornerRadius: 14).fill(palette.link.opacity(0.1)) }
        }
        .overlay {
            if isCurrent { RoundedRectangle(cornerRadius: 14).strokeBorder(palette.link, lineWidth: 1.5) }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityIdentifier("request-row-" + row.key.messageID.rawValue)
    }

    private var connector: some View {
        VStack(spacing: 0) {
            Rectangle().fill(joinsPrevious ? palette.label.opacity(0.26) : .clear)
            Rectangle().fill(joinsNext ? palette.label.opacity(0.26) : .clear)
        }
        .frame(width: 2)
        .accessibilityHidden(true)
    }

    private var mark: some View {
        ZStack {
            if let percent = row.progress?.snapshot?.percent, state == .progress {
                Circle().stroke(palette.sky.opacity(0.2), lineWidth: 3)
                Circle().trim(from: 0, to: CGFloat(percent) / 100)
                    .stroke(palette.sky, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            } else {
                RoundedRectangle(cornerRadius: state == .fyi || state == .waiting ? 10 : markSize / 2)
                    .fill(markColor)
            }
            Image(systemName: state.symbol)
                .font(.headline.weight(.semibold))
                .foregroundStyle(state == .progress ? palette.sky : palette.background)
        }
        .frame(width: markSize, height: markSize)
        .background { Circle().fill(palette.background).padding(-3) }
        .overlay(alignment: .topTrailing) {
            if showsNew {
                Circle().fill(palette.violet)
                    .overlay { Circle().strokeBorder(palette.background, lineWidth: 2) }
                    .frame(width: 12, height: 12)
                    .offset(x: 2, y: -2)
            }
        }
    }

    private enum State: Equatable {
        case request, fyi, progress, complete, sending, waiting, failed

        var symbol: String {
            switch self {
            case .request: "questionmark"
            case .fyi: "info"
            case .progress: "chart.bar.fill"
            case .complete: "checkmark"
            case .sending: "paperplane"
            case .waiting: "hourglass"
            case .failed: "exclamationmark"
            }
        }
    }

    private var state: State {
        if row.hasFailedResponse || row.seenFlagFailed { return .failed }
        if row.isSeenPending || row.localStatus != nil { return .sending }
        if row.isRepliedFYI || row.hasUserAction || row.isSharedAnswerSettled { return .complete }
        if row.isProgress { return .progress }
        if row.isResolved { return .waiting }
        if row.isFYI { return .fyi }
        return .request
    }

    private var markColor: Color {
        switch state {
        case .request: palette.violet
        case .fyi, .sending, .progress: palette.sky
        case .complete: palette.teal
        case .waiting: palette.amber
        case .failed: palette.coral
        }
    }

    private var showsNew: Bool { state == .fyi && row.viewed == false }

    private var statusLine: String {
        if let status = row.localStatus { return status }
        if state == .failed { return String(localized: "Failed") }
        if row.isRepliedFYI {
            return row.usesAcknowledgement ? String(localized: "Acknowledged") : String(localized: "Seen")
        }
        if !row.visibleStatus.isEmpty { return row.visibleStatus }
        switch state {
        case .request: return String(localized: "Needs an answer")
        case .fyi: return showsNew ? String(localized: "New · FYI") : String(localized: "FYI")
        case .progress:
            if let percent = row.progress?.snapshot?.percent {
                let amount = (percent / 100).formatted(.percent.precision(.fractionLength(0)))
                return String(localized: "In progress · \(amount)")
            }
            return String(localized: "In progress")
        case .complete: return String(localized: "Answered")
        case .sending: return String(localized: "Sending")
        case .waiting: return String(localized: "Waiting")
        case .failed: return String(localized: "Failed")
        }
    }
}
