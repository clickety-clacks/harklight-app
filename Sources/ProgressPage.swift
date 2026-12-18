import AttentionDomain
import SwiftUI

/// One drawn piece of a Progress bar: one per update message, in order.
struct ProgressDrawnSegment: Equatable {
    /// The update's position among all updates, so its colour stays the same
    /// when a later update compresses the bar.
    let update: Int
    var width: Double
}

enum ProgressDrawnSegments {
    /// Each update adds the distance from the bar's previous end to its
    /// reported percent. An update that moves the bar backwards compresses
    /// every earlier segment proportionally into its value: every update stays
    /// drawn, and only the overall percent changes. Its own segment is zero
    /// width. An update without a reported percent adds its sent width.
    static func segments(_ snapshot: ProgressSnapshot) -> [ProgressDrawnSegment] {
        var drawn: [ProgressDrawnSegment] = []
        var end = 0.0
        for (index, visit) in snapshot.visits.enumerated() {
            let target = min(100, max(0, visit.reportedPercent ?? end + visit.width))
            if target < end {
                let scale = target / end
                drawn = drawn.map { ProgressDrawnSegment(update: $0.update, width: $0.width * scale) }
                drawn.append(ProgressDrawnSegment(update: index, width: 0))
            } else {
                drawn.append(ProgressDrawnSegment(update: index, width: target - end))
            }
            end = target
        }
        return drawn
    }

    /// A bar keeps full colour until the last quarter of the time between its
    /// latest update and its next-update due time, then fades to grey at the
    /// due time and stays grey. Without a due time the default is one day
    /// after the update.
    static func saturation(updatedAt: Date, dueAt: Date?, now: Date) -> Double {
        let due = dueAt ?? updatedAt.addingTimeInterval(24 * 60 * 60)
        let interval = due.timeIntervalSince(updatedAt)
        guard interval > 0 else { return now >= due ? 0 : 1 }
        let fadeStart = updatedAt.addingTimeInterval(interval * 0.75)
        guard now > fadeStart else { return 1 }
        guard now < due else { return 0 }
        return due.timeIntervalSince(now) / (interval * 0.25)
    }

    /// Complementary design-system colours, repeated in order, so neighbouring
    /// updates always differ.
    static let colors: [HarklightColor.Token] = [.sky, .amber, .teal, .coral, .violet]

    static func color(forUpdate update: Int) -> HarklightColor {
        HarklightColor(token: colors[update % colors.count])
    }
}

/// Server timing shared by the list bars and the detail.
struct ProgressUpdateTiming {
    let updatedAt: Date
    let dueAt: Date?

    static var schedule: PeriodicTimelineSchedule { .periodic(from: .now, by: 60) }

    func saturation(at date: Date) -> Double {
        ProgressDrawnSegments.saturation(updatedAt: updatedAt, dueAt: dueAt, now: date)
    }
}

private struct TimedProgressUpdateBar: View {
    let snapshot: ProgressSnapshot
    let updatedAt: Date?
    let dueAt: Date?
    let height: CGFloat

    var body: some View {
        let timing = ProgressUpdateTiming(updatedAt: updatedAt ?? snapshot.updatedAt, dueAt: dueAt)
        TimelineView(ProgressUpdateTiming.schedule) { timeline in
            ProgressUpdateBar(snapshot: snapshot, saturation: timing.saturation(at: timeline.date), height: height)
        }
    }
}

/// A Progress bar drawn as one segment per update message.
struct ProgressUpdateBar: View {
    let snapshot: ProgressSnapshot
    let saturation: Double
    var height: CGFloat = 8

    var body: some View {
        bar.saturation(saturation)
            .frame(height: height)
            .progressBlockedOutline(snapshot.blockedReason != nil)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Progress")
            .accessibilityValue("\(ProgressPageText.percent(snapshot.percent)) percent")
            .accessibilityIdentifier("progress-update-bar")
    }

    private var bar: some View {
        let segments = ProgressDrawnSegments.segments(snapshot)
        return GeometryReader { geometry in
            HStack(spacing: 0) {
                ForEach(segments, id: \.update) { segment in
                    if segment.width > 0 {
                        Rectangle()
                            .fill(ProgressDrawnSegments.color(forUpdate: segment.update))
                            .frame(width: geometry.size.width * segment.width / 100)
                    }
                }
                Spacer(minLength: 0)
            }
            .background(.hkLine)
            .clipShape(Capsule())
        }
    }
}

