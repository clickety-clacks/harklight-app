import SwiftUI
import AttentionDomain

/// The chat-send morph: when the person sends a chat message, the whole input
/// field (its outline and its words) travels and reshapes into the sent
/// message's bubble. The composer itself never leaves, so a copy of the field
/// flies from the composer's frame to the new bubble's frame while the real
/// bubble waits hidden underneath; when the copy lands the two crossfade.
/// The spring moves only the copy's progress. The copy is drawn that share of
/// the way from the field to wherever the bubble is drawn now, so it moves with
/// the history and lands on the bubble's actual place.
/// It belongs to the same family as `AnswerMorph`, a little lazier.
@MainActor
@Observable
final class ChatSendMorph {
    /// How long an arriving agent message travels, in seconds. The arrival
    /// motion uses `spring`.
    static let duration = 0.7
    /// A gentle spring with no overshoot, slower than the answer morph.
    static let spring = Animation.spring(duration: duration, bounce: 0)
    /// How long a sent prompt travels into its bubble, in seconds.
    static let sendDuration = 0.55
    /// The send's spring: a little quicker than an arrival, with no overshoot.
    static let sendSpring = Animation.spring(duration: sendDuration, bounce: 0)
    /// How long the history takes to glide up and make room for a new message,
    /// in seconds. An arriving message rises once the glide is over; a sent
    /// prompt travels while it runs.
    static let scrollGlideDuration = 0.25
    static let scrollGlide = Animation.easeInOut(duration: scrollGlideDuration)
    /// Reduce Motion: nothing travels; the new bubble fades in.
    static let reducedMotion = AnswerMorph.reducedMotion
    /// The copy and the real bubble trade places with a short crossfade.
    static let handoff = Animation.easeInOut(duration: 0.16)
    /// The bubble's extra info (heading with the time, attachments, status)
    /// fades in from the moment the copy lands.
    static let infoFade = Animation.easeInOut(duration: 0.3)
    static let coordinateSpace = "chat-send-morph"

    struct Flight: Equatable {
        let id = UUID()
        /// Transcript row ids the sent message can appear under.
        let targetRowIDs: Set<ExactText>
        let text: String
        let source: CGRect
        let reduceMotion: Bool
        /// Where the bubble is drawn now; the input field until the bubble reports.
        var frame: CGRect
        /// 0 is the input field's look, 1 is the bubble's look.
        var progress: CGFloat = 0
        /// Where the message's words start inside the bubble.
        var targetTextTop: CGFloat?
        /// The bubble's text width. The words are laid out once at the
        /// composer's width and once at this width, never re-wrapped mid-flight.
        var targetTextWidth: CGFloat?
        var hasTarget = false
        /// The copy has arrived; the real bubble is showing.
        var landed = false
    }

    private(set) var flight: Flight?
    /// The copy is still on its way to the bubble.
    var isFlying: Bool { flight.map { !$0.landed } ?? false }
    /// Test diagnostics: how many sends morphed, and how the last one ended.
    private(set) var begun = 0
    private(set) var finished = 0
    private(set) var lastLanding = "none"
    private(set) var lastInfo = "none"

    /// The rows whose extra info is hidden or still fading in. It outlives the
    /// flight, because the fade is longer than the handoff.
    private struct Info {
        let flightID: UUID
        let rowIDs: Set<ExactText>
        var shown = false
    }
    private var info: Info?

    var diagnosticSummary: String {
        "begun=\(begun) finished=\(finished) active=\(flight != nil) last=\(lastLanding) info=\(lastInfo) flying=\(isFlying)"
    }

    func begin(text: String, source: CGRect, targetRowIDs: Set<ExactText>, reduceMotion: Bool) {
        guard !targetRowIDs.isEmpty else { return }
        let next = Flight(targetRowIDs: targetRowIDs, text: text, source: source,
                          reduceMotion: reduceMotion, frame: source)
        flight = next
        // With Reduce Motion the info is part of the bubble's own fade.
        info = reduceMotion ? nil : Info(flightID: next.id, rowIDs: targetRowIDs)
        lastInfo = reduceMotion ? "with-bubble" : "hidden"
        begun += 1
        // A flight always ends, even if its bubble never reports where it is
        // (not built yet, replaced, the app backgrounded). Then the composer
        // and the bubble simply show, with no animation.
        Task { [weak self] in
            try? await Task.sleep(for: Self.targetWait)
            if self?.flight?.id == next.id, self?.flight?.hasTarget == false { self?.abandon(next.id) }
            try? await Task.sleep(for: Self.longestFlight - Self.targetWait)
            if self?.flight?.id == next.id { self?.abandon(next.id) }
        }
    }

