import SwiftUI
import AttentionDomain
import HarklightNativeRelay

/// What the importance line offers on a message: one tap that marks it, or
/// the mark it carries with Undo.
enum ImportanceControl: Equatable {
    case offer(ImportanceMark)
    case marked(ImportanceMark)
}

extension ImportanceMark {
    /// The words of the control that sets this mark.
    var offerLabel: LocalizedStringResource {
        switch self {
        case .notPressing: "Not pressing"
        case .buried: "Buried"
        }
    }

    var markedLabel: LocalizedStringResource {
        switch self {
        case .notPressing: "Marked not pressing"
        case .buried: "Marked buried"
        }
    }
}

/// Quiet text that takes the size and color of the line it sits on.
struct ImportanceControlText: View {
    let control: ImportanceControl
    let set: (ImportanceMark?) -> Void

    var body: some View {
        Group {
            switch control {
            case let .offer(mark):
                ImportanceTextButton(label: mark.offerLabel) { set(mark) }
                    .accessibilityIdentifier("importance-\(mark.rawValue)")
            case let .marked(mark):
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text(mark.markedLabel)
                        .accessibilityIdentifier("importance-marked-\(mark.rawValue)")
                    Text(verbatim: " · ").accessibilityHidden(true)
                    ImportanceTextButton(label: "Undo") { set(nil) }
                        .accessibilityIdentifier("importance-undo")
                }
            }
        }
        .fontWeight(.regular)
    }
}

private struct ImportanceTextButton: View {
    let label: LocalizedStringResource
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            // The text is small; the tap area reaches past it, short of the row's title.
            Text(label).contentShape(Rectangle().inset(by: -8))
        }
        .buttonStyle(.plain)
    }
}

extension MessageOpenContext {
    /// A message's place among a list's messages as shown.
    static func inList(_ key: RequestKey, _ rows: [InboxRequestRow], order: InboxOrder) -> Self {
        let shown = rows.filter { $0.key == key || !$0.hidesDuringInboxSubmission }
        guard let index = shown.firstIndex(where: { $0.key == key }) else { return .other }
        return .list(order: order == .priority ? .priority : .posted, position: index + 1,
                     waitingAbove: shown[..<index].count { $0.isWaiting })
    }
}
