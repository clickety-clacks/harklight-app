import AttentionDomain
import HarklightNativeRelay
import Observation
import SwiftUI
import UIKit

struct MessageIDByline<Identity: View>: View {
    let identity: Identity
    let itemID: ExactText
    @State private var confirmation: UUID?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                identity.fixedSize(horizontal: true, vertical: false)
                pill.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 0) {
                identity
                pill
            }
        }
        .task(id: confirmation) {
            guard confirmation != nil else { return }
            do {
                try await Task.sleep(for: .seconds(2))
            } catch {
                return
            }
            confirmation = nil
        }
    }

    private var pill: some View {
        Button {
            UIPasteboard.general.string = itemID.rawValue
            confirmation = UUID()
            AccessibilityNotification.Announcement(String(localized: "Copied")).post()
        } label: {
            pillLabel
                .padding(.horizontal, HarklightDesignSystem.shape(.messageIDPillHorizontalPadding))
                .padding(.vertical, HarklightDesignSystem.shape(.messageIDPillVerticalPadding))
                .background(.quaternary, in: RoundedRectangle(
                    cornerRadius: HarklightDesignSystem.shape(.messageIDPillRadius), style: .circular))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Copy message ID")
        .accessibilityValue(confirmation == nil ? Text(verbatim: itemID.rawValue) : Text("Copied"))
        .accessibilityIdentifier("copy-message-id")
    }

    private var pillLabel: some View {
        ZStack {
            Text(verbatim: itemID.rawValue).opacity(confirmation == nil ? 1 : 0)
            if confirmation != nil { Text("Copied") }
        }
        .harklightType(.messageIDPill)
        .foregroundStyle(.secondary)
    }
}

struct RequestDetailMetadata: View {
    let isAlarm: Bool
    let inboxPriority: InboxMessagePriority?
    let inboxScore: Double?
    let deadline: Date?
    let stake: String?
    let supersedesMessageIDs: [ExactText]
    let supersedesTarget: (ExactText) -> RelatedMessageTarget?
    let secondaryTextColor: Color
    /// Whether the message asks for an answer, named beside Buried when no priority is.
    var needsAnswer = false
    var importanceControl: ImportanceControl? = nil
    var setImportanceMark: (ImportanceMark?) -> Void = { _ in }