    /// How long the copy waits for its bubble before giving up.
    static let targetWait = Duration.milliseconds(500)
    /// No flight, retargets included, outlasts this.
    static let longestFlight = Duration.seconds(2)

    private func abandon(_ id: UUID) {
        guard let current = flight, current.id == id else { return }
        // "overdue": it reached for its bubble, but the spring never came to rest.
        lastLanding = current.hasTarget ? "overdue" : "abandoned"
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            flight = nil
            info = nil
        }
        lastInfo = "shown"
        finished += 1
    }

    @ObservationIgnored private var latestTarget: CGRect?

    func isTarget(_ rowID: ExactText) -> Bool {
        flight?.targetRowIDs.contains(rowID) == true || info?.rowIDs.contains(rowID) == true
    }

    /// The bubble's extra info stays invisible until the copy has landed.
    func hidesInfo(_ rowID: ExactText) -> Bool {
        guard let info, info.rowIDs.contains(rowID) else { return false }
        return !info.shown
    }

    /// The real bubble stays invisible until the copy has landed on it.
    func hidesBubble(_ rowID: ExactText) -> Bool {
        guard let flight, flight.targetRowIDs.contains(rowID) else { return false }
        return !flight.landed
    }

    var hidesComposerField: Bool {
        guard let flight, !flight.reduceMotion else { return false }
        return !flight.hasTarget
    }

    func targetTextTop(_ top: CGFloat) {
        guard flight != nil, flight?.targetTextTop != top else { return }
        flight?.targetTextTop = top
    }

    /// The bubble reported where it is. The first report starts the flight.
    /// Later ones (the history gliding up, the keyboard moving, a status that
    /// arrives during the handoff) move the copy's destination at once, without
    /// animation: the copy is drawn part of the way there, so it moves with
    /// the bubble. A brief misplaced report, such as a new row's estimated
    /// place, moves it only by the share of the way it has travelled.
    func target(_ frame: CGRect) {
        guard let current = flight else { return }
        // A new row's first report can be an estimate far below the composer,
        // where the history doesn't reach. The copy waits at the field for a
        // place above it.
        guard current.hasTarget || frame.minY < current.source.maxY else { return }
        latestTarget = frame
        guard current.frame != frame || !current.hasTarget else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { flight?.frame = frame }
        guard !current.hasTarget, !current.landed else { return }
        let id = current.id
        flight?.hasTarget = true
        if current.reduceMotion {
            lastLanding = "fade"
            withAnimation(Self.reducedMotion) { flight?.landed = true } completion: { [weak self] in
                self?.finish(id)
            }
            return
        }
        flight?.targetTextWidth = frame.width - ChatSendMorphCopy.textInset * 2
        // Hand over once the spring has logically arrived. Its settling tail
        // barely moves the copy, and waiting for it held the bubble's status
        // back for about half a second.
        withAnimation(Self.sendSpring, completionCriteria: .logicallyComplete) {
            flight?.progress = 1
        } completion: { [weak self] in
            self?.land(id)
        }
    }

    private func land(_ id: UUID) {
        guard let current = flight, current.id == id, !current.landed else { return }
        lastLanding = current.progress == 1 && current.frame == latestTarget ? "on-bubble" : "off-bubble"
        withAnimation(Self.handoff) { flight?.landed = true } completion: { [weak self] in
            self?.finish(id)
        }
        withAnimation(Self.infoFade) { info?.shown = true } completion: { [weak self] in
            guard self?.info?.flightID == id else { return }
            self?.info = nil
            self?.lastInfo = "faded"
        }
    }

    private func finish(_ id: UUID) {
        guard flight?.id == id else { return }
        flight = nil
        finished += 1
    }
}

extension EnvironmentValues {
    /// Set by the chat panel; nil anywhere else, where nothing morphs.
    @Entry var chatSendMorph: ChatSendMorph? = nil
}

/// The flying copy of the input field, drawn over the whole chat panel.
struct ChatSendMorphCopy: View {
    let morph: ChatSendMorph
    @State private var textHeight: CGFloat = 0

    /// The composer's and the bubble's leading and trailing text inset.
    static let textInset: CGFloat = 12

