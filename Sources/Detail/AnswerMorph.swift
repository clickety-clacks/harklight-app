import SwiftUI

/// The answer morph: when the person sends an answer or acknowledges, the
/// control they used reshapes into the answered card. The picked control and
/// the card share one matched-geometry id, so the card grows out of the exact
/// frame the person tapped while the controls they did not pick fade away.
/// A failed send reverses the same morph back into the controls.
enum AnswerMorph {
    static let id = "answer-morph"

    /// An unhurried, gentle settle with no overshoot. The chat-send
    /// morph (`ChatSendMorph`) is the same family, a little lazier still.
    static let spring = Animation.spring(duration: 0.44, bounce: 0)

    /// Reduce Motion: no travel or reshaping, only a short crossfade.
    static let reducedMotion = Animation.easeInOut(duration: 0.2)

    static func animation(reduceMotion: Bool) -> Animation {
        reduceMotion ? reducedMotion : spring
    }

    /// True when a control in the answer area becomes its card.
    static func becomesCard(from current: [Stage], to next: [Stage]) -> Bool {
        zip(current, next).contains { $0 == .controls && $1 == .card }
    }

    /// What the answer area shows; the morph runs when this changes.
    enum Stage: Hashable {
        case controls
        case card
        /// A plain Seen has no card: its control goes away.
        case gone
    }
}

extension EnvironmentValues {
    /// Set by the message detail. Nil under Reduce Motion or outside a
    /// detail, so nothing moves and the answer area only crossfades.
    @Entry var harklightAnswerMorphNamespace: Namespace.ID? = nil
    /// The Seen stage the message detail has on screen. Nil outside a
    /// detail, where the Seen control follows its status directly.
    @Entry var harklightDisplayedSeenStage: AnswerMorph.Stage? = nil
}

private struct AnswerMorphGeometry: ViewModifier {
    let active: Bool
    let idleID: String
    @Environment(\.harklightAnswerMorphNamespace) private var namespace

    func body(content: Content) -> some View {
        if let namespace {
            // An inactive control keeps the effect under its own id, so
            // picking it changes only the id and never the view's identity.
            content.matchedGeometryEffect(id: active ? AnswerMorph.id : "answer-morph-idle-" + idleID,
                                          in: namespace, properties: .frame)
        } else {
            content
        }
    }
}

extension View {
    /// Marks the control the person picked, or the card it becomes. Only one
    /// view in a detail is active at a time; `idleID` is unique per control.
    func answerMorph(_ active: Bool = true, idleID: String = "card") -> some View {
        modifier(AnswerMorphGeometry(active: active, idleID: idleID))
    }
}
