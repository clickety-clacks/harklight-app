import SwiftUI
import AttentionDomain

/// An agent's message that arrives while its chat is open moves up into place
/// and fades in, on the same spring as a sent chat (`ChatSendMorph`). The row
/// itself moves: there is no copy, and it is transparent from its first frame,
/// so the finished message never shows ahead of the motion.
///
/// Only arrivals move. History shown when the chat opens, loads older pages or
/// scrolls is never registered here, so it stays still.
@MainActor
@Observable
final class ChatArrivalMotion {
    /// How far below its place an arriving message starts. Shared with web.
    static let rise: CGFloat = 28
    static let spring = ChatSendMorph.spring
    /// Reduce Motion, or a reader further up: a plain fade in place.
    static let fade = ChatSendMorph.reducedMotion

    /// Arrivals that have not settled, and whether each one travels. Recorded
    /// while the history projects its rows, before an arriving row first draws.
    @ObservationIgnored private var travels: [ExactText: Bool] = [:]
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
        for turn in newer where turn.author == .origin || turn.author == .agent {
            travels[turn.id] = !reduceMotion && readerIsAtBottom
        }
    }

    func isHidden(_ rowID: ExactText) -> Bool {
        travels[rowID] != nil && !started.contains(rowID)
    }

    func offset(_ rowID: ExactText) -> CGFloat {
        travels[rowID] == true && !started.contains(rowID) ? Self.rise : 0
    }

    /// Starts every waiting arrival together. While the person's own message is
    /// still flying to its bubble, arrivals wait for it to land.
    func start(after sendMorph: ChatSendMorph?) {
        guard sendMorph?.isFlying != true else { return }
        let waiting = travels.filter { !started.contains($0.key) }
        for (moves, animation) in [(true, Self.spring), (false, Self.fade)] {
            let rows = Set(waiting.filter { $0.value == moves }.keys)
            guard !rows.isEmpty else { continue }
            begun += rows.count
            last = moves ? "rise" : "fade"
            withAnimation(animation) { started.formUnion(rows) } completion: { [weak self] in
                guard let self else { return }
                for row in rows { self.travels[row] = nil }
                self.started.subtract(rows)
                self.finished += rows.count
            }
        }
    }
}

private struct ChatArrivalRow: ViewModifier {
    let motion: ChatArrivalMotion
    let rowID: ExactText
    @Environment(\.chatSendMorph) private var sendMorph

    func body(content: Content) -> some View {
        content
            .offset(y: motion.offset(rowID))
            .opacity(motion.isHidden(rowID) ? 0 : 1)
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