    var body: some View {
        let priorityLabel = InboxPriorityDisplay.forEntry(score: inboxScore, priority: inboxPriority, isAlarm: isAlarm)
        Group {
            if priorityLabel != nil || importanceControl != nil {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    if let priorityLabel {
                        Label {
                            Text(priorityLabel.title)
                        } icon: {
                            Image(systemName: "flag.fill")
                        }
                            .accessibilityLabel(Text(priorityLabel.title))
                            .accessibilityIdentifier("request-priority")
                    } else if needsAnswer, case .offer? = importanceControl {
                        Text("Needs an answer")
                            .fontWeight(.regular)
                            .foregroundStyle(secondaryTextColor)
                    }
                    if let importanceControl {
                        Group {
                            if priorityLabel != nil || (needsAnswer && importanceControl == .offer(.buried)) {
                                Text(verbatim: " · ").accessibilityHidden(true)
                            }
                            ImportanceControlText(control: importanceControl, set: setImportanceMark)
                        }
                        .foregroundStyle(secondaryTextColor)
                    }
                }
                .font(.caption.weight(.semibold))
            }
            if let deadline {
                Label("Deadline · \(deadline.formatted(date: .omitted, time: .shortened))",
                      systemImage: "calendar")
                    .font(.subheadline)
                    .accessibilityIdentifier("request-deadline")
            }
            if let stake {
                VStack(alignment: .leading, spacing: 4) {
                    Text("What’s at stake")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(secondaryTextColor)
                    Text(MessageMarkdown.attributed(stake))
                        .harklightType(.messageBody, scalesWithMessageText: true, standardFont: .body)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("request-stake")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !supersedesMessageIDs.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Supersedes")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(secondaryTextColor)
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(supersedesMessageIDs, id: \.self) { messageID in
                            let id = messageID.rawValue
                            let label = id.count > 12 ? String(id.prefix(12)) + "…" : id
                            if let target = supersedesTarget(messageID) {
                                NavigationLink(value: InboxRoute.related(target)) {
                                    Text(verbatim: label)
                                        .font(.subheadline)
                                        .foregroundStyle(.tint)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("request-supersedes-" + id)
                            } else {
                                Text(verbatim: label)
                                    .font(.subheadline)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

struct RequestDetailLifecycleContent: View {
    let isCurrent: Bool
    let lifecycleText: String?
    let supersedingMessageKeys: [RequestKey]
    let messageLabel: (RequestKey, String) -> String
    let replyText: String?
    let seenStatus: InformationalSeenStatus?
    let localOperationStatus: String?
    let showsDefaultAnswer: Bool
    let defaultAnswerWords: String?
    let textColor: Color
    let secondaryTextColor: Color

    var body: some View {
        Group {
            if isCurrent {
                if let lifecycleText {
                    SupersededLifecycleStatus(text: lifecycleText,
                        replacementKeys: supersedingMessageKeys, messageLabel: messageLabel,
                        secondaryTextColor: secondaryTextColor)
                        .font(.caption)
                        .accessibilityIdentifier("request-lifecycle-status")
                }
                if let replyText {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Reply")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(secondaryTextColor)
                        Text(replyText)
                            .font(.subheadline)
                            .foregroundStyle(textColor)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("request-account-answer")
                    }
                }
                if let seenStatus {
                    Image(systemName: LiveRequestDetail.informationalSeenSymbol(seenStatus))
                        .font(.caption).foregroundStyle(secondaryTextColor)
                        .accessibilityLabel(Text(LiveRequestDetail.informationalSeenText(seenStatus)))
                        .accessibilityIdentifier("informational-seen-status")
                }
            } else {
                Label("Cached history · status not refreshed", systemImage: "clock.arrow.circlepath")
                    .font(.caption).foregroundStyle(secondaryTextColor)
                    .accessibilityIdentifier("inbox-status-unrefreshed")
                if let localOperationStatus {
                    Text(localOperationStatus).font(.caption).foregroundStyle(secondaryTextColor)
                }
            }
            if showsDefaultAnswer {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Answered by default", systemImage: "clock")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(secondaryTextColor)
                        .accessibilityIdentifier("request-default-answer-status")
                    if let defaultAnswerWords, !defaultAnswerWords.isEmpty {
                        Text(defaultAnswerWords)
                            .font(.subheadline)
                            .foregroundStyle(textColor)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("request-default-answer")
                    }
                }
            }
        }
    }
}

/// SwiftUI shows a navigation container's bottom bar only when a screen
/// appears in it or that screen's bottom-bar visibility changes. When the
/// split view collapses or expands (a large iPhone turning between portrait
/// and landscape), the open message moves to another container without
/// either, and the bar holding Chat stays hidden there. Restating the
/// visibility once the size class has changed shows the bar again. The
/// restatement has to follow the change: one made in the same update as the
/// move is lost.
struct ChatBottomBarVisibility: ViewModifier {
    let offersChat: Bool
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var restated = false

    func body(content: Content) -> some View {
        content
            .toolbarVisibility(offersChat && restated ? .visible : .automatic, for: .bottomBar)
            .onChange(of: horizontalSizeClass) { restated.toggle() }
    }
}

/// Keep the presenting navigation stack from starting an interactive pop
/// while Chat owns the interaction. Restore its recognizers on dismissal.
@MainActor
struct DetailChatPopoverButton<Panel: View>: View {
    @Binding var isPresented: Bool
    let hasUnreadReply: Bool
    /// On a short compact screen (a folded Duo) a popover leaves room for only
    /// a few lines above the keyboard, so Chat adapts to a full-height sheet
    /// there and closes with the standard swipe down. See ChatPresentationLayout.
    var fillsScreen = false
    let open: () -> Void
    @ViewBuilder let panel: () -> Panel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let color = HarklightDesignSystem.palette(for: colorScheme).text
        Button(action: open) {
            Label("Chat", systemImage: "bubble.left")
                .labelStyle(.iconOnly)
                .foregroundStyle(color)

        }
        .tint(color)
        .badge(hasUnreadReply ? 1 : 0)
        .accessibilityLabel("Chat")
        .accessibilityHint(hasUnreadReply ? "Unread conversation" : "")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            DetailChatPresentedPanel(isPresented: $isPresented,
                                     requestsSheet: fillsScreen,
                                     panel: panel())
        }
    }
}

/// Where the Chat toolbar button sits in the window, so the hint's beak can
/// point at it on any device, size or orientation. The system puts it in a bar
/// below the hint, or in a rail beside it on a folded Duo.
@MainActor @Observable
final class ChatHintAnchor {
    static let shared = ChatHintAnchor()
    var chatFrame: CGRect?
}

/// A toolbar item is hosted outside the detail's SwiftUI tree, where SwiftUI
/// geometry cannot see the window. This finds its UIKit view and reports its
/// frame in window coordinates.
private struct ChatHintAnchorReporter: UIViewRepresentable {
    /// Measures again whenever the hint itself moves or resizes.
    let hintFrame: CGRect?

    final class ReportingView: UIView {
        override func didMoveToWindow() { super.didMoveToWindow(); report() }
        override func layoutSubviews() { super.layoutSubviews(); report() }
        func report() {
            measure()
            // The bar lays out after this view during rotation and size changes.
            for delay in [0.1, 0.5] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.measure() }
            }
        }
        private func measure() {
            guard let window else { return }
            var frame: CGRect?
            func visit(_ view: UIView) {
                if frame == nil, view.accessibilityLabel == "Chat", view is UIControl,
                   !view.isHidden, view.window != nil {
                    frame = view.convert(view.bounds, to: window)
                }
                view.subviews.forEach(visit)
            }
            visit(window)
            if let frame, ChatHintAnchor.shared.chatFrame != frame { ChatHintAnchor.shared.chatFrame = frame }
        }
    }
    func makeUIView(context: Context) -> ReportingView {
        let view = ReportingView()
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: ReportingView, context: Context) {
        DispatchQueue.main.async { view.report() }
    }
}

/// Kept on the detail, rather than the toolbar hosting view, so rebuilding a
/// toolbar or rotating does not start another encounter. The preference is
/// shared by every message kind and account on this installation.
struct ChatEncounterHint: ViewModifier {
    let requestKey: RequestKey
    let offersChat: Bool
    let chatOpen: Bool
    @AppStorage("chatAgentHintEncounterCount") private var encounterCount = 0
    @State private var activeRequest: RequestKey?
    @State private var settled = false
    @State private var showsHint = false

