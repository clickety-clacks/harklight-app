import SwiftUI
import AttentionDomain

/// The chat-send morph: when the person sends a chat message, the whole input
/// field (its outline and its words) travels and reshapes into the sent
/// message's bubble. The composer itself never leaves, so a copy of the field
/// flies from the composer's frame to the new bubble's frame while the real
/// bubble waits hidden underneath; when the copy lands the two crossfade.
/// It belongs to the same family as `AnswerMorph`, a little lazier.
@MainActor
@Observable
final class ChatSendMorph {
    /// How long a sent prompt and an arriving agent message travel, in seconds.
    /// One value for both: the arrival motion uses `spring` too.
    static let duration = 0.7
    /// A gentle spring with no overshoot, slower than the answer morph.
    static let spring = Animation.spring(duration: duration, bounce: 0)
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
        /// The copy's current frame; starts at the input field.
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
    /// How far above the composer field the bubble was when last reported in flight.
    @ObservationIgnored private var lastGap = 0

    /// The rows whose extra info is hidden or still fading in. It outlives the
    /// flight, because the fade is longer than the handoff.
    private struct Info {
        let flightID: UUID
        let rowIDs: Set<ExactText>
        var shown = false
    }
    private var info: Info?

    var diagnosticSummary: String {
        "begun=\(begun) finished=\(finished) active=\(flight != nil) last=\(lastLanding) info=\(lastInfo) gap=\(lastGap)"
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

    /// The bubble reported where it is. The first report starts the flight;
    /// later ones (the history settling at the bottom, the keyboard moving)
    /// retarget the same spring so the copy never jumps.
    func target(_ frame: CGRect) {
        guard let current = flight, !current.landed else { return }
        latestTarget = frame
        lastGap = Int(current.source.minY - frame.maxY)
        guard current.frame != frame || !current.hasTarget else { return }
        let id = current.id
        if current.reduceMotion {
            flight?.hasTarget = true
            lastLanding = "fade"
            withAnimation(Self.reducedMotion) { flight?.landed = true } completion: { [weak self] in
                self?.finish(id)
            }
            return
        }
        if !current.hasTarget {
            flight?.hasTarget = true
            flight?.targetTextWidth = frame.width - ChatSendMorphCopy.textInset * 2
        }
        // `.removed` waits for the spring to come to rest, not just look done.
        withAnimation(Self.spring, completionCriteria: .removed) {
            flight?.frame = frame
            flight?.progress = 1
        } completion: { [weak self] in
            // While the history glides the bubble keeps moving: only the travel
            // to its newest place can land.
            guard self?.latestTarget == frame else { return }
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

    private static let fieldRadius: CGFloat = 20
    private static let fieldTextInset = EdgeInsets(top: 11, leading: 12, bottom: 11, trailing: 12)
    /// The composer's and the bubble's leading and trailing text inset.
    static let textInset: CGFloat = 12

    private func words(_ text: String, width: CGFloat) -> some View {
        Text(text)
            .harklightType(.chatTurn, scalesWithMessageText: true)
            .foregroundStyle(.hkText)
            .frame(width: max(0, width), alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        if let flight = morph.flight, !flight.reduceMotion {
            let p = flight.progress
            let radius = Self.fieldRadius + (HarklightDesignSystem.shape(.card) - Self.fieldRadius) * p
            let shape = RoundedRectangle(cornerRadius: radius)
            // A long draft shows its last lines in the composer; start there.
            let sourceTop = Self.fieldTextInset.top
                - max(0, textHeight + Self.fieldTextInset.top + Self.fieldTextInset.bottom - flight.source.height)
            let targetTop = flight.targetTextTop ?? sourceTop
            ZStack(alignment: .topLeading) {
                Color.clear
                    .glassEffect(.regular, in: shape)
                    .opacity(1 - p)
                shape.fill(.hkRaised)
                    .overlay(shape.strokeBorder(.hkLine, lineWidth: HarklightDesignSystem.shape(.lineWidth)))
                    .opacity(p)
                let textOffset = CGSize(width: Self.textInset, height: sourceTop + (targetTop - sourceTop) * p)
                // Animating one Text's width re-wraps it word by word mid-flight;
                // instead the composer's wrapping fades into the bubble's.
                words(flight.text, width: flight.source.width - Self.textInset * 2)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { textHeight = $0 }
                    .offset(textOffset)
                    .opacity(1 - p)
                if let width = flight.targetTextWidth {
                    words(flight.text, width: width)
                        .offset(textOffset)
                        .opacity(p)
                }
            }
            .frame(width: flight.frame.width, height: flight.frame.height, alignment: .topLeading)
            .clipShape(shape)
            .offset(x: flight.frame.minX, y: flight.frame.minY)
            .opacity(flight.landed ? 0 : 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

private struct ChatSendMorphBubble: ViewModifier {
    let rowID: ExactText
    @Environment(\.chatSendMorph) private var morph

    func body(content: Content) -> some View {
        if let morph, morph.isTarget(rowID) {
            content
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .named(ChatSendMorph.coordinateSpace))
                } action: { morph.target($0) }
                .opacity(morph.hidesBubble(rowID) ? 0 : 1)
        } else {
            content
        }
    }
}

private struct ChatSendMorphBubbleText: ViewModifier {
    @Environment(\.chatSendMorph) private var morph
    let rowID: ExactText

    func body(content: Content) -> some View {
        if let morph, morph.isTarget(rowID) {
            content.background {
                GeometryReader { text in
                    Color.clear.onChange(of: text.frame(in: .named("chat-send-morph-bubble")).minY, initial: true) { _, top in
                        morph.targetTextTop(top)
                    }
                }
            }
        } else {
            content
        }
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