extension View {
    /// The outline stays red while the underlying segments follow their due time.
    func progressBlockedOutline(_ blocked: Bool) -> some View {
        overlay {
            if blocked {
                Capsule()
                    .strokeBorder(.hkCoral, lineWidth: HarklightDesignSystem.shape(.lineWidth))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

struct ProgressBlockedReason: View {
    let reason: String

    var body: some View {
        Text("Blocked · \(reason)")
            .harklightType(.rowBody, scalesWithMessageText: true)
            .foregroundStyle(.hkCoral)
            .accessibilityIdentifier("progress-blocked-reason")
    }
}

enum ProgressPageText {
    static func percent(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2)))
    }

    static func stage(_ stage: String) -> String? {
        let trimmed = stage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return switch trimmed {
        case "spec_writing": "Spec writing"
        case "coding": "Coding"
        case "review": "Review"
        default: trimmed
        }
    }

    /// The latest update's message: the snapshot note, or the newest update note.
    static func latestUpdate(_ snapshot: ProgressSnapshot) -> String? {
        let note = snapshot.note ?? snapshot.visits.last?.note
        guard let note, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return note
    }
}

enum ProgressPageProjection {
    /// Every Progress bar that hasn't been cleared, in the Inbox or Replied.
    static func bars(_ items: [InboxItem]) -> [InboxRequestRow] {
        let rows = items.compactMap { item -> InboxRequestRow? in
            guard case let .request(row) = item, row.progressTab != nil, !row.isSuperseded else { return nil }
            return row
        }
        return ordered(rows)
    }

    /// Unseen first, then by priority, then the most recently updated.
    static func ordered(_ rows: [InboxRequestRow]) -> [InboxRequestRow] {
        rows.sorted { left, right in
            if left.isUnseenProgress != right.isUnseenProgress { return left.isUnseenProgress }
            if left.fyiRankScore != right.fyiRankScore { return left.fyiRankScore > right.fyiRankScore }
            let leftDate = left.progress?.snapshot?.updatedAt ?? .distantPast
            let rightDate = right.progress?.snapshot?.updatedAt ?? .distantPast
            if leftDate != rightDate { return leftDate > rightDate }
            return (left.key.senderID.rawValue, left.key.messageID.rawValue) <
                (right.key.senderID.rawValue, right.key.messageID.rawValue)
        }
    }

    static func mostRecentlyUpdated(_ rows: [InboxRequestRow]) -> InboxRequestRow? {
        rows.max { ($0.progress?.snapshot?.updatedAt ?? .distantPast) < ($1.progress?.snapshot?.updatedAt ?? .distantPast) }
    }
}

/// The main list's single Progress entry: the most recently updated bar in
/// small, and how many bars are unseen.
struct ProgressInboxRow: View {
    let bars: [InboxRequestRow]
    let open: () -> Void

    var body: some View {
        let latest = ProgressPageProjection.mostRecentlyUpdated(bars)
        let unseen = bars.filter(\.isUnseenProgress).count
        let label: Text = unseen > 0 ? Text("Progress, \(unseen) unseen") : Text("Progress")
        Button(action: open) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("Progress").font(.caption.weight(.semibold))
                    if unseen > 0 {
                        Text("\(unseen) unseen")
                            .font(.caption2.monospacedDigit())
                            .padding(.horizontal, HarklightDesignSystem.shape(.fyiDigestBadgeHorizontalPadding))
                            .padding(.vertical, HarklightDesignSystem.shape(.fyiDigestBadgeVerticalPadding))
                            .overlay(Capsule().strokeBorder(.hkLine, lineWidth: HarklightDesignSystem.shape(.lineWidth)))
                            .accessibilityIdentifier("progress-entry-unseen")
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.hkLabel)
                        .accessibilityHidden(true)
                }
                if let latest, let snapshot = latest.progress?.snapshot {
                    HStack(alignment: .firstTextBaseline) {
                        Text(latest.title)
                            .harklightType(.rowBody, scalesWithMessageText: true)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text("\(ProgressPageText.percent(snapshot.percent))%")
                            .harklightType(.rowTime)
                            .monospacedDigit()
                            .foregroundStyle(.hkLabel)
                    }
                    TimedProgressUpdateBar(snapshot: snapshot, updatedAt: latest.progressUpdatedAt,
                                           dueAt: latest.progressNextUpdateDueAt, height: 5)
                    if let reason = snapshot.blockedReason {
                        ProgressBlockedReason(reason: reason)
                    }
                }
            }
            .padding(HarklightDesignSystem.shape(.fyiDigestPadding))
            .foregroundStyle(.hkText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.hkPanel, in: RoundedRectangle(cornerRadius: HarklightDesignSystem.shape(.fyiDigestRadius)))
            .contentShape(RoundedRectangle(cornerRadius: HarklightDesignSystem.shape(.fyiDigestRadius)))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(latest?.progress?.snapshot?.blockedReason.map {
            Text("\(label), blocked, \($0)")
        } ?? label)
        .accessibilityIdentifier(bars.isEmpty ? "inbox-progress-empty" : "inbox-progress")
    }
}

