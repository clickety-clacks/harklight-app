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
    public static let pin = "2026-12-11"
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
