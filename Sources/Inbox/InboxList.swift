import SwiftUI
import UIKit
import AttentionDomain
import HarklightNativeRelay

@MainActor
/// Retains the outgoing content long enough to scale it even in a native
/// List cell. The List still owns scrolling, selection, and swipe actions.
struct AnimatedInboxRows<Row: Identifiable, Content: View>: View {
    let rows: [Row]
    let rollbackKeys: Set<RequestKey>
    let requestKeys: (Row) -> [RequestKey]
    /// Changes when rows are added that are not news (the next page of
    /// History): the list takes them as they are, without motion.
    var quietGeneration = 0
    @ViewBuilder let content: ([Row], Set<Row.ID>) -> Content

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.harklightReduceMotionOverride) private var reduceMotionOverride
    private var reduceMotion: Bool { reduceMotionOverride ?? systemReduceMotion }

    @State private var displayed: [Row]?
    @State private var target: [Row] = []
    @State private var removalPositions: [Row.ID: (index: Int, key: RequestKey)] = [:]
    @State private var shrinking: Set<Row.ID> = []
    @State private var animating = false
    @State private var generation = 0
    @State private var phaseDeadline: Task<Void, Never>?
    @State private var adoptedQuietGeneration = 0

    var body: some View {
        let ids = rows.map(\.id)
        content(currentRows(ids: ids), reduceMotion ? [] : shrinking)
            .transaction { transaction in
                if reduceMotion {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
            .onChange(of: ids, initial: true) { _, _ in
                target = rows
                if quietGeneration != adoptedQuietGeneration {
                    adoptedQuietGeneration = quietGeneration
                    snapToTarget()
                    return
                }
                captureRemovalPositions(nextIDs: Set(ids))
                advance()
            }
            .onChange(of: rollbackKeys) { _, keys in
                removalPositions = removalPositions.filter { keys.contains($0.value.key) }
            }
            .onChange(of: reduceMotion) { _, _ in
                target = rows
                snapToTarget()
            }
    }

    private func currentRows(ids: [Row.ID]) -> [Row] {
        guard !reduceMotion, let displayed, displayed.map(\.id) != ids else { return rows }
        let latest = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return displayed.map { latest[$0.id] ?? $0 }
    }

    private func snapToTarget() {
        generation += 1
        phaseDeadline?.cancel()
        phaseDeadline = nil
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            displayed = target
            shrinking = []
            animating = false
            removalPositions.removeAll()
        }
    }

    private func captureRemovalPositions(nextIDs: Set<Row.ID>) {
        guard let displayed, !rollbackKeys.isEmpty else { return }
        for (index, row) in displayed.enumerated() where !nextIDs.contains(row.id) {
            if removalPositions[row.id] == nil,
               let key = requestKeys(row).first(where: rollbackKeys.contains) {
                removalPositions[row.id] = (index, key)
            }
        }
    }

    private func advance() {
        guard !reduceMotion else { snapToTarget(); return }
        guard !animating else { return }
        guard let displayed else { self.displayed = target; return }

        let previousIDs = displayed.map(\.id)
        let nextIDs = target.map(\.id)
        guard let stage = InboxListMotion.nextStage(from: previousIDs, to: nextIDs,
            restoring: removalPositions.mapValues(\.index)) else { return }
        switch stage {
        case .reorder:
            let ordered = target
            animate { self.displayed = ordered } completion: { advance() }

        case let .membership(order):
            let oldIDs = Set(previousIDs)
            let newIDs = Set(nextIDs)
            let removed = oldIDs.subtracting(newIDs)
            let inserted = newIDs.subtracting(oldIDs)
            let byID = Dictionary(target.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let membership = order.compactMap { byID[$0] }
            for id in inserted { removalPositions.removeValue(forKey: id) }

            func applyMembership() {
                animate {
                    self.displayed = membership
                    shrinking = removed.union(inserted)
                } completion: {
                    if inserted.isEmpty {
                        shrinking = []
                        advance()
                    } else {
                        // Native List also transitions the cell's height. Scale
                        // its content in after mounting it at the staged slot.
                        animate { shrinking = [] } completion: { advance() }
                    }
                }
            }
            if removed.isEmpty {
                applyMembership()
            } else {
                animate { shrinking = removed } completion: { applyMembership() }
            }
        }
    }

    private func animate(_ change: () -> Void, completion: @escaping () -> Void) {
        let duration = 0.22
        let clock = ContinuousClock()
        let earliestFinish = clock.now + .seconds(duration)
        animating = true
        generation += 1
        let ticket = generation

        func finish() {
            guard animating, ticket == generation else { return }
            phaseDeadline?.cancel()
            phaseDeadline = nil
            animating = false
            completion()
        }

        // A native List can leave a structural transaction's completion
        // pending after its visible changes settle. Give each phase its own
        // bounded lifetime so a missing callback cannot block later updates.
        phaseDeadline = Task { @MainActor in
            do {
                try await clock.sleep(until: earliestFinish + .milliseconds(80))
            } catch {
                return
            }
            finish()
        }
        withAnimation(.easeInOut(duration: duration), completionCriteria: .removed) {
            change()
        } completion: {
            // A skipped animation can complete synchronously. Keep the next
            // phase from sharing this state update, even in that case.
            if clock.now >= earliestFinish { finish() }
        }
    }
}

extension View {
    func inboxRowMotion(shrinking: Bool) -> some View {
        scaleEffect(shrinking ? 0.01 : 1)
            .opacity(shrinking ? 0 : 1)
            .allowsHitTesting(!shrinking)
            .accessibilityHidden(shrinking)
            .transition(.scale(scale: 0.01).combined(with: .opacity))
    }
}

#if DEBUG
/// Synthetic snapshots rendered by the same native List motion code as FYIs.
struct InboxListMotionTestFixture: View {
    @State private var useUpdate = false
    @State private var observations: [String] = []

    private let initial = [("A", 9), ("R", 7), ("B", 5)]
    private let updated = [("I", 9), ("B", 8), ("A", 2)]

    var body: some View {
        VStack {
            Button("Apply Server snapshot") { useUpdate = true }
                .accessibilityIdentifier("motion-apply-snapshot")
                .disabled(useUpdate)
            Text(observations.joined(separator: ";"))
                .accessibilityIdentifier("motion-observations")
            AnimatedInboxRows(rows: rows(), rollbackKeys: [], requestKeys: { [$0.key] }) { shown, shrinking in
                let ids = shown.map { $0.key.messageID.rawValue }.joined()
                let hidden = shrinking.map(\.messageID.rawValue).sorted().joined()
                let observation = ids + ":" + hidden
                List(shown) { row in
                    Text(row.title)
                        .accessibilityIdentifier("motion-row-" + row.key.messageID.rawValue)
                        .inboxRowMotion(shrinking: shrinking.contains(row.key))
                }
                .onChange(of: observation, initial: true) { _, value in
                    if observations.last != value { observations.append(value) }
                }
            }
        }
    }

    private func rows() -> [InboxRequestRow] {
        let revision = useUpdate ? 2 : 1
        let items = (useUpdate ? updated : initial).map { label, score in
            #"""
            {"item_id":"\#(label)","rev":\#(revision),"sender":"fixture:motion",
             "request_revision":1,"seen":false,"message":{"title":"\#(label)","message_type":"fyi"},
             "files":[],"chat":{"started":false},"rank":{"key":"\#(label)","score":0.\#(score),"section":"current"}}
            """#
        }.joined(separator: ",")
        let snapshot = #"{"rev":\#(revision),"counts":{"unresolved":3},"items":[\#(items)]}"#
        guard let json = try? JSONValue.parse(Data(snapshot.utf8)),
              let page = try? APIInboxPage(json: json), page.items.count == 3 else { return [] }
        return InboxOrder.priority.sortedFYIs(page.items.map { item in
            let key = RequestKey(accountScope: ExactText("motion-fixture"), senderID: item.sender,
                                 messageID: item.itemID)
            return InboxRequestRow(key: key, title: item.itemID.rawValue,
                                   sender: item.sender.rawValue, status: "",
                                   declaredMessageType: .fyi,
                                   fyiPriorityScore: item.rank.score.flatMap { Double($0.lexeme) })
        })
    }
}
#endif

/// A single value supplies Progress swipe commands without retaining the parent view.
@MainActor
struct InboxProgressActions {
    let store: LivePresentationStore?

    func buttons(for row: InboxRequestRow, in tab: InboxWorkspaceTab) -> some View {
        InboxRowActionButtons(
            actions: row.progressRowActions(isLive: store?.isReadOnly == false, isReplied: tab == .replied),
            markSeen: { _ = store?.markProgressSeen(row.key, requestRevision: row.requestRevision) },
            retrySeen: { _ = store?.retrySeen(row.key, requestRevision: row.requestRevision) },
            dismiss: { store?.dismissProgressFromUser(row.key, revision: row.requestRevision) })
    }
}

struct InboxProgressSection: View {
    let rows: [InboxRequestRow]
    let totalCount: Int
    let tab: InboxWorkspaceTab
    let shrinking: Set<RequestKey>
    let rowSurface: Color
    let actions: InboxProgressActions
    @Binding var isExpanded: Bool
    @Environment(\.colorScheme) private var colorScheme

    private var designPalette: HarklightDesignSource.Appearance {
        HarklightDesignSystem.palette(for: colorScheme)
    }

    var body: some View {
        Section {
            ForEach(rows) { row in
                NavigationLink(value: InboxSelection.request(row.key)) {
                    ProgressMessageRow(title: row.title, progress: row.progress!,
                                       messageType: row.resolvedMessageType, metadata: row.messageMetadata,
                                       seenMark: row.seenSubmissionMark)
                        .padding(.horizontal, HarklightDesignSystem.shape(.rowHorizontalPadding))
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(designPalette.line).frame(height: 1)
                        }
                }
                .buttonStyle(.plain)
                .navigationLinkIndicatorVisibility(.hidden)
                .tag(InboxSelection.request(row.key))
                .id(InboxListRowScrollTarget(tab: tab, selection: .request(row.key)))
                .accessibilityValue(row.seenSubmissionMark.map { Text($0.label) } ?? Text(""))
                .accessibilityIdentifier("progress-row-\(row.key.messageID.rawValue)")
                .swipeActions(edge: .leading, allowsFullSwipe: false) {
                    actions.buttons(for: row, in: tab)
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    actions.buttons(for: row, in: tab)
                }
                .inboxRowMotion(shrinking: shrinking.contains(row.id))
            }
            if totalCount > 5 && !isExpanded {
                Button("More…") { isExpanded = true }
                    .harklightType(.more)
                    .foregroundStyle(designPalette.text)
                    .padding(.horizontal, HarklightDesignSystem.shape(.rowHorizontalPadding))
                    .padding(.vertical, HarklightDesignSystem.shape(.rowVerticalPadding))
                    .accessibilityIdentifier("progress-more")
            }
        } header: {
            Text("Progress · \(rows.count) of \(totalCount)")
                .harklightType(.sectionHeading)
                .foregroundStyle(designPalette.label)
                .textCase(nil)
                .padding(.horizontal, HarklightDesignSystem.shape(.rowHorizontalPadding))
                .padding(.vertical, 8)
                .accessibilityIdentifier("progress-header")
        }
        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
        .listRowSeparator(.hidden)
        .listRowBackground(rowSurface)
        .listSectionMargins(.vertical, 0)
    }
}

/// Shared message content keeps history and active rows visually consistent.
struct InboxMessageRowContent: View {
    let row: InboxItem
    let isSelected: Bool
    let tab: InboxWorkspaceTab
    var setImportanceMark: ((InboxRequestRow, ImportanceMark?) -> Void)? = nil

    var body: some View {
        let renderedRow: InboxRequestRow? = {
            var request: InboxRequestRow? = switch row {
            case let .request(request): request
            case let .example(_, response): response.inboxRow
            }
            request?.createdAt = row.postedAt
            return request
        }()
        if let request = renderedRow {
            NavigationLink(value: row.id) {
                InboxRowContent(row: request, selected: isSelected, messageTab: tab.messageTab,
                                setImportanceMark: setImportanceMark.map { set in { set(request, $0) } })
            }
            .buttonStyle(.plain)
            .navigationLinkIndicatorVisibility(.hidden)
        }
    }
}

/// The one swipe action an Inbox row offers. Seen is for FYIs, which have no
/// choices; a request offers No comment instead; Progress keeps Dismiss.
/// Rows that can't act here (Replied, retracted, already answered) have none.
enum InboxRowSwipeAction: Equatable {
    case dismissProgress
    case seen
    case noComment

    static func applicable(canDismissProgress: Bool, canAct: Bool,
                           canMarkSeen: Bool, canNoComment: Bool) -> InboxRowSwipeAction? {
        if canDismissProgress { return .dismissProgress }
        guard canAct else { return nil }
        if canMarkSeen { return .seen }
        if canNoComment { return .noComment }
        return nil
    }
}

/// Commands shared by active rows; the row never retains its parent view.
@MainActor
struct InboxMessageActions {
    let dismissProgress: (RequestKey, UInt64) -> Void
    let markSeen: (InboxSelection) -> Void
    let markNoComment: (InboxSelection) -> Void
    var markViewed: ((InboxRequestRow) -> Void)?
    var markUnviewed: ((InboxRequestRow) -> Void)?
    var setImportanceMark: ((InboxRequestRow, ImportanceMark?) -> Void)?
}

/// The person's Seen state is separate from the sender-facing trailing action.
@MainActor
struct PersonSeenSwipeAction: View {
    let seen: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if seen {
                Label("Mark Unseen", systemImage: "eye.slash")
            } else {
                Label("Mark Seen", systemImage: "eye")
            }
        }
        .accessibilityIdentifier(seen ? "inbox-mark-unviewed" : "inbox-mark-viewed")
    }
}

struct InboxMessageRow: View {
    let row: InboxItem
    let isSelected: Bool
    let tab: InboxWorkspaceTab
    let rowSurface: Color
    let actions: InboxMessageActions
    @Environment(\.colorScheme) private var colorScheme

    private var designPalette: HarklightDesignSource.Appearance {
        HarklightDesignSystem.palette(for: colorScheme)
    }

    var body: some View {
        let allowsFullSwipe: Bool = if case let .request(request) = row { !request.canDismissProgress } else { true }
        InboxMessageRowContent(row: row, isSelected: isSelected, tab: tab,
                               setImportanceMark: actions.setImportanceMark)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .tag(row.id)
            .swipeActions(edge: .trailing, allowsFullSwipe: allowsFullSwipe) {
                swipeActions
            }
            .swipeActions(edge: .leading, allowsFullSwipe: allowsFullSwipe) {
                if case let .request(request) = row, request.viewed != nil {
                    if !request.isProgress && !request.isRetracted {
                        if request.viewed == true, let markUnviewed = actions.markUnviewed {
                            PersonSeenSwipeAction(seen: true) { markUnviewed(request) }
                        } else if request.canMarkViewed, let markViewed = actions.markViewed {
                            PersonSeenSwipeAction(seen: false) { markViewed(request) }
                        }
                    }
                } else {
                    swipeActions
                }
            }
            .id(InboxListRowScrollTarget(tab: tab, selection: row.id))
            .accessibilityIdentifier(row.accessibilityID)
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            .listRowSeparator(.hidden)
            .listRowBackground(rowSurface)
    }

    @ViewBuilder
    private var swipeActions: some View {
        // Only the one action that applies, so a full swipe does what it shows.
        switch swipeAction {
        case .dismissProgress?:
            if case let .request(request) = row {
                Button {
                    actions.dismissProgress(request.key, request.requestRevision)
                } label: { Label("Dismiss", systemImage: "xmark") }
                .accessibilityIdentifier("progress-dismiss")
            }
        case .seen?:
            Button { actions.markSeen(row.id) } label: {
                if case let .request(request) = row, request.usesAcknowledgement {
                    Label("Acknowledge", systemImage: "checkmark")
                } else {
                    Label("Seen", systemImage: "eye")
                }
            }
            .tint(designPalette.teal)
            .accessibilityIdentifier("inbox-mark-seen")
        case .noComment?:
            Button { actions.markNoComment(row.id) } label: {
                Label("No comment", systemImage: "hand.raised")
            }
            .tint(designPalette.secondary)
            .accessibilityIdentifier("inbox-no-comment")
        case nil:
            EmptyView()
        }
    }

    private var swipeAction: InboxRowSwipeAction? {
        let canDismissProgress = if case let .request(request) = row { request.canDismissProgress } else { false }
        return InboxRowSwipeAction.applicable(
            canDismissProgress: canDismissProgress,
            canAct: tab.messageTab == .inbox && !row.belongsToReplied,
            canMarkSeen: row.canMarkSeen,
            canNoComment: row.canNoComment && !row.noCommentUnavailable)
    }
}

struct InboxRetractionHistoryRow: View {
    let row: InboxRequestRow
    let tab: InboxWorkspaceTab
    let isSelected: Bool
    let rowSurface: Color

    var body: some View {
        let item = InboxItem.request(row)
        InboxMessageRowContent(row: item, isSelected: isSelected, tab: tab)
            .tag(item.id)
            .id(InboxListRowScrollTarget(tab: tab, selection: item.id))
            .accessibilityIdentifier("expired-retraction-history-\(row.key.messageID.rawValue)")
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            .listRowSeparator(.hidden)
            .listRowBackground(rowSurface)
    }
}

struct InboxRetractionHistorySection: View {
    let rows: [InboxRequestRow]
    let tab: InboxWorkspaceTab
    let selected: InboxSelection?
    let shrinking: Set<RequestKey>
    let rowSurface: Color
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Section {
            ForEach(rows) { row in
                InboxRetractionHistoryRow(row: row, tab: tab, isSelected: selected == .request(row.key), rowSurface: rowSurface)
                    .inboxRowMotion(shrinking: shrinking.contains(row.id))
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            .listRowSeparator(.hidden)
            .listRowBackground(rowSurface)
        } header: {
            Text("Retracted history")
                .harklightType(.sectionHeading)
                .foregroundStyle(HarklightDesignSystem.palette(for: colorScheme).label)
                .textCase(nil)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("expired-retraction-history-header")
        }
    }
}

/// Expansion stays with the list so restoring a selected row can reveal it.
struct InboxRetractedSection: View {
    let rows: [InboxRetractionRow]
    let selected: InboxSelection?
    let shrinking: Set<InboxSelection>
    let rowSurface: Color
    let actions: InboxMessageActions
    @Binding var isExpanded: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.harklightReduceMotionOverride) private var reduceMotionOverride

    private var designPalette: HarklightDesignSource.Appearance {
        HarklightDesignSystem.palette(for: colorScheme)
    }

    var body: some View {
        let count = rows.count
        if count > 0 {
            Button {
                withAnimation((reduceMotionOverride ?? systemReduceMotion) ? nil : .default) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Text("Retracted")
                        .harklightType(.sectionHeading)
                    Text(count.formatted())
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.thinMaterial, in: Capsule())
                        .accessibilityHidden(true)
                    Spacer()
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(designPalette.label)
                .padding(.horizontal, HarklightDesignSystem.shape(.rowHorizontalPadding))
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("inbox-retracted-section")
            .accessibilityValue(Text(count.formatted()))
            .accessibilityHint(isExpanded ? Text("Collapses retracted messages") : Text("Expands retracted messages"))
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            .listRowSeparator(.hidden)
            .listRowBackground(rowSurface)
            if isExpanded {
                ForEach(rows) { row in
                    switch row {
                    case let .current(item):
                        InboxMessageRow(row: item, isSelected: selected == item.id, tab: .inbox,
                                        rowSurface: rowSurface, actions: actions)
                            .id(InboxNormalListDisplayEntry.ID.message(.row(item.id)))
                            .inboxRowMotion(shrinking: shrinking.contains(row.id))
                    case let .history(item):
                        InboxRetractionHistoryRow(row: item, tab: .inbox, isSelected: selected == .request(item.key), rowSurface: rowSurface)
                            .inboxRowMotion(shrinking: shrinking.contains(row.id))
                    }
                }
            }
        }
    }
}

/// The list keeps restoration and sort state; this row reports when children appear.
struct InboxThreadGroupRow: View {
    let members: [InboxItem]
    let selected: InboxSelection?
    let tab: InboxWorkspaceTab
    let group: InboxListRowScrollTarget
    let shrinking: Set<InboxSelection>
    let rowSurface: Color
    let actions: InboxMessageActions
    @Binding var isExpanded: Bool
    let memberVisibilityChanged: (InboxSelection, Bool) -> Void
    @Environment(\.colorScheme) private var colorScheme

    private var designPalette: HarklightDesignSource.Appearance {
        HarklightDesignSystem.palette(for: colorScheme)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            ForEach(members.map { InboxThreadListMember(item: $0, tab: tab) }) { member in
                InboxMessageRow(row: member.item, isSelected: selected == member.item.id, tab: tab,
                                rowSurface: rowSurface, actions: actions)
                    .inboxRowMotion(shrinking: shrinking.contains(member.item.id))
                    .onScrollVisibilityChange(threshold: 0.001) { isVisible in
                        memberVisibilityChanged(member.item.id, isVisible)
                    }
            }
        } label: {
            groupLabel
        }
        .tint(tab.messageTab == .replied ? designPalette.secondary : designPalette.link)
        .id(group)
        .accessibilityIdentifier("inbox-thread-group-\(members[0].accessibilityID)")
        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }

    private var groupLabel: some View {
        let sender = members.first.map { item -> String in
            switch item {
            case let .request(row): row.senderLabel
            case let .example(message, _): message.sender
            }
        } ?? String(localized: "Sender")
        return HStack(spacing: 10) {
            Image(systemName: "square.stack")
                .foregroundStyle(designPalette.label)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "\(members.count) messages from \(sender)"))
                    .harklightType(.more)
                    .foregroundStyle(tab.messageTab == .replied ? designPalette.secondary : designPalette.text)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(String(localized: "\(members.count) messages from \(sender), in one thread"))
    }
}

/// Reply rows receive presentation and commands, with no store or list-state input.
@MainActor
struct InboxReplyItemActions {
    let open: (RequestKey, ExactText?, UInt64?) -> Void
    let loadDiscussion: (RequestKey) async -> Void
    /// Marks the row's replies read; nil while they can't be marked yet.
    let markSeen: (() -> Void)?
}

struct InboxReplyItemRow: View {
    let reference: InboxViewListItem
    let tab: InboxWorkspaceTab
    let targetTurnID: ExactText?
    let content: ReplyItemNormalRowContent
    let rowSurface: Color
    let actions: InboxReplyItemActions
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button {
            let targetSequence = (reference.unseenCount ?? 0) > 0
                ? reference.openAtConversationSequence
                : reference.conversationSequence
            actions.open(reference.key, targetTurnID, targetSequence)
        } label: {
            content
        }
        .buttonStyle(.plain)
        .disabled(targetTurnID == nil)
        .task(id: targetTurnID == nil) {
            guard targetTurnID == nil else { return }
            await actions.loadDiscussion(reference.key)
        }
        .tint(.clear)
        // The same Seen swipe as message rows: read through the row's newest
        // reply, which takes the row out of the list.
        .swipeActions(edge: .trailing, allowsFullSwipe: true) { seenButton }
        .swipeActions(edge: .leading, allowsFullSwipe: true) { seenButton }
        .tag(InboxSelection.request(reference.key))
        .id(InboxListRowScrollTarget(tab: tab,
                                     selection: .request(reference.key),
                                     placement: .normalReplyItem))
        .accessibilityIdentifier("normal-reply-item-\(reference.key.messageID.rawValue)")
        .accessibilityValue(Text("\(reference.unseenCount ?? 0) unread"))
        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
        .listRowSeparator(.hidden)
        .listRowBackground(rowSurface)
    }

    private var seenButton: some View {
        Button { actions.markSeen?() } label: {
            Label("Seen", systemImage: "eye")
        }
        .disabled(actions.markSeen == nil)
        .tint(HarklightDesignSystem.palette(for: colorScheme).teal)
        .accessibilityIdentifier("inbox-mark-seen")
    }
}

struct InboxList: View {
    let tab: InboxWorkspaceTab
    let rows: [InboxItem]
    /// The store build behind `rows` (`inboxRowsBuild`); nil for local
    /// examples. It keys the list projections kept in `listModel`.
    var rowsBuild: UInt64? = nil
    let warnings: [String]
    var fyiInboxRow: FYIInboxRow? = nil
    var progressInboxRow: ProgressInboxRow? = nil
    /// With the Progress page, the list shows one Progress entry instead of its Progress section.
    var showsProgressPage = false
    var activeFYIsOnly = false
    var inboxOrder: Binding<InboxOrder>? = nil
    var showsBasicOrderMarker = false
    var isRefreshing = false
    var refreshInbox: (@MainActor () async -> Void)? = nil
    let conversationStore: LivePresentationStore?
    let replyItemAreaStore: ReplyItemAreaStore?
    let openReplyItem: (RequestKey, ExactText?, UInt64?) -> Void
    @Binding var selected: InboxSelection?
    @Binding var workspaceTab: InboxWorkspaceTab
    @Binding var search: String
    let lastViewedSelection: InboxSelection?
    let restoreLastViewed: Bool
    let didRestoreLastViewed: () -> Void
    let showSettings: () -> Void
    let markSeen: (InboxSelection) -> Void
    let markNoComment: (InboxSelection) -> Void
    var setImportanceMark: ((InboxRequestRow, ImportanceMark?) -> Void)? = nil
    let fetchOlderInboxPage: (() async -> Bool)?
    let notificationNavigation: NativeInboxNavigation?
    var notificationPendingPresentation: InboxNotificationPendingPresentation? = nil
    let triggerNotification: (() -> Void)?
    var showsNotificationTestActionWithRows = false
    /// Whether the window is regular width, so the list is the split view's
    /// floating sidebar. Read from the scene by the owner: inside a split
    /// view the sidebar column itself always reports a compact width.
    var isRegularSidebar = false
    @Environment(\.colorScheme) private var colorScheme
    @State private var canRequestOlderPageOnDrag = false
    @State private var isUserScrolling = false
    @State private var requestedInGesture = false
    @State private var isFetchingOlderPage = false
    @State private var sidebarRefreshArmed = false
    @State private var expandedThreadGroups: Set<InboxListEntryID> = []
    @State private var sortScroll = InboxSortScrollState()
    @State private var isProgressExpanded = false
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.harklightReduceMotionOverride) private var reduceMotionOverride
    @State private var isRetractedExpanded = false
    @State private var lastViewedReplyTarget: RequestKey?
    /// Set while the restore waits for the last viewed message's answer to
    /// finish sending (see `LastViewedRestorePlan.Step.waitForAnswer`).
    @State private var restoreWaitedForAnswer = false
    @State private var restoreWaitingForMount = false
    @State private var visibleThreadGroups: Set<InboxListRowScrollTarget> = []
    /// How many History entries are shown; see `pagedHistory`.
    @State private var shownHistory = InboxNormalListProjection.historyPageSize
    // A plain reference: keeping a result must not invalidate the view.
    @State private var listModel = InboxListModel()

    private enum AnimatedRow: Identifiable {
        case progress(InboxRequestRow)
        case normal(InboxNormalListDisplayEntry)
        case member(group: InboxListEntryID, item: InboxItem)
        case history(InboxRequestRow)
        case retraction(InboxRetractionRow)
        case digest(FYIInboxRow)

        enum ID: Hashable {
            case progress(RequestKey)
            case normal(InboxNormalListDisplayEntry.ID)
            case member(InboxListEntryID, InboxSelection)
            case history(RequestKey)
            case retraction(InboxSelection)
            case digest
        }

        var id: ID {
            switch self {
            case let .progress(row): .progress(row.id)
            case let .normal(entry): .normal(entry.id)
            case let .member(group, item): .member(group, item.id)
            case let .history(row): .history(row.id)
            case let .retraction(row): .retraction(row.id)
            case .digest: .digest
            }
        }

        var requestKeys: [RequestKey] {
            switch self {
            case let .progress(row): [row.key]
            case let .normal(.message(entry)):
                entry.members.compactMap(Self.requestKey)
            case let .member(_, item): Self.requestKey(item).map { [$0] } ?? []
            default: []
            }
        }

        private static func requestKey(_ item: InboxItem) -> RequestKey? {
            if case let .request(row) = item { return row.key }
            return nil
        }
    }

    private struct NormalReplyItemListRow: Identifiable {
        let reference: InboxViewListItem
        let projection: ReplyItemNormalRow?
        let parent: InboxRequestRow?

        var id: RequestKey { reference.key }
        var parentTitle: String { parent?.title ?? reference.key.messageID.rawValue }
        var senderLabel: String {
            InboxRequestRow.replySenderLine(parent: parent, senderID: reference.key.senderID.rawValue)
        }
    }

    private var designPalette: HarklightDesignSource.Appearance {
        HarklightDesignSystem.palette(for: colorScheme)
    }

    /// Rows sit on the page background in a compact width. In a regular width
    /// the list is in the system's floating glass sidebar, so rows leave the
    /// glass showing.
    private var rowSurface: Color {
        isRegularSidebar ? .clear : designPalette.background
    }


    private var listTint: Color {
        guard let selected,
              let item = rows.first(where: { $0.id == selected }) else {
            return designPalette.link
        }
        return designPalette.openRowFill(item.resolvedMessageType)
    }

    private func filteredRows(in tab: InboxWorkspaceTab) -> [InboxItem] {
        if showsFreeOrder || normalOrder == .posted {
            return normalListEntries.flatMap { entry -> [InboxItem] in
                guard case let .message(message) = entry else { return [] }
                return message.members
            }
        }
        return InboxListProjection.filteredRows(rows, in: tab, search: search)
    }

    private var showsFreeOrder: Bool {
        tab == .inbox && InboxFreeOrder.isSupported(
            version: conversationStore?.presentation.inboxFreeOrderVersion,
            items: conversationStore?.presentation.inboxViewListItems)
    }

    private var freeHistoryIDs: Set<InboxNormalListDisplayEntry.ID> {
        InboxListModel.freeHistoryIDs(tab: tab,
            serverItems: conversationStore?.presentation.inboxViewListItems,
            freeOrderVersion: conversationStore?.presentation.inboxFreeOrderVersion)
    }

    private var showsInboxSort: Bool {
        tab == .inbox && inboxOrder != nil && search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var sortScrollContext: InboxSortScrollState.Context {
        .init(selection: selected, search: search, tab: workspaceTab, order: inboxOrder?.wrappedValue)
    }

    private var normalOrder: InboxOrder {
        guard showsInboxSort, let inboxOrder else { return .priority }
        return inboxOrder.wrappedValue
    }

    private var normalListEntries: [InboxNormalListDisplayEntry] { projected.entries }

    /// The list's row projections. They are derived from every row, and the
    /// body reads them several times per evaluation, so they are kept until
    /// the rows, the tab, the search, the order, the server list, the local
    /// replies or the Progress flag change.
    private var projected: InboxListProjected {
        let progressEnabled = NativeRelayLifecycle.shared.featureFlags.isEnabled(.progressInbox)
        let key = InboxListModel.ListKey(rowsBuild: rowsBuild, tab: tab, search: search,
            activeFYIsOnly: activeFYIsOnly, hasFYIInboxRow: fyiInboxRow != nil, order: normalOrder,
            serverItems: conversationStore?.presentation.inboxViewListItems,
            freeOrderVersion: conversationStore?.presentation.inboxFreeOrderVersion,
            replyEntries: tab == .inbox ? replyItemAreaStore?.entries ?? [] : [],
            progressEnabled: progressEnabled)
        return listModel.projected(rows: rows, key: key,
            rowForReply: { conversationStore?.inboxRow(for: $0) },
            locallyReadThrough: { InboxReplyObservation.readThrough(for: $0, in: conversationStore) },
            replyReceiptDate: { normalReplyProjection(for: $0)?.receivedAt })
    }

    private var matchingExpiredRetractionRows: [InboxRequestRow] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, let conversationStore else { return [] }
        let isRepliedTab = tab.messageTab == .replied
        return conversationStore.expiredRetractionSearchRows.filter { row in
            let item = InboxItem.request(row)
            return item.usesNormalMessageList &&
                item.belongsToReplied == isRepliedTab && item.matchesSearch(query)
        }
    }

    private func normalReplyProjection(for reference: InboxViewListItem) -> ReplyItemNormalRow? {
        InboxReplyObservation.row(for: reference, in: conversationStore)
    }

    private func normalReplyItemRow(_ reference: InboxViewListItem,
                                   in tab: InboxWorkspaceTab,
                                   selected isSelected: Bool,
                                   local: ReplyItemEntry?) -> some View {
        let parent = conversationStore?.inboxRow(for: reference.key) ?? rows.compactMap { item -> InboxRequestRow? in
            guard case let .request(row) = item, row.key == reference.key else { return nil }
            return row
        }.first
        let item = NormalReplyItemListRow(
            reference: reference,
            projection: normalReplyProjection(for: reference),
            parent: parent)
        let targetTurnID = item.projection?.openTargetTurnID ?? local?.earliestUnseenReply?.turnID
        let readThrough = conversationStore == nil ? nil
            : ReplyItemDismissal.readThroughTurnID(reference: reference,
                projection: item.projection, local: local)
        return InboxReplyItemRow(reference: reference, tab: tab, targetTurnID: targetTurnID,
            content: ReplyItemNormalRowContent(
                reference: item.reference,
                perReplyPriorities: parent?.inboxReplyPriorities ?? [:],
                localPriority: local.flatMap { entry in
                    ReplyItemPriorityProjection.display(for: entry,
                        perReplyScores: parent?.inboxReplyScores ?? [:],
                        perReplyPriorities: parent?.inboxReplyPriorities ?? [:],
                        serverListItems: conversationStore?.presentation.inboxViewListItems)
                },
                quote: item.projection?.quotedReply.text.rawValue ?? local?.newestUnseenReply?.text,
                parentTitle: item.parentTitle,
                senderLabel: item.senderLabel,
                date: reference.postedAt(fallingBackTo: item.projection?.receivedAt ?? local?.receivedAt),
                selected: isSelected),
            rowSurface: rowSurface,
            actions: InboxReplyItemActions(
                open: { key, turnID, sequence in
                    lastViewedReplyTarget = key
                    openReplyItem(key, turnID, sequence)
                },
                loadDiscussion: { [store = conversationStore] key in
                    _ = await store?.loadDiscussionOnOpen(key)
                },
                markSeen: readThrough.map { turnID in
                    { [store = conversationStore] in
                        store?.markConversationRead(reference.key, through: turnID)
                    }
                }))
    }

    private var brandAndStatusHeader: some View {
        HStack(spacing: HarklightDesignSystem.shape(.brandHeaderStatusGap)) {
            HarklightBrand().accessibilityIdentifier("inbox-brand")
            if isRefreshing {
                // Refreshing is status, not a control: a plain spinner with no
                // capsule or button chrome around it.
                ProgressView()
                    .controlSize(.small)
                    .tint(designPalette.label)
                    .accessibilityLabel("Refreshing")
                    .accessibilityIdentifier("inbox-refreshing-badge")
            }
        }
    }

    private var settingsButton: some View {
        Button(action: showSettings) {
            Label("Settings", systemImage: "gearshape")
                .labelStyle(.iconOnly)
                .foregroundStyle(designPalette.text)
        }
        .tint(designPalette.text)
            .accessibilityIdentifier("inbox-settings")
    }

    private func restoreLastViewed(using proxy: ScrollViewProxy, in tab: InboxWorkspaceTab) {
        guard restoreLastViewed else { return }
        let requestedReplyTarget: RequestKey? = if case let .request(key)? = lastViewedSelection,
                                                     lastViewedReplyTarget == key {
            key
        } else {
            nil
        }
        let step = LastViewedRestorePlan.next(
            hasLastViewed: lastViewedSelection != nil,
            replyTargetRequested: requestedReplyTarget != nil,
            replyEntryListed: requestedReplyTarget.map { key in
                normalListEntries.contains(where: { $0.id == .reply(key) })
            } ?? false,
            otherReplyTargetPending: lastViewedReplyTarget != nil,
            inRows: lastViewedSelection.map { selection in rows.contains(where: { $0.id == selection }) } ?? false,
            inProgress: lastViewedSelection.map { selection in
                projected.progressRows.contains(where: { InboxSelection.request($0.key) == selection })
            } ?? false,
            inTabRows: lastViewedSelection.map { selection in
                filteredRows(in: tab).contains(where: { $0.id == selection })
            } ?? false,
            searchIsEmpty: search.isEmpty,
            answerInFlight: lastViewedAnswerInFlight,
            waitedForAnswer: restoreWaitedForAnswer)
        switch step {
        case .wait:
            return
        case .waitForAnswer:
            if !restoreWaitedForAnswer {
                restoreWaitedForAnswer = true
                UIDiagnostics.shared.record("list.restoreWaitsForAnswer last=\(UIDiagnostics.describe(lastViewedSelection))")
            }
        case .finish:
            if lastViewedSelection != nil {
                UIDiagnostics.shared.record("list.restoreGivesUp last=\(UIDiagnostics.describe(lastViewedSelection))")
            }
            finishLastViewedRestore()
        case .revealProgress:
            guard let lastViewedSelection else { return }
            isProgressExpanded = true
            proxy.scrollTo(InboxListRowScrollTarget(tab: tab, selection: lastViewedSelection), anchor: .center)
            finishLastViewedRestore()
        case .scrollToReplyItem:
            guard let lastViewedSelection else { return }
            proxy.scrollTo(InboxListRowScrollTarget(tab: tab,
                selection: lastViewedSelection, placement: .normalReplyItem), anchor: .center)
            lastViewedReplyTarget = nil
            finishLastViewedRestore()
        case .clearSearch:
            UIDiagnostics.shared.record("list.restoreClearsSearch search=\(search) last=\(UIDiagnostics.describe(lastViewedSelection))")
            search = ""
        case let .scrollToRow(asReplyItem):
            guard let lastViewedSelection else { return }
            if !asReplyItem {
                expandThreadContaining(lastViewedSelection, in: tab)
            }
            if restoreWaitedForAnswer, !asReplyItem {
                // Desired rows can lead the animated list. Its staged target
                // task will scroll only after insertion and thread expansion.
                restoreWaitingForMount = true
                return
            }
            proxy.scrollTo(InboxListRowScrollTarget(
                tab: tab,
                selection: lastViewedSelection,
                placement: asReplyItem ? .normalReplyItem : .normal), anchor: .center)
            lastViewedReplyTarget = nil
            finishLastViewedRestore()
        }
    }

    private func finishLastViewedRestore() {
        restoreWaitedForAnswer = false
        restoreWaitingForMount = false
        didRestoreLastViewed()
    }

    private func scrollMountedRestore(_ target: InboxSortScrollTarget,
                                      using proxy: ScrollViewProxy, in tab: InboxWorkspaceTab) async {
        // Let the staged List install this data ID, as with scrolling after sort.
        await Task.yield()
        guard !Task.isCancelled, restoreLastViewed, restoreWaitingForMount,
              workspaceTab == tab else { return }
        switch target {
        case let .row(row):
            let displayID: InboxNormalListDisplayEntry.ID
            if row.placement == .normalReplyItem, case let .request(key) = row.selection {
                displayID = .reply(key)
            } else {
                displayID = .message(.row(row.selection))
            }
            proxy.scrollTo(displayID, anchor: .center)
            lastViewedReplyTarget = nil
            finishLastViewedRestore()
        case let .thread(group, member):
            if visibleThreadGroups.contains(group) {
                proxy.scrollTo(member, anchor: .center)
                lastViewedReplyTarget = nil
                finishLastViewedRestore()
            } else {
                // Bring the expanded group into view first. Its first visible
                // child finishes the scroll once the staged target is present.
                proxy.scrollTo(group, anchor: .center)
            }
        }
    }

    /// Whether the last viewed message's answer (or no-comment reply) is still
    /// sending. A sending answer can take the row out of the list briefly.
    private var lastViewedAnswerInFlight: Bool {
        guard case let .request(key)? = lastViewedSelection,
              let phase = conversationStore?.submissionPhases[key],
              phase.kind == .answer || phase.kind == .noComment,
              case .sending = phase.phase else { return false }
        return true
    }

    /// When a filter shrinks the list while it is scrolled down, the lazy stack
    /// can keep its old visible range and draw none of the matching rows, so a
    /// filter change starts the list again at its first row.
    private struct WarningScrollTarget: Hashable {
        let message: String
        let occurrence: Int
    }

    private var warningRows: [WarningScrollTarget] {
        var counts: [String: Int] = [:]
        return warnings.map { message in
            let occurrence = counts[message, default: 0]
            counts[message] = occurrence + 1
            return WarningScrollTarget(message: message, occurrence: occurrence)
        }
    }

    private func showFirstRow(using proxy: ScrollViewProxy, in tab: InboxWorkspaceTab) {
        if tab == .inbox {
            for entry in InboxNormalListProjection.inboxSections(normalListEntries).mixed {
                switch entry {
                case .heading: continue
                case let .reply(reference):
                    proxy.scrollTo(InboxListRowScrollTarget(tab: tab,
                        selection: .request(reference.key), placement: .normalReplyItem), anchor: .top)
                case let .message(message):
                    let first = message.members[0]
                    expandThreadContaining(first.id, in: tab)
                    proxy.scrollTo(InboxListRowScrollTarget(tab: tab, selection: first.id), anchor: .top)
                }
                return
            }
            return
        }
        guard let first = filteredRows(in: tab).first else { return }
        expandThreadContaining(first.id, in: tab)
        proxy.scrollTo(InboxListRowScrollTarget(tab: tab, selection: first.id), anchor: .top)
    }

    private func expandThreadContaining(_ selection: InboxSelection, in tab: InboxWorkspaceTab) {
        let entries: [InboxListEntry] = if showsFreeOrder || normalOrder == .posted {
            normalListEntries.compactMap {
                guard case let .message(message) = $0 else { return nil }
                return message
            }
        } else {
            InboxListProjection.visibleEntries(rows, in: tab, search: search)
        }
        guard let group = entries
            .first(where: { entry in
                guard case .thread = entry else { return false }
                return entry.members.contains { $0.id == selection }
            }) else { return }
        expandedThreadGroups.insert(group.id)
    }

    private func scrollAfterSort(_ request: InboxSortScrollState.Request,
                                 using proxy: ScrollViewProxy, in tab: InboxWorkspaceTab) async {
        // Each order has its own list positions. Scroll after the new list is installed.
        await Task.yield()
        guard !Task.isCancelled, sortScroll.accepts(request, in: sortScrollContext),
              workspaceTab == tab, showsInboxSort else { return }
        switch request.target {
        case let .row(row):
            // Use the data ID so the list can find a row that has not been laid out yet.
            let displayID: InboxNormalListDisplayEntry.ID
            if row.placement == .normalReplyItem, case let .request(key) = row.selection {
                displayID = .reply(key)
            } else {
                displayID = .message(.row(row.selection))
            }
            proxy.scrollTo(displayID, anchor: .center)
            sortScroll.cancel()
        case let .thread(group, _):
            proxy.scrollTo(group, anchor: .center)
        }
    }

    private func openSettings() {
        showSettings()
    }

    private var diagnosticSummary: String {
        let selectedMessageTab = tab.messageTab
        let inTab = rows.filter { $0.belongsToReplied == (selectedMessageTab == .replied) }
        let filtered = filteredRows(in: tab).map { row -> String in
            let missingRow: Bool = if case let .example(_, response) = row { response.inboxRow == nil } else { false }
            return row.accessibilityID + (missingRow ? ":empty" : "")
        }
        return [
            "search=\(search) workspaceTab=\(workspaceTab) listTab=\(tab) tab=\(selectedMessageTab.rawValue)",
            "restoreLastViewed=\(restoreLastViewed) lastViewed=\(UIDiagnostics.describe(lastViewedSelection)) selected=\(UIDiagnostics.describe(selected))",
            "refreshAvailable=\(refreshInbox != nil) isRefreshing=\(isRefreshing)",
            "rows=\(rows.count) inTab=\(inTab.count) filtered=\(filtered)",
        ].joined(separator: " | ")
    }

    private func requestOlderPage() {
        guard !requestedInGesture, !isFetchingOlderPage,
              fetchOlderInboxPage != nil else { return }
        requestedInGesture = true
        // Animate the loading row in and out: an unanimated content-size change
        // while the list is displaced past its extents clamps the offset and
        // reads as a snap instead of the native elastic settle.
        withAnimation { isFetchingOlderPage = true }
    }

    private func inboxScrollMetrics(from geometry: ScrollGeometry) -> InboxScrollMetrics {
        let top: CGFloat = geometry.contentOffset.y + geometry.contentInsets.top
        let extent: CGFloat = max(0, geometry.contentSize.height - geometry.containerSize.height +
            geometry.contentInsets.top + geometry.contentInsets.bottom)
        let distanceToBottom: CGFloat = max(0, extent - top)
        return InboxScrollMetrics(offsetY: geometry.contentOffset.y,
                                  distanceToBottom: distanceToBottom,
                                  contentFits: extent == 0,
                                  pulledPastRefreshThreshold: top <= -60)
    }

    private func updateScrollMetrics(from oldMetrics: InboxScrollMetrics,
                                     to newMetrics: InboxScrollMetrics) {
        if isRegularSidebar, refreshInbox != nil, isUserScrolling, !isRefreshing,
           newMetrics.pulledPastRefreshThreshold {
            sidebarRefreshArmed = true
        }
        let canPageOnDrag = newMetrics.contentFits || newMetrics.distanceToBottom <= 80
        // Pixel offsets are for this callback only; publishing each one invalidates the list.
        if canRequestOlderPageOnDrag != canPageOnDrag {
            canRequestOlderPageOnDrag = canPageOnDrag
        }
        guard isUserScrolling,
              newMetrics.offsetY > oldMetrics.offsetY + 1,
              newMetrics.distanceToBottom <= 80 else { return }
        requestOlderPage()
    }

    private func updateScrollPhase(from oldPhase: ScrollPhase, to newPhase: ScrollPhase) {
        if newPhase == .interacting { sidebarRefreshArmed = false }
        if oldPhase == .interacting, newPhase != .interacting {
            let shouldRefresh = sidebarRefreshArmed
            sidebarRefreshArmed = false
            if shouldRefresh, isRegularSidebar, !isRefreshing, let refreshInbox {
                Task { await refreshInbox() }
            }
        }
        let scrolling: Bool = newPhase == .interacting || newPhase == .decelerating
        if scrolling && !isUserScrolling { requestedInGesture = false }
        if isUserScrolling != scrolling { isUserScrolling = scrolling }
        if oldPhase == .interacting && !scrolling { requestedInGesture = false }
    }

    private var listSelection: Binding<InboxSelection?>? {
        $selected
    }

    private func listRow(for row: InboxItem, in tab: InboxWorkspaceTab) -> some View {
        InboxMessageRow(row: row, isSelected: selected == row.id, tab: tab, rowSurface: rowSurface,
            actions: InboxMessageActions(
                dismissProgress: { [store = conversationStore] key, revision in
                    store?.dismissProgressFromUser(key, revision: revision)
                }, markSeen: markSeen,
                markNoComment: markNoComment, markViewed: markViewed, markUnviewed: markUnviewed,
                setImportanceMark: setImportanceMark))
    }

    private func markViewed(_ row: InboxRequestRow) {
        conversationStore?.setRowSeen(row, seen: true)
    }

    private var markUnviewed: ((InboxRequestRow) -> Void)? {
        guard let store = conversationStore, store.supportsMarkUnseen else { return nil }
        return { store.setRowSeen($0, seen: false) }
    }

    private func threadExpansionBinding(for id: InboxListEntryID) -> Binding<Bool> {
        Binding(
            get: { expandedThreadGroups.contains(id) },
            set: { isExpanded in
                if isExpanded {
                    expandedThreadGroups.insert(id)
                } else {
                    expandedThreadGroups.remove(id)
                }
            })
    }

    @ViewBuilder
    private func normalListRow(_ entry: InboxNormalListDisplayEntry,
                               in tab: InboxWorkspaceTab,
                               localReplies: [RequestKey: ReplyItemEntry],
                               threadMembers: [InboxListEntryID: [InboxItem]],
                               shrinking: Set<AnimatedRow.ID>,
                               using proxy: ScrollViewProxy) -> some View {
        switch entry {
        case let .heading(heading):
            VStack(alignment: .leading, spacing: 4) {
                Text(heading.title)
                    .harklightType(.sectionHeading)
                    .accessibilityAddTraits(.isHeader)
                if let explanation = heading.explanation {
                    Text(explanation).harklightType(.newStatus)
                }
            }
            .foregroundStyle(designPalette.label)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            .listRowSeparator(.hidden)
            .listRowBackground(rowSurface)
        case let .message(messageEntry):
            switch messageEntry {
            case let .row(row):
                listRow(for: row, in: tab)
            case let .thread(_, originalMembers):
                let members = threadMembers[messageEntry.id] ?? originalMembers
                let request = sortScroll.pending
                let group = InboxListRowScrollTarget(tab: tab, selection: members[0].id, placement: .threadGroup)
                InboxThreadGroupRow(members: members, selected: selected, tab: tab, group: group,
                    shrinking: Set(shrinking.compactMap { row in
                        if case let .member(id, selection) = row, id == messageEntry.id { return selection }
                        return nil
                    }), rowSurface: rowSurface,
                    actions: InboxMessageActions(
                        dismissProgress: { [store = conversationStore] key, revision in
                            store?.dismissProgressFromUser(key, revision: revision)
                        }, markSeen: markSeen, markNoComment: markNoComment, markViewed: markViewed,
                        markUnviewed: markUnviewed, setImportanceMark: setImportanceMark),
                    isExpanded: threadExpansionBinding(for: messageEntry.id)) { memberSelection, isVisible in
                    guard memberSelection == members[0].id else { return }
                    if isVisible { visibleThreadGroups.insert(group) }
                    else { visibleThreadGroups.remove(group) }
                    if isVisible, restoreLastViewed, restoreWaitingForMount,
                       workspaceTab == tab, let lastViewedSelection,
                       members.contains(where: { $0.id == lastViewedSelection }) {
                        proxy.scrollTo(InboxListRowScrollTarget(tab: tab, selection: lastViewedSelection),
                                       anchor: .center)
                        lastViewedReplyTarget = nil
                        finishLastViewedRestore()
                    }
                    // The children are ready to scroll once the first one is visible.
                    guard isVisible,
                          let request, case let .thread(expectedGroup, target) = request.target,
                          expectedGroup == group, sortScroll.accepts(request, in: sortScrollContext),
                          members.contains(where: { $0.id == target.selection }),
                          workspaceTab == tab, showsInboxSort else { return }
                    proxy.scrollTo(target, anchor: .center)
                    sortScroll.cancel()
                }
            }
        case let .reply(reference):
            let selection = InboxSelection.request(reference.key)
            normalReplyItemRow(reference, in: tab,
                               selected: selected == selection || lastViewedSelection == selection,
                               local: localReplies[reference.key])
        }
    }

    private func retractedSection(rows: [InboxRetractionRow], shrinking: Set<AnimatedRow.ID>) -> some View {
        InboxRetractedSection(rows: rows, selected: selected,
            shrinking: Set(shrinking.compactMap { row in
                if case let .retraction(id) = row { return id }
                return nil
            }), rowSurface: rowSurface,
            actions: InboxMessageActions(
                dismissProgress: { [store = conversationStore] key, revision in
                    store?.dismissProgressFromUser(key, revision: revision)
                }, markSeen: markSeen,
                markNoComment: markNoComment),
            isExpanded: $isRetractedExpanded)
    }

    @ViewBuilder
    private func listContent(for tab: InboxWorkspaceTab,
                             using proxy: ScrollViewProxy) -> some View {
        let projection = projected
        let progressRows = projection.progressRows
        let shownProgressRows = showsProgressPage ? []
            : ProgressInboxProjection.shown(progressRows, expanded: isProgressExpanded)
        let localReplies = projection.localReplies
        let sections = projection.sections
        let historyIDs = freeHistoryIDs
        let isRepliedList = tab.messageTab == .replied
        let paged = InboxNormalListProjection.pagedHistory(sections.mixed, shownHistory: shownHistory,
            keeping: [selected, lastViewedSelection].compactMap { $0 }) { entry in
            if isRepliedList { return true }
            if case let .heading(heading) = entry { return heading.state == .history }
            return historyIDs.contains(entry.id)
        }
        let normalEntries = paged.entries
        let history = matchingExpiredRetractionRows
        let retractionRows = tab == .inbox
            ? InboxNormalListProjection.retractedRows(current: sections.retracted, history: history,
                order: inboxOrder?.wrappedValue ?? .priority,
                serverItems: conversationStore?.presentation.inboxViewListItems).map(AnimatedRow.retraction)
            : history.map(AnimatedRow.history)
        let digest = search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? fyiInboxRow.map { [AnimatedRow.digest($0)] } ?? [] : []
        let normalRows = normalEntries.flatMap { entry -> [AnimatedRow] in
            guard case let .message(group) = entry, case let .thread(_, members) = group,
                  expandedThreadGroups.contains(group.id) else { return [.normal(entry)] }
            return [.normal(entry)] + members.map { .member(group: group.id, item: $0) }
        }
        let desired = digest + shownProgressRows.map(AnimatedRow.progress)
            + normalRows + retractionRows
        let pending = Set(rows.compactMap { item -> RequestKey? in
            guard case let .request(row) = item,
                  row.hidesDuringInboxSubmission || row.hasFailedResponse || row.seenFlagFailed else { return nil }
            return row.key
        })
        AnimatedInboxRows(rows: desired, rollbackKeys: pending, requestKeys: \.requestKeys,
                          quietGeneration: shownHistory) {
            shown, shrinking in
            stagedList(for: tab, using: proxy, shown: shown, shrinking: shrinking,
                       progressRowCount: progressRows.count, localReplies: localReplies,
                       desiredNormalEntries: normalEntries, loadsMoreHistoryAfter: paged.loadsMoreAfter,
                       shownHistoryLimit: paged.shown)
        }
        .id(tab)
    }

    private func stagedList(for tab: InboxWorkspaceTab, using proxy: ScrollViewProxy,
                            shown: [AnimatedRow], shrinking: Set<AnimatedRow.ID>,
                            progressRowCount: Int, localReplies: [ReplyItemEntry],
                            desiredNormalEntries: [InboxNormalListDisplayEntry],
                            loadsMoreHistoryAfter: InboxNormalListDisplayEntry.ID?,
                            shownHistoryLimit: Int) -> some View {
        let repliesByParent = Dictionary(uniqueKeysWithValues: localReplies.map { ($0.parent, $0) })
        let shownProgressRows = shown.compactMap {
            if case let .progress(row) = $0 { return row }
            return nil
        }
        let normalEntries = shown.compactMap {
            if case let .normal(entry) = $0 { return entry }
            return nil
        }
        var threadMembers: [InboxListEntryID: [InboxItem]] = [:]
        for case let .member(group, item) in shown {
            threadMembers[group, default: []].append(item)
        }
        let retractionRows = shown.compactMap {
            if case let .retraction(row) = $0 { return row }
            return nil
        }
        let historyRows = shown.compactMap {
            if case let .history(row) = $0 { return row }
            return nil
        }
        let digest = shown.compactMap {
            if case let .digest(row) = $0 { return row }
            return nil
        }.first
        let pendingRestoreScroll = restoreLastViewed && restoreWaitingForMount
            ? LastViewedRestorePlan.renderedScrollTarget(lastViewedSelection, in: tab,
                entries: normalEntries, threadMembers: threadMembers, expandedGroups: expandedThreadGroups)
            : nil
        let pendingSortScroll = sortScroll.pending
        let historyIDs = freeHistoryIDs
        return List(selection: listSelection) {
            if let digest {
                digest
                    .inboxRowMotion(shrinking: shrinking.contains(.digest))
                    .listRowInsets(EdgeInsets(top: HarklightDesignSystem.shape(.fyiDigestTopInset),
                                              leading: HarklightDesignSystem.shape(.fyiDigestHorizontalInset),
                                              bottom: HarklightDesignSystem.shape(.fyiDigestBottomInset),
                                              trailing: HarklightDesignSystem.shape(.fyiDigestHorizontalInset)))
                    .listRowSeparator(.hidden)
                    .listRowBackground(rowSurface)
            }
            if let progressInboxRow {
                progressInboxRow
                    .listRowInsets(EdgeInsets(top: HarklightDesignSystem.shape(.fyiDigestTopInset),
                                              leading: HarklightDesignSystem.shape(.fyiDigestHorizontalInset),
                                              bottom: HarklightDesignSystem.shape(.fyiDigestBottomInset),
                                              trailing: HarklightDesignSystem.shape(.fyiDigestHorizontalInset)))
                    .listRowSeparator(.hidden)
                    .listRowBackground(rowSurface)
            }
            if tab == .inbox { ErrorLogInboxBannerRows() }
            ForEach(warningRows, id: \.self) { warning in
                Text(warning.message)
                    .font(.footnote)
                    .foregroundStyle(.hkSecondary)
                    .accessibilityIdentifier("inbox-warning-message")
                    .id(warning)
            }
            if tab == .inbox, let route = notificationNavigation, route.isPending {
                let rowState = notificationPendingPresentation.flatMap {
                    $0.serial == route.serial ? $0.listRowState : nil
                } ?? .invalid
                NavigationLink(value: InboxSelection.notificationPending(route.serial)) {
                    InboxNotificationPendingListRow(state: rowState)
                }
                .buttonStyle(.plain)
                .navigationLinkIndicatorVisibility(.hidden)
                .listRowSeparator(.hidden)
                .accessibilityIdentifier("notification-pending-row")
            }
            if !shownProgressRows.isEmpty {
                InboxProgressSection(rows: shownProgressRows, totalCount: progressRowCount, tab: tab,
                    shrinking: Set(shrinking.compactMap { row in
                        if case let .progress(key) = row { return key }
                        return nil
                    }),
                    rowSurface: rowSurface, actions: InboxProgressActions(store: conversationStore),
                    isExpanded: $isProgressExpanded)
            }
            if tab == .inbox && showsBasicOrderMarker && !showsFreeOrder && normalOrder == .priority {
                Text("Basic order")
                    .harklightType(.sectionHeading)
                    .foregroundStyle(designPalette.label)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .listRowSeparator(.hidden)
                    .accessibilityIdentifier("inbox-basic-order")
            }
            ForEach(normalEntries) { entry in
                normalListRow(entry, in: tab, localReplies: repliesByParent,
                              threadMembers: threadMembers, shrinking: shrinking, using: proxy)
                    .opacity(historyIDs.contains(entry.id) ? 0.7 : 1)
                    .inboxRowMotion(shrinking: shrinking.contains(.normal(entry.id)))
                    .onAppear {
                        // The page may already reach past shownHistory to a
                        // kept message; the next page starts after it.
                        if entry.id == loadsMoreHistoryAfter {
                            shownHistory = shownHistoryLimit + InboxNormalListProjection.historyPageSize
                        }
                    }
            }
            // Row modifiers inside the conditional row builders do not reach
            // the list, so the list-row surface is set on each ForEach.
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            .listRowSeparator(.hidden)
            .listRowBackground(rowSurface)
            if tab == .inbox {
                retractedSection(rows: retractionRows, shrinking: shrinking)
            } else if !historyRows.isEmpty {
                InboxRetractionHistorySection(rows: historyRows, tab: tab, selected: selected,
                    shrinking: Set(shrinking.compactMap { row in
                        if case let .history(key) = row { return key }
                        return nil
                    }), rowSurface: rowSurface)
            }
            if (showsNotificationTestActionWithRows
                || (normalEntries.isEmpty && retractionRows.isEmpty && historyRows.isEmpty)),
               let triggerNotification {
                Button("Open notification", action: triggerNotification)
                    .accessibilityIdentifier("harklight-test-notification")
            }
            if isFetchingOlderPage {
                ProgressView().frame(maxWidth: .infinity).padding()
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .listSectionSeparator(.hidden)
        .contentMargins(.horizontal, 0, for: .scrollContent)
        .tint(listTint)
        .scrollContentBackground(.hidden)
        .background { rowSurface.ignoresSafeArea() }
        .foregroundStyle(designPalette.text)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Harklight")
        .toolbarTitleDisplayMode(.inline)
        .toolbar(removing: .title)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                brandAndStatusHeader
            }
            .sharedBackgroundVisibility(.hidden)
            // Settings stands alone in the top bar, as before Sort was added;
            // the owner places Inbox Sort in the bottom bar.
            ToolbarItem(placement: .topBarTrailing) {
                settingsButton
            }
        }
        .toolbarMinimizationBehavior(.onScrollDown, for: .navigationBar)
        .toolbarMinimizationRestoration(.automatic, for: .navigationBar)
        .onAppear {
            guard workspaceTab == tab else { return }
            restoreLastViewed(using: proxy, in: tab)
        }
        .onChange(of: workspaceTab) { _, activeTab in
            guard activeTab == tab else { return }
            if restoreLastViewed {
                restoreLastViewed(using: proxy, in: tab)
            } else if search.isEmpty, !warnings.isEmpty {
                proxy.scrollTo(WarningScrollTarget(message: warnings[0], occurrence: 0), anchor: .top)
            } else {
                showFirstRow(using: proxy, in: tab)
            }
        }
        .onChange(of: restoreLastViewed) { _, shouldRestore in
            // Each tab's list keeps its own wait flag; drop it once any list
            // finishes the restore, so a later restore starts fresh.
            if !shouldRestore {
                restoreWaitedForAnswer = false
                restoreWaitingForMount = false
            }
            if shouldRestore, workspaceTab == tab {
                restoreLastViewed(using: proxy, in: tab)
            }
        }
        .onChange(of: notificationNavigation) { _, route in
            guard route != nil, workspaceTab == tab else { return }
            search = ""
        }
        .onChange(of: search) { _, _ in
            guard workspaceTab == tab else { return }
            if restoreLastViewed, restoreWaitedForAnswer {
                finishLastViewedRestore()
                return
            }
            if restoreLastViewed {
                restoreLastViewed(using: proxy, in: tab)
            } else {
                showFirstRow(using: proxy, in: tab)
            }
        }
        .onChange(of: inboxOrder?.wrappedValue) { _, _ in
            sortScroll.cancel()
            guard workspaceTab == tab, showsInboxSort, let selected else { return }
            let placement: InboxListRowPlacement
            if case let .request(key) = selected, lastViewedReplyTarget == key,
               desiredNormalEntries.contains(where: { $0.id == .reply(key) }) {
                placement = .normalReplyItem
            } else if let message = desiredNormalEntries.compactMap({
                if case let .message(entry) = $0 { return entry }
                return nil
            }).first(where: { $0.members.contains { $0.id == selected } }) {
                if case let .thread(_, members) = message {
                    expandedThreadGroups.insert(message.id)
                    let target = InboxSortScrollTarget.thread(
                        group: .init(tab: tab, selection: members[0].id, placement: .threadGroup),
                        member: .init(tab: tab, selection: selected))
                    sortScroll.start(target, in: sortScrollContext)
                    return
                }
                placement = .normal
            } else if isRetractedExpanded, retractionRows.contains(where: { $0.id == selected }) {
                placement = .normal
            } else {
                return
            }
            sortScroll.start(.row(.init(tab: tab, selection: selected, placement: placement)),
                             in: sortScrollContext)
        }
        .task(id: pendingRestoreScroll) {
            if let pendingRestoreScroll {
                await scrollMountedRestore(pendingRestoreScroll, using: proxy, in: tab)
            }
        }
        .task(id: pendingSortScroll) {
            if let pendingSortScroll {
                await scrollAfterSort(pendingSortScroll, using: proxy, in: tab)
            }
        }
        .onChange(of: restoreLastViewed && LastViewedRestorePlan.targetIsListed(lastViewedSelection, in: normalEntries)) { _, _ in
            guard workspaceTab == tab, restoreLastViewed else { return }
            restoreLastViewed(using: proxy, in: tab)
        }
        .onChange(of: restoreLastViewed && lastViewedAnswerInFlight) { _, sending in
            guard !sending, restoreWaitedForAnswer, workspaceTab == tab, restoreLastViewed else { return }
            restoreLastViewed(using: proxy, in: tab)
        }
        .onChange(of: normalEntries.map(\.id)) { _, _ in
            guard workspaceTab == tab, restoreLastViewed else { return }
            restoreLastViewed(using: proxy, in: tab)
        }
        .onScrollGeometryChange(for: InboxScrollMetrics.self) { geometry in
            inboxScrollMetrics(from: geometry)
        } action: { oldMetrics, newMetrics in
            updateScrollMetrics(from: oldMetrics, to: newMetrics)
        }
        .onScrollPhaseChange { oldPhase, newPhase in
            updateScrollPhase(from: oldPhase, to: newPhase)
        }
        .task(id: isFetchingOlderPage) {
            guard isFetchingOlderPage, let fetchOlderInboxPage else { return }
            _ = await fetchOlderInboxPage()
            guard !Task.isCancelled else { return }
            withAnimation { isFetchingOlderPage = false }
        }
        .onDisappear { isFetchingOlderPage = false }
        .simultaneousGesture(DragGesture(minimumDistance: 10)
            .onChanged { value in
                guard value.translation.height < -12 else { return }
                if !isUserScrolling { isUserScrolling = true }
                if canRequestOlderPageOnDrag {
                    requestOlderPage()
                }
            }
            .onEnded { _ in
                isUserScrolling = false
                requestedInGesture = false
            })
    }

    @ViewBuilder
    private func renderedList(using proxy: ScrollViewProxy) -> some View {
        listContent(for: tab, using: proxy)
            .uiDiagnostics("inbox-list-diagnostics", diagnosticSummary)
    }

    var body: some View {
        ScrollViewReader { proxy in
            renderedList(using: proxy)
                .modifier(InboxRefreshControl(action: refreshInbox, isRegularSidebar: isRegularSidebar))
        }
        .onChange(of: sortScrollContext) { _, context in
            sortScroll.contextDidChange(to: context)
        }
        .onDisappear { sortScroll.cancel() }
    }
}