    func body(content: Content) -> some View {
        content
            // Reserve actual space above the toolbar. The last message lines
            // and choices can scroll clear of the hint, including large type.
            .safeAreaInset(edge: .bottom, alignment: .trailing, spacing: 0) {
                if showsHint && offersChat && !chatOpen {
                    // Dismissing keeps the encounter active, so redraws and
                    // returning from Chat do not bring this hint back or spend
                    // another impression.
                    ChatEncounterHintBubble(dismiss: { showsHint = false })
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                }
            }
            .background {
                DetailSettleProbe(settled: { _ in
                    settled = true
                    beginEncounterIfNeeded()
                }, unsettled: {
                    settled = false
                }, departed: {
                    // A cancelled interactive pop never did disappear. A
                    // covering Chat sheet also retains the same encounter.
                    if !chatOpen { endEncounter() }
                })
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
            }
            .onChange(of: requestKey) { _, _ in
                endEncounter()
                if settled { beginEncounterIfNeeded() }
            }
            .onChange(of: chatOpen) { _, _ in
                if settled { beginEncounterIfNeeded() }
            }
            .onChange(of: offersChat) { _, offered in
                if !offered { endEncounter() }
                else if settled { beginEncounterIfNeeded() }
            }
    }

    private func beginEncounterIfNeeded() {
        // A visit that starts with Chat already open has no visible hint and
        // spends no impression. Closing Chat can expose its first hint once.
        guard offersChat, !chatOpen, activeRequest != requestKey else { return }
        activeRequest = requestKey
        showsHint = encounterCount < 3
        if showsHint { encounterCount += 1 }
    }

