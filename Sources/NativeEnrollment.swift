import AttentionDomain
import Foundation
import HarklightNativeRelay
import Security

enum NativeEnrollmentError: Error {
    case invalidIdentity
    case identityStorage
    case credentialUnavailable
    case emptyAPNsToken
    case noPendingEnrollment
    case wrongApprovedDevice
    case keyPending
    case keyInUse

    static func checkCredentialRead(_ status: OSStatus, itemExists: Bool = false) throws {
        if status == errSecInteractionNotAllowed || status == errSecNotAvailable ||
            (itemExists && status != errSecSuccess && status != errSecItemNotFound) {
            throw NativeEnrollmentError.credentialUnavailable
        }
    }
    static func checkCredentialRead(_ status: OSStatus, query: [String: Any],
                                    lookup: NativeKeychainLookup) throws {
        try checkCredentialRead(status)
        guard status != errSecSuccess, status != errSecItemNotFound else { return }
        // A failed material read is temporary when the same item can still
        // be found without requesting its protected value/reference.
        var existenceQuery = query
        existenceQuery.removeValue(forKey: kSecReturnData as String)
        existenceQuery.removeValue(forKey: kSecReturnRef as String)
        existenceQuery[kSecReturnAttributes as String] = true
        var attributes: CFTypeRef?
        try checkCredentialRead(status, itemExists: lookup(existenceQuery as CFDictionary, &attributes) == errSecSuccess)
    }
}

struct NativeEnrollmentSettings {
    static func certificateDER(from pem: String) -> Data? {
        let base64 = pem
            .replacingOccurrences(of: "-----BEGIN CERTIFICATE-----", with: "")
            .replacingOccurrences(of: "-----END CERTIFICATE-----", with: "")
            .filter { !$0.isWhitespace }
        return Data(base64Encoded: base64)
    }
}

enum NativeSessionMigration: Codable, Equatable {
    case redeeming(origin: URL, pending: NativeSessionRedemption, principal: APIPushPrincipal)
    case keyAttached(origin: URL, pending: NativeSessionRedemption, principal: APIPushPrincipal)
    case activating(origin: URL, proof: NativeSessionProof, signature: String)
    case active(origin: URL, proof: NativeSessionProof)
}

enum NativeHostedOrigin {
    static let production = URL(string: "https://app.harklight.net")!

    static func matches(_ origin: URL) -> Bool {
        #if DEBUG
        let process = ProcessInfo.processInfo
        if process.arguments.contains("--harklight-test-real-sign-in"),
           let fixture = process.environment["HARKLIGHT_FIRST_AGENT_FIXTURE_ORIGIN"],
           origin == URL(string: fixture) { return true }
        #endif
        return origin == production
    }
}

enum NativeFirstAgentAction: String, Codable {
    case opened, dismissed
}

struct NativeEnrollmentRecord: Codable, Equatable {
    var host: String
    var enrollmentPort: Int
    var relayPort: Int
    let trustedRootDER: Data
    let identityLabel: String
    var deviceLabel: String? = nil
    let deviceID: String
    let approvalCode: String
    let statusSecret: String
    /// Nil when the Server gave no deadline (it no longer expires requests).
    let expiresAt: Int64?
    let statusExpiresAt: Int64?
    var personID: String?
    var v2Revoked: Bool? = nil
    var v2PushRegistration: ClientAPIPushRegistrationState? = nil
    var serverDisplayName: String? = nil
    var accountDisplayName: String? = nil
    var notificationExplanationSeen: Bool? = nil
    var foregroundRelayConfirmed: Bool? = nil
    /// Stable local account/storage authority. Nil on records written before
    /// endpoint migration; those records use their enrollment host.
    var localProfileAuthority: String? = nil
    var notificationProfileGeneration: UUID? = nil
    var sessionMigration: NativeSessionMigration? = nil
    var legacyReceiptCutoff: Date? = nil
    var signedInOrigin: URL? = nil
    var pendingFirstAgentAction: NativeFirstAgentAction? = nil
    /// The sign-in email the server reported, kept for the default account name.
    var email: String? = nil
    /// The name the person gave this account. It is a label on this device
    /// only: it is never sent and has no part in identity or sign-in.
    var accountName: String? = nil
    /// Set when an account is added, until the person confirms its name.
    var accountNamePending: Bool? = nil

