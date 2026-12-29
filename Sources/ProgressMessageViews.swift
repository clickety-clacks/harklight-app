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
    /// The Progress detail marks the type once, on the sender line above.
    var showsTypeIcon = true
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let text = Text(title)
        HStack(alignment: .firstTextBaseline, spacing: HarklightDesignSystem.shape(.rowTypeColumnGap)) {
            if showsTypeIcon, !metadata.accessibilityLabels.isEmpty {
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
    @State private var contentWidth: CGFloat = 390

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
                if let snapshot = progress.snapshot {
                    VStack(alignment: .leading, spacing: 12) {
                        progressHeading(percent: snapshot.percent)
                        ProgressWidget(model: ProgressWidgetModel(snapshot: snapshot, dueAt: progressNextUpdateDueAt),
                                       itemID: itemID, inset: inset)
                    }
                } else {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            titleView()
                            if let itemID {
                                MessageIDByline(identity: byline, itemID: itemID)
                                    .id(itemID)
                            } else {
                                byline
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Text("Progress unavailable")
                        .harklightType(.messageBody, scalesWithMessageText: true)
                        .foregroundStyle(.hkSecondary)
                }
                if let html = request.html?.rawValue {
                    if store.messageFilesEnabled {
                        RevisionMessageBody(text: request.body?.rawValue ?? "", html: html, key: request.key, revision: request.requestRevision, enabled: true,
                            loadFiles: { try await store.messageBodyFiles(for: request.key, revision: request.requestRevision) },
                            previewFile: { file in try await store.prepareConversationPreview(file, for: request.key, revision: request.requestRevision) }, legacyFiles: request.deliveredFiles)
                    } else {
                        MessageHTMLView(html: html)
                    }
                } else if let bodyText = request.body?.rawValue, !bodyText.isEmpty {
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
            .padding(.horizontal, inset)
            .padding(.top, contentWidth >= 600 ? 14 : 8)
            // Room below the last line for the floating Chat button.
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { contentWidth = $0 }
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

    /// The detail's side margin: wider on a wide screen, as the design's container does.
    private var inset: CGFloat { contentWidth >= 600 ? 32 : 18 }

    private func titleView(showsTypeIcon: Bool = true) -> some View {
        ProgressMessageTitle(title: title, style: .messageTitle,
            messageType: context.messageType,
            metadata: .init(declaredType: request.messageType, kind: request.messageKind,
                            hasSeenDescriptor: request.informationalSeenStatus != nil),
            showsTypeIcon: showsTypeIcon)
    }

    /// A small sender line, then the title beside the large percentage.
    private func progressHeading(percent: Double) -> some View {
        let palette = HarklightDesignSystem.palette(for: colorScheme)
        let percentSize: CGFloat = contentWidth >= 600 ? 48 : (contentWidth <= 430 ? 34 : 40)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: "chart.bar.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.sky)
                    .accessibilityHidden(true)
                Text(verbatim: sender)
                    .harklightType(.messageSender)
                    .foregroundStyle(ProgressWidgetInk(colorScheme).quiet)
                    .accessibilityIdentifier("message-sender-byline")
            }
            HStack(alignment: .top, spacing: 14) {
                titleView(showsTypeIcon: false)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ProgressWidgetPercent(percent: percent, size: percentSize)
                    .padding(.top, 1)
            }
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

/// One plan line. A step is done when the Progress data lists it in `done_steps`;
/// without that list, done state is inferred from the legacy current step.
/// Both current-step fields contribute active rows, with explicit done labels winning.
enum ProgressPlanStepState: Equatable {
    case done, current, blocked, upcoming
}

struct ProgressPlanRow: Equatable {
    let text: String
    let state: ProgressPlanStepState
}

func progressPlanRows(steps: [String], currentStep: String?, currentSteps: [String]? = nil, doneSteps: [String]?,
                      blocked: Bool, complete: Bool) -> [ProgressPlanRow] {
    let currentState: ProgressPlanStepState = blocked ? .blocked : .current
    let at = currentStep.flatMap { steps.firstIndex(of: $0) }
    var active = currentSteps ?? []
    if let currentStep, !active.contains(currentStep) { active.append(currentStep) }
    var rows = steps.enumerated().map { index, text in
        // A reported list is the whole truth, and wins over the current step. Without one,
        // the steps before the current step are done, or every step of a finished bar
        // that names no current step.
        let done = doneSteps.map { $0.contains(text) }
            ?? (active.contains(text) ? false : at.map { index < $0 }
                ?? (active.isEmpty && complete))
        return ProgressPlanRow(text: text, state: done ? .done : (active.contains(text) ? currentState : .upcoming))
    }
    // Active steps outside the plan are shown on their own lines.
    for text in active.reversed() where !steps.contains(text) {
        rows.insert(ProgressPlanRow(text: text, state: doneSteps?.contains(text) == true ? .done : currentState), at: 0)
    }
    return rows
}
