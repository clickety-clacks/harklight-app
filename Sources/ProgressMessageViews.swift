import AttentionDomain
import SwiftUI

private enum ProgressStageStyle {
    static func label(_ stage: String) -> String {
        switch stage {
        case "spec_writing": "Spec writing"
        case "coding": "Coding"
        case "review": "Review"
        default: stage
        }
    }

    static func hasLabel(_ stage: String) -> Bool {
        !stage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// "45%" or "45% · Coding"; a blank stage shows the percent alone.
    static func summary(percent: Double, stage: String) -> String {
        hasLabel(stage) ? "\(number(percent)) percent, \(label(stage))" : "\(number(percent)) percent"
    }

    static func color(_ stage: String) -> HarklightColor {
        let token: HarklightColor.Token = switch ProgressPhase(rawValue: stage) {
        case .specWriting: .sky
        case .coding: .teal
        case .review: .amber
        case nil: .secondary
        }
        return HarklightColor(token: token)
    }

    static func number(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2)))
    }
}

struct ProgressSegmentedBar: View {
    let snapshot: ProgressSnapshot
    var height: CGFloat = 7

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                ForEach(Array(snapshot.visits.enumerated()), id: \.offset) { _, visit in
                    if visit.width > 0 {
                        Rectangle()
                            .fill(ProgressStageStyle.color(visit.stage))
                            .frame(width: geometry.size.width * visit.width / 100)
                    }
                }
                Spacer(minLength: 0)
            }
            .background(.hkLine)
            .clipShape(RoundedRectangle(cornerRadius: height > 7 ? 7 : 6))
        }
        .frame(height: height)
        .progressBlockedOutline(snapshot.blockedReason != nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Progress")
        .accessibilityValue(ProgressStageStyle.summary(percent: snapshot.percent, stage: snapshot.stage))
    }
}

private struct ProgressMessageTitle: View {
    let title: String
    let style: HarklightTextStyle
    let messageType: HarklightMessageType
    let metadata: MessageMetadataPresentation
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let text = Text(title)
        HStack(alignment: .firstTextBaseline, spacing: HarklightDesignSystem.shape(.rowTypeColumnGap)) {
            if !metadata.accessibilityLabels.isEmpty {
                Image(systemName: metadata.iconRole(for: messageType).token.sfSymbol)
                    .font(style == .messageTitle ? .title3 : .body)
                    .foregroundStyle(HarklightDesignSystem.palette(for: colorScheme).typeColor(messageType))
                    .accessibilityHidden(true)
            }
            text
                .harklightType(style, scalesWithMessageText: true)
                .foregroundStyle(.hkText)
                .accessibilityLabel(metadata.accessibilityTitle(text))
                .accessibilityAddTraits(style == .messageTitle ? .isHeader : [])
        }
    }
}

struct ProgressMessageRow: View {
    let title: String
    let progress: MessageProgress
    let messageType: HarklightMessageType
    let metadata: MessageMetadataPresentation

    var seenMark: SubmissionStatusMark.State? = nil
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                ProgressMessageTitle(title: title, style: .rowTitle, messageType: messageType, metadata: metadata)
                if let seenMark {
                    SubmissionStatusMark(state: seenMark, tint: HarklightDesignSystem.palette(for: colorScheme).text)
                }
            }
            if let snapshot = progress.snapshot {
                ProgressSegmentedBar(snapshot: snapshot)
                if let reason = snapshot.blockedReason {
                    ProgressBlockedReason(reason: reason)
                }
                HStack(alignment: .firstTextBaseline) {
                    Text(ProgressStageStyle.hasLabel(snapshot.stage)
                         ? "\(ProgressStageStyle.number(snapshot.percent))% · \(ProgressStageStyle.label(snapshot.stage))"
                         : "\(ProgressStageStyle.number(snapshot.percent))%")
                    Spacer(minLength: 8)
                    Text(snapshot.updatedAt, format: .dateTime.hour().minute())
                }
                .harklightType(.rowTime)
                .foregroundStyle(.hkLabel)
            } else {
                Text("Progress unavailable")
                    .harklightType(.rowBody)
                    .foregroundStyle(.hkSecondary)
            }
        }
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }
}