    var isApproved: Bool { personID != nil }
    /// The name the person chose, else the invitation's person label when it
    /// supplied one. Earlier builds saved the join screen's placeholder when
    /// the label was absent; that is not a name.
    var savedAccountName: String? {
        if let accountName, !accountName.isEmpty { return accountName }
        guard let accountDisplayName,
              !accountDisplayName.isEmpty,
              accountDisplayName != NativeJoinInvitation.unnamedAccountPlaceholder else { return nil }
        return accountDisplayName
    }
    /// Shared by Settings and contextual warnings so colliding names stay identifiable.
    func accountTitle(among accounts: [NativeEnrollmentRecord]) -> String {
        func label(_ record: NativeEnrollmentRecord) -> String {
            record.savedAccountName ?? record.serverDisplayName ?? record.host
        }
        let name = label(self)
        let matching = accounts.filter { label($0) == name }
        guard matching.count > 1,
              let index = matching.firstIndex(where: { $0.accountIdentity == accountIdentity }) else {
            return name
        }
        return "\(name) · Account \(index + 1)"
    }

    func errorLogAccountLabel(among accounts: [NativeEnrollmentRecord]) -> String {
        let title = accountTitle(among: accounts)
        let server = serverDisplayName ?? host
        return title == server ? title : "\(title) · \(server)"
    }

    var profileAuthority: String { localProfileAuthority ?? host }

    var accountIdentity: ProfileIdentity? {
        personID.map {
            ProfileIdentity(trustedRelayAuthority: ExactText(profileAuthority),
                            personID: ExactText($0), deviceID: ExactText(deviceID))
        }
    }

    var deviceURL: URL? {
        // The existing record stores the device listener port as relayPort.
        var origin = URLComponents()
        origin.scheme = "https"
        origin.host = host
        origin.port = relayPort
        return origin.url
    }

    var receiptCutoffBeforeOpeningOutbox: Date? {
        if case .active = sessionMigration { return legacyReceiptCutoff }
        return nil
    }

    func sameRecipient(personID: String, deviceID: String) -> Bool {
        NativeAuthorityBinding.samePerson(self.personID, personID) && ExactText(self.deviceID) == ExactText(deviceID)
    }

    func matchesRecoveryOrigin(_ origin: URL) -> Bool {
        if let signedInOrigin { return signedInOrigin == origin }
        return origin.scheme == "https" && origin.host?.lowercased() == host.lowercased()
    }

    /// Whether a sign-in at this server as this person is the saved account
    /// signing in again.
    func isSameAccount(origin: URL, personID: String) -> Bool {
        matchesRecoveryOrigin(origin) && NativeAuthorityBinding.samePerson(self.personID, personID)
    }

    /// The connected account a signed-out entry belongs to, if exactly one.
    func connectedAccount(among accounts: [NativeEnrollmentRecord]) -> NativeEnrollmentRecord? {
        guard let person = personID, !person.isEmpty else { return nil }
        let matches = accounts.filter { account in
            guard NativeAuthorityBinding.samePerson(account.personID, person) else { return false }
            if let origin = signedInOrigin {
                return account.signedInOrigin == origin
            }
            return account.signedInOrigin == nil && !trustedRootDER.isEmpty &&
                trustedRootDER == account.trustedRootDER && deviceURL == account.deviceURL
        }
        return matches.count == 1 ? matches.first : nil
    }