    private func endEncounter() {
        activeRequest = nil
        showsHint = false
    }
}

private struct ChatEncounterHintBubble: View {
    let dismiss: () -> Void
    // The theme amber that keeps white text readable. The dark palette's amber
    // is a light gold with poor contrast under white, so both appearances use
    // the light palette's deeper amber.
    private let fill = HarklightDesignSystem.palette(for: .light).amber
    private let anchor = ChatHintAnchor.shared
    /// Where layout puts the hint, before `placement` shifts it.
    @State private var hintFrame: CGRect?
    private static let beakWidth = ChatHintBeak.width
    private static let beakLength = ChatHintBeak.length
    private static let cornerRadius: CGFloat = 12

    /// The beak's edge and its center along that edge, measured from the
    /// bubble's top left, plus how far the hint moves to keep the beak level
    /// with the Chat button and clear of the bubble's rounded corners.
    private var placement: (beak: ChatHintBeak, shift: CGSize) {
        guard let hintFrame, let chat = anchor.chatFrame else {
            return (ChatHintBeak(edge: .bottom, center: nil), .zero)
        }
        var bubble = hintFrame
        bubble.size.height -= Self.beakLength
        if chat.minY < bubble.maxY {
            // Chat is beside the bubble.
            let inset = min(Self.cornerRadius + Self.beakWidth / 2, bubble.height / 2)
            let center = min(max(inset, chat.midY - bubble.minY), bubble.height - inset)
            return (ChatHintBeak(edge: chat.midX < bubble.midX ? .left : .right, center: center),
                    CGSize(width: 0, height: chat.midY - bubble.minY - center))
        }
        // Chat is below. The bottom bar reaches past the side safe area in
        // landscape, so the hint moves outward just enough to meet it.
        let center = min(max(Self.beakWidth, chat.midX - bubble.minX), bubble.width - Self.beakWidth)
        return (ChatHintBeak(edge: .bottom, center: center),
                CGSize(width: max(0, chat.midX - bubble.minX - center), height: 0))
    }

    var body: some View {
        let placement = placement
        Text("Chat with your agent!")
            .font(.callout)
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: 250)
            .fixedSize(horizontal: false, vertical: true)
            .background(fill, in: RoundedRectangle(cornerRadius: Self.cornerRadius))
            .background(placement.beak.fill(fill))
            // Reserved whichever edge the beak is on, so the hint's own size,
            // which the placement is measured from, never changes with it.
            .padding(.bottom, Self.beakLength)
            .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
            .background(ChatHintAnchorReporter(hintFrame: hintFrame))
            .contentShape(Rectangle())
            .onTapGesture(perform: dismiss)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Chat with your agent!")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("chat-agent-hint")
            .offset(placement.shift)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { hintFrame = $0 }
    }
}

/// A triangle joined to the outside of one edge of the hint bubble.
private struct ChatHintBeak: Shape {
    enum Edge { case bottom, left, right }
    let edge: Edge
    /// Distance along the edge from the bubble's top left, or nil until the
    /// Chat button has been measured.
    let center: CGFloat?
    static let width: CGFloat = 16
    static let length: CGFloat = 8

    // Positions come from window coordinates, which do not mirror.
    var layoutDirectionBehavior: LayoutDirectionBehavior { .fixed }

    func path(in rect: CGRect) -> Path {
        let halfWidth = Self.width / 2
        let length = Self.length
        var path = Path()
        switch edge {
        case .bottom:
            let x = center.map { rect.minX + $0 } ?? rect.maxX - 36
            path.move(to: CGPoint(x: x - halfWidth, y: rect.maxY))
            path.addLine(to: CGPoint(x: x + halfWidth, y: rect.maxY))
            path.addLine(to: CGPoint(x: x, y: rect.maxY + length))
        case .left, .right:
            let y = center.map { rect.minY + $0 } ?? rect.midY
            let base = edge == .left ? rect.minX : rect.maxX
            path.move(to: CGPoint(x: base, y: y - halfWidth))
            path.addLine(to: CGPoint(x: base, y: y + halfWidth))
            path.addLine(to: CGPoint(x: edge == .left ? base - length : base + length, y: y))
        }
        path.closeSubpath()
        return path
    }
}

/// UIKit can retain an adapted sheet after rotation. Keep its dismissal
/// controls together until this presentation closes; a fresh open uses the
/// current layout again.
private struct DetailChatPresentedPanel<Panel: View>: View {
    @Binding var isPresented: Bool
    let requestsSheet: Bool
    let panel: Panel
    @State private var hasAdaptedToSheet: Bool