/// Dedicated Progress content with the existing Seen action when available.
/// The caller supplies the current accepted revision, including authoritative
/// lifecycle removal, through the same navigation used for the ordinary identity.
@MainActor
struct ProgressMessageDetail: View {
    let request: PresentedRequest
    let progress: MessageProgress
    let store: LivePresentationStore
    let context: InboxCardContext
    var itemID: ExactText?
    var seenMark: SubmissionStatusMark.State?
    var onSeen: (() -> Void)? = nil
    var onRetrySeen: (() -> Void)? = nil
    var onDismiss: (() -> Void)? = nil
    var progressUpdatedAt: Date? = nil
    var progressNextUpdateDueAt: Date? = nil

    @State private var chatPresented = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.workspaceLayout) private var workspaceLayout
    /// Full scene size, including safe areas, for choosing how Chat presents.
    @State private var sceneSize: CGSize = .zero
    /// The detail's push has finished and its toolbar is in the window.
    @State private var detailSettled = false
    /// A route asked for Chat before the detail settled.
    @State private var chatOpenAwaitingSettle = false
    @State private var savedHistoryExpanded = false
    @State private var chatScrollTarget: ConversationScrollTarget?

    private var title: String { request.title?.rawValue ?? "Message" }
    private var sender: String { request.senderDisplayName?.rawValue ?? request.key.senderID.rawValue }

    private var offersChat: Bool {
        !context.isSupersedesTarget && request.lifecycleStatus != .superseded &&
            store.canSendDiscussion(for: request.key)
    }

    @ScaledMetric(relativeTo: .body) private var savedConversationHeight: CGFloat = 320
    @Environment(\.colorScheme) private var colorScheme

    private var retrySeen: (() -> Void)? { onRetrySeen ?? onSeen }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressMessageTitle(title: title, style: .messageTitle,
                        messageType: context.messageType,
                        metadata: .init(declaredType: request.messageType, kind: request.messageKind,
                                        hasSeenDescriptor: request.informationalSeenStatus != nil))
                    if let itemID {
                        MessageIDByline(identity: byline, itemID: itemID)
                            .id(itemID)
                    } else {
                        byline
                    }
                }
                if let snapshot = progress.snapshot {
                    ProgressDetailUpdates(snapshot: snapshot, updatedAt: progressUpdatedAt,
                                          dueAt: progressNextUpdateDueAt)
                } else {
                    Text("Progress unavailable")
                        .harklightType(.messageBody, scalesWithMessageText: true)
                        .foregroundStyle(.hkSecondary)
                }
                if let bodyText = request.body?.rawValue, !bodyText.isEmpty {
                    Group {
                        if store.messageFilesEnabled {
                            RevisionMessageBody(text: bodyText, key: request.key, revision: request.requestRevision, enabled: store.messageFilesEnabled,
                            loadFiles: { try await store.messageBodyFiles(for: request.key, revision: request.requestRevision) },
                            previewFile: { file in try await store.prepareConversationPreview(file, for: request.key, revision: request.requestRevision) }, legacyFiles: request.deliveredFiles)
                        } else {
                            Text(MessageTextLinks.attributed(bodyText))
                        }
                    }
                        .harklightType(.messageBody, scalesWithMessageText: true)
                        .foregroundStyle(.hkText)
                        .textSelection(.enabled)
                }
                if !offersChat, store.conversation(for: request.key)?.hasSavedDiscussion == true {
                    DisclosureGroup("Saved conversation", isExpanded: $savedHistoryExpanded) {
                        ConversationPanel(store: store, key: request.key, sender: sender, title: title,
                                          initialScrollTarget: chatScrollTarget, showsSavedHistoryOnly: true)
                            .frame(minHeight: savedConversationHeight)
                    }
                    .accessibilityIdentifier("progress-saved-history")
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(.hkBackground)
        .accessibilityIdentifier("progress.detail")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let onDismiss {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Dismiss", systemImage: "xmark", action: onDismiss)
                        .accessibilityLabel("Dismiss Progress")
                        .accessibilityIdentifier("progress-detail-dismiss")
                }
            }
            if !request.isProcessNotice {
                ToolbarSpacer(.flexible, placement: .bottomBar)
                ToolbarItem(placement: .bottomBar) { chatButton }
            }
            if seenMark != nil || onSeen != nil {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        if let seenMark {
                            if seenMark == .failed { retrySeen?() }
                        } else {
                            onSeen?()
                        }
                    } label: {
                        if let seenMark {
                            SubmissionStatusMark(state: seenMark, tint: HarklightDesignSystem.palette(for: colorScheme).text)
                        } else {
                            Label("Seen", systemImage: "eye")
                        }
                    }
                    .disabled(seenMark != nil && (seenMark != .failed || retrySeen == nil))
                    .accessibilityLabel(seenMark == .failed && retrySeen != nil ? "Retry Seen" : "Seen")
                    .accessibilityValue(seenMark.map { Text($0.label) } ?? Text("Available"))
                    .accessibilityIdentifier("request-seen-action")
                }
            }
        }
        .modifier(ChatBottomBarVisibility(offersChat: !request.isProcessNotice))
        .modifier(ChatEncounterHint(requestKey: request.key, offersChat: !request.isProcessNotice,
            chatOpen: chatPresented || chatOpenAwaitingSettle))
        .guardsChatPopoverNavigation(whilePresented: chatPresented)
        .task(id: offersChat) {
            if !offersChat { _ = await store.loadDiscussionOnOpen(request.key) }
        }
        .onChange(of: context.chatTargetFallsBackToMessage) { _, fallsBack in
            if fallsBack {
                chatPresented = false
                cancelChatOpenAwaitingSettle()
            }
        }
        .onChange(of: context.messageOnlyRouteSerial) { _, serial in
            guard serial != nil else { return }
            chatPresented = false
            cancelChatOpenAwaitingSettle()
        }
        .background {
            if workspaceLayout == nil {
                WorkspaceWindowReader { sceneSize = $0 }
            }
        }
        .uiDiagnostics("chat-layout-diagnostics",
                       "layout=\(chatFillsScreen ? "full-screen" : "popover") "
                       + "sizeClass=\(horizontalSizeClass == .compact ? "compact" : "regular") "
                       + "scene=\(Int(chatLayout.windowSize.width))x\(Int(chatLayout.windowSize.height))")
        .background {
            // Chat anchors to its toolbar button; a route opens it only after
            // the push has finished, as on other message details. The window
            // size seeds the layout choice if the scene isn't measured yet.
            DetailSettleProbe(settled: { size in
                if sceneSize == .zero { sceneSize = size }
                detailDidSettle()
            }, unsettled: { detailSettled = false })
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        }
        .onChange(of: context.notificationChatRouteSerial, initial: true) { _, serial in
            guard serial != nil else { return }
            chatScrollTarget = context.chatScrollTarget
            if offersChat {
                if chatPresented {
                    context.notificationChatRouteDidOpen?()
                } else if detailSettled {
                    chatPresented = true
                } else {
                    chatOpenAwaitingSettle = true
                }
            } else {
                savedHistoryExpanded = chatScrollTarget != nil
                context.notificationChatRouteDidOpen?()
            }
        }
    }

    private func detailDidSettle() {
        detailSettled = true
        guard chatOpenAwaitingSettle else { return }
        chatOpenAwaitingSettle = false
        if offersChat, !context.chatTargetFallsBackToMessage {
            chatPresented = true
        } else {
            context.notificationChatRouteDidOpen?()
        }
    }

    private func cancelChatOpenAwaitingSettle() {
        guard chatOpenAwaitingSettle else { return }
        chatOpenAwaitingSettle = false
        context.notificationChatRouteDidOpen?()
    }

    private var chatLayout: WorkspaceLayout {
        workspaceLayout ?? WorkspaceLayout(windowSize: sceneSize,
                                            horizontalSizeClass: horizontalSizeClass,
                                            compatibility: .current)
    }

    /// Same rule as other message details: a short compact screen (a folded
    /// Duo) gets the full-height sheet; see ChatPresentationLayout.
    private var chatFillsScreen: Bool {
        chatLayout.chatPresentation() == .fullScreen
    }

    private var chatButton: some View {
        DetailChatPopoverButton(isPresented: $chatPresented, hasUnreadReply: store.hasUnreadAgentReply(request.key),
                                fillsScreen: chatFillsScreen) {
            if !store.isLocalExample {
                // Opening Chat counts as touching the content; Seen stays explicit.
                NativePushedViewCoordinator.shared.contentWasTouched(request.key)
                NativePushedViewCoordinator.shared.recordOwnOpen()
            }
            chatPresented = true
        } panel: {
            ConversationPanel(store: store, key: request.key, sender: sender, title: title,
                initialScrollTarget: chatScrollTarget,
                discussionUnavailableReason: context.isSupersedesTarget || request.lifecycleStatus == .superseded
                    ? ConversationPanelText.supersededReadOnlyReason : nil)
                .onAppear { context.notificationChatRouteDidOpen?() }
                .onDisappear { chatScrollTarget = nil }
        }
    }

    private var byline: some View {
        let date = request.createdAt.map { InboxFriendlyDate.detailLabel(for: $0) }
        return Text(verbatim: [sender, date].compactMap { $0 }
            .joined(separator: " · "))
            .harklightType(.messageSender)
            .foregroundStyle(.hkSecondary)
            .accessibilityIdentifier("message-sender-byline")
    }

}