    func removalArchiveRecord() -> Self {
        Self(host: host, enrollmentPort: enrollmentPort, relayPort: relayPort,
             trustedRootDER: trustedRootDER, identityLabel: identityLabel,
             deviceLabel: deviceLabel, deviceID: deviceID, approvalCode: "", statusSecret: "",
             expiresAt: nil, statusExpiresAt: nil, personID: personID, v2Revoked: v2Revoked,
             serverDisplayName: serverDisplayName, accountDisplayName: accountDisplayName,
             localProfileAuthority: localProfileAuthority, signedInOrigin: signedInOrigin,
             email: email, accountName: accountName)
    }
}

/// The default name offered when an account is added.
enum NativeAccountName {
    static let personalMailDomains: Set<String> = [
        "gmail.com", "googlemail.com", "icloud.com", "me.com", "mac.com", "outlook.com", "hotmail.com",
        "live.com", "msn.com", "yahoo.com", "aol.com", "proton.me", "protonmail.com", "fastmail.com",
        "gmx.com", "hey.com"
    ]
    static let fallback = "Harklight account"
    private static let secondLevelLabels: Set<String> = ["co", "com", "org", "net", "ac", "gov", "edu", "or", "ne"]

    /// A personal mailbox gives its mailbox name; any other email gives the
    /// organisation from its domain; otherwise the server's name, else its
    /// host. A default that another saved account already uses becomes the
    /// full email, or the host.
    static func suggested(email: String?, serverName: String?, host: String?,
                          otherNames: [String]) -> String {
        let email = email?.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = host?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = fromEmail(email) ?? nonEmpty(serverName) ?? nonEmpty(host) ?? fallback
        let taken = Set(otherNames.map { $0.lowercased() })
        guard taken.contains(name.lowercased()) else { return name }
        return nonEmpty(email.flatMap { fromEmail($0) == nil ? nil : $0 }) ?? nonEmpty(host) ?? name
    }

    /// The names Settings › Accounts lists for other accounts: each saved
    /// account, and each signed-out one still listed on its own.
    static func listedNames(accounts: [NativeEnrollmentRecord], departed: [NativeEnrollmentRecord]) -> [String] {
        accounts.map { $0.savedAccountName ?? $0.serverDisplayName ?? $0.host }
            + departed.filter { $0.connectedAccount(among: accounts) == nil }.compactMap(\.savedAccountName)
    }

    private static func fromEmail(_ email: String?) -> String? {
        guard let email, let at = email.lastIndex(of: "@") else { return nil }
        let mailbox = String(email[..<at])
        let domain = email[email.index(after: at)...].lowercased()
        guard !mailbox.isEmpty, !domain.isEmpty else { return nil }
        if personalMailDomains.contains(domain) { return mailbox }
        var labels = domain.split(separator: ".").map(String.init)
        // A country domain can carry a second level (acme.co.uk), so drop that too.
        let countryDomain = labels.count > 2 && labels.last?.count == 2
        if labels.count > 1 { labels.removeLast() }
        if countryDomain, let last = labels.last, secondLevelLabels.contains(last) { labels.removeLast() }
        guard let organisation = labels.last, let first = organisation.first else { return nil }
        return first.uppercased() + organisation.dropFirst()
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}

/// Account identifiers are opaque wire bytes, including across Unicode forms.
enum NativeAuthorityBinding {
    static func samePerson(_ lhs: String?, _ rhs: String?) -> Bool {
        switch (lhs, rhs) {
        case let (.some(left), .some(right)): left.utf8.elementsEqual(right.utf8)
        case (.none, .none): true
        default: false
        }
    }
}

struct NativePendingSignIn: Codable {
    let origin: URL
    let transaction: NativeSignInAPI.Transaction
    let rememberMethod: Bool
    let allowsLegacyRecovery: Bool
    var redemption: NativeSessionRedemption?
    var addingAccount: Bool? = nil
    var email: String? = nil
}

private struct NativeEnrollmentAccounts: Codable {
    var records: [NativeEnrollmentRecord]
    var selected: ProfileIdentity?