/// The Progress page in the detail pane. Bars sit side by side when the pane
/// is wide enough.
struct ProgressPage: View {
    let bars: [InboxRequestRow]
    let clear: (InboxRequestRow) -> Void
    let open: (RequestKey) -> Void
    var markAllSeen: (([InboxRequestRow]) -> Void)? = nil

    @ScaledMetric(relativeTo: .body) private var minimumBarWidth: CGFloat = 300

    @ViewBuilder private var content: some View {
        if bars.isEmpty {
            ProgressEmptyState()
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: minimumBarWidth), spacing: 14, alignment: .top)],
                          alignment: .leading, spacing: 14) {
                    ForEach(bars) { row in
                        ProgressPageBar(row: row, clear: row.canDismissProgress ? { clear(row) } : nil,
                                        open: { open(row.key) })
                    }
                }
                .padding(16)
            }
        }
    }

    var body: some View {
        content
        .background(.hkBackground)
        .navigationTitle("Progress")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Menu {
                    if let markAllSeen {
                        Button {
                            markAllSeen(bars.filter { $0.viewed == false })
                        } label: {
                            Label("Mark All Seen", systemImage: "eye")
                        }
                        .disabled(!bars.contains { $0.viewed == false })
                        .accessibilityIdentifier("progress-mark-all-seen")
                    }
                    Button("Clear Completed") {
                        for row in bars where row.canDismissProgress && row.progress?.snapshot?.percent == 100 {
                            clear(row)
                        }
                    }
                    .disabled(!bars.contains { $0.canDismissProgress && $0.progress?.snapshot?.percent == 100 })
                    .accessibilityIdentifier("progress-clear-completed")
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
                .accessibilityIdentifier("progress-more-actions")
            }
        }
        .accessibilityIdentifier("progress-page")
    }
}