    var body: some View {
        if let flight = morph.flight, !flight.reduceMotion {
            ChatSendMorphCopyFrame(flight: flight, progress: flight.progress, textHeight: $textHeight)
                .opacity(flight.landed ? 0 : 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// The copy at one point of its flight. The spring animates `progress` alone,
/// and each frame places the copy that share of the way from the input field
/// to the bubble's latest frame.
private struct ChatSendMorphCopyFrame: View, Animatable {
    let flight: ChatSendMorph.Flight
    nonisolated var progress: CGFloat
    @Binding var textHeight: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    private static let fieldRadius: CGFloat = 20
    private static let fieldTextInset = EdgeInsets(top: 11, leading: 12, bottom: 11, trailing: 12)

    private func words(_ text: String, width: CGFloat) -> some View {
        Text(text)
            .harklightType(.chatTurn, scalesWithMessageText: true)
            .foregroundStyle(.hkText)
            .frame(width: max(0, width), alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        let p = progress
        let source = flight.source
        let frame = CGRect(x: source.minX + (flight.frame.minX - source.minX) * p,
                           y: source.minY + (flight.frame.minY - source.minY) * p,
                           width: source.width + (flight.frame.width - source.width) * p,
                           height: source.height + (flight.frame.height - source.height) * p)
        let radius = Self.fieldRadius + (HarklightDesignSystem.shape(.card) - Self.fieldRadius) * p
        let shape = RoundedRectangle(cornerRadius: radius)
        // A long draft shows its last lines in the composer; start there.
        let sourceTop = Self.fieldTextInset.top
            - max(0, textHeight + Self.fieldTextInset.top + Self.fieldTextInset.bottom - source.height)
        let targetTop = flight.targetTextTop ?? sourceTop
        ZStack(alignment: .topLeading) {
            Color.clear
                .glassEffect(.regular, in: shape)
                .opacity(1 - p)
            shape.fill(.hkRaised)
                .overlay(shape.strokeBorder(.hkLine, lineWidth: HarklightDesignSystem.shape(.lineWidth)))
                .opacity(p)
            let textOffset = CGSize(width: ChatSendMorphCopy.textInset, height: sourceTop + (targetTop - sourceTop) * p)
            // Animating one Text's width re-wraps it word by word mid-flight;
            // instead the composer's wrapping fades into the bubble's.
            words(flight.text, width: source.width - ChatSendMorphCopy.textInset * 2)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { textHeight = $0 }
                .offset(textOffset)
                .opacity(1 - p)
            if let width = flight.targetTextWidth {
                words(flight.text, width: width)
                    .offset(textOffset)
                    .opacity(p)
            }
        }
        .frame(width: frame.width, height: frame.height, alignment: .topLeading)
        .clipShape(shape)
        .offset(x: frame.minX, y: frame.minY)
    }
}

// Both modifiers keep one shape whether or not the row is a target. Branching
// would rebuild the bubble when the morph ends, just after it has landed.
private struct ChatSendMorphBubble: ViewModifier {
    let rowID: ExactText
    @Environment(\.chatSendMorph) private var morph

    func body(content: Content) -> some View {
        let isTarget = morph?.isTarget(rowID) == true
        content
            .onGeometryChange(for: CGRect?.self) {
                isTarget ? $0.frame(in: .named(ChatSendMorph.coordinateSpace)) : nil
            } action: { if let frame = $0 { morph?.target(frame) } }
            .opacity(morph?.hidesBubble(rowID) == true ? 0 : 1)
    }
}

private struct ChatSendMorphBubbleText: ViewModifier {
    @Environment(\.chatSendMorph) private var morph
    let rowID: ExactText

    func body(content: Content) -> some View {
        let isTarget = morph?.isTarget(rowID) == true
        content.onGeometryChange(for: CGFloat?.self) {
            isTarget ? $0.frame(in: .named("chat-send-morph-bubble")).minY : nil
        } action: { if let top = $0 { morph?.targetTextTop(top) } }
    }
}

private struct ChatSendMorphInfo: ViewModifier {
    let rowID: ExactText
    @Environment(\.chatSendMorph) private var morph

    func body(content: Content) -> some View {
        content.opacity(morph?.hidesInfo(rowID) == true ? 0 : 1)
    }
}

extension View {
    /// Marks a sent message's bubble as a place the chat-send morph can land.
    func chatSendMorphBubble(_ rowID: ExactText) -> some View {
        modifier(ChatSendMorphBubble(rowID: rowID))
            .coordinateSpace(.named("chat-send-morph-bubble"))
    }

    /// Marks the words inside a bubble, so the flying words land on them.
    func chatSendMorphBubbleText(_ rowID: ExactText) -> some View {
        modifier(ChatSendMorphBubbleText(rowID: rowID))
    }

    /// Marks what a bubble shows besides the sent words, so it fades in once
    /// the flying words have landed.
    func chatSendMorphInfo(_ rowID: ExactText) -> some View {
        modifier(ChatSendMorphInfo(rowID: rowID))
    }
}