    init(isPresented: Binding<Bool>, requestsSheet: Bool, panel: Panel) {
        _isPresented = isPresented
        self.requestsSheet = requestsSheet
        self.panel = panel
        _hasAdaptedToSheet = State(initialValue: requestsSheet)
    }

    var body: some View {
        let keepsSheetControls = requestsSheet || hasAdaptedToSheet
        panel
            .environment(\.chatUsesPresentationCorners, true)
            .presentationBackground(.hkChatBackground)
            .frame(idealWidth: 420, idealHeight: 640)
            .modifier(WorkspaceViewportChatPresentation(fillsScreen: keepsSheetControls))
            .presentationCompactAdaptation(keepsSheetControls ? .sheet : .popover)
            .presentationDetents([.large])
            .presentationDragIndicator(keepsSheetControls ? .visible : .hidden)
            .navigationTransition(.automatic)
            .interactiveDismissDisabled(!keepsSheetControls)
            .background {
                if !keepsSheetControls {
                    ChatPopoverTransition { isPresented = false }
                        .frame(width: 0, height: 0)
                        .allowsHitTesting(false)
                }
            }
            .background {
                ChatPopoverFallbackAnchor(replacesButton: keepsSheetControls)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
            }
            .onChange(of: requestsSheet) { _, requestsSheet in
                if requestsSheet { hasAdaptedToSheet = true }
            }
    }
}

extension View {
    func guardsChatPopoverNavigation(whilePresented presented: Bool) -> some View {
        background {
            if presented {
                ChatPopoverNavigationGestures()
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
            }
        }
    }
}

private struct ChatPopoverNavigationGestures: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {}

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.restoreGestures()
    }

    final class Controller: UIViewController {
        private var suspendedGestures: [UIGestureRecognizer] = []

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            if parent == nil {
                restoreGestures()
            } else {
                suspendGestures()
            }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            suspendGestures()
        }

        private func suspendGestures() {
            guard let navigationController else { return }
            let gestures = [
                navigationController.interactivePopGestureRecognizer,
                navigationController.interactiveContentPopGestureRecognizer
            ].compactMap { $0 }
            for gesture in gestures where gesture.isEnabled {
                suspendedGestures.append(gesture)
                gesture.isEnabled = false
            }
        }

        func restoreGestures() {
            for gesture in suspendedGestures {
                gesture.isEnabled = true
            }
            suspendedGestures.removeAll()
        }
    }
}

/// Chooses how Chat presents. Size classes can't tell a folded Duo from an
/// ordinary iPhone: both are compact width and regular height in portrait. So
/// on compact width, a scene shorter than `minimumPopoverHeight` points gets a
/// full-height sheet; anything taller keeps the anchored popover. Regular
/// width (iPad, unfolded Duo) always keeps the popover.
enum ChatPresentationLayout {
    static let minimumPopoverHeight = WorkspaceLayout.minimumPopoverHeight

    static func fillsScreen(sceneSize: CGSize, horizontalSizeClass: UserInterfaceSizeClass?) -> Bool {
        WorkspaceLayout(windowSize: sceneSize, horizontalSizeClass: horizontalSizeClass,
                        compatibility: .init(supportsInlineChat: false, usesPortraitOverlayChrome: false))
            .chatPresentation() == .fullScreen
    }
}

/// Report when the detail has finished appearing, so route-driven Chat can
/// present its toolbar-anchored popover only after the navigation push ends.
struct DetailSettleProbe: UIViewControllerRepresentable {
    /// Receives the window size, so layout choices never rely on an
    /// unmeasured scene.
    let settled: (CGSize) -> Void
    let unsettled: () -> Void
    var departed: () -> Void = {}

    func makeUIViewController(context: Context) -> Controller {
        Controller(settled: settled, unsettled: unsettled, departed: departed)
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.settled = settled
        controller.unsettled = unsettled
        controller.departed = departed
    }

    final class Controller: UIViewController {
        var settled: (CGSize) -> Void
        var unsettled: () -> Void
        var departed: () -> Void