    var selectedRecord: NativeEnrollmentRecord? {
        guard let selected else { return nil }
        return records.first { $0.accountIdentity == selected }
    }

    mutating func retain(_ record: NativeEnrollmentRecord, select: Bool) throws {
        guard let identity = record.accountIdentity else { throw NativeEnrollmentError.invalidIdentity }
        if let index = records.firstIndex(where: { $0.accountIdentity == identity }) {
            records[index] = record
        } else {
            records.append(record)
        }
        if select { selected = identity }
    }
}

typealias NativeKeychainLookup = @Sendable (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus

struct NativeEnrollmentStore {
    private let service: String
    private let keychainLookup: NativeKeychainLookup
    private static let account = "current-installation"
    private static let pendingSignInAccount = "pending-session-sign-in"
    private static let v2APNsAccount = "client-api-v2-apns-token"

    init(service: String = "co.clicketyclacks.Harklight.native-enrollment",
         keychainLookup: @escaping NativeKeychainLookup = { SecItemCopyMatching($0, $1) }) {
        self.service = service
        self.keychainLookup = keychainLookup
    }

    func pendingSignIn() throws -> NativePendingSignIn? {
        try loadData(account: Self.pendingSignInAccount).map {
            try JSONDecoder().decode(NativePendingSignIn.self, from: $0)
        }
    }

    func savePendingSignIn(_ pending: NativePendingSignIn) throws {
        try saveData(JSONEncoder().encode(pending), account: Self.pendingSignInAccount)
    }

    func clearPendingSignIn() throws {
        let status = SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service,
                                   kSecAttrAccount as String: Self.pendingSignInAccount] as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw NativeEnrollmentError.identityStorage
        }
    }

    func retainSignedInSession(origin: URL, proof: NativeSessionProof, result: NativeSignInAPI.Result,
                               label: String, attachedLegacy: NativeEnrollmentRecord?,
                               addingAccount: Bool = false,
                               earlierEntry: NativeEnrollmentRecord? = nil,
                               departedAccounts: [NativeEnrollmentRecord] = [],
                               fallbackEmail: String? = nil) throws -> NativeEnrollmentRecord {
        guard let host = origin.host, !result.personID.isEmpty, !result.deviceID.isEmpty else {
            throw NativeEnrollmentError.invalidIdentity
        }
        let current = try load()
        // Signing in again as the saved account updates it in place when the
        // server attaches the session to the same device. Sign-in gives a new
        // device only after the earlier entry has been signed out
        // (NativeAppLaunch.replaceEarlierEntries), so one person keeps one entry.
        let signingInAgain = current?.v2Revoked != true &&
            current?.isSameAccount(origin: origin, personID: result.personID) == true
        guard addingAccount || signingInAgain || current == nil || current?.v2Revoked == true else {
            throw NativeJoinError.existingAccount
        }
        let port = origin.port ?? 443
        var record = NativeEnrollmentRecord(host: host, enrollmentPort: port, relayPort: port,
            trustedRootDER: Data(), identityLabel: "", deviceLabel: label, deviceID: result.deviceID,
            approvalCode: "", statusSecret: "", expiresAt: nil, statusExpiresAt: nil, personID: result.personID,
            localProfileAuthority: origin.absoluteString)
        if let old = attachedLegacy, result.oldDevice == .attached,
           old.sameRecipient(personID: result.personID, deviceID: result.deviceID) {
            record = old
            record.v2Revoked = nil
        }
        record.signedInOrigin = origin
        if signingInAgain, current?.deviceID == record.deviceID {
            record.pendingFirstAgentAction = current?.pendingFirstAgentAction
        }
        if let name = result.displayName, !name.isEmpty { record.accountDisplayName = name }
        if let email = [result.email, fallbackEmail].compactMap({ $0 }).first(where: { !$0.isEmpty }) {
            record.email = email
        }
        let saved = try accounts()
        // Signing in again keeps the account's name; only an added account is named.
        if let earlier = earlierEntry ?? saved.first(where: { $0.accountIdentity == record.accountIdentity }) {
            record.accountName = earlier.accountName ?? record.accountName
        } else if record.accountName == nil {
            record.accountName = NativeAccountName.suggested(email: record.email, serverName: record.serverDisplayName,
                host: host, otherNames: NativeAccountName.listedNames(
                    accounts: saved.filter { $0.accountIdentity != record.accountIdentity },
                    departed: departedAccounts.filter { !$0.isSameAccount(origin: origin, personID: result.personID) }))
            record.accountNamePending = true
        }
        record.sessionMigration = .active(origin: origin, proof: proof)
        if addingAccount || signingInAgain {
            try retainAccount(record)
        } else {
            try save(record)
        }
        return record
    }