private struct ProgressEmptyState: View {
    private static let prompt = "give me a Harklight progress bar for [subject]"
    @State private var copied: UUID?

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 28) {
                    ProgressEmptyPreview()
                    VStack(spacing: 12) {
                        Text("Follow your agent’s work")
                            .harklightType(.messageTitle)
                            .foregroundStyle(.hkText)
                            .multilineTextAlignment(.center)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("progress-empty-title")
                        Text("A Harklight progress bar shows how your agent’s work is going. Your agent updates it as work moves forward and can tell you if it gets blocked.")
                            .harklightType(.messageBody)
                            .foregroundStyle(.hkSecondary)
                            .multilineTextAlignment(.center)
                            .accessibilityIdentifier("progress-empty-description")
                    }
                    VStack(spacing: 10) {
                        Text(copied == nil ? "Ask your agent" : "Copied")
                            .harklightType(.rowTime)
                            .foregroundStyle(copied == nil ? .hkLabel : .hkLink)
                            .accessibilityIdentifier(copied == nil ? "progress-empty-ask" : "progress-empty-copied")
                        promptPill
                    }
                }
                .frame(maxWidth: 440)
                .padding(.horizontal, 24)
                .padding(.vertical, 32)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
        }
        .task(id: copied) {
            guard copied != nil else { return }
            do {
                try await Task.sleep(for: .seconds(2))
            } catch {
                return
            }
            copied = nil
        }
    }

    private var promptPill: some View {
        Button {
            UIPasteboard.general.string = Self.prompt
            copied = UUID()
            AccessibilityNotification.Announcement(String(localized: "Copied")).post()
        } label: {
            HStack(spacing: 10) {
                Text(verbatim: Self.prompt)
                    .harklightType(.rowBody)
                    .foregroundStyle(.hkText)
                    .multilineTextAlignment(.leading)
                    .accessibilityIdentifier("progress-empty-prompt")
                Image(systemName: copied == nil ? "doc.on.doc" : "checkmark")
                    .foregroundStyle(.hkLink)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .frame(minHeight: 44)
            .background(.hkRaised, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(.hkLine, lineWidth: 1))
            .animation(.easeOut(duration: 0.15), value: copied)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Copy prompt")
        .accessibilityValue(Text(verbatim: Self.prompt))
        .accessibilityIdentifier("progress-empty-copy")
    }
}

/// A static sample of a Progress bar card, so a first-time user sees what to expect.
private struct ProgressEmptyPreview: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Draft the launch post")
                .harklightType(.rowTitle)
                .foregroundStyle(.hkText)
            Text("Your agent")
                .harklightType(.rowSender)
                .foregroundStyle(.hkSecondary)
            Capsule()
                .fill(.hkLine)
                .frame(height: 10)
                .overlay(alignment: .leading) {
                    GeometryReader { geometry in
                        Capsule().fill(.hkAmber).frame(width: geometry.size.width * 0.62)
                    }
                }
                .padding(.top, 4)
            Text("62% · Drafting")
                .harklightType(.rowTime)
                .foregroundStyle(.hkLabel)
        }
        .padding(16)
        .frame(maxWidth: 300, alignment: .leading)
        .background(.hkPanel, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(.hkLine, lineWidth: 1))
        .shadow(color: .black.opacity(0.10), radius: 14, y: 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Example progress bar: Draft the launch post, 62 percent, Drafting")
        .accessibilityIdentifier("progress-empty-preview")
    }
}

struct ProgressPageBar: View {
    let row: InboxRequestRow
    let clear: (() -> Void)?
    let open: () -> Void

    var body: some View {
        let snapshot = row.progress?.snapshot
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if row.isUnseenProgress {
                    UnseenDot()
                }
                Text(row.title)
                    .harklightType(.rowTitle, scalesWithMessageText: true)
                    .lineLimit(2)
                Spacer(minLength: 8)
                if let clear {
                    Button(action: clear) {
                        Label("Clear", systemImage: "xmark")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.hkLabel)
                    .accessibilityLabel("Clear \(row.title)")
                    .accessibilityIdentifier("progress-clear-\(row.key.messageID.rawValue)")
                }
            }
            Text(verbatim: row.senderLine)
                .harklightType(.rowSender)
                .foregroundStyle(.hkSecondary)
                .lineLimit(1)
            if let snapshot {
                TimedProgressUpdateBar(snapshot: snapshot, updatedAt: row.progressUpdatedAt,
                                       dueAt: row.progressNextUpdateDueAt, height: 10)
                if let reason = snapshot.blockedReason {
                    ProgressBlockedReason(reason: reason)
                }
                HStack(alignment: .firstTextBaseline) {
                    Text([ "\(ProgressPageText.percent(snapshot.percent))%", ProgressPageText.stage(snapshot.stage)]
                        .compactMap { $0 }.joined(separator: " · "))
                    Spacer(minLength: 8)
                    Text(snapshot.updatedAt, format: .dateTime.hour().minute())
                }
                .harklightType(.rowTime)
                .foregroundStyle(.hkLabel)
                if let latest = ProgressPageText.latestUpdate(snapshot) {
                    Text(latest)
                        .harklightType(.rowBody, scalesWithMessageText: true)
                        .lineLimit(2)
                        .accessibilityIdentifier("progress-latest-\(row.key.messageID.rawValue)")
                }
            } else {
                Text("Progress unavailable")
                    .harklightType(.rowBody)
                    .foregroundStyle(.hkSecondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.hkText)
        .background(.hkPanel, in: RoundedRectangle(cornerRadius: HarklightDesignSystem.shape(.fyiDigestRadius)))
        .contentShape(RoundedRectangle(cornerRadius: HarklightDesignSystem.shape(.fyiDigestRadius)))
        .onTapGesture(perform: open)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("progress-bar-\(row.key.messageID.rawValue)")
    }
}
