import Foundation
import AttentionDomain

/// What the thread pane shows as its heading. A sender's thread value is
/// often an opaque ID, which is never shown.
enum InboxThreadHeading {
    static func text(name: ExactText, timeline: InboxThreadTimeline?) -> String? {
        if !name.rawValue.isEmpty, !isOpaqueID(name.rawValue) { return name.rawValue }
        return oldestTitle(in: timeline)
    }

    /// A UUID (any case), or only hex digits and dashes with at least 16 hex
    /// digits. Surrounding whitespace is ignored for the test, as on Web.
    static func isOpaqueID(_ value: String) -> Bool {
        let id = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let hexDigits = id.filter { $0 != "-" }
        guard hexDigits.count >= 16 else { return false }
        return id.allSatisfy { $0 == "-" || $0.isASCII && $0.isHexDigit }
    }

    /// The completed-thread row shows its newest message's title, never the
    /// thread value. Web's row shows "Message" when there is no title.
    static func rowTitle(newest: InboxRequestRow) -> String {
        newest.title.isEmpty ? String(localized: "Message") : newest.title
    }

    /// Entries run newest first, so the oldest message is the last one.
    private static func oldestTitle(in timeline: InboxThreadTimeline?) -> String? {
        guard let timeline else { return nil }
        for entry in timeline.entries.reversed() {
            if case let .message(row) = entry {
                return row.title.isEmpty ? nil : row.title
            }
        }
        return nil
    }
}
