import SwiftUI
import AttentionDomain

/// An agent's message that arrives while its chat is open travels from the
/// prompt field up into place and fades in, on the same spring as a sent chat
/// (`ChatSendMorph`). The row itself moves: there is no copy, and it is
/// transparent from its first frame, so the finished message never shows ahead
/// of the motion. The history clips it at the composer, so it never covers the
/// prompt field.
///
/// Only arrivals move. History shown when the chat opens, loads older pages or
/// scrolls is never registered here, so it stays still.
@MainActor
@Observable
final class ChatArrivalMotion {
    static let spring = ChatSendMorph.spring
    /// Reduce Motion, or a reader further up: a plain fade in place.
    static let fade = ChatSendMorph.reducedMotion

    /// Arrivals that have not settled, and the rows each one travels with; none
    /// for a fade in place. Recorded while the history projects its rows, before
    /// an arriving row first draws.
    @ObservationIgnored private var groups: [ExactText: Set<ExactText>] = [:]
    /// The top of each arrival in its place, and of the composer, in the chat panel.
    private var tops: [ExactText: CGFloat] = [:]
    var composerTop: CGFloat = 0
    @ObservationIgnored private var known: Set<ExactText>?
    @ObservationIgnored private var wasLoaded = false
    /// False while the person reads further up, where an arrival must not move them.
    @ObservationIgnored var readerIsAtBottom = true
    private var started: Set<ExactText> = []

    /// Test diagnostics.
    private var begun = 0
    private var finished = 0
    private var last = "none"
    var diagnosticSummary: String { "begun=\(begun) finished=\(finished) last=\(last)" }

    /// Compares the history with what the open chat last showed. Only agent
    /// messages after the newest known turn are arrivals; older pages are not.
    func observe(_ turns: [ConversationTurn], loaded: Bool, isActive: Bool, reduceMotion: Bool) {
        defer {
            known = Set(turns.map(\.id))
            wasLoaded = loaded
        }
        guard let known, wasLoaded, loaded, isActive else { return }
        let newer = turns.reversed().prefix { !known.contains($0.id) }
        let arrivals = Set(newer.filter { $0.author == .origin || $0.author == .agent }.map(\.id))
        for id in arrivals {
            groups[id] = !reduceMotion && readerIsAtBottom ? arrivals : []
        }
    }

    func isArriving(_ rowID: ExactText) -> Bool { groups[rowID] != nil }

    func isHidden(_ rowID: ExactText) -> Bool {
        groups[rowID] != nil && !started.contains(rowID)
    }

    /// How far below its place an arrival starts: its top at the composer. Rows
    /// that arrive together share the top one's distance, so they keep their spacing.
    func distance(_ rowID: ExactText) -> CGFloat {
        guard let top = groups[rowID]?.compactMap({ tops[$0] }).min() else { return 0 }
        return composerTop - top
    }

    func place(_ rowID: ExactText, top: CGFloat) {
        if isArriving(rowID) { tops[rowID] = top }
    }

    /// Starts every waiting arrival together. While the person's own message is
    /// still flying to its bubble, arrivals wait for it to land.
    func start(after sendMorph: ChatSendMorph?) {
        guard sendMorph?.isFlying != true else { return }
        let waiting = groups.filter { !started.contains($0.key) }
        for (moves, animation) in [(true, Self.spring), (false, Self.fade)] {
            let rows = Set(waiting.filter { $0.value.isEmpty != moves }.keys)
            guard !rows.isEmpty else { continue }
            begun += rows.count
            withAnimation(animation) { started.formUnion(rows) } completion: { [weak self] in
                guard let self else { return }
                self.last = moves ? "rise from=\(Int(rows.map(self.distance).max() ?? 0))" : "fade"
                for row in rows { self.groups[row] = nil; self.tops[row] = nil }
                self.started.subtract(rows)
                self.finished += rows.count
            }
        }
    }
}

/// Animates the share of the way still to go, not the offset, so the start stays
/// at the composer when the history scrolls to make room for the arrival.
private struct ChatArrivalTravel: ViewModifier, Animatable {
    nonisolated var remaining: CGFloat
    let distance: CGFloat
    nonisolated var animatableData: CGFloat {
        get { remaining }
        set { remaining = newValue }
    }

    func body(content: Content) -> some View {
        content.offset(y: remaining * distance)
    }
}

private struct ChatArrivalRow: ViewModifier {
    let motion: ChatArrivalMotion
    let rowID: ExactText
    @Environment(\.chatSendMorph) private var sendMorph

    func body(content: Content) -> some View {
        let isArriving = motion.isArriving(rowID)
        content
            .modifier(ChatArrivalTravel(remaining: motion.isHidden(rowID) ? 1 : 0, distance: motion.distance(rowID)))
            .opacity(motion.isHidden(rowID) ? 0 : 1)
            .onGeometryChange(for: CGFloat?.self) {
                isArriving ? $0.frame(in: .named(ChatSendMorph.coordinateSpace)).minY : nil
            } action: { if let top = $0 { motion.place(rowID, top: top) } }
            .onAppear { if motion.isHidden(rowID) { motion.start(after: sendMorph) } }
    }
}

/// Starts arrivals whose row didn't start them: the ones that waited for the
/// person's own message, and the ones off screen, which must already be still
/// when the person scrolls to them.
private struct ChatArrivalStarts: ViewModifier {
    let motion: ChatArrivalMotion
    let newest: ExactText?
    @Environment(\.chatSendMorph) private var sendMorph

    func body(content: Content) -> some View {
        content
            // The history ends where the composer begins.
            .onGeometryChange(for: CGFloat.self) {
                $0.frame(in: .named(ChatSendMorph.coordinateSpace)).maxY
            } action: { motion.composerTop = $0 }
            .uiDiagnostics("chat-arrival-diagnostics", motion.diagnosticSummary)
            .onChange(of: sendMorph?.isFlying) { motion.start(after: sendMorph) }
            .onChange(of: newest) {
                Task {
                    try? await Task.sleep(for: .milliseconds(100))
                    motion.start(after: sendMorph)
                }
            }
    }
}

extension View {
    func chatArrivalRow(_ rowID: ExactText, motion: ChatArrivalMotion) -> some View {
        modifier(ChatArrivalRow(motion: motion, rowID: rowID))
    }

    func chatArrivalStarts(_ motion: ChatArrivalMotion, newest: ExactText?) -> some View {
        modifier(ChatArrivalStarts(motion: motion, newest: newest))
    }
}
