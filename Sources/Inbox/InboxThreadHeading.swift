import Foundation
import AttentionDomain

/// What the thread pane shows as its heading. A sender's thread value is
/// often an opaque ID, which is never shown.
enum InboxThreadHeading {
    static func text(name: ExactText, timeline: InboxThreadTimeline?) -> String? {
        if !isOpaqueID(name.rawValue) { return name.rawValue }
        return oldestTitle(in: timeline)
    }

    /// A UUID, or a run of 16 or more hex characters with dashes allowed.
    static func isOpaqueID(_ value: String) -> Bool {
        let hex = Set("0123456789abcdefABCDEF")
        let uuid = /^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$/
        if value.wholeMatch(of: uuid) != nil { return true }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let isHexRun = !trimmed.isEmpty && trimmed.allSatisfy { $0 == "-" || hex.contains($0) }
        return isHexRun && trimmed.filter { $0 != "-" }.count >= 16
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
