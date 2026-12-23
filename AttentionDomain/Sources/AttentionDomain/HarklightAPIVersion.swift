import Foundation

/// The dated Harklight API version this build was written against. Every
/// request sends it as `Harklight-Api-Version`; the Server answers in that
/// version's shape (or the newest it has, if it is older). No header means
/// the baseline. Move `pin` only in the change that teaches the app the
/// shape of the version it names.
public enum HarklightAPIVersion {
    public static let headerName = "Harklight-Api-Version"
    /// The wire as it was before versioning; a Server or saved state that
    /// names no version speaks this one.
    public static let baseline = "2026-12-09"
    public static let pin = focusThreadShow

    /// Focus shows can open the thread containing the addressed item.
    public static let focusThreadShow = "2026-12-23"

    /// Focus shows can carry a URL without an item ID.
    public static let focusURLShow = "2026-12-13"

    /// Seen is split: the checkmark becomes `acknowledged` (`POST
    /// /v2/items/{id}/acknowledge`), and `seen` now means the person viewed
    /// the item (`POST /v2/items/{id}/seen` with its request revision).
    public static let seenAcknowledgedSplit = "2026-12-12"

    /// The version this client and a Server speak together: the older of
    /// the client's pin and what the Server applied on `GET /v2/me`. A Server
    /// that reports no `api` predates versioning and speaks the baseline.
    public static func spoken(with server: APIVersionRange?, pin: String = pin) -> String {
        min(pin, server?.version ?? baseline)
    }

    /// The one decision on whether the Seen/Acknowledged split is in force.
    /// Everything that differs between the two shapes asks this, through
    /// `ServerModelV2Presentation.seenAcknowledgedSplit`.
    public static func includesSeenAcknowledgedSplit(_ server: APIVersionRange?, pin: String = pin) -> Bool {
        spoken(with: server, pin: pin) >= seenAcknowledgedSplit
    }
}

/// `GET /v2/me` `api`: the version the Server applied to this request, and the
/// oldest and newest it serves. Absent from Servers that predate versioning.
public struct APIVersionRange: Equatable, Sendable {
    public let version: String
    public let oldest: String?
    public let newest: String?

    public init(version: String, oldest: String?, newest: String?) {
        self.version = version
        self.oldest = oldest
        self.newest = newest
    }
}