    func load() throws -> NativeEnrollmentRecord? {
        try loadAccounts().selectedRecord
    }

    func accounts() throws -> [NativeEnrollmentRecord] {
        try loadAccounts().records
    }

    func selectAccount(_ identity: ProfileIdentity) throws {
        var accounts = try loadAccounts()
        guard accounts.records.contains(where: { $0.accountIdentity == identity && $0.v2Revoked != true }) else {
            throw NativeJoinError.superseded
        }
        accounts.selected = identity
        try saveAccounts(accounts)
    }

    /// Names a saved account on this device and confirms its name.
    func setAccountName(_ name: String, for identity: ProfileIdentity) throws {
        var accounts = try loadAccounts()
        guard let index = accounts.records.firstIndex(where: { $0.accountIdentity == identity }) else {
            throw NativeJoinError.superseded
        }
        accounts.records[index].accountName = name
        accounts.records[index].accountNamePending = nil
        try saveAccounts(accounts)
    }

    func retainAccount(_ record: NativeEnrollmentRecord) throws {
        var accounts = try loadAccounts()
        try accounts.retain(record, select: true)
        try saveAccounts(accounts)
    }

    private func loadAccounts() throws -> NativeEnrollmentAccounts {
        guard let data = try loadData(account: Self.account) else {
            return NativeEnrollmentAccounts(records: [], selected: nil)
        }
        let decoder = JSONDecoder()
        if let accounts = try? decoder.decode(NativeEnrollmentAccounts.self, from: data) {
            return accounts
        }
        let legacy = try decoder.decode(NativeEnrollmentRecord.self, from: data)
        return NativeEnrollmentAccounts(records: [legacy], selected: legacy.accountIdentity)
    }