/// Progress updates are drawn from their segment positions. Reverse only the
/// display order so a note keeps the same color as its part of the bar.
private struct ProgressDetailUpdates: View {
    let snapshot: ProgressSnapshot
    let updatedAt: Date?
    let dueAt: Date?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("\(ProgressStageStyle.number(snapshot.percent))%")
                .font(.largeTitle.bold())
                .monospacedDigit()
                .foregroundStyle(.hkText)
            if ProgressStageStyle.hasLabel(snapshot.stage) {
                Text(ProgressStageStyle.label(snapshot.stage))
                    .harklightType(.messageBody, scalesWithMessageText: true)
                    .foregroundStyle(.hkSecondary)
            }
        }
        let timing = ProgressUpdateTiming(updatedAt: updatedAt ?? snapshot.updatedAt, dueAt: dueAt)
        TimelineView(ProgressUpdateTiming.schedule) { timeline in
            let saturation = timing.saturation(at: timeline.date)
            VStack(alignment: .leading, spacing: 18) {
                ProgressUpdateBar(snapshot: snapshot, saturation: saturation, height: 22)
                if let reason = snapshot.blockedReason {
                    ProgressBlockedReason(reason: reason)
                }
                if !snapshot.plan.isEmpty || snapshot.currentStep != nil {
                    ProgressDetailPlan(steps: snapshot.plan, currentStep: snapshot.currentStep,
                                       doneSteps: snapshot.doneSteps,
                                       blocked: snapshot.blockedReason != nil,
                                       complete: snapshot.percent >= 100)
                }
                if let note = snapshot.note, !note.isEmpty {
                    ProgressDetailNote(note: note, update: snapshot.visits.indices.last,
                                       saturation: saturation, style: .messageBody)
                }
                Text("Agent update time: \(snapshot.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                    .harklightType(.rowTime)
                    .foregroundStyle(.hkLabel)
                ForEach(snapshot.visits.indices.reversed(), id: \.self) { index in
                    ProgressDetailVisit(visit: snapshot.visits[index], update: index, saturation: saturation)
                }
            }
        }
    }
}