        init(settled: @escaping (CGSize) -> Void, unsettled: @escaping () -> Void,
             departed: @escaping () -> Void) {
            self.settled = settled
            self.unsettled = unsettled
            self.departed = departed
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        /// Between viewDidAppear and viewWillDisappear: the push (or the
        /// uncover) has finished and the toolbar is on screen.
        private var appeared = false
        private var reported = false
        /// Bumped on every disappearance so stale continuations do nothing.
        private var generation = 0

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            appeared = true
            scheduleSettleCheck()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            appeared = false
            reported = false
            generation &+= 1
            unsettled()
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            departed()
        }

        /// Checks again on the next main-queue turn, after the current
        /// transition callback or layout pass has returned.
        private func scheduleSettleCheck() {
            let expected = generation
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == expected else { return }
                self.reportWhenSettled()
            }
        }

        private func reportWhenSettled() {
            guard appeared, !reported, viewIfLoaded?.window != nil else { return }
            if let coordinator = transitionCoordinator ?? parent?.transitionCoordinator {
                let queued = coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                    self?.scheduleSettleCheck()
                }
                // UIKit declines when the transition is already ending; try
                // again once it has.
                if !queued { scheduleSettleCheck() }
                return
            }
            reported = true
            // One more turn so the toolbar finishes hosting its items before
            // anything anchors to them.
            let expected = generation
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == expected, self.appeared,
                      let window = self.viewIfLoaded?.window else { return }
                self.settled(window.bounds.size)
            }
        }
    }
}

/// UIKit aborts the app if it presents a popover that has nothing to attach
/// to. The system replaces the Chat toolbar button when the window changes size
/// (folding, rotating, or the app switcher picture), so a Chat sheet that turns
/// back into a popover can find its button gone. Give it a lasting place beside
/// the button. A popover that still has its button is left alone.
private struct ChatPopoverFallbackAnchor: UIViewControllerRepresentable {
    let replacesButton: Bool

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.replacesButton = replacesButton
        controller.attachIfNeeded()
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.anchor.removeFromSuperview()
    }

    final class Controller: UIViewController {
        var replacesButton = false
        let anchor = UIView()

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            attachIfNeeded()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            attachIfNeeded()
        }

        func attachIfNeeded() {
            var host = parent
            while let next = host?.parent { host = next }
            guard let host, host.modalPresentationStyle == .popover,
                  let popover = host.popoverPresentationController,
                  replacesButton || (popover.barButtonItem == nil && popover.sourceView == nil),
                  let view = popover.presentingViewController.view else { return }
            if anchor.superview !== view {
                let area = view.bounds.inset(by: view.safeAreaInsets)
                anchor.frame = CGRect(x: area.maxX - 60, y: area.maxY - 44, width: 44, height: 44)
                anchor.autoresizingMask = [.flexibleLeftMargin, .flexibleTopMargin]
                anchor.isUserInteractionEnabled = false
                view.addSubview(anchor)
            }
            // UIKit prefers the button whenever one is set, even off screen.
            if popover.barButtonItem != nil { popover.barButtonItem = nil }
            if popover.sourceView !== anchor { popover.sourceView = anchor }
        }
    }
}

/// Keep the native popover, with a tap-only backdrop and no interactive
/// zoom dismissal. UIKit's default dismissal also responds to edge drags.
/// One deliberate tap outside Chat closes it, and the keyboard with it, even
/// while the keyboard is up. Drags, scrolls and taps inside never do.
private struct ChatPopoverTransition: UIViewControllerRepresentable {
    let dismiss: () -> Void