    private func loadData(account: String) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = keychainLookup(query as CFDictionary, &result)
        try NativeEnrollmentError.checkCredentialRead(status, query: query, lookup: keychainLookup)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw NativeEnrollmentError.identityStorage
        }
        return data
    }

    func v2APNsAddress() throws -> String? {
        try loadData(account: Self.v2APNsAccount)?.map { String(format: "%02x", $0) }.joined()
    }

    func storeV2APNsToken(_ token: Data) throws {
        guard !token.isEmpty else {
            try clearV2APNsToken()
            throw NativeEnrollmentError.emptyAPNsToken
        }
        try saveData(token, account: Self.v2APNsAccount)
    }

    func clearV2APNsToken() throws {
        let status = SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service,
                                   kSecAttrAccount as String: Self.v2APNsAccount] as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw NativeEnrollmentError.identityStorage
        }
    }

    /// Reads only durable enrollment material so launch can distinguish an
    /// upgrade from a fresh install before it writes any release-note marker.
    func hasSavedInstallationState() throws -> Bool {
        try load() != nil
    }

    func lateProof(for record: NativeEnrollmentRecord, message: Data) throws -> NativeSessionRedemption.OldProof {
        if let namespace = guidedIdentityNamespace(for: record.identityLabel) {
            return try NativeInstallationIdentityStore(namespace: namespace)
                .lateSignInProof(deviceID: record.deviceID, message: message)
        }
        var key: SecKey?
        if let retained = identity(label: record.identityLabel) {
            _ = SecIdentityCopyPrivateKey(retained, &key)
        }
        guard let key else { throw NativeEnrollmentError.invalidIdentity }
        return try NativeInstallationIdentityStore.lateSignInProof(key: key, deviceID: record.deviceID, message: message)
    }

    func material(from record: NativeEnrollmentRecord) throws -> NativeInstallationMaterial {
        guard let personID = record.personID,
              !personID.isEmpty,
              let deviceURL = record.deviceURL else {
            throw NativeEnrollmentError.invalidIdentity
        }
        let clientIdentity: SecIdentity
        if let namespace = guidedIdentityNamespace(for: record.identityLabel) {
            let installation = try NativeInstallationIdentityStore(namespace: namespace,
                keychainLookup: keychainLookup).loadExisting()
            guard installation.label == record.identityLabel,
                  installation.deviceID == record.deviceID else {
                throw NativeEnrollmentError.invalidIdentity
            }
            clientIdentity = installation.value
        } else if let retained = try readableIdentity(label: record.identityLabel) {
            clientIdentity = retained
        } else {
            throw NativeEnrollmentError.invalidIdentity
        }
        var certificate: SecCertificate?
        let certificateStatus = SecIdentityCopyCertificate(clientIdentity, &certificate)
        try NativeEnrollmentError.checkCredentialRead(certificateStatus, itemExists: true)
        guard certificateStatus == errSecSuccess,
              let certificate,
              DeviceCertificateBinding.matches(SecCertificateCopyData(certificate) as Data,
                                               expectedDeviceID: record.deviceID) else {
            throw NativeEnrollmentError.invalidIdentity
        }
        let profile = ProfileContext(identity: ProfileIdentity(trustedRelayAuthority: ExactText(record.profileAuthority),
                                                               personID: ExactText(personID),
                                                               deviceID: ExactText(record.deviceID)),
                                     transportMode: .relay)
        return NativeInstallationMaterial(context: profile,
                                          deviceURL: deviceURL,
                                          keychainIdentity: clientIdentity,
                                          trustedRootDER: record.trustedRootDER)
    }

    private func guidedIdentityNamespace(for label: String) -> String? {
        let certificateSuffix = ".certificate"
        guard label.hasPrefix(service + ".key."), label.hasSuffix(certificateSuffix) else { return nil }
        return String(label.dropLast(certificateSuffix.count))
    }

    func retainApprovedGuided(_ record: NativeEnrollmentRecord,
                              expectedPersonID: String,
                              expectedDeviceID: String,
                              replacingUnconfirmedAccount: NativeEnrollmentRecord? = nil,
                              addingAccount: Bool = false) throws {
        guard NativeAuthorityBinding.samePerson(record.personID, expectedPersonID),
              record.deviceID == expectedDeviceID, record.isApproved else {
            throw NativeEnrollmentError.wrongApprovedDevice
        }
        _ = try material(from: record)
        if addingAccount {
            if let existing = try accounts().first(where: { $0.accountIdentity == record.accountIdentity }) {
                guard let identity = existing.accountIdentity, existing.sameNotificationProfile(as: record) else {
                    throw NativeJoinError.superseded
                }
                try selectAccount(identity)
            } else {
                try retainAccount(record)
            }
            return
        }
        if let current = try load(), current.isApproved {
            let isSameEnrollment = current.deviceID == record.deviceID &&
                NativeAuthorityBinding.samePerson(current.personID, record.personID) &&
                current.host == record.host && current.enrollmentPort == record.enrollmentPort &&
                current.relayPort == record.relayPort && current.trustedRootDER == record.trustedRootDER &&
                current.profileAuthority == record.profileAuthority
            guard isSameEnrollment || current == replacingUnconfirmedAccount else {
                throw NativeJoinError.existingAccount
            }
            guard isSameEnrollment else {
                // The prior enrollment remains durably attached to its
                // unconfirmed standalone departure. A newly approved
                // invitation receives its own identity and replaces only the
                // active-enrollment pointer; the prior profile data is intact.
                try save(record)
                return
            }
            // A repeated approved status is not a new installation. Keep the
            // existing durable APNs operation/revision and enrollment record.
            return
        }
        try save(record)
    }

    func markNotificationExplanationSeen(for deviceID: String) throws {
        guard var record = try load(), record.isApproved, record.deviceID == deviceID else {
            throw NativeEnrollmentError.wrongApprovedDevice
        }
        record.notificationExplanationSeen = true
        try save(record)
    }

    func markForegroundRelayConfirmed(for deviceID: String) throws {
        guard var record = try load(), record.isApproved, record.deviceID == deviceID else {
            throw NativeEnrollmentError.wrongApprovedDevice
        }
        record.foregroundRelayConfirmed = true
        try save(record)
    }

    func saveSessionMigration(_ migration: NativeSessionMigration?, for expected: NativeEnrollmentRecord) throws {
        guard var current = try load(), current.isApproved, current.v2Revoked != true,
              current.host == expected.host, current.trustedRootDER == expected.trustedRootDER,
              current.deviceID == expected.deviceID, current.profileAuthority == expected.profileAuthority,
              NativeAuthorityBinding.samePerson(current.personID, expected.personID),
              current.sessionMigration == expected.sessionMigration else {
            throw NativeJoinError.superseded
        }
        if case let .active(origin, _) = migration {
            current.signedInOrigin = origin
            if current.legacyReceiptCutoff == nil {
                current.legacyReceiptCutoff = Date().addingTimeInterval(-30 * 24 * 60 * 60)
            }
        }
        current.sessionMigration = migration
        try save(current)
    }

    func clearAfterConfirmedRemoval(of expected: NativeEnrollmentRecord, selectRemaining: Bool = true) throws {
        try removeLocalRecord(expected, selectRemaining: selectRemaining)
    }

    func removeLocalRecord(_ expected: NativeEnrollmentRecord, selectRemaining: Bool = true) throws {
        var accounts = try loadAccounts()
        guard !accounts.records.isEmpty else { return }
        guard let index = accounts.records.firstIndex(where: {
            $0.accountIdentity == expected.accountIdentity && $0.host == expected.host &&
                $0.trustedRootDER == expected.trustedRootDER
        }) else {
            throw NativeJoinError.superseded
        }
        let removed = accounts.records.remove(at: index)
        if accounts.selected == removed.accountIdentity {
            accounts.selected = selectRemaining ? accounts.records.first { $0.v2Revoked != true }?.accountIdentity : nil
        }
        guard accounts.records.isEmpty else {
            try saveAccounts(accounts)
            return
        }
        let status = SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service,
                                   kSecAttrAccount as String: Self.account] as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw NativeEnrollmentError.identityStorage
        }
    }

    func retireDeviceIdentity(_ record: NativeEnrollmentRecord) throws {
        if let namespace = guidedIdentityNamespace(for: record.identityLabel) {
            try NativeInstallationIdentityStore(namespace: namespace).retire()
            return
        }
        guard identity(label: record.identityLabel) != nil else { return }
        _ = try material(from: record)
        let query: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecAttrLabel as String: record.identityLabel
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw NativeEnrollmentError.identityStorage
        }
    }

    /// Check and update the protected record in one main-actor operation.
    @MainActor func updateV2PushRegistration<T>(
        for expected: NativeEnrollmentRecord, _ update: (inout ClientAPIPushRegistrationState) throws -> T
    ) throws -> T {
        var accounts = try loadAccounts()
        guard let index = accounts.records.firstIndex(where: { $0.sameNotificationProfile(as: expected) }) else {
            throw NativeJoinError.superseded
        }
        var record = accounts.records[index]
        let prior = record.v2PushRegistration ?? ClientAPIPushRegistrationState()
        var next = prior
        let result = try update(&next)
        if next != prior {
            record.v2PushRegistration = next
            accounts.records[index] = record
            try saveAccounts(accounts)
        }
        return result
    }

    @MainActor func markV2Revoked(_ expected: NativeEnrollmentRecord) throws {
        var accounts = try loadAccounts()
        guard let index = accounts.records.firstIndex(where: { $0.sameNotificationProfile(as: expected) }) else {
            throw NativeJoinError.superseded
        }
        guard accounts.records[index].v2Revoked != true else { return }
        accounts.records[index].v2Revoked = true
        try saveAccounts(accounts)
    }

    @MainActor func updatePendingFirstAgentAction(for identity: ProfileIdentity,
                                                 from prior: NativeFirstAgentAction?,
                                                 to next: NativeFirstAgentAction?) throws {
        guard var record = try load(), record.matchesNotificationIdentity(identity),
              record.v2Revoked != true, case .active = record.sessionMigration,
              record.pendingFirstAgentAction == prior else { return }
        record.pendingFirstAgentAction = next
        try save(record)
    }

    private func identity(label: String) -> SecIdentity? {
        try? readableIdentity(label: label)
    }

    private func readableIdentity(label: String) throws -> SecIdentity? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecAttrLabel as String: label,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = keychainLookup(query as CFDictionary, &result)
        try NativeEnrollmentError.checkCredentialRead(status, query: query, lookup: keychainLookup)
        guard status == errSecSuccess else { return nil }
        return (result as! SecIdentity)
    }

    private func save(_ record: NativeEnrollmentRecord) throws {
        var accounts = try loadAccounts()
        if let selected = accounts.selected, selected != record.accountIdentity {
            accounts.records.removeAll { $0.accountIdentity == selected }
        }
        try accounts.retain(record, select: true)
        try saveAccounts(accounts)
    }

    private func saveAccounts(_ accounts: NativeEnrollmentAccounts) throws {
        let encoder = JSONEncoder()
        if accounts.records.count == 1, let selected = accounts.selectedRecord {
            try saveData(encoder.encode(selected), account: Self.account)
        } else {
            try saveData(encoder.encode(accounts), account: Self.account)
        }
    }

    private func saveData(_ data: Data, account: String) throws {
        let match: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemUpdate(match as CFDictionary,
                                   [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw NativeEnrollmentError.identityStorage }
        var addition = match
        addition[kSecValueData as String] = data
        addition[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard SecItemAdd(addition as CFDictionary, nil) == errSecSuccess else {
            throw NativeEnrollmentError.identityStorage
        }
    }
}

final class EnrollmentTrustDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let host: String
    let root: SecCertificate?
    let identity: SecIdentity?

    init(host: String, rootDER: Data, identity: SecIdentity? = nil) {
        self.host = host
        self.root = SecCertificateCreateWithData(nil, rootDER as CFData)
        self.identity = identity
    }

    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        // The status secret in the request body must not follow a redirect to another host.
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodClientCertificate,
           challenge.protectionSpace.host == host {
            if let identity {
                completionHandler(.useCredential, URLCredential(identity: identity, certificates: nil, persistence: .forSession))
            } else {
                // The enrollment listener requests certificates optionally;
                // the first join has none. This ephemeral session has no
                // credential store, so default handling sends no identity.
                completionHandler(.performDefaultHandling, nil)
            }
            return
        }
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              challenge.protectionSpace.host == host,
              let trust = challenge.protectionSpace.serverTrust,
              let root,
              SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, host as CFString)) == errSecSuccess,
              SecTrustSetAnchorCertificates(trust, [root] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustEvaluateWithError(trust, nil) else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}
