import SwiftUI
import AttentionDomain

/// An agent's message that arrives while its chat is open travels from the
/// prompt field up into place and fades in, on the same spring as a sent chat
/// (`ChatSendMorph`). The row itself moves: there is no copy, and it is
/// transparent from its first frame, so the finished message never shows ahead
/// of the motion. The history clips it at the composer, so it never covers the
/// prompt field. When the history has to scroll to make room, it glides up first
/// (`ChatSendMorph.scrollGlide`) and the message starts as the glide ends.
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
    /// When the history has finished gliding up for each arrival, if it has to.
    @ObservationIgnored private var roomOpens: [ExactText: ContinuousClock.Instant] = [:]
    /// The top of each arrival in its place, and of the composer, in the chat panel.
    private var tops: [ExactText: CGFloat] = [:]
    var composerTop: CGFloat = 0
    @ObservationIgnored private var known: Set<ExactText>?
    @ObservationIgnored private var wasLoaded = false
    /// False while the person reads further up, where an arrival must not move them.
    @ObservationIgnored var readerIsAtBottom = true
    /// The first message of the latest arrival, whose top the chat scrolls to and
    /// no further. Nil once the person scrolls or sends.
    @ObservationIgnored var arrivalTop: ExactText?
    /// The history is gliding up for an arrival. Its end is not "further down" yet.
    var isMakingRoom = false
    /// The person's own message is flying, or only just landed, so arrivals wait.
    var isHolding = false
    /// The person's finger is on the history; nothing may scroll it under them.
    @ObservationIgnored var readerIsScrolling = false
    /// Rows of the history with any part showing.
    @ObservationIgnored var visibleRows: Set<ExactText> = []
    /// The person's latest message, if it was sent from further up.
    @ObservationIgnored var sentRow: ExactText?
    /// What part of the history is on screen.
    @ObservationIgnored var geometry: ScrollGeometry?
    /// The history is taller than its viewport, so a new message needs a scroll.
    @ObservationIgnored var historyOverflows = false
    private var started: Set<ExactText> = []

    /// Test diagnostics.
    private var begun = 0
    private var finished = 0
    private var last = "none"
    var diagnosticSummary: String { "begun=\(begun) finished=\(finished) last=\(last)" }

    /// The person scrolled or sent: the chat no longer stays at an arrival's top.
    func stopFollowing() {
        arrivalTop = nil
        isMakingRoom = false
    }

    /// The history without agent messages that arrived while the person's own
    /// message is flying to its bubble. They join once it has landed: making room
    /// for them sooner would move the bubble away from the flight, and leave the
    /// chat empty until both were done.
    func heldBack(_ turns: [ConversationTurn], isFlying: Bool) -> [ConversationTurn] {
        guard isFlying || isHolding, wasLoaded, let known else { return turns }
        let newer = turns.reversed().prefix { !known.contains($0.id) }.count
        guard newer > 0 else { return turns }
        return turns.dropLast(newer) + turns.suffix(newer).filter { $0.author != .origin && $0.author != .agent }
    }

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
        let opens = ContinuousClock.now + .seconds(ChatSendMorph.scrollGlideDuration)
        for id in arrivals {
            let rises = !reduceMotion && (readerIsAtBottom || arrivalTop != nil) && !readerIsScrolling
            groups[id] = rises ? arrivals : []
            roomOpens[id] = rises ? opens : nil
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

    /// Starts every waiting arrival together, once the history has made room.
    /// While the person's own message is still flying to its bubble, arrivals
    /// wait for it to land.
    func start(after sendMorph: ChatSendMorph?) {
        guard sendMorph?.isFlying != true else { return }
        begin(rising: false)
        Task {
            // The layout with the new message has now said whether it fits.
            if historyOverflows, let opens = roomOpens.values.max() {
                try? await Task.sleep(until: opens, clock: .continuous)
            }
            guard sendMorph?.isFlying != true else { return }
            begin(rising: true)
        }
    }

    private func begin(rising: Bool) {
        let now = ContinuousClock.now
        let rows = Set(groups.filter { id, group in
            group.isEmpty != rising && !started.contains(id)
                && (!historyOverflows || roomOpens[id].map { $0 <= now } ?? true)
        }.keys)
        guard !rows.isEmpty else { return }
        begun += rows.count
        // `.removed` waits for the spring to come to rest. When it only looks
        // done, about 1% of the way is left, and ending there would jump it.
        withAnimation(rising ? Self.spring : Self.fade, completionCriteria: .removed) {
            started.formUnion(rows)
        } completion: { [weak self] in
            guard let self else { return }
            self.last = rising ? "rise from=\(Int(rows.map(self.distance).max() ?? 0))" : "fade"
            for row in rows { self.groups[row] = nil; self.roomOpens[row] = nil; self.tops[row] = nil }
            self.started.subtract(rows)
            self.finished += rows.count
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
            .onChange(of: sendMorph?.isFlying) { _, isFlying in
                motion.start(after: sendMorph)
                if isFlying == true {
                    motion.isHolding = true
                } else {
                    // In an update of its own: inside the landing's animation the
                    // history would still be growing, and the scroll to the
                    // arrival would stop at its old end.
                    Task { motion.isHolding = sendMorph?.isFlying == true }
                }
            }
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