    func makeUIViewController(context: Context) -> Controller { Controller(dismiss: dismiss) }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.dismiss = dismiss
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.removeBackdrop()
    }

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        var dismiss: () -> Void
        private let backdrop = UIView()
        /// Watches the presenting window, so a tap in the narrow space left
        /// outside Chat while the keyboard is up still counts as outside.
        private lazy var windowTap: UITapGestureRecognizer = {
            let tap = UITapGestureRecognizer(target: self, action: #selector(didTapOutside))
            tap.cancelsTouchesInView = false
            tap.delaysTouchesBegan = false
            tap.delaysTouchesEnded = false
            tap.delegate = self
            return tap
        }()
        private weak var popoverView: UIView?

        init(dismiss: @escaping () -> Void) {
            self.dismiss = dismiss
            super.init(nibName: nil, bundle: nil)
            backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            backdrop.accessibilityElementsHidden = true
            backdrop.addGestureRecognizer(UITapGestureRecognizer(
                target: self, action: #selector(didTapOutside)))
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            popoverHost?.preferredTransition = .crossDissolve
            if parent == nil { removeBackdrop() }
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            popoverHost?.preferredTransition = .crossDissolve
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            installBackdrop()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            installBackdrop()
        }

        private var popoverHost: UIViewController? {
            var ancestor = parent
            while let controller = ancestor {
                if controller.modalPresentationStyle == .popover || controller.popoverPresentationController != nil {
                    return controller
                }
                ancestor = controller.parent
            }
            return nil
        }

        private func installBackdrop() {
            guard let presentation = popoverHost?.popoverPresentationController,
                  let container = presentation.containerView,
                  let presentedView = presentation.presentedView,
                  presentedView.isDescendant(of: container) else { return }
            var popover = presentedView
            while let parent = popover.superview, parent !== container { popover = parent }
            guard popover.superview === container else { return }
            popoverView = popover
            if let window = container.window, windowTap.view !== window {
                windowTap.view?.removeGestureRecognizer(windowTap)
                window.addGestureRecognizer(windowTap)
            }
            guard backdrop.superview !== container else { return }
            backdrop.frame = container.bounds
            container.insertSubview(backdrop, belowSubview: popover)
        }

        func removeBackdrop() {
            backdrop.removeFromSuperview()
            windowTap.view?.removeGestureRecognizer(windowTap)
        }

        @objc private func didTapOutside(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended, popoverHost?.presentedViewController == nil,
                  isOutsidePopover(recognizer) else { return }
            // Keep the draft: the composer saves as it edits, so ending editing
            // only lowers the keyboard.
            recognizer.view?.window?.endEditing(true)
            dismiss()
        }

        private func isOutsidePopover(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let popover = popoverView, popover.window != nil else { return false }
            return !popover.bounds.contains(recognizer.location(in: popover))
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldReceive touch: UITouch) -> Bool {
            guard let popover = popoverView, popover.window != nil,
                  touch.window === popover.window else { return false }
            // While Chat shows something of its own on top (a file preview,
            // the camera, a share sheet), taps belong to that, not to "outside".
            // The recognizer resumes once it is dismissed.
            guard popoverHost?.presentedViewController == nil else { return false }
            return !popover.bounds.contains(touch.location(in: popover))
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }
    }
}

/// Two warnings share one toolbar slot, leaving the finish/Seen check visible.
struct DetailMessageWarningsMenu: View {
    let showMessageLoadWarning: () -> Void
    let showResponseWarning: () -> Void

    var body: some View {
        Menu {
            Section("Message warnings") {
                Button("Message not loaded", action: showMessageLoadWarning)
                Button("Response not delivered", action: showResponseWarning)
            }
        } label: {
            Label("Message warnings", systemImage: "exclamationmark.triangle.fill")
                .labelStyle(.iconOnly)
        }
        .tint(HarklightColor(token: .coral))
        .accessibilityLabel("Message warnings")
        .accessibilityIdentifier("request-message-warnings")
    }
}

/// Uses the same destinations and ordering as the Replaced by section.
struct SupersededLifecycleStatus: View {
    let text: String
    let replacementKeys: [RequestKey]
    let messageLabel: (RequestKey, String) -> String
    let secondaryTextColor: Color

    var body: some View {
        if replacementKeys.count == 1, let key = replacementKeys.first {
            NavigationLink(value: InboxRoute.related(.replacement(key))) {
                Text(text)
            }
        } else if replacementKeys.count > 1 {
            Menu {
                ForEach(ReplacedByMessagesSection.orderedReplacementKeys(replacementKeys), id: \.self) { key in
                    NavigationLink(value: InboxRoute.related(.replacement(key))) {
                        Text(messageLabel(key, String(localized: "Replacement message")))
                    }
                }
            } label: {
                Text(text)
            }
        } else {
            Text(text).foregroundStyle(secondaryTextColor)
        }
    }
}