/// One plan line. A step is done when the Progress data lists it in `done_steps`;
/// without that list, state is inferred from the current step, here and nowhere else.
enum ProgressPlanStepState: Equatable {
    case done, current, blocked, upcoming
}

struct ProgressPlanRow: Equatable {
    let text: String
    let state: ProgressPlanStepState
}

func progressPlanRows(steps: [String], currentStep: String?, doneSteps: [String]?,
                      blocked: Bool, complete: Bool) -> [ProgressPlanRow] {
    let currentState: ProgressPlanStepState = blocked ? .blocked : .current
    let at = currentStep.flatMap { steps.firstIndex(of: $0) }
    var rows = steps.enumerated().map { index, text in
        // A reported list is the whole truth, and wins over the current step. Without one,
        // the steps before the current step are done, or every step of a finished bar
        // that names no current step.
        let done = doneSteps.map { $0.contains(text) }
            ?? at.map { index < $0 }
            ?? (currentStep == nil && complete)
        return ProgressPlanRow(text: text, state: done ? .done : (index == at ? currentState : .upcoming))
    }
    // A current step outside the list is shown on its own line.
    if let currentStep, at == nil {
        rows.insert(ProgressPlanRow(text: currentStep, state: currentState), at: 0)
    }
    return rows
}

private struct ProgressDetailPlan: View {
    let steps: [String]
    let currentStep: String?
    let doneSteps: [String]?
    let blocked: Bool
    let complete: Bool
    @ScaledMetric(relativeTo: .body) private var markWidth: CGFloat = 16

