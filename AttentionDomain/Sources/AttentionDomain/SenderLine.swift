import Foundation

/// The sender line shown in message headers, Inbox rows and Chat entries.
/// The sender label is a friendly name the agent picks and is shown exactly
/// as sent; the proven connection it came through follows it.
public enum SenderLine {
    /// `<sender label> · via <connection>`, or the label alone when there is
    /// no connection (older Servers) or the connection has the same name.
    public static func text(label: String, via: APIVia?) -> String {
        guard let via else { return label }
        let connection = via.label.rawValue
        if normalized(label) == normalized(connection) { return label }
        return label + " · via " + connection
    }

    private static func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