    var body: some View {
        let rows = progressPlanRows(steps: steps, currentStep: currentStep, doneSteps: doneSteps,
                                     blocked: blocked, complete: complete)
        VStack(alignment: .leading, spacing: 6) {
            ForEach(rows.indices, id: \.self) { index in
                let row = rows[index]
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    mark(row.state)
                        .frame(width: markWidth, alignment: .leading)
                        .accessibilityHidden(true)
                    Group {
                        if row.state == .blocked {
                            Text(row.text).fontWeight(.semibold).foregroundStyle(.hkText)
                                + Text(" blocked").foregroundStyle(.hkSecondary)
                        } else {
                            Text(row.text)
                                .fontWeight(row.state == .current ? .semibold : .regular)
                                .foregroundStyle(.hkText)
                        }
                    }
                }
                .harklightType(.rowBody, scalesWithMessageText: true)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.text)
                .accessibilityValue(Self.spoken(row.state))
                .accessibilityAddTraits(row.state == .done ? .isSelected : [])
                .accessibilityIdentifier("progress-plan-step-\(index)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("progress-plan")
    }

    @ViewBuilder private func mark(_ state: ProgressPlanStepState) -> some View {
        switch state {
        case .done: Image(systemName: "checkmark").imageScale(.small).foregroundStyle(.hkSecondary)
        case .current:
            // The step being worked on spins in the checkmark's place; the
            // column width and row height stay as they were.
            Image(systemName: "checkmark").imageScale(.small).hidden()
                .overlay(alignment: .leading) {
                    ProgressView().progressViewStyle(.circular).controlSize(.mini).tint(HarklightColor(token: .secondary))
                }
        case .blocked, .upcoming:
            Image(systemName: "circle").imageScale(.small).foregroundStyle(.hkSecondary).opacity(0.5)
        }
    }

    private static func spoken(_ state: ProgressPlanStepState) -> String {
        switch state {
        case .done: "Done"
        case .current: "Current step"
        case .blocked: "Current step, blocked"
        case .upcoming: ""
        }
    }
}

private struct ProgressDetailVisit: View {
    let visit: ProgressVisit
    let update: Int
    let saturation: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider().overlay(.hkLine)
            HStack(alignment: .firstTextBaseline) {
                if ProgressStageStyle.hasLabel(visit.stage) {
                    Text(ProgressStageStyle.label(visit.stage))
                }
                if let percent = visit.reportedPercent {
                    Text("\(ProgressStageStyle.number(percent))%")
                }
                if let delta = visit.delta {
                    Text("\(delta >= 0 ? "+" : "")\(ProgressStageStyle.number(delta))%")
                }
            }
            .harklightType(.rowSender)
            .foregroundStyle(.hkSecondary)
            if let time = visit.visitAt {
                Text("Agent time: \(time.formatted(date: .abbreviated, time: .shortened))")
                    .harklightType(.rowTime)
                    .foregroundStyle(.hkLabel)
            }
            if let note = visit.note, !note.isEmpty {
                ProgressDetailNote(note: note, update: update, saturation: saturation, style: .rowBody)
                    .accessibilityIdentifier("progress-update-note-\(update)")
            }
        }
    }
}

private struct ProgressDetailNote: View {
    let note: String
    let update: Int?
    let saturation: Double
    let style: HarklightTextStyle

    var body: some View {
        Text(MessageTextLinks.attributed(note))
            .harklightType(style, scalesWithMessageText: true)
            .foregroundStyle(.hkText)
            .textSelection(.enabled)
            .padding(.leading, update == nil ? 0 : 11)
            .overlay(alignment: .leading) {
                if let update {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(ProgressDrawnSegments.color(forUpdate: update))
                        .saturation(saturation)
                        .frame(width: 3)
                        .accessibilityHidden(true)
                }
            }
    }
}
